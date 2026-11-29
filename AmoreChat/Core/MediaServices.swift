import Foundation

// Metadata only: neither account JWTs nor custom API keys are Codable fields.
enum MediaKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case image, speech, transcription
    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .image: return "图片生成"
        case .speech: return "语音合成"
        case .transcription: return "语音识别"
        }
    }
}

enum MediaConnection: String, Codable, CaseIterable, Sendable {
    case server, custom
    var displayName: String { self == .server ? "AmoreChat 服务器" : "自己的 API" }
}

struct MediaServiceProfile: Identifiable, Codable, Equatable, Sendable {
    var id: UUID
    var kind: MediaKind
    var label: String
    var connection: MediaConnection
    var baseURL: String
    /// Server: numeric public catalog ID. Custom: actual upstream model name.
    var model: String
    var voice: String

    init(id: UUID = UUID(), kind: MediaKind = .image, label: String = "",
         connection: MediaConnection = .custom, baseURL: String = "",
         model: String = "", voice: String = "alloy") {
        self.id = id
        self.kind = kind
        self.label = label
        self.connection = connection
        self.baseURL = baseURL
        self.model = model
        self.voice = voice
    }
}

struct ServerMediaModel: Decodable, Identifiable, Equatable, Sendable {
    let id: Int64
    let kind: MediaKind
    let model: String
    let label: String
    let voice: String
    /// FINAL per-call charge, already inclusive of the server's rate. UI must
    /// explicitly confirm this number; never multiply it or call it text usage.
    let fixedTokens: Int64
    let routeCount: Int?

    init(id: Int64, kind: MediaKind, model: String, label: String,
         voice: String = "alloy", fixedTokens: Int64, routeCount: Int? = nil) {
        self.id = id
        self.kind = kind
        self.model = model
        self.label = label
        self.voice = voice
        self.fixedTokens = fixedTokens
        self.routeCount = routeCount
    }

    private enum CodingKeys: String, CodingKey {
        case id, kind, model, label, voice, fixedTokens, routeCount
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(Int64.self, forKey: .id)
        kind = try c.decode(MediaKind.self, forKey: .kind)
        model = try c.decode(String.self, forKey: .model)
        label = try c.decode(String.self, forKey: .label)
        voice = try c.decodeIfPresent(String.self, forKey: .voice) ?? "alloy"
        fixedTokens = try c.decode(Int64.self, forKey: .fixedTokens)
        routeCount = try c.decodeIfPresent(Int.self, forKey: .routeCount)
    }
}

struct GeneratedMedia: Sendable {
    let url: URL
    let mime: String
}

/// All user-facing errors are fixed local UTF-8 strings. Never surface an
/// NSError, provider message, request URL, prompt, filename or response body.
enum MediaServiceError: LocalizedError, Equatable, Sendable {
    case invalidURL, invalidProfile, missingCredential, unauthorized
    case invalidInput, inputTooLarge, responseTooLarge, invalidResponse
    case base64Required, unsupportedMedia, emptyTranscription
    case network, timeout, redirect, paymentRequired, quotaExceeded
    case unavailable, duplicateRequest, rejected, fileAccess, keychain, priceChanged

    var errorDescription: String? {
        switch self {
        case .invalidURL: return "请输入不含账号、查询参数或片段的 HTTPS API 根地址。"
        case .invalidProfile: return "媒体接口配置无效，请重新选择或填写真实模型。"
        case .missingCredential: return "请先登录服务器，或为自己的接口填写独立的 API Key。"
        case .unauthorized: return "媒体接口认证已失效，请重新登录或检查独立 API Key。"
        case .invalidInput: return "请检查输入内容、图片尺寸、语音或语速设置。"
        case .inputTooLarge: return "输入超过媒体接口的安全大小限制。"
        case .responseTooLarge: return "媒体响应超过安全大小限制，已停止接收。"
        case .invalidResponse: return "媒体接口未返回有效的结果。"
        case .base64Required: return "图片接口必须返回 b64_json；不支持仅返回远程图片链接。"
        case .unsupportedMedia: return "媒体内容格式无效；仅支持有效图片及受支持的音频。"
        case .emptyTranscription: return "未识别到有效文字，请检查录音后手动重试。"
        case .network: return "无法连接媒体接口，请检查网络；不会自动重试。"
        case .timeout: return "媒体请求超时；不会自动重试，供应商可能已产生费用。"
        case .redirect: return "为保护凭据，已拒绝媒体接口重定向。"
        case .paymentRequired: return "服务器余额不足，无法进行本次媒体调用。"
        case .quotaExceeded: return "媒体调用已达到账号限额，请检查额度。"
        case .priceChanged: return "媒体额度报价已变更，请刷新接口并重新确认。"
        case .unavailable: return "此媒体模型暂不可用，请刷新接口列表后重新选择。"
        case .duplicateRequest: return "此媒体请求已提交或处理，未自动再次生成。"
        case .rejected: return "媒体接口拒绝了请求，请检查配置后手动重试。"
        case .fileAccess: return "无法安全读取或保存本机媒体文件。"
        case .keychain: return "无法安全保存媒体 API Key，配置未保存。"
        }
    }
}

enum MediaEndpoint {
    /// Custom URLs are API roots, not operation URLs. Append /v1 exactly once.
    static func root(_ text: String) throws -> URL {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count <= 2_048, !trimmed.contains("\\"),
              let components = URLComponents(string: trimmed),
              let path = components.percentEncodedPath.removingPercentEncoding else {
            throw MediaServiceError.invalidURL
        }
        _ = try strictHTTPS(components.url)
        let parts = path.split(separator: "/").map { $0.lowercased() }
        guard !parts.contains("."), !parts.contains(".."),
              parts.filter({ $0 == "v1" }).count <= 1,
              !parts.contains("v1") || parts.last == "v1",
              !parts.contains("generations"), !parts.contains("speech"),
              !parts.contains("transcriptions"), !parts.contains("completions") else {
            throw MediaServiceError.invalidURL
        }
        do { return try ModelEndpoint.root(trimmed, appendV1: true) }
        catch { throw MediaServiceError.invalidURL }
    }

    static func strictHTTPS(_ url: URL?) throws -> URL {
        guard let url, let c = URLComponents(url: url, resolvingAgainstBaseURL: false),
              c.scheme?.lowercased() == "https", let host = c.host, !host.isEmpty,
              c.user == nil, c.password == nil, c.query == nil, c.fragment == nil,
              c.port == nil || (1...65_535).contains(c.port!),
              !url.absoluteString.contains("\\") else { throw MediaServiceError.invalidURL }
        return url
    }

    static func url(profile: MediaServiceProfile, kind: MediaKind) throws -> URL {
        guard profile.kind == kind, !profile.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              profile.model.count <= 200,
              !profile.model.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
            throw MediaServiceError.invalidProfile
        }
        if profile.connection == .server {
            guard let id = Int64(profile.model), id > 0 else { throw MediaServiceError.invalidProfile }
            let suffix: String
            switch kind {
            case .image: suffix = "images"
            case .speech: suffix = "speech"
            case .transcription: suffix = "transcriptions"
            }
            // Ignore profile.baseURL for server JWTs: only the configured origin.
            return try strictHTTPS(BackendConfig.apiURL("/api/v1/ai/media/" + suffix))
        }
        let suffix: String
        switch kind {
        case .image: suffix = "images/generations"
        case .speech: suffix = "audio/speech"
        case .transcription: suffix = "audio/transcriptions"
        }
        return try strictHTTPS(try root(profile.baseURL).appendingPathComponent(suffix))
    }
}
