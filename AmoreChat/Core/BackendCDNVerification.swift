import Foundation
import Security

/// Human-completed CDN challenge cookies only. Never copies WebKit login tokens,
/// arbitrary cookies, user/password fields or data from other origins.
actor BackendCDNVerification {
    static let shared = BackendCDNVerification()
    private static let service = "app.amorechat.standalone.cdn-verification"
    private static let account = "verified-origin-v1"
    private static let names: Set<String> = ["guard", "guarddata"]

    private struct Item: Codable {
        let name: String
        let value: String
        let path: String
        let expires: Date
    }
    private struct Saved: Codable {
        let origin: String
        let userAgent: String?
        let items: [Item]
    }
    private var saved: Saved?
    private var loaded = false

    nonisolated static func isSameOrigin(_ url: URL?) -> Bool {
        guard let url, let base = URLComponents(url: BackendConfig.baseURL, resolvingAgainstBaseURL: false),
              let target = URLComponents(url: url, resolvingAgainstBaseURL: false),
              base.scheme?.lowercased() == "https", target.scheme?.lowercased() == "https",
              target.user == nil, target.password == nil,
              target.host?.lowercased() == base.host?.lowercased(),
              (target.port ?? 443) == (base.port ?? 443) else { return false }
        return true
    }

    @discardableResult
    func replace(cookies: [HTTPCookie], userAgent: String?) -> Bool {
        let now = Date(), host = BackendConfig.baseURL.host?.lowercased() ?? ""
        let items = cookies.compactMap { cookie -> Item? in
            let domain = cookie.domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
            guard Self.names.contains(cookie.name), !domain.isEmpty,
                  host == domain || host.hasSuffix("." + domain), domain.contains("."),
                  !cookie.value.isEmpty, cookie.value.utf8.count <= 16_384,
                  !cookie.value.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
                  !cookie.value.contains(";"), cookie.path.hasPrefix("/") else { return nil }
            let expires = min(cookie.expiresDate ?? now.addingTimeInterval(12 * 3600), now.addingTimeInterval(7 * 86400))
            guard expires > now else { return nil }
            return Item(name: cookie.name, value: cookie.value, path: cookie.path, expires: expires)
        }
        guard !items.isEmpty else { return false }
        let agent = userAgent.flatMap { value -> String? in
            value.utf8.count <= 512 && !value.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) ? value : nil
        }
        let value = Saved(origin: BackendConfig.baseURL.absoluteString, userAgent: agent, items: Array(items.prefix(2)))
        guard let data = try? JSONEncoder().encode(value) else { return false }
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service, kSecAttrAccount as String: Self.account]
        var update: [String: Any] = [kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        let status = SecItemUpdate(query as CFDictionary, update as CFDictionary)
        if status == errSecItemNotFound {
            update.merge(query) { _, new in new }
            guard SecItemAdd(update as CFDictionary, nil) == errSecSuccess else { return false }
        } else if status != errSecSuccess { return false }
        saved = value; loaded = true
        return true
    }

    func apply(to input: URLRequest) -> URLRequest {
        guard Self.isSameOrigin(input.url) else { return input }
        load()
        guard let saved, saved.origin == BackendConfig.baseURL.absoluteString else { return input }
        let now = Date(), path = input.url?.path ?? "/"
        let active = saved.items.filter { $0.expires > now && path.hasPrefix($0.path) }
        guard !active.isEmpty else { return input }
        var request = input
        request.setValue(active.map { "\($0.name)=\($0.value)" }.joined(separator: "; "), forHTTPHeaderField: "Cookie")
        if let userAgent = saved.userAgent { request.setValue(userAgent, forHTTPHeaderField: "User-Agent") }
        return request
    }

    private func load() {
        guard !loaded else { return }
        loaded = true
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service, kSecAttrAccount as String: Self.account,
            kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data,
              data.count <= 48 * 1024 else { return }
        saved = try? JSONDecoder().decode(Saved.self, from: data)
    }
}
