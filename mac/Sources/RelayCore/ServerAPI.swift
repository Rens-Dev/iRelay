import Foundation
import Security

/// The server's HTTP endpoints for the Mac app (server/src/index.ts, "/device/…").
public struct ServerAPI {
    public let baseURL: URL

    public init(baseURL: URL) {
        self.baseURL = baseURL
    }

    public enum APIError: Error, LocalizedError {
        case unlinked
        case server(Int)
        case badResponse

        public var errorDescription: String? {
            switch self {
            case .unlinked: return "The server no longer knows this Mac."
            case .server(let status): return "The server answered \(status)."
            case .badResponse: return "The server's answer was not understood."
            }
        }
    }

    public func register(macName: String) async throws -> DeviceCredentials {
        let data = try await post("device/register", body: ["macName": macName], auth: nil)
        return try JSONDecoder().decode(DeviceCredentials.self, from: data)
    }

    public struct PairingCode: Decodable {
        public let code: String
        public let expiresIn: Int
        /// "ABCD-EFGH", easier to read and type.
        public var display: String { "\(code.prefix(4))-\(code.dropFirst(4))" }
    }

    public func pairingCode(_ credentials: DeviceCredentials) async throws -> PairingCode {
        let data = try await post("device/pair", body: [:], auth: credentials)
        return try JSONDecoder().decode(PairingCode.self, from: data)
    }

    public func unlink(_ credentials: DeviceCredentials) async throws {
        _ = try await post("device/unlink", body: [:], auth: credentials)
    }

    private func post(_ path: String, body: [String: String], auth: DeviceCredentials?) async throws -> Data {
        var request = URLRequest(url: baseURL.appendingPathComponent(path))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let auth { request.setValue(auth.authorization, forHTTPHeaderField: "Authorization") }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw APIError.badResponse }
        if http.statusCode == 401 { throw APIError.unlinked }
        guard (200..<300).contains(http.statusCode) else { throw APIError.server(http.statusCode) }
        return data
    }
}

/// Stores this Mac's device ID and secret in the login keychain.
public enum CredentialStore {
    static let service = "io.github.rens-dev.irelay.device"
    /// Where versions before the iRelay rename kept it. Read once and moved, so a Mac stays linked.
    static let legacyService = "app.icloudrelay.device"

    public static func load(account: String) -> DeviceCredentials? {
        if let current = read(service: service, account: account) { return current }
        guard let old = read(service: legacyService, account: account) else { return nil }
        if (try? save(old, account: account)) != nil { delete(service: legacyService, account: account) }
        return old
    }

    static func read(service: String, account: String) -> DeviceCredentials? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return try? JSONDecoder().decode(DeviceCredentials.self, from: data)
    }

    public static func save(_ credentials: DeviceCredentials, account: String) throws {
        delete(service: service, account: account) // the legacy entry stays until this save worked
        let data = try JSONEncoder().encode(credentials)
        let item: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            kSecValueData as String: data,
        ]
        let status = SecItemAdd(item as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
    }

    public static func delete(account: String) {
        delete(service: service, account: account)
        delete(service: legacyService, account: account)
    }

    static func delete(service: String, account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
    }
}
