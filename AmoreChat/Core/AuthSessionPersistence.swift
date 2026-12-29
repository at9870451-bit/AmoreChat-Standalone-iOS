import Foundation

/// Credentials never enter UserDefaults, metadata files, logs, or the chat database.
struct AuthSessionCredentials: Codable, Sendable {
    let accessToken: String
    let refreshToken: String?
    let expiresAt: Date?
    let userID: Int64?
    let origin: String
    // Set durably BEFORE a rotating POST. An ambiguous response must never replay its refresh token.
    var refreshPending: Bool = false
    var requiresRenewal: Bool = false
}

/// Only server-verified, non-secret discovery/profile metadata. Not an authorization grant.
struct AuthSessionSnapshot: Codable, Sendable {
    let user: BackendUser
    let publicConfig: BackendPublicConfig?
    let models: [BackendServerModel]
    let verifiedAt: Date
    let origin: String
}

@MainActor
protocol AuthSessionPersistence: AnyObject {
    func loadCredentials() throws -> AuthSessionCredentials?
    func saveCredentials(_ credentials: AuthSessionCredentials) throws
    func loadSnapshot() throws -> AuthSessionSnapshot?
    func saveSnapshot(_ snapshot: AuthSessionSnapshot) throws
    func clear()
}

/// Injectable so persistence tests never touch the device's real Keychain.
@MainActor
protocol AuthCredentialStorage {
    func sessionData() throws -> Data?
    func legacyToken() throws -> String?
    func saveSessionData(_ data: Data) throws
    func clear()
}

@MainActor
private struct KeychainAuthCredentialStorage: AuthCredentialStorage {
    func sessionData() throws -> Data? { try BackendTokenKeychain.loadSessionData() }
    func legacyToken() throws -> String? { try BackendTokenKeychain.load() }
    func saveSessionData(_ data: Data) throws { try BackendTokenKeychain.saveSessionData(data) }
    func clear() { BackendTokenKeychain.remove() }
}

@MainActor
final class DeviceAuthSessionPersistence: AuthSessionPersistence {
    static var origin: String { BackendConfig.baseURL.absoluteString }
    private let fileManager: FileManager
    private let credentialStorage: any AuthCredentialStorage
    private let directory: URL
    private var snapshotURL: URL { directory.appendingPathComponent("verified-session.json") }

    init(directory: URL? = nil, fileManager: FileManager = .default,
         credentialStorage: (any AuthCredentialStorage)? = nil) {
        self.fileManager = fileManager
        self.credentialStorage = credentialStorage ?? KeychainAuthCredentialStorage()
        self.directory = directory ?? fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("VerifiedBackendSession", isDirectory: true)
    }

    func loadCredentials() throws -> AuthSessionCredentials? {
        if let data = try credentialStorage.sessionData() {
            let value = try JSONDecoder().decode(AuthSessionCredentials.self, from: data)
            // 凭据不绑域名：换线路（候选域名切换/热更新）后仍是同一账号，
            // 只要求存的是合法 https origin，绝不因当前域名不同就当未登录。
            guard BackendConfig.sanitizedEndpoint(value.origin) != nil else { return nil }
            return value
        }
        // Keep the old token intact. No unverified JWT claims are used to invent a local identity.
        guard let legacy = try credentialStorage.legacyToken() else { return nil }
        // JWT claims are NOT identity proof. Only use exp to conservatively bound
        // the old credential; /me must still verify it before cloud access is exposed.
        let parts = legacy.split(separator: ".", omittingEmptySubsequences: false)
        var expiry: Date?
        if parts.count == 3, parts[1].utf8.count <= 16_384 {
            var payload = String(parts[1]).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
            payload += String(repeating: "=", count: (4 - payload.count % 4) % 4)
            if let data = Data(base64Encoded: payload),
               let claims = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let seconds = claims["exp"] as? Double, seconds.isFinite, seconds > 0 {
                expiry = Date(timeIntervalSince1970: seconds)
            }
        }
        return AuthSessionCredentials(accessToken: legacy, refreshToken: nil, expiresAt: expiry,
                                      userID: nil, origin: Self.origin)
    }

    func saveCredentials(_ credentials: AuthSessionCredentials) throws {
        // Both rotated tokens are committed in one atomic Keychain update, never delete-then-add.
        try credentialStorage.saveSessionData(JSONEncoder().encode(credentials))
    }

    func loadSnapshot() throws -> AuthSessionSnapshot? {
        guard fileManager.fileExists(atPath: snapshotURL.path) else { return nil }
        let values = try snapshotURL.resourceValues(forKeys: [.fileSizeKey])
        guard (values.fileSize ?? Int.max) <= 2_097_152 else { return nil }
        let snapshot = try JSONDecoder().decode(AuthSessionSnapshot.self, from: Data(contentsOf: snapshotURL))
        // 快照同理不绑域名，换线后资料仍恢复（是否授权仍由 /me 验证）。
        return BackendConfig.sanitizedEndpoint(snapshot.origin) != nil ? snapshot : nil
    }

    func saveSnapshot(_ snapshot: AuthSessionSnapshot) throws {
        var attributes: [FileAttributeKey: Any] = [.posixPermissions: 0o700]
        #if os(iOS)
        attributes[.protectionKey] = FileProtectionType.completeUntilFirstUserAuthentication
        #endif
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true, attributes: attributes)
        var dir = directory
        var exclusion = URLResourceValues()
        exclusion.isExcludedFromBackup = true
        try dir.setResourceValues(exclusion)
        let data = try JSONEncoder().encode(snapshot)
        guard data.count <= 2_097_152 else { throw BackendError.responseTooLarge }
        var options: Data.WritingOptions = [.atomic]
        #if os(iOS)
        options.insert(.completeFileProtectionUntilFirstUserAuthentication)
        #endif
        try data.write(to: snapshotURL, options: options)
        var file = snapshotURL
        try file.setResourceValues(exclusion)
    }

    func clear() {
        credentialStorage.clear()
        try? fileManager.removeItem(at: directory)
        // Deliberately do not touch chats, local attachments, or the separate per-account local profile.
    }
}
