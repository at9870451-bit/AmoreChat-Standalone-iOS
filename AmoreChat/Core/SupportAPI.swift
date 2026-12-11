import Foundation

struct RemoteHelpDocument: Decodable, Equatable, Sendable {
    let version: Int64
    let title: String
    let body: String
    let images: [String]
    let qqGroup: String
    let qqLink: String
    let updatedAt: String?
}

struct FeedbackReceipt: Decodable, Sendable {
    let id: Int64
    let status: String
    let createdAt: String
}

struct FeedbackSubmission: Encodable, Equatable, Sendable {
    let requestId: UUID
    let content: String
    let contact: String
    let appVersion: String
}

enum SupportAPIError: LocalizedError {
    case invalidResponse, network, unauthorized, rateLimited, unavailable
    var errorDescription: String? {
        switch self {
        case .invalidResponse: "服务器内容格式无效，请稍后重试。"
        case .network: "暂时无法连接服务器；未确认是否提交成功，可重试同一条反馈以避免重复。"
        case .unauthorized: "请重新登录后提交反馈。"
        case .rateLimited: "提交过于频繁，请稍后再试。"
        case .unavailable: "帮助与反馈服务暂不可用，请稍后再试。"
        }
    }
}

/// Only public help assets and explicit user-authored feedback use these endpoints.
/// No history, model keys, attachments, hardware identifiers or diagnostic dumps.
actor SupportClient {
    static let shared = SupportClient()
    private let session: URLSession

    init(session: URLSession? = nil) {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        self.session = session ?? URLSession(configuration: config, delegate: ModelNoRedirect.shared, delegateQueue: nil)
    }

    func help() async throws -> RemoteHelpDocument {
        let request = request("/api/v1/public/help")
        let (data, _) = try await receive(request, maxBytes: 192 * 1024)
        guard let document = try? JSONDecoder().decode(RemoteHelpDocument.self, from: data),
              document.title.utf16.count <= 120, document.body.utf16.count <= 20_000,
              document.images.count <= 8, document.qqGroup.utf16.count <= 32,
              document.qqLink.utf8.count <= 2048 else { throw SupportAPIError.invalidResponse }
        return document
    }

    func submit(_ submission: FeedbackSubmission, token: String) async throws -> FeedbackReceipt {
        guard !token.isEmpty, !token.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
              !submission.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              submission.content.utf16.count <= 5000, submission.contact.utf16.count <= 160,
              submission.appVersion.utf16.count <= 40 else { throw SupportAPIError.invalidResponse }
        var request = request("/api/v1/feedback")
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(submission.requestId.uuidString, forHTTPHeaderField: "Idempotency-Key")
        request.httpBody = try JSONEncoder().encode(submission)
        let (data, _) = try await receive(request, maxBytes: 16 * 1024)
        guard let receipt = try? JSONDecoder().decode(FeedbackReceipt.self, from: data), receipt.id > 0 else {
            throw SupportAPIError.invalidResponse
        }
        return receipt
    }

    func image(path: String) async throws -> Data {
        guard let url = Self.imageURL(path) else { throw SupportAPIError.invalidResponse }
        var request = URLRequest(url: url)
        request.timeoutInterval = 25
        request.setValue("image/png, image/jpeg", forHTTPHeaderField: "Accept")
        let (data, response) = try await receive(request, maxBytes: 8 * 1024 * 1024)
        guard let mime = response.mimeType?.lowercased(), ["image/png", "image/jpeg"].contains(mime) else {
            throw SupportAPIError.invalidResponse
        }
        return data
    }

    nonisolated static func imageURL(_ path: String) -> URL? {
        // Never load third-party tracking images or arbitrary backend endpoints.
        let prefixes = ["/api/v1/public/help-image/", "/api/v1/public/ad-image/"]
        guard let prefix = prefixes.first(where: { path.hasPrefix($0) }),
              !path.contains("%"), !path.contains("?"), !path.contains("#"),
              !path.contains("\\"), !path.contains("..") else { return nil }
        let filename = String(path.dropFirst(prefix.count))
        guard !filename.isEmpty, filename.utf8.count <= 128,
              filename.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "-_.".contains($0)) }),
              ["png", "jpg", "jpeg"].contains((filename as NSString).pathExtension.lowercased()),
              let url = BackendConfig.absoluteURL(path), url.scheme == BackendConfig.baseURL.scheme,
              url.host == BackendConfig.baseURL.host, url.port == BackendConfig.baseURL.port else { return nil }
        return url
    }

    nonisolated static func qqURL(_ raw: String) -> URL? {
        guard !raw.isEmpty, raw.utf8.count <= 2048,
              let parts = URLComponents(string: raw), parts.scheme?.lowercased() == "https",
              parts.user == nil, parts.password == nil, parts.port == nil || parts.port == 443,
              let host = parts.host?.lowercased(), host == "qq.com" || host.hasSuffix(".qq.com"),
              let url = parts.url else { return nil }
        return url
    }

    private func request(_ path: String) -> URLRequest {
        var value = URLRequest(url: BackendConfig.apiURL(path))
        value.timeoutInterval = 25
        value.setValue("application/json", forHTTPHeaderField: "Accept")
        value.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        return value
    }

    private func receive(_ request: URLRequest, maxBytes: Int) async throws -> (Data, HTTPURLResponse) {
        do {
            let prepared = await BackendCDNVerification.shared.apply(to: request)
            let (bytes, response) = try await session.bytes(for: prepared, delegate: ModelNoRedirect.shared)
            defer { bytes.task.cancel() }
            guard let http = response as? HTTPURLResponse else { throw SupportAPIError.invalidResponse }
            guard (200..<300).contains(http.statusCode) else {
                switch http.statusCode {
                case 401: throw SupportAPIError.unauthorized
                case 429: throw SupportAPIError.rateLimited
                default: throw SupportAPIError.unavailable
                }
            }
            guard response.expectedContentLength <= Int64(maxBytes) else { throw SupportAPIError.invalidResponse }
            var data = Data()
            for try await byte in bytes {
                try Task.checkCancellation()
                guard data.count < maxBytes else { throw SupportAPIError.invalidResponse }
                data.append(byte)
            }
            return (data, http)
        } catch is CancellationError { throw CancellationError() }
        catch let error as SupportAPIError { throw error }
        catch {
            if Task.isCancelled { throw CancellationError() }
            throw SupportAPIError.network
        }
    }
}
