import Foundation
import Observation
import Security
import CryptoKit

@MainActor protocol MediaCredentialStore {
    func read(for id: UUID) -> String?
    func save(_ value: String, for id: UUID) throws
    func remove(for id: UUID)
}

/// Custom metadata/selection are local. Server catalog, profiles and selections
/// are deliberately session-scoped: relaunch/login changes require reselection.
/// No JWT or credential, nor any generated content, goes into UserDefaults.
@MainActor @Observable final class MediaServiceStore {
    static let shared = MediaServiceStore()
    private(set) var profiles: [MediaServiceProfile] = []
    private(set) var serverModels: [ServerMediaModel] = []
    private(set) var isLoading = false
    private(set) var errorText: String?
    private var selection: [MediaKind: UUID] = [:]

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let secrets: any MediaCredentialStore
    @ObservationIgnored private let client: MediaServiceClient
    @ObservationIgnored private var currentToken: String?
    @ObservationIgnored private var generation: UInt64 = 0
    private static let storageKey = "standalone.mediaServices.v1"
    private struct Snapshot: Codable {
        var profiles: [MediaServiceProfile]
        var selection: [String: UUID]
    }

    init(defaults: UserDefaults = .standard, secrets: (any MediaCredentialStore)? = nil,
         client: MediaServiceClient = MediaServiceClient()) {
        self.defaults = defaults
        self.secrets = secrets ?? MediaKeychain()
        self.client = client
        if let data = defaults.data(forKey: Self.storageKey),
           let snapshot = try? JSONDecoder().decode(Snapshot.self, from: data) {
            // Even a legacy/malformed snapshot can never restore a server route.
            var seen = Set<UUID>()
            profiles = snapshot.profiles.filter {
                $0.connection == .custom && seen.insert($0.id).inserted
            }
            for kind in MediaKind.allCases {
                if let id = snapshot.selection[kind.rawValue],
                   profiles.contains(where: { $0.id == id && $0.kind == kind }) {
                    selection[kind] = id
                }
            }
        }
    }

    func selected(for kind: MediaKind) -> MediaServiceProfile? {
        guard let id = selection[kind] else { return nil }
        return profiles.first { $0.id == id && $0.kind == kind }
    }

    func select(_ id: UUID) {
        guard let profile = profiles.first(where: { $0.id == id }) else { return }
        if profile.connection == .server, serverModel(for: profile) == nil { return }
        selection[profile.kind] = id
        persist()
    }

    func save(_ profile: MediaServiceProfile, apiKey: String) throws {
        // Public server routes must be explicitly activated from this session's
        // validated catalog, not forged by editing numeric IDs.
        guard profile.connection == .custom,
              !profiles.contains(where: { $0.id == profile.id && $0.connection == .server }) else {
            throw MediaServiceError.invalidProfile
        }
        var clean = profile
        clean.label = profile.label.trimmingCharacters(in: .whitespacesAndNewlines)
        clean.model = profile.model.trimmingCharacters(in: .whitespacesAndNewlines)
        clean.voice = profile.voice.trimmingCharacters(in: .whitespacesAndNewlines)
        if clean.voice.isEmpty { clean.voice = "alloy" }
        guard !clean.label.isEmpty, clean.label.count <= 120,
              clean.voice.count <= 100 else { throw MediaServiceError.invalidProfile }
        clean.baseURL = try MediaEndpoint.root(profile.baseURL).absoluteString
        _ = try MediaEndpoint.url(profile: clean, kind: clean.kind)
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !key.isEmpty {
            guard key.utf8.count <= 8_192,
                  !key.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
                throw MediaServiceError.missingCredential
            }
            do { try secrets.save(key, for: clean.id) }
            catch { throw MediaServiceError.keychain }
        } else if secrets.read(for: clean.id)?.isEmpty != false {
            throw MediaServiceError.missingCredential
        }
        if let i = profiles.firstIndex(where: { $0.id == clean.id }) {
            let previousKind = profiles[i].kind
            profiles[i] = clean
            if previousKind != clean.kind, selection[previousKind] == clean.id {
                selection.removeValue(forKey: previousKind)
            }
        } else { profiles.append(clean) }
        if selection[clean.kind] == nil { selection[clean.kind] = clean.id }
        errorText = nil
        persist()
    }

    func remove(_ id: UUID) {
        guard let profile = profiles.first(where: { $0.id == id }) else { return }
        profiles.removeAll { $0.id == id }
        if profile.connection == .custom { secrets.remove(for: id) }
        if selection[profile.kind] == id {
            selection[profile.kind] = profiles.first(where: { $0.kind == profile.kind })?.id
        }
        persist()
    }

    func activateServer(_ model: ServerMediaModel) {
        guard currentToken != nil, serverModels.contains(model) else {
            errorText = MediaServiceError.unavailable.localizedDescription
            return
        }
        let id = Self.serverProfileID(model)
        let profile = MediaServiceProfile(id: id, kind: model.kind, label: model.label,
            connection: .server, baseURL: "", model: String(model.id), voice: model.voice)
        if let i = profiles.firstIndex(where: { $0.id == id }) { profiles[i] = profile }
        else { profiles.append(profile) }
        selection[model.kind] = id
        errorText = nil
        persist()
    }

    /// Returns final catalog cost for the UI's explicit preflight confirmation.
    /// A missing model is unavailable, never free, and never a fake default.
    func serverModel(for profile: MediaServiceProfile) -> ServerMediaModel? {
        guard profile.connection == .server, currentToken != nil else { return nil }
        return serverModels.first { $0.kind == profile.kind && String($0.id) == profile.model }
    }

    /// UI passes the CURRENT account JWT; call with nil immediately on logout,
    /// before loading another account. Both token and request generation gate
    /// every async completion, including errors and loading state.
    func refreshServerModels(token: String?) async {
        let token = token?.trimmingCharacters(in: .whitespacesAndNewlines)
        let incoming = token.flatMap { $0.isEmpty ? nil : $0 }
        generation &+= 1
        let requestGeneration = generation
        if currentToken != incoming {
            clearServerState()
            currentToken = incoming
        }
        errorText = nil
        guard let incoming else {
            clearServerState()
            isLoading = false
            return
        }
        isLoading = true
        defer {
            if generation == requestGeneration && currentToken == incoming { isLoading = false }
        }
        do {
            let models = try await client.serverModels(token: incoming)
            try Task.checkCancellation()
            guard generation == requestGeneration, currentToken == incoming else { return }
            serverModels = models
            let allowed = Set(models.map(Self.serverProfileID))
            profiles.removeAll { $0.connection == .server && !allowed.contains($0.id) }
            for model in models {
                if let i = profiles.firstIndex(where: { $0.id == Self.serverProfileID(model) }) {
                    profiles[i].label = model.label
                    profiles[i].voice = model.voice
                }
            }
            for kind in MediaKind.allCases where !profiles.contains(where: { $0.id == selection[kind] }) {
                selection.removeValue(forKey: kind)
            }
            persist()
        } catch {
            guard generation == requestGeneration, currentToken == incoming else { return }
            clearServerState()
            if !(error is CancellationError) {
                errorText = (error as? MediaServiceError ?? .network).localizedDescription
            }
        }
    }

    /// Custom keys only. Server JWT is ALWAYS supplied by the calling UI at the
    /// point of use; never read the account Keychain from this media subsystem.
    func credential(for id: UUID) -> String? {
        guard profiles.contains(where: { $0.id == id && $0.connection == .custom }) else { return nil }
        return secrets.read(for: id)
    }

    private func clearServerState() {
        serverModels = []
        profiles.removeAll { $0.connection == .server }
        for kind in MediaKind.allCases where !profiles.contains(where: { $0.id == selection[kind] }) {
            selection.removeValue(forKey: kind)
        }
    }

    private static func serverProfileID(_ model: ServerMediaModel) -> UUID {
        // Stable across refreshes, ordering, app launches and display-name edits.
        // No token/account data enters this identifier or persistent metadata.
        var b = Array(SHA256.hash(data: Data("amore.media.\(model.kind.rawValue).\(model.id)".utf8)).prefix(16))
        b[6] = (b[6] & 0x0f) | 0x50
        b[8] = (b[8] & 0x3f) | 0x80
        return UUID(uuid: (b[0], b[1], b[2], b[3], b[4], b[5], b[6], b[7],
                           b[8], b[9], b[10], b[11], b[12], b[13], b[14], b[15]))
    }

    private func persist() {
        let custom = profiles.filter { $0.connection == .custom }
        var saved: [String: UUID] = [:]
        for kind in MediaKind.allCases {
            if let id = selection[kind], custom.contains(where: { $0.id == id }) { saved[kind.rawValue] = id }
        }
        if let data = try? JSONEncoder().encode(Snapshot(profiles: custom, selection: saved)) {
            defaults.set(data, forKey: Self.storageKey)
        }
    }
}

@MainActor private struct MediaKeychain: MediaCredentialStore {
    private let service = "app.amorechat.standalone.media.custom"
    private func query(_ id: UUID) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service, kSecAttrAccount as String: id.uuidString,
         kSecAttrSynchronizable as String: false]
    }
    func read(for id: UUID) -> String? {
        var q = query(id)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }
    func save(_ value: String, for id: UUID) throws {
        let q = query(id)
        let attributes: [String: Any] = [kSecValueData as String: Data(value.utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        let status = SecItemUpdate(q as CFDictionary, attributes as CFDictionary)
        if status == errSecSuccess { return }
        guard status == errSecItemNotFound else { throw MediaServiceError.keychain }
        var item = q
        attributes.forEach { item[$0.key] = $0.value }
        guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else { throw MediaServiceError.keychain }
    }
    func remove(for id: UUID) { SecItemDelete(query(id) as CFDictionary) }
}
