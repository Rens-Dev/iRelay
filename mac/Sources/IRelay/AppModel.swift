import AppKit
import Foundation
import Network
import RelayCore
import ServiceManagement

/// Everything the menu shows, and the work behind its buttons.
@MainActor
final class AppModel: ObservableObject {
    @Published var state: RelayState = .stopped
    @Published var pairing: ServerAPI.PairingCode?
    @Published var pairingExpires: Date?
    @Published var message: String?
    @Published var busy = false
    @Published var startsAtLogin = SMAppService.mainApp.status == .enabled

    let serverURL: URL
    private let api: ServerAPI
    private var client: RelayClient?
    private let pathMonitor = NWPathMonitor()
    private let files = FileService(makeGuard: {
        PathGuard.forCurrentUser(appName: AppNames.lookup, include: AppFolderChoices.include)
    })

    static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"

    init() {
        // Info.plist key set by scripts/build-app.sh; `defaults write io.github.rens-dev.irelay ServerURL …` overrides it.
        let configured = UserDefaults.standard.string(forKey: "ServerURL")
            ?? Bundle.main.object(forInfoDictionaryKey: "RelayServerURL") as? String
            ?? "http://localhost:8787"
        serverURL = URL(string: configured)!
        api = ServerAPI(baseURL: serverURL)

        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.client?.reconnectNow() }
        }
        pathMonitor.pathUpdateHandler = { [weak self] path in
            guard path.status == .satisfied else { return }
            Task { @MainActor in self?.client?.reconnectNow() }
        }
        pathMonitor.start(queue: .global())

        Task { await start() }
    }

    private var keychainAccount: String { serverURL.absoluteString }

    /// Register this Mac once, then stay connected.
    func start() async {
        requestFolderAccess()
        var stored = CredentialStore.load(account: keychainAccount)
        if stored == nil {
            do {
                let fresh = try await api.register(macName: Host.current().localizedName ?? "Mac")
                try CredentialStore.save(fresh, account: keychainAccount)
                stored = fresh
            } catch {
                message = "Couldn't reach the server: \(error.localizedDescription) Retrying in 30 s."
                try? await Task.sleep(nanoseconds: 30_000_000_000)
                await start()
                return
            }
        }
        guard let credentials = stored else { return }
        let client = RelayClient(serverURL: serverURL, credentials: credentials, files: files,
                                 agentVersion: Self.version, macName: Host.current().localizedName ?? "Mac")
        client.onStateChange = { [weak self, weak client] state in
            Task { @MainActor in
                // Ignore a client that was already replaced or stopped.
                guard let self, let client, self.client === client else { return }
                self.stateChanged(state)
            }
        }
        self.client = client
        client.start()
    }

    private func stateChanged(_ new: RelayState) {
        state = new
        if new == .unlinked {
            // The server forgot this Mac: start over with a new identity.
            CredentialStore.delete(account: keychainAccount)
            client = nil
            pairing = nil
            message = "This Mac was unlinked. Get a new pairing code to link Claude again."
            Task { await start() }
        }
    }

    /// Show a one-time code to type into Claude's linking page.
    func getPairingCode() async {
        guard let credentials = CredentialStore.load(account: keychainAccount) else { return }
        busy = true
        defer { busy = false }
        do {
            let code = try await api.pairingCode(credentials)
            pairing = code
            pairingExpires = Date().addingTimeInterval(TimeInterval(code.expiresIn))
            message = nil
        } catch ServerAPI.APIError.unlinked {
            stateChanged(.unlinked)
        } catch {
            message = "Couldn't get a code: \(error.localizedDescription)"
        }
    }

    func copyPairingCode() {
        guard let pairing else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(pairing.code, forType: .string)
    }

    /// Revoke every Claude link to this Mac and forget its identity.
    func unlink() async {
        guard let credentials = CredentialStore.load(account: keychainAccount) else { return }
        busy = true
        defer { busy = false }
        // Detach the current connection first, so the server closing it doesn't look like a surprise unlink.
        let old = client
        client = nil
        old?.stop()
        do {
            try await api.unlink(credentials)
            CredentialStore.delete(account: keychainAccount)
            pairing = nil
            state = .unlinked
            message = "Unlinked. Claude can no longer reach this Mac. Use Link Claude… to connect again."
            await start() // a fresh identity, ready to link again
        } catch {
            message = "Couldn't unlink: \(error.localizedDescription)"
            client = old
            old?.start()
        }
    }

    func setStartsAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            message = "Couldn't change the login item: \(error.localizedDescription)"
        }
        startsAtLogin = SMAppService.mainApp.status == .enabled
    }

    /// The user ticked or unticked an app folder: serve the new set from the next request on.
    func appFoldersChanged() {
        files.refresh()
    }

    func openICloudDrive() {
        NSWorkspace.shared.open(files.pathGuard.root)
    }

    /// Touch each folder once so macOS asks for access now, not in the middle of a Claude request.
    private func requestFolderAccess() {
        let roots = files.pathGuard.allowedRealRoots // plain URLs: safe to hand to another thread
        DispatchQueue.global().async {
            for root in roots {
                _ = try? FileManager.default.contentsOfDirectory(atPath: root.path)
            }
        }
    }
}

/// Names an app's iCloud container after the app, as Finder does: "iCloud~md~obsidian" → "Obsidian".
enum AppNames {
    private static var cache: [String: String?] = [:]
    private static let lock = NSLock()

    static func lookup(_ containerID: String) -> String? {
        lock.lock()
        defer { lock.unlock() }
        if let known = cache[containerID] { return known }
        // Container "iCloud~md~obsidian" usually belongs to the app with bundle ID "md.obsidian".
        var bundleID = containerID.replacingOccurrences(of: "~", with: ".")
        if bundleID.hasPrefix("iCloud.") { bundleID.removeFirst("iCloud.".count) }
        var name: String?
        if let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            let shown = FileManager.default.displayName(atPath: app.path)
            name = shown.hasSuffix(".app") ? String(shown.dropLast(4)) : shown
        }
        cache.updateValue(name, forKey: containerID) // nil is cached too: no app found, use the fallback
        return name
    }
}

/// Which apps' iCloud folders Claude may see. Unset means Finder's choice: apps that keep documents.
enum AppFolderChoices {
    static let key = "AppFolderChoices"

    static func load() -> [String: Bool] {
        UserDefaults.standard.dictionary(forKey: key) as? [String: Bool] ?? [:]
    }

    static func save(_ choices: [String: Bool]) {
        UserDefaults.standard.set(choices, forKey: key)
    }

    static func include(_ container: PathGuard.AppContainer) -> Bool {
        load()[container.id] ?? container.hasDocuments
    }
}
