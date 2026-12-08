import Foundation

/// Must match PROTOCOL_VERSION in server/src/protocol.ts.
public let relayProtocolVersion = 1

public struct DeviceCredentials: Codable, Equatable {
    public let deviceId: String
    public let deviceSecret: String
    public var authorization: String { "Device \(deviceId).\(deviceSecret)" }
}

public enum RelayState: Equatable {
    case stopped
    case connecting
    case connected
    /// Not connected; will retry by itself.
    case offline(String)
    /// The server speaks a newer protocol.
    case needsUpdate
    /// The server no longer knows this Mac (unlinked or reset). Register again.
    case unlinked
}

/// Keeps one WebSocket open to the server, answers its requests with FileService, and reconnects
/// with backoff when the network or the Mac's sleep breaks the connection.
public final class RelayClient: NSObject, URLSessionWebSocketDelegate {
    public var onStateChange: ((RelayState) -> Void)?
    public private(set) var state: RelayState = .stopped {
        didSet {
            let s = state
            DispatchQueue.main.async { self.onStateChange?(s) }
        }
    }

    private let serverURL: URL
    private let credentials: DeviceCredentials
    private let files: FileService
    private let agentVersion: String
    private let macName: String

    private let delegateQueue: OperationQueue = {
        let q = OperationQueue()
        q.maxConcurrentOperationCount = 1
        q.name = "relay.socket"
        return q
    }()
    /// File work runs here, a few at a time, so a slow download doesn't block other requests.
    private let workQueue: OperationQueue = {
        let q = OperationQueue()
        q.maxConcurrentOperationCount = 4
        q.name = "relay.files"
        return q
    }()
    private lazy var session = URLSession(configuration: .default, delegate: self, delegateQueue: delegateQueue)
    private var task: URLSessionWebSocketTask?
    private var pingTimer: DispatchSourceTimer?
    private var retryDelay: TimeInterval = 1
    private var retryWork: DispatchWorkItem?
    private var running = false

    public init(serverURL: URL, credentials: DeviceCredentials, files: FileService, agentVersion: String, macName: String) {
        self.serverURL = serverURL
        self.credentials = credentials
        self.files = files
        self.agentVersion = agentVersion
        self.macName = macName
    }

    public func start() {
        delegateQueue.addOperation {
            guard !self.running else { return }
            self.running = true
            self.connect()
        }
    }

    public func stop() {
        delegateQueue.addOperation {
            self.running = false
            self.retryWork?.cancel()
            self.stopPing()
            self.task?.cancel(with: .goingAway, reason: nil)
            self.task = nil
            self.state = .stopped
        }
    }

    /// Reconnect at once, e.g. after the Mac wakes or the network comes back.
    public func reconnectNow() {
        delegateQueue.addOperation {
            guard self.running, self.state != .connected else { return }
            self.retryWork?.cancel()
            self.retryDelay = 1
            self.task?.cancel(with: .goingAway, reason: nil)
            self.task = nil
            self.connect()
        }
    }

    // MARK: - Connection

    private func connect() {
        guard running else { return }
        var components = URLComponents(url: serverURL.appendingPathComponent("device/connect"), resolvingAgainstBaseURL: false)!
        components.scheme = components.scheme == "http" ? "ws" : "wss"
        var request = URLRequest(url: components.url!)
        request.setValue(credentials.authorization, forHTTPHeaderField: "Authorization")
        let task = session.webSocketTask(with: request)
        task.maximumMessageSize = 64 * 1024 * 1024
        self.task = task
        state = .connecting
        task.resume()
        receive(on: task)
    }

    private func scheduleReconnect(_ reason: String) {
        stopPing()
        task = nil
        guard running else { return }
        state = .offline(reason)
        let delay = retryDelay
        retryDelay = min(retryDelay * 2, 60)
        let work = DispatchWorkItem { [weak self] in
            self?.delegateQueue.addOperation { self?.connect() }
        }
        retryWork = work
        DispatchQueue.global().asyncAfter(deadline: .now() + delay, execute: work)
    }

    public func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol protocol: String?) {
        guard webSocketTask === task else { return }
        retryDelay = 1
        send(["type": "hello", "protocol": relayProtocolVersion, "agentVersion": agentVersion, "macName": macName])
        state = .connected
        startPing(webSocketTask)
    }

    public func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask,
                           didCloseWith closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) {
        guard webSocketTask === task else { return }
        switch closeCode.rawValue {
        case 4001:
            running = false
            stopPing()
            state = .needsUpdate
        case 4003:
            running = false
            stopPing()
            state = .unlinked
        case 4000:
            // Another copy of this app took over the connection: don't fight it.
            running = false
            stopPing()
            state = .offline("Connected from another copy of this app")
        default:
            scheduleReconnect("Connection closed")
        }
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard task === self.task else { return }
        let status = (task.response as? HTTPURLResponse)?.statusCode
        if status == 401 || status == 403 {
            running = false
            stopPing()
            state = .unlinked
            return
        }
        if error != nil { scheduleReconnect(Self.describe(error)) }
    }

    private func receive(on task: URLSessionWebSocketTask) {
        task.receive { [weak self] result in
            guard let self, task === self.task else { return }
            switch result {
            case .success(.string(let text)):
                self.handle(text)
                self.receive(on: task)
            case .success(.data(let data)):
                self.handle(String(decoding: data, as: UTF8.self))
                self.receive(on: task)
            case .success:
                self.receive(on: task)
            case .failure:
                break // didCompleteWithError / didCloseWith decide what happens next.
            }
        }
    }

    // MARK: - Requests

    private func handle(_ text: String) {
        if text == "pong" { return }
        guard let data = text.data(using: .utf8),
              let message = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              message["type"] as? String == "req",
              let id = message["id"] as? String,
              let op = message["op"] as? String else { return }
        let args = message["args"] as? [String: Any] ?? [:]
        workQueue.addOperation { [weak self] in
            guard let self else { return }
            do {
                let result = try self.files.handle(op: op, args: args)
                self.send(["type": "res", "id": id, "ok": true, "result": result])
            } catch {
                let failure = FileService.relayError(error)
                self.send(["type": "res", "id": id, "ok": false,
                           "error": ["code": failure.code, "message": failure.message]])
            }
        }
    }

    private func send(_ message: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: message),
              let text = String(data: data, encoding: .utf8) else { return }
        delegateQueue.addOperation {
            self.task?.send(.string(text)) { _ in }
        }
    }

    // MARK: - Keepalive

    private func startPing(_ task: URLSessionWebSocketTask) {
        stopPing()
        let timer = DispatchSource.makeTimerSource(queue: .global())
        timer.schedule(deadline: .now() + 25, repeating: 25)
        timer.setEventHandler { [weak self, weak task] in
            guard let task else { return }
            self?.delegateQueue.addOperation { task.send(.string("ping")) { _ in } }
        }
        timer.resume()
        pingTimer = timer
    }

    private func stopPing() {
        pingTimer?.cancel()
        pingTimer = nil
    }

    static func describe(_ error: Error?) -> String {
        guard let error = error as? URLError else { return "Can't reach the server" }
        switch error.code {
        case .notConnectedToInternet, .networkConnectionLost: return "No internet connection"
        case .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed: return "Can't reach the server"
        case .timedOut: return "The server didn't answer"
        default: return "Connection lost"
        }
    }
}
