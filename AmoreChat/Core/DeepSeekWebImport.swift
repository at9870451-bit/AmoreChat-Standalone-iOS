import Foundation
import CoreFoundation

/// Evidence checked against the public, unauthenticated official page on 2026-11-29:
/// https://fe-static.deepseek.com/chat/static/main.b2127178f0.js (bG / bY)
/// GET /api/v0/download_export_history: biz_code 1/2 = absent/expired;
/// biz_data.status INIT/PENDING/FINISHED, history_download_url (not legacy_history_download_url).
/// GET /api/v0/export_all: biz_code 1 = rate limit. The official UI polls every 5 seconds.
/// This is NOT the local-only exporter in deepseek-ai/chat-demo. No private API was probed.
/// Undocumented endpoints can change: fail closed and offer the original ZIP picker.
/// A cross-origin signed download must permit CORS and remain on a DeepSeek-owned HTTPS host;
/// unknown storage hosts and redirects are deliberately NOT followed or granted credentials.
enum DeepSeekWebImportPolicy {
    static let pageURL = URL(string: "https://chat.deepseek.com/")!
    static let maxArchiveBytes = 1_024 * 1_024 * 1_024
    static let chunkBytes = 48 * 1_024
    static let maxBase64Characters = chunkBytes / 3 * 4

    static func isOfficialPage(_ url: URL?) -> Bool {
        secureHost(url) == "chat.deepseek.com"
    }

    static func allowsNavigation(_ url: URL?, isMainFrame: Bool) -> Bool {
        guard let host = secureHost(url) else { return false }
        if host == "chat.deepseek.com" { return true }
        guard !isMainFrame else { return false }
        // Captcha services referenced by the public official login bundle. Never bridge these frames.
        return host == "challenges.cloudflare.com" || host == "hcaptcha.com"
            || host.hasSuffix(".hcaptcha.com") || host.hasSuffix(".captcha-sdk.awswaf.com")
            || host.hasSuffix(".edge.sdk.awswaf.com")
    }

    static func acceptsBridge(pageURL: URL?, frameURL: URL?, isMainFrame: Bool,
                              originScheme: String, originHost: String, originPort: Int) -> Bool {
        isMainFrame && isOfficialPage(pageURL) && isOfficialPage(frameURL)
            && originScheme.lowercased() == "https" && originHost.lowercased() == "chat.deepseek.com"
            && (originPort == 0 || originPort == 443)
    }

    private static func secureHost(_ url: URL?) -> String? {
        guard let url, let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme?.lowercased() == "https", parts.user == nil, parts.password == nil,
              parts.port == nil || parts.port == 443, let host = parts.host?.lowercased(),
              !host.hasSuffix(".") else { return nil }
        return host
    }
}

enum DeepSeekWebImportFailure: String, LocalizedError, Sendable {
    case notLoggedIn, authExpired, rateLimited, exportFailed, timeout, unsupportedResponse
    case downloadHost, downloadUnavailable, archiveTooLarge, network, pageChanged, invalidBridge

    var errorDescription: String? {
        let reason: String
        switch self {
        case .notLoggedIn: reason = "请先在下方 DeepSeek 官网完成登录，再点击获取。"
        case .authExpired: reason = "官网登录已失效，或官网要求重新验证。请在网页完成验证后重试。"
        case .rateLimited: reason = "DeepSeek 官方限制了导出频率。请稍后重试，不会自动反复创建任务。"
        case .exportFailed: reason = "DeepSeek 官方未能完成导出。"
        case .timeout: reason = "等待官方导出超过 10 分钟，或单次网络请求超时。官方任务可能仍在处理。"
        case .unsupportedResponse: reason = "官网导出接口或数据格式已变化，已停止自动获取。"
        case .downloadHost: reason = "官方返回的下载地址不在本功能的 DeepSeek HTTPS 安全范围内，已停止下载。"
        case .downloadUnavailable: reason = "浏览器无法直接读取官方 ZIP（可能是跨域下载限制、重定向或下载链接失效）。"
        case .archiveTooLarge: reason = "网页获取的 ZIP 超过 1 GiB 限制，已停止下载。"
        case .network: reason = "无法连接官网，或官网安全验证阻止了自动获取。"
        case .pageChanged: reason = "网页已切换或重载，已取消本次获取。"
        case .invalidBridge: reason = "归档传输校验失败，已丢弃临时文件。"
        }
        return reason + " 尚未导入任何聊天。可返回使用「选择 DeepSeek ZIP」导入官方原始导出。"
    }
}

/// The bridge accepts only bounded archive chunks and enumerated results, never URLs, tokens,
/// account details, raw server errors, or DOM content. Operation IDs reject stale/replayed jobs.
enum DeepSeekWebBridgeMessage {
    case state(String), begin(Int?), chunk(sequence: Int, base64: String), finish, failure(DeepSeekWebImportFailure)

    static func decode(_ body: Any, operationID: String) throws -> Self {
        guard let object = body as? [String: Any], object["operation"] as? String == operationID,
              let kind = object["kind"] as? String else { throw DeepSeekWebImportFailure.invalidBridge }
        func keys(_ names: Set<String>) -> Bool { Set(object.keys) == names.union(["operation", "kind"]) }
        switch kind {
        case "state":
            guard keys(["value"]), let value = object["value"] as? String,
                  ["starting", "pending", "downloading"].contains(value) else { break }
            return .state(value)
        case "begin":
            guard keys(["size"]) else { break }
            if object["size"] is NSNull { return .begin(nil) }
            guard let size = integer(object["size"]) else { break }
            return .begin(size)
        case "chunk":
            guard keys(["sequence", "data"]), let sequence = integer(object["sequence"]),
                  let data = object["data"] as? String, !data.isEmpty,
                  data.utf8.count <= DeepSeekWebImportPolicy.maxBase64Characters else { break }
            return .chunk(sequence: sequence, base64: data)
        case "finish":
            guard keys([]) else { break }
            return .finish
        case "error":
            guard keys(["code"]), let code = object["code"] as? String,
                  code.utf8.count <= 32, let failure = DeepSeekWebImportFailure(rawValue: code) else { break }
            return .failure(failure)
        default: break
        }
        throw DeepSeekWebImportFailure.invalidBridge
    }

    private static func integer(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              number.doubleValue.isFinite, number.doubleValue >= 0,
              number.doubleValue <= Double(DeepSeekWebImportPolicy.maxArchiveBytes),
              number.doubleValue.rounded() == number.doubleValue else { return nil }
        return number.intValue
    }
}
