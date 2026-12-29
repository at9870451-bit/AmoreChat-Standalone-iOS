import Foundation
import Security
#if canImport(UIKit)
import UIKit
#endif

enum BackendConfig {
    private static let originLock = NSLock()
    private static var selectedOrigin = URL(string: "https://ww.uc0.cn")!
    private static var didResolveOrigin = false

    static var preferredBaseURL: URL {
        let raw = (Bundle.main.object(forInfoDictionaryKey: "BackendBaseURL") as? String
            ?? "https://ww.uc0.cn").trimmingCharacters(in: .whitespacesAndNewlines)
        let normalized = raw.contains("://") ? raw : "https://" + raw
        guard let url = URL(string: normalized), url.scheme?.lowercased() == "https",
              url.host != nil, url.user == nil, url.password == nil else {
            return URL(string: "https://ww.uc0.cn")!
        }
        return url
    }

    // MARK: - Hot-update endpoints

    private static let endpointsCacheKey = "amorechat.endpointOrigins.v1"
    private static let endpointsPath = "/api/v1/public/endpoints"
    private static let defaultOrigins: [String] = [
        "https://ww.uc0.cn", "https://www.daykai.asia", "https://api.daykai.asia"
    ]

    static func sanitizedEndpoint(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !trimmed.isEmpty, trimmed.count <= 200,
              !trimmed.unicodeScalars.contains(where: {
                  CharacterSet.whitespacesAndNewlines.contains($0) || CharacterSet.controlCharacters.contains($0)
              }),
              !trimmed.contains("\\"),
              let u = URL(string: trimmed), u.scheme == "https", u.user == nil, u.password == nil,
              (u.port == nil || u.port == 443), !(u.host?.isEmpty ?? true),
              (u.path.isEmpty || u.path == "/"), u.query == nil, u.fragment == nil else { return nil }
        return trimmed.lowercased()
    }

    private static func orderedUnique(_ values: [String]) -> [String] {
        var seen = Set<String>()
        return values.filter { seen.insert($0).inserted }
    }

    private static var cachedOrigins: [String] {
        get {
            guard let data = UserDefaults.standard.data(forKey: endpointsCacheKey),
                  let arr = try? JSONSerialization.jsonObject(with: data) as? [String] else { return defaultOrigins }
            let valid = arr.compactMap(sanitizedEndpoint)
            return valid.isEmpty ? defaultOrigins : orderedUnique(valid)
        }
        set {
            if let data = try? JSONSerialization.data(withJSONObject: newValue) {
                UserDefaults.standard.set(data, forKey: endpointsCacheKey)
            }
        }
    }

    private static func fetchNoRedirect(_ request: URLRequest) async -> (Data, URLResponse)? {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        let session = URLSession(configuration: config, delegate: ModelNoRedirect.shared, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        return try? await session.data(for: request, delegate: ModelNoRedirect.shared)
    }

    /// Fetch the server-configured origin list; call once at startup and on foreground.
    static func refreshEndpoints() async {
        struct Payload: Decodable { let enabled: Bool?; let urls: [String] }
        let candidates = orderedUnique(cachedOrigins + defaultOrigins)
        for origin in candidates.prefix(6) {
            guard let url = URL(string: origin + endpointsPath) else { continue }
            var request = URLRequest(url: url)
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
            guard let (data, response) = await fetchNoRedirect(request),
                  let http = response as? HTTPURLResponse, http.statusCode == 200,
                  http.url == url,
                  let payload = try? JSONDecoder().decode(Payload.self, from: data) else { continue }
            if payload.enabled == false {
                cachedOrigins = defaultOrigins
                return
            }
            let valid = payload.urls.compactMap(sanitizedEndpoint)
            if !valid.isEmpty {
                cachedOrigins = orderedUnique(valid)
                return
            }
        }
    }

    private static func probeHealthy(_ origin: String) async -> Bool {
        guard let url = URL(string: origin + "/api/v1/public/health") else { return false }
        var request = URLRequest(url: url)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        guard let (data, response) = await fetchNoRedirect(request),
              let http = response as? HTTPURLResponse, http.statusCode == 200,
              http.url == url,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              json["status"] as? String == "ok" else { return false }
        return true
    }

    static var fallbackBaseURL: URL {
        URL(string: cachedOrigins.dropFirst().first ?? "https://www.daykai.asia")!
    }

    /// Extra HTTPS origins tried in order when the preferred host is unhealthy,
    /// so a network that blocks one domain can still reach the service.
    static var alternateBaseURLs: [URL] {
        cachedOrigins.dropFirst().compactMap { URL(string: $0) }
    }

    static var candidateBaseURLs: [URL] {
        var seen = Set<String>()
        return (cachedOrigins.compactMap { URL(string: $0) } + defaultOrigins.compactMap { URL(string: $0) })
            .filter { seen.insert($0.absoluteString).inserted }
    }

    static var baseURL: URL {
        originLock.lock(); defer { originLock.unlock() }
        return selectedOrigin
    }

    /// 线路故障切换：当前域名网络失败/5xx/网关拦截时切到下一个候选域名并记住，
    /// 后续请求直接走新线路，不必等重启重新探测。返回新域名，无可切时 nil。
    @discardableResult
    static func rotateOrigin() -> URL? {
        originLock.lock(); defer { originLock.unlock() }
        let candidates = candidateBaseURLs
        guard candidates.count > 1,
              let index = candidates.firstIndex(where: { $0.host?.lowercased() == selectedOrigin.host?.lowercased() })
        else { return nil }
        let next = candidates[(index + 1) % candidates.count]
        selectedOrigin = next
        didResolveOrigin = true
        return next
    }

    static func prepareOrigin() async {
        let selected = await BackendOriginResolver.shared.resolve(candidates: candidateBaseURLs)
        commitOrigin(selected)
    }

    private static func commitOrigin(_ selected: URL) {
        originLock.lock(); defer { originLock.unlock() }
        guard !didResolveOrigin, selected.scheme?.lowercased() == "https",
              selected.user == nil, selected.password == nil,
              (selected.port == nil || selected.port == 443),
              sanitizedEndpoint(selected.absoluteString) != nil else { return }
        selectedOrigin = selected
        didResolveOrigin = true
    }

    static func apiURL(_ path: String) -> URL {
        URL(string: path, relativeTo: baseURL)?.absoluteURL ?? baseURL
    }

    static func absoluteURL(_ path: String) -> URL? {
        guard !path.isEmpty else { return nil }
        return URL(string: path, relativeTo: baseURL)?.absoluteURL
    }

    /// First healthy candidate in order; when none answers the health probe,
    /// the preferred host stays selected so the normal error path runs unchanged.
    static func origin(candidates: [URL], healthy: [Bool]) -> URL {
        for (index, candidate) in candidates.enumerated() where index < healthy.count && healthy[index] {
            if candidate.scheme?.lowercased() == "https", candidate.user == nil, candidate.password == nil,
               (candidate.port == nil || candidate.port == 443),
               sanitizedEndpoint(candidate.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))) != nil {
                return candidate
            }
        }
        return URL(string: "https://ww.uc0.cn")!
    }
}

/// Makes one anonymous, side-effect-free HTTPS health request per foreground
/// launch. A fresh launch retries the preferred host; no API request is replayed.
actor BackendOriginResolver {
    static let shared = BackendOriginResolver()
    private var resolution: Task<URL, Never>?

    func resolve(candidates: [URL]) async -> URL {
        if let resolution { return await resolution.value }
        let task = Task {
            var healthy = [Bool](repeating: false, count: candidates.count)
            await withTaskGroup(of: (Int, Bool).self) { group in
                for (index, candidate) in candidates.enumerated() {
                    group.addTask { (index, await Self.healthIsValid(candidate)) }
                }
                for await (index, valid) in group where valid { healthy[index] = true }
            }
            return BackendConfig.origin(candidates: candidates, healthy: healthy)
        }
        resolution = task
        return await task.value
    }

    private static func healthIsValid(_ origin: URL) async -> Bool {
        guard origin.scheme?.lowercased() == "https", let host = origin.host else { return false }
        var components = URLComponents(url: origin, resolvingAgainstBaseURL: false)
        components?.path = "/api/v1/public/health"
        components?.query = nil
        components?.fragment = nil
        guard let url = components?.url else { return false }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 4)
        request.httpMethod = "GET"
        request.httpShouldHandleCookies = false
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        let session = URLSession(configuration: configuration, delegate: ModelNoRedirect.shared, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        do {
            let (bytes, response) = try await session.bytes(for: request, delegate: ModelNoRedirect.shared)
            defer { bytes.task.cancel() }
            guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                  http.url?.scheme?.lowercased() == "https", http.url?.host?.lowercased() == host.lowercased(),
                  (http.mimeType?.lowercased() == "application/json" || http.mimeType?.lowercased().hasSuffix("+json") == true),
                  response.expectedContentLength <= 4_096 else { return false }
            var data = Data()
            for try await byte in bytes {
                guard data.count < 4_096 else { return false }
                data.append(byte)
            }
            guard let body = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  body["status"] as? String == "ok" else { return false }
            return true
        } catch { return false }
    }
}

struct BackendUser: Codable, Identifiable, Equatable, Sendable {
    let id: Int64
    let username: String
    let role: String
    let tokenBalance: Int64
    let inviteCode: String
    let inviteCount: Int
    let enabled: Bool
    let createdAt: String?
    let lastLoginAt: String?
    let membershipExpiresAt: String? = nil
    let membershipPlan: String? = nil

    var isAdmin: Bool { role == "ADMIN" }
}


struct MembershipPlan: Decodable, Identifiable, Sendable, Equatable {
    let id: Int64
    let name: String
    let description: String
    let priceCents: Int64
    let mode: String
    let durationDays: Int
    let quotaTokens: Int64
    let enabled: Bool
    let sortOrder: Int
    var isTime: Bool { mode == "TIME" }
    var priceText: String { "¥" + String(format: "%.2f", Double(priceCents) / 100) }
}

struct MembershipProvider: Decodable, Identifiable, Sendable, Equatable {
    let id: Int64
    let code: String
    let name: String
    let channel: String
    let enabled: Bool
}

struct MembershipOrder: Decodable, Sendable, Equatable {
    let orderNo: String
    let planName: String
    let amountCents: Int64
    let mode: String
    let durationDays: Int
    let quotaTokens: Int64
    let provider: String
    let status: String
    let payUrl: String?
    let createdAt: String
    let paidAt: String?
    let expiresAt: String
    var isPaid: Bool { status == "PAID" }
}

struct BackendAuthResponse: Decodable, Sendable {
    let token: String
    let expiresInSeconds: Int64
    let user: BackendUser
    let refreshToken: String?
    let refreshExpiresInSeconds: Int64?
}

struct BackendLedgerEntry: Decodable, Identifiable, Sendable, Equatable {
    let id: Int64
    let delta: Int64
    let balanceAfter: Int64
    let reason: String
    let reference: String
    let createdAt: String
}

struct BackendLedgerPage: Decodable, Sendable {
    let items: [BackendLedgerEntry]
    let total: Int64
    let page: Int
    let size: Int
    let balance: Int64
}

struct BackendChatMessage: Encodable, Sendable {
    let role: String
    let content: String
    let reasoning: String?
    let createdAt: String
}

struct BackendChatSyncRequest: Encodable, Sendable {
    let title: String
    let messages: [BackendChatMessage]
}


struct BackendServerModel: Codable, Identifiable, Sendable, Equatable {
    let id: Int64
    let label: String
    let model: String
    let provider: String
    let supportsThinking: Bool
    let supportsWebSearch: Bool?
    let maxOutputTokens: Int
    let routeCount: Int?
    // 能力标注字段（可选，旧后端不下发时按模型名本地兜底识别）。
    var capabilities: [String]? = nil
    var supportsImage: Bool? = nil
    var supportsVoice: Bool? = nil
    var supportsSearch: Bool? = nil
    var supportsReasoning: Bool? = nil

    var webSearchEnabled: Bool { supportsWebSearch == true }
    var capabilityTags: [String] {
        ModelCapabilities.tags(modelName: model, label: label, capabilities: capabilities,
                               supportsImage: supportsImage, supportsVoice: supportsVoice,
                               supportsSearch: supportsSearch ?? supportsWebSearch,
                               supportsReasoning: supportsReasoning,
                               supportsThinking: supportsThinking)
    }
    var routeTotal: Int { max(1, routeCount ?? 1) }
}

private struct BackendServerModelList: Decodable, Sendable {
    let data: [BackendServerModel]
}

enum BackendError: LocalizedError, Sendable {
    case network
    case invalidResponse
    case unauthorized
    case gatewayChallenge
    case responseTooLarge
    case sessionUnavailable
    case http(Int, String, String)

    var errorDescription: String? {
        switch self {
        case .network: return "无法连接服务器；已登录的本机内容仍可使用，请稍后重试云端连接。"
        case .invalidResponse: return "服务器返回了无法识别的内容，请稍后重试。"
        case .unauthorized: return "云端登录状态已失效，请重新登录；本机内容仍保留。"
        case .gatewayChallenge: return "服务器安全验证暂未通过，请稍后重试；已登录的本机内容仍可使用。"
        case .responseTooLarge: return "服务器响应超出安全大小限制，请稍后重试。"
        case .sessionUnavailable: return "暂时无法确认云端会话，请重新登录以恢复云端；本机内容仍可使用。"
        case let .http(status, code, _):
            // Never display raw server messages: they may contain HTML, credentials or internals.
            switch code {
            case "INVALID_CREDENTIALS", "BAD_CREDENTIALS": return "用户名或密码不正确。"
            case "ACCOUNT_DISABLED": return "云端账户已停用；本机内容仍保留。"
            case "USERNAME_TAKEN", "USERNAME_EXISTS": return "该用户名已被使用。"
            case "INVALID_INVITE_CODE": return "邀请码无效。"
            case "VALIDATION_ERROR": return "提交的信息不符合要求，请检查后重试。"
            case "FORBIDDEN": return "当前账户没有此云端操作权限。"
            default:
                if status == 429 { return "请求过于频繁，请稍后重试。" }
                if status >= 500 { return "云端服务暂时不可用，请稍后重试。" }
                return "云端请求未完成，请稍后重试（\(status)）。"
            }
        }
    }

    var statusCode: Int? {
        if case .unauthorized = self { return 401 }
        if case .http(let status, _, _) = self { return status }
        return nil
    }

    /// Only the backend's explicit JSON 401 for an access-token failure permits
    /// one read retry. HTML/empty 401s and refresh-token errors are not access verdicts.
    var isUnauthorized: Bool {
        if case .unauthorized = self { return true }
        if case .http(401, "UNAUTHORIZED", _) = self { return true }
        return false
    }

    var isRefreshRejected: Bool {
        if case .http(401, "INVALID_REFRESH", _) = self { return true }
        return false
    }

    var isAccountDisabled: Bool {
        if case .http(403, "ACCOUNT_DISABLED", _) = self { return true }
        return false
    }
}

private struct BackendErrorEnvelope: Decodable {
    struct Detail: Decodable {
        let code: String?
        // Message deliberately ignored: only fixed local codes may reach the UI.
    }
    let error: Detail
}

private struct ThemeApplyRequest: Encodable {
    let themeId: Int64?
    enum CodingKeys: String, CodingKey { case themeId }
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        if let themeId { try c.encode(themeId, forKey: .themeId) } else { try c.encodeNil(forKey: .themeId) }
    }
}

private struct ThemeCustomRequest: Encodable {
    let config: ThemeJSONValue
}

private struct BackendEmpty: Codable {}

private struct MembershipOrderRequest: Encodable {
    let planId: Int64
    let provider: String
}

actor BackendClient {
    private let session: URLSession
    private let resolvesOrigin: Bool
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    init(session: URLSession? = nil) {
        resolvesOrigin = session == nil
        // Login bodies and bearer tokens belong only to the configured origin.
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        self.session = session ?? URLSession(configuration: config, delegate: ModelNoRedirect.shared, delegateQueue: nil)
    }

    func themes(token: String?) async throws -> [ThemeSummary] {
        try await send("/api/v1/themes", method: "GET", token: token, as: [ThemeSummary].self)
    }

    func favoriteThemes(token: String) async throws -> [ThemeSummary] {
        try await send("/api/v1/user/themes/favorites", method: "GET", token: token, as: [ThemeSummary].self)
    }

    func userTheme(token: String) async throws -> ThemeJSONValue {
        try await send("/api/v1/user/theme", method: "GET", token: token, as: ThemeJSONValue.self)
    }

    func themeConfiguration(id: Int64, token: String?) async throws -> ThemeJSONValue {
        try await send("/api/v1/themes/\(id)/config", method: "GET", token: token, as: ThemeJSONValue.self)
    }

    func applyTheme(_ id: Int64?, token: String) async throws {
        _ = try await send("/api/v1/user/theme", method: "POST", body: ThemeApplyRequest(themeId: id), token: token, as: BackendEmpty.self)
    }

    func saveCustomTheme(_ config: ThemeJSONValue, token: String) async throws {
        _ = try await send("/api/v1/user/theme/custom", method: "POST", body: ThemeCustomRequest(config: ThemeProtocol.wire(config)), token: token, as: BackendEmpty.self)
    }

    func uploadThemeImage(_ jpeg: Data, token: String) async throws -> String {
        guard !jpeg.isEmpty, jpeg.count <= 16 * 1024 * 1024 else { throw BackendError.invalidResponse }
        await BackendConfig.prepareOrigin()
        let url = BackendConfig.apiURL("/api/v1/user/themes/upload")
        let boundary = "Theme-\(UUID().uuidString)"
        var body = Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"theme.jpg\"\r\nContent-Type: image/jpeg\r\n\r\n".utf8)
        body.append(jpeg)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 45)
        request.httpMethod = "POST"
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await session.upload(for: request, from: body)
        struct Uploaded: Decodable { let url: String }
        guard let http = response as? HTTPURLResponse, http.url == url,
              (200..<300).contains(http.statusCode), data.count <= 4096,
              let result = try? JSONDecoder().decode(Uploaded.self, from: data),
              ThemeProtocol.imageURL(result.url) != nil else { throw BackendError.invalidResponse }
        return result.url
    }

    func toggleThemeFavorite(id: Int64, token: String) async throws {
        _ = try await send("/api/v1/user/themes/\(id)/favorite", method: "POST", token: token, as: BackendEmpty.self)
    }

    func login(username: String, password: String) async throws -> BackendAuthResponse {
        try await send("/api/v1/auth/login", method: "POST",
                       body: ["username": username, "password": password],
                       token: nil, as: BackendAuthResponse.self)
    }

    private static var installationID: String {
        #if canImport(UIKit)
        return UIDevice.current.identifierForVendor?.uuidString ?? ""
        #else
        return ""
        #endif
    }

    func register(username: String, password: String, inviteCode: String) async throws -> BackendAuthResponse {
        try await send("/api/v1/auth/register", method: "POST",
                       body: ["username": username, "password": password, "inviteCode": inviteCode,
                              "deviceId": Self.installationID],
                       token: nil, as: BackendAuthResponse.self)
    }

    func refresh(refreshToken: String) async throws -> BackendAuthResponse {
        try await send("/api/v1/auth/refresh", method: "POST", body: ["refreshToken": refreshToken],
                       token: nil, as: BackendAuthResponse.self)
    }

    func logout(token: String) async throws {
        _ = try await send("/api/v1/auth/logout", method: "POST", token: token, as: BackendEmpty.self)
    }

    func me(token: String) async throws -> BackendUser {
        try await send("/api/v1/auth/me", method: "GET", token: token, as: BackendUser.self)
    }

    func publicConfig() async throws -> BackendPublicConfig {
        try await send("/api/v1/public/config", method: "GET", token: nil, as: BackendPublicConfig.self)
    }

    func serverModels(token: String) async throws -> [BackendServerModel] {
        let result = try await send("/api/v1/ai/models", method: "GET", token: token,
                                    as: BackendServerModelList.self)
        return result.data
    }

    func ledger(token: String, page: Int = 0, size: Int = 20) async throws -> BackendLedgerPage {
        try await send("/api/v1/tokens/ledger?page=\(page)&size=\(size)",
                       method: "GET", token: token, as: BackendLedgerPage.self)
    }


    func membershipPlans() async throws -> [MembershipPlan] {
        try await send("/api/v1/public/membership/plans", method: "GET", token: nil, as: [MembershipPlan].self)
    }

    func membershipProviders() async throws -> [MembershipProvider] {
        try await send("/api/v1/public/membership/providers", method: "GET", token: nil, as: [MembershipProvider].self)
    }

    func createMembershipOrder(token: String, planID: Int64, provider: String) async throws -> MembershipOrder {
        try await send("/api/v1/membership/orders", method: "POST",
                       body: MembershipOrderRequest(planId: planID, provider: provider),
                       token: token, as: MembershipOrder.self)
    }

    func membershipOrder(token: String, orderNo: String) async throws -> MembershipOrder {
        try await send("/api/v1/membership/orders/\(orderNo)", method: "GET", token: token, as: MembershipOrder.self)
    }

    private func send<T: Decodable>(_ path: String, method: String, token: String?,
                                    as type: T.Type) async throws -> T {
        try await send(path, method: method, body: Optional<BackendEmpty>.none, token: token, as: type)
    }

    private func send<T: Decodable, B: Encodable>(_ path: String, method: String,
                                                  body: B?, token: String?, as type: T.Type) async throws -> T {
        // 线路切换：只读请求与登录在网络失败、网关拦截、5xx 时自动换域名重试
        // （最多试遍候选域名）；refresh 是轮换型写操作绝不重放——首发可能已被
        // 服务端消费只是响应丢失，重放旧 refreshToken 会被判 INVALID_REFRESH
        // 直接判死账号。注册/下单等不可重放的写操作同样不重试。
        let retryable = method == "GET" || path == "/api/v1/auth/login"
        let attempts = (retryable && resolvesOrigin) ? min(3, BackendConfig.candidateBaseURLs.count) : 1
        var lastError: Error = BackendError.network
        for attempt in 0..<max(1, attempts) {
            do {
                return try await sendOnce(path, method: method, body: body, token: token, as: type)
            } catch let error as BackendError {
                lastError = error
                let lineFailure: Bool
                switch error {
                case .network, .gatewayChallenge: lineFailure = true
                case .http(let status, _, _): lineFailure = status >= 500
                default: lineFailure = false
                }
                guard lineFailure, attempt + 1 < attempts, BackendConfig.rotateOrigin() != nil else { throw error }
                try await Task.sleep(for: .milliseconds(300 * (attempt + 1)))
            }
        }
        throw lastError
    }

    private func sendOnce<T: Decodable, B: Encodable>(_ path: String, method: String,
                                                  body: B?, token: String?, as type: T.Type) async throws -> T {
        if resolvesOrigin { await BackendConfig.prepareOrigin() }
        let url = BackendConfig.apiURL(path)
        guard Self.sameOrigin(url, BackendConfig.baseURL), url.scheme == BackendConfig.baseURL.scheme else {
            throw BackendError.invalidResponse
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = 25
        request.httpShouldHandleCookies = false
        request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try encoder.encode(body)
        }
        request = await BackendCDNVerification.shared.apply(to: request)
        do {
            // Per-task redirect rejection also protects injected sessions. No direct-IP/CDN bypass.
            let (bytes, response) = try await session.bytes(for: request, delegate: ModelNoRedirect.shared)
            defer { bytes.task.cancel() }
            guard let http = response as? HTTPURLResponse,
                  let responseURL = http.url, Self.sameOrigin(responseURL, url) else {
                throw BackendError.invalidResponse
            }
            if http.statusCode == 204 && T.self == BackendEmpty.self { return BackendEmpty() as! T }
            let mime = http.mimeType?.lowercased() ?? ""
            guard mime == "application/json" || mime.hasSuffix("+json") else {
                throw BackendError.gatewayChallenge
            }
            let success = (200..<300).contains(http.statusCode)
            let limit = success ? (path.contains("/models") || path.contains("/ledger") ? 1_048_576 : 262_144) : 65_536
            guard response.expectedContentLength <= Int64(limit) else { throw BackendError.responseTooLarge }
            var data = Data()
            for try await byte in bytes {
                try Task.checkCancellation()
                guard data.count < limit else { throw BackendError.responseTooLarge }
                data.append(byte)
            }
            if !success {
                let envelope = try? decoder.decode(BackendErrorEnvelope.self, from: data)
                let code = envelope?.error.code ?? ""
                // Status alone is not an auth verdict. CDN HTML/empty 401/403 never revoke a session.
                if http.statusCode == 401 && code == "UNAUTHORIZED" {
                    throw BackendError.unauthorized
                }
                // Retain only fixed, locally mapped codes, never arbitrary origin/CDN text.
                let known: Set<String> = ["INVALID_REFRESH", "INVALID_CREDENTIALS", "BAD_CREDENTIALS",
                    "ACCOUNT_DISABLED", "USERNAME_TAKEN", "USERNAME_EXISTS", "INVALID_INVITE_CODE",
                    "VALIDATION_ERROR", "FORBIDDEN", "RATE_LIMITED", "REGISTRATION_CONFLICT"]
                throw BackendError.http(http.statusCode, known.contains(code) ? code : "", "")
            }
            if T.self == BackendEmpty.self { return BackendEmpty() as! T }
            guard let value = try? decoder.decode(T.self, from: data) else { throw BackendError.invalidResponse }
            return value
        } catch is CancellationError { throw CancellationError() }
        catch let error as BackendError { throw error }
        catch {
            if Task.isCancelled { throw CancellationError() }
            throw BackendError.network
        }
    }

    private static func sameOrigin(_ lhs: URL, _ rhs: URL) -> Bool {
        lhs.scheme?.lowercased() == rhs.scheme?.lowercased() &&
        lhs.host?.lowercased() == rhs.host?.lowercased() &&
        (lhs.port ?? 443) == (rhs.port ?? 443) && lhs.user == nil && lhs.password == nil
    }
}

enum BackendTokenKeychain {
    private static let service = "app.amorechat.standalone.backend"
    private static let account = "accessToken"

    static func load() throws -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw storageError(status) }
        guard let data = item as? Data,
              let token = String(data: data, encoding: .utf8),
              !token.isEmpty else { return nil }
        return token
    }

    static func save(_ token: String) throws {
        try write(Data(token.utf8), account: account)
    }

    static func loadSessionData() throws -> Data? {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service, kSecAttrAccount as String: "session-v2",
            kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw storageError(status) }
        return item as? Data
    }

    private static func storageError(_ status: OSStatus) -> NSError {
        NSError(domain: "AmoreChat.BackendAuth", code: Int(status),
                userInfo: [NSLocalizedDescriptionKey: "无法读取安全登录状态，请解锁设备后重试。"])
    }

    static func saveSessionData(_ data: Data) throws { try write(data, account: "session-v2") }

    private static func write(_ data: Data, account name: String) throws {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service, kSecAttrAccount as String: name]
        let attributes: [String: Any] = [kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        var status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(query.merging(attributes) { _, new in new } as CFDictionary, nil)
        }
        guard status == errSecSuccess else {
            throw NSError(domain: "AmoreChat.BackendAuth", code: Int(status),
                          userInfo: [NSLocalizedDescriptionKey: "无法安全保存登录状态，请解锁设备后重试。"])
        }
    }

    static func remove() {
        let sessionQuery: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service, kSecAttrAccount as String: "session-v2"]
        SecItemDelete(sessionQuery as CFDictionary)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
    }
}