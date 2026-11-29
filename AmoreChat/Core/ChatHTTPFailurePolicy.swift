import Foundation

/// Deliberately separates our account session from a user's provider API key.
enum ChatHTTPFailure: Error, LocalizedError, ChatFailureClassifying, Sendable, Equatable {
    case serverUnauthorized
    case providerUnauthorized
    case gatewayVerification
    case accessDenied

    var failureReason: MessageFailureReason {
        switch self {
        case .serverUnauthorized: .serverAuthentication
        case .providerUnauthorized: .providerAuthentication
        case .gatewayVerification: .gatewayVerification
        case .accessDenied: .accessDenied
        }
    }

    var errorDescription: String? {
        switch self {
        case .serverUnauthorized: "服务器账号登录已失效，请前往设置中的账号重新登录。"
        case .providerUnauthorized: "自有服务商 API 鉴权失败，请检查设置中的 API Key 和服务商地址。"
        case .gatewayVerification: "网络网关需要人工验证，请在设置中完成网络验证后重试；这不代表账号或 API Key 已失效。"
        case .accessDenied: "访问被拒绝，当前账号或服务商没有此请求的权限，请检查权限或联系管理员。"
        }
    }
}

/// Pure Foundation policy. Never returns server response text for display, logs or storage.
enum ChatHTTPFailurePolicy {
    static func classify(status: Int, mediaType: String?, data: Data, isServer: Bool) -> ChatHTTPFailure? {
        // Challenge pages also arrive as 200/401, sometimes falsely labelled JSON.
        if isHTML(mediaType: mediaType, data: data) { return .gatewayVerification }
        guard status == 401 || status == 403 else { return nil }

        // The adapter bounds reads too; keep parsing bounded even for other callers.
        let object: [String: Any]?
        if data.count <= 64 * 1024 {
            object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        } else {
            object = nil
        }
        if isServer {
            // Same origin alone does not make arbitrary error codes trustworthy.
            // Only the typed account-session rejection permits one refresh/replay.
            if status == 401, isJSON(mediaType),
               let error = object?["error"] as? [String: Any],
               error["code"] as? String == "UNAUTHORIZED" {
                return .serverUnauthorized
            }
            return .accessDenied
        }

        if status == 401 { return object == nil ? .accessDenied : .providerUnauthorized }
        let error = object?["error"] as? [String: Any]
        let codes = [error?["code"], error?["type"], object?["code"], object?["type"]]
        let keyErrors: Set<String> = ["invalid_api_key", "invalid_key", "authentication_error"]
        if codes.contains(where: { value in
            guard let code = value as? String else { return false }
            return keyErrors.contains(code.lowercased())
        }) { return .providerUnauthorized }
        return .accessDenied
    }

    private static func isJSON(_ mediaType: String?) -> Bool {
        guard let type = mediaType?.prefix(128).lowercased()
            .split(separator: ";", maxSplits: 1).first?
            .trimmingCharacters(in: .whitespacesAndNewlines) else { return false }
        return type == "application/json" || (type.hasPrefix("application/") && type.hasSuffix("+json"))
    }

    private static func isHTML(mediaType: String?, data: Data) -> Bool {
        if let type = mediaType?.prefix(128).lowercased(),
           type.contains("text/html") || type.contains("application/xhtml+xml") { return true }
        // Only this bounded prefix is decoded/scanned, never the full error body.
        let prefix = String(decoding: data.prefix(512), as: UTF8.self).lowercased()
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{feff}")))
        guard prefix.hasPrefix("<") else { return false }
        return ["<!doctype html", "<html", "<head", "<body", "<title", "<script", "<meta", "<form"]
            .contains(where: { prefix.contains($0) })
    }
}
