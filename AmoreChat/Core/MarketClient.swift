import Foundation
import UniformTypeIdentifiers
import PDFKit

enum MarketKind: String, CaseIterable, Codable, Sendable {
    case persona = "PERSONA", worldbook = "WORLDBOOK", other = "OTHER"
    var title: String {
        switch self {
        case .persona: return "人设"
        case .worldbook: return "世界书"
        case .other: return "其他"
        }
    }
}

struct MarketItem: Codable, Identifiable, Sendable, Equatable {
    let id: Int64
    let kind: MarketKind
    let title: String
    let description: String
    let fileName: String
    let contentType: String
    let sizeBytes: Int64
    let sha256: String
    let owner: String
    let createdAt: Date
    let downloadUrl: String
    // 以下为新版后端可选字段：旧后端不返回时全部解码为 nil，不影响列表。
    var coverUrl: String? = nil
    var tags: [String]? = nil
    var gender: String? = nil
    var intro: String? = nil

    /// 卡片/详情展示简介：优先 intro，退回 description。
    var displayIntro: String {
        if let intro, !intro.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return intro }
        return description
    }
    var displayTags: [String] { tags ?? [] }
}

enum MarketError: LocalizedError {
    case invalidResponse, tooLarge, unauthorized, forbidden, missing, server(String)
    var errorDescription: String? {
        switch self {
        case .invalidResponse: return "市场返回了无法识别的数据。"
        case .tooLarge: return "文件超过后台上传上限。"
        case .unauthorized: return "请先在设置中登录后再上传。"
        case .forbidden: return "只能删除自己上传的内容。"
        case .missing: return "文件已被下架或删除。"
        case .server(let text): return text
        }
    }
}

/// Public market reads are anonymous; writes use the existing account bearer token.
actor MarketClient {
    private let session: URLSession
    init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 45
        configuration.timeoutIntervalForResource = 300
        session = URLSession(configuration: configuration)
    }

    struct Config: Decodable { let maxUploadBytes: Int64 }

    func config() async throws -> Config {
        var request = URLRequest(url: BackendConfig.apiURL("/api/v1/public/market/config"))
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let (data, response) = try await session.data(for: request)
        try Self.check(response, data: data)
        return try JSONDecoder().decode(Config.self, from: data)
    }

    func list(kind: MarketKind?, query: String) async throws -> [MarketItem] {
        var components = URLComponents(url: BackendConfig.apiURL("/api/v1/public/market/items"),
                                        resolvingAgainstBaseURL: false)
        var values = [URLQueryItem(name: "kind", value: kind?.rawValue ?? "ALL")]
        if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            values.append(URLQueryItem(name: "q", value: String(query.prefix(60))))
        }
        components?.queryItems = values
        guard let url = components?.url else { throw MarketError.invalidResponse }
        var request = URLRequest(url: url)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await session.data(for: request)
        try Self.check(response, data: data)
        let decoder = Self.decoder()
        return try decoder.decode([MarketItem].self, from: data)
    }

    func download(_ item: MarketItem, to destination: URL) async throws {
        guard let url = BackendConfig.absoluteURL(item.downloadUrl) else { throw MarketError.invalidResponse }
        var request = URLRequest(url: url)
        request.timeoutInterval = 300
        let (temporary, response) = try await session.download(for: request)
        try Self.check(response, data: nil)
        try? FileManager.default.removeItem(at: destination)
        try FileManager.default.moveItem(at: temporary, to: destination)
    }

    /// 上传可选扩展字段：封面图（JPEG 数据）、标签、性别、简介。
    /// 旧后端忽略未知 multipart 字段时仍可上传主体文件。
    struct UploadExtras: Sendable {
        var coverJPEG: Data? = nil
        var tags: [String] = []
        var gender: String? = nil
        var intro: String? = nil
    }

    func upload(file: URL, kind: MarketKind, title: String, description: String,
                token: String, extras: UploadExtras = UploadExtras()) async throws -> MarketItem {
        let boundary = "AmoreMarket-" + UUID().uuidString
        let multipart = FileManager.default.temporaryDirectory
            .appendingPathComponent("market-upload-" + UUID().uuidString)
        FileManager.default.createFile(atPath: multipart.path, contents: nil)
        let output = try FileHandle(forWritingTo: multipart)
        defer { try? FileManager.default.removeItem(at: multipart) }
        func field(_ name: String, _ value: String) throws {
            try output.write(contentsOf: Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".utf8))
        }
        try field("kind", kind.rawValue)
        try field("title", title)
        try field("description", description)
        if !extras.tags.isEmpty,
           let tagsData = try? JSONSerialization.data(withJSONObject: extras.tags),
           let tagsText = String(data: tagsData, encoding: .utf8) {
            try field("tags", tagsText)
        }
        if let gender = extras.gender, !gender.isEmpty { try field("gender", gender) }
        if let intro = extras.intro, !intro.isEmpty { try field("intro", intro) }
        if let cover = extras.coverJPEG, !cover.isEmpty {
            try output.write(contentsOf: Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"cover\"; filename=\"cover.jpg\"\r\nContent-Type: image/jpeg\r\n\r\n".utf8))
            try output.write(contentsOf: cover)
            try output.write(contentsOf: Data("\r\n".utf8))
        }
        let safeName = file.lastPathComponent.replacingOccurrences(of: "\"", with: "")
        try output.write(contentsOf: Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"\(safeName)\"\r\nContent-Type: application/octet-stream\r\n\r\n".utf8))
        let input = try FileHandle(forReadingFrom: file)
        while let chunk = try input.read(upToCount: 256 * 1024), !chunk.isEmpty {
            try output.write(contentsOf: chunk)
        }
        try input.close()
        try output.write(contentsOf: Data("\r\n--\(boundary)--\r\n".utf8))
        try output.close()

        var request = URLRequest(url: BackendConfig.apiURL("/api/v2/market/items"))
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await session.upload(for: request, fromFile: multipart)
        try Self.check(response, data: data)
        let decoder = Self.decoder()
        return try decoder.decode(MarketItem.self, from: data)
    }

    func delete(_ item: MarketItem, token: String) async throws {
        guard let url = BackendConfig.absoluteURL("/api/v2/market/items/\(item.id)") else {
            throw MarketError.invalidResponse
        }
        var request = URLRequest(url: url)
        request.httpMethod = "DELETE"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await session.data(for: request)
        try Self.check(response, data: data)
    }

    private static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let plain = ISO8601DateFormatter()
        decoder.dateDecodingStrategy = .custom { value in
            let text = try value.singleValueContainer().decode(String.self)
            // The server stores DATETIME(6) and serializes six fractional digits;
            // Foundation's ISO8601 parser is reliable with milliseconds only.
            let normalized = text.replacingOccurrences(
                of: #"(\.\d{3})\d+"#, with: "$1", options: .regularExpression)
            if let date = fractional.date(from: normalized) ?? plain.date(from: normalized)
                ?? fractional.date(from: text) ?? plain.date(from: text) { return date }
            throw MarketError.invalidResponse
        }
        return decoder
    }

    private static func check(_ response: URLResponse, data: Data?) throws {
        guard let http = response as? HTTPURLResponse else { throw MarketError.invalidResponse }
        if (200..<300).contains(http.statusCode) { return }
        if http.statusCode == 401 { throw MarketError.unauthorized }
        if http.statusCode == 403 { throw MarketError.forbidden }
        if http.statusCode == 404 { throw MarketError.missing }
        if http.statusCode == 413 { throw MarketError.tooLarge }
        if let data, let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let error = object["error"] as? [String: Any], let message = error["message"] as? String {
            throw MarketError.server(String(message.prefix(300)))
        }
        throw MarketError.server("请求未完成（HTTP \(http.statusCode)）。")
    }
}

enum MarketDocument {
    /// Convert a downloaded public document into model context. The caller still owns the
    /// downloaded file and decides whether to keep it locally.
    static func text(at url: URL) throws -> String {
        let value = try rawText(at: url)
        return url.pathExtension.lowercased() == "json" ? ContextJSON.readable(value) : value
    }

    /// 原始文本（JSON 不转可读版）：导入人设/世界书库时保留结构供 ContextJSON 解析。
    static func rawText(at url: URL) throws -> String {
        let ext = url.pathExtension.lowercased()
        switch ext {
        case "txt", "text", "md", "markdown", "json":
            let data = try Data(contentsOf: url, options: .mappedIfSafe)
            guard !data.isEmpty, let value = String(data: data, encoding: .utf8),
                  !value.contains("\0") else { throw MarketError.invalidResponse }
            return value
        case "docx":
            return try OfficeDocumentText.docx(url)
        case "pdf":
            guard let document = PDFDocument(url: url), let value = document.string,
                  !value.isEmpty else { throw MarketError.invalidResponse }
            return value
        default:
            throw MarketError.server("该文件可以先保存到本地，但暂不能注入为上下文。")
        }
    }
}
