import Foundation
import ImageIO

/// Explicit one-shot paid calls only: no retries, discovery fallback, URL fetches,
/// chat storage, account Keychain access, telemetry or generated-content logs.
struct MediaServiceClient: Sendable {
    private let transport: MediaSession

    init(session: URLSession? = nil) {
        // Preserve only fixture URLProtocol classes from injected sessions. Never
        // inherit a caller's cookies, cache, proxy headers or credential storage.
        transport = MediaSession(protocolClasses: session?.configuration.protocolClasses)
    }

    func generateImage(profile: MediaServiceProfile, credential: String,
                       prompt: String, size: String = "1024x1024", expectedTokens: Int64? = nil) async throws -> GeneratedMedia {
        try await Self.offMain {
            let url = try MediaEndpoint.url(profile: profile, kind: .image)
            guard !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  ["256x256", "512x512", "1024x1024", "1024x1536", "1536x1024",
                   "1024x1792", "1792x1024", "auto"].contains(size) else {
                throw MediaServiceError.invalidInput
            }
            guard prompt.count <= 12_000 else { throw MediaServiceError.inputTooLarge }
            var body: [String: Any] = ["model": try Self.model(profile), "prompt": prompt, "size": size]
            if profile.connection == .custom { body["n"] = 1; body["response_format"] = "b64_json" }
            else { body["expectedTokens"] = try Self.quote(expectedTokens) }
            let request = try Self.request(url: url, credential: credential,
                body: Self.json(body), contentType: "application/json")
            let response = try await self.receive(request, limit: Self.jsonLimit)
            let json = try Self.object(response)
            guard let data = json["data"] as? [[String: Any]], data.count == 1,
                  let first = data.first else { throw MediaServiceError.invalidResponse }
            guard let encoded = first["b64_json"] as? String, !encoded.isEmpty else {
                throw MediaServiceError.base64Required
            }
            let bytes = try Self.decodeBase64(encoded)
            let type = try MediaBytes.imageType(bytes)
            try Self.checkDeclaredMIME(first["mime"] as? String, actual: type.mime)
            return try MediaFiles.save(bytes, mime: type.mime, ext: type.ext)
        }
    }

    func synthesize(profile: MediaServiceProfile, credential: String, text: String,
                    voice: String = "", speed: Double = 1, expectedTokens: Int64? = nil) async throws -> GeneratedMedia {
        try await Self.offMain {
            let url = try MediaEndpoint.url(profile: profile, kind: .speech)
            let spokenVoice = (voice.isEmpty ? profile.voice : voice).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  speed.isFinite, (0.25...4).contains(speed), !spokenVoice.isEmpty,
                  spokenVoice.count <= 100, !spokenVoice.contains(where: { $0.isNewline }) else {
                throw MediaServiceError.invalidInput
            }
            guard text.count <= 6_000 else { throw MediaServiceError.inputTooLarge }
            var body: [String: Any] = ["model": try Self.model(profile), "input": text,
                                       "voice": spokenVoice, "speed": speed]
            if profile.connection == .custom { body["response_format"] = "mp3" }
            else { body["expectedTokens"] = try Self.quote(expectedTokens) }
            let request = try Self.request(url: url, credential: credential,
                body: Self.json(body), contentType: "application/json",
                accept: profile.connection == .server ? "application/json" : "audio/mpeg, audio/wav")
            let response = try await self.receive(request,
                limit: profile.connection == .server ? Self.jsonLimit : Self.binaryLimit)
            let bytes: Data
            var declaredMIME: String?
            if profile.connection == .server {
                let json = try Self.object(response)
                guard let encoded = json["audio"] as? String else { throw MediaServiceError.invalidResponse }
                bytes = try Self.decodeBase64(encoded)
                declaredMIME = json["mime"] as? String
            } else { bytes = response }
            let type = try MediaBytes.outputAudioType(bytes)
            try Self.checkDeclaredMIME(declaredMIME, actual: type.mime)
            return try MediaFiles.save(bytes, mime: type.mime, ext: type.ext)
        }
    }

    func transcribe(profile: MediaServiceProfile, credential: String, audioURL: URL, expectedTokens: Int64? = nil) async throws -> String {
        try await Self.offMain {
            let url = try MediaEndpoint.url(profile: profile, kind: .transcription)
            // File reading, byte validation, base64 and multipart construction all
            // happen inside this detached task, never on the UI actor.
            let audio = try MediaFiles.readAudio(audioURL)
            let type = try MediaBytes.inputAudioType(audio)
            try Task.checkCancellation()
            let body: Data
            let contentType: String
            if profile.connection == .server {
                body = try Self.json(["model": try Self.model(profile), "audio": audio.base64EncodedString(),
                    "mime": type.mime, "filename": "recording." + type.ext,
                    "expectedTokens": try Self.quote(expectedTokens)])
                contentType = "application/json"
            } else {
                let boundary = "AmoreMedia" + UUID().uuidString.replacingOccurrences(of: "-", with: "")
                body = try Self.multipart(audio: audio, type: type, model: profile.model, boundary: boundary)
                contentType = "multipart/form-data; boundary=" + boundary
            }
            try Task.checkCancellation()
            let request = try Self.request(url: url, credential: credential, body: body, contentType: contentType)
            let result = try Self.object(try await self.receive(request, limit: 2 * 1_024 * 1_024))
            guard let text = result["text"] as? String else { throw MediaServiceError.invalidResponse }
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw MediaServiceError.emptyTranscription
            }
            try Task.checkCancellation()
            return text
        }
    }

    // Internal for the store and synthetic URLProtocol tests. No account cache.
    func serverModels(token: String) async throws -> [ServerMediaModel] {
        try await Self.offMain {
            let url = try MediaEndpoint.strictHTTPS(BackendConfig.apiURL("/api/v1/ai/media/models"))
            var request = try Self.request(url: url, credential: token, body: nil, contentType: nil)
            request.httpMethod = "GET"
            let data = try await self.receive(request, limit: 2 * 1_024 * 1_024)
            struct Catalog: Decodable { let data: [ServerMediaModel] }
            guard let result = try? JSONDecoder().decode(Catalog.self, from: data),
                  result.data.count <= 2_000 else { throw MediaServiceError.invalidResponse }
            var ids = Set<Int64>()
            for model in result.data {
                guard model.id > 0, ids.insert(model.id).inserted,
                      !model.model.isEmpty, model.model.count <= 200,
                      !model.label.isEmpty, model.label.count <= 200,
                      model.voice.count <= 100, (1...5_000_000).contains(model.fixedTokens),
                      model.routeCount == nil || (1...100_000).contains(model.routeCount!) else {
                    throw MediaServiceError.invalidResponse
                }
            }
            try Task.checkCancellation()
            return result.data
        }
    }

    private static let binaryLimit = 24 * 1_024 * 1_024
    private static let jsonLimit = 40 * 1_024 * 1_024

    private static func offMain<T: Sendable>(_ operation: @escaping @Sendable () async throws -> T) async throws -> T {
        try Task.checkCancellation()
        let worker = Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            do { return try await operation() }
            catch is CancellationError { throw CancellationError() }
            catch let error as MediaServiceError { throw error }
            catch {
                if Task.isCancelled || (error as? URLError)?.code == .cancelled { throw CancellationError() }
                if (error as? URLError)?.code == .timedOut { throw MediaServiceError.timeout }
                throw MediaServiceError.network
            }
        }
        return try await withTaskCancellationHandler {
            let value = try await worker.value
            if Task.isCancelled {
                if let media = value as? GeneratedMedia {
                    try? FileManager.default.removeItem(at: media.url)
                }
                throw CancellationError()
            }
            return value
        } onCancel: { worker.cancel() }
    }

    private static func quote(_ amount: Int64?) throws -> Int64 {
        guard let amount, (1...5_000_000).contains(amount) else { throw MediaServiceError.invalidInput }
        return amount
    }

    private static func model(_ profile: MediaServiceProfile) throws -> Any {
        if profile.connection == .server {
            guard let id = Int64(profile.model), id > 0 else { throw MediaServiceError.invalidProfile }
            return id
        }
        return profile.model
    }

    private static func json(_ object: [String: Any]) throws -> Data {
        try Task.checkCancellation()
        guard JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(withJSONObject: object), data.count <= jsonLimit else {
            throw MediaServiceError.invalidInput
        }
        try Task.checkCancellation()
        return data
    }

    private static func request(url: URL, credential: String, body: Data?, contentType: String?,
                                accept: String = "application/json") throws -> URLRequest {
        let url = try MediaEndpoint.strictHTTPS(url)
        let key = credential.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty, key.utf8.count <= 8_192,
              !key.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
            throw MediaServiceError.missingCredential
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: 120)
        request.httpMethod = "POST"
        request.httpShouldHandleCookies = false
        request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        request.setValue(UUID().uuidString, forHTTPHeaderField: "X-Request-Id")
        request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        request.setValue(accept, forHTTPHeaderField: "Accept")
        request.setValue(contentType, forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        return request
    }

    private func receive(_ request: URLRequest, limit: Int) async throws -> Data {
        try Task.checkCancellation()
        let (bytes, response) = try await transport.session.bytes(for: request, delegate: MediaRejectRedirects())
        defer { bytes.task.cancel() }
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse else { throw MediaServiceError.invalidResponse }
        // Defense in depth, including custom URLProtocol responses.
        guard http.url?.scheme == request.url?.scheme, http.url?.host == request.url?.host,
              http.url?.port == request.url?.port else { throw MediaServiceError.redirect }
        if (300...399).contains(http.statusCode) { throw MediaServiceError.redirect }
        let success = http.statusCode == 200
        let maximum = success ? limit : 16 * 1_024
        if success, response.expectedContentLength > Int64(maximum) { throw MediaServiceError.responseTooLarge }
        var data = Data()
        if response.expectedContentLength > 0 {
            data.reserveCapacity(min(maximum, Int(response.expectedContentLength)))
        }
        for try await byte in bytes {
            try Task.checkCancellation()
            if data.count == maximum {
                if success { throw MediaServiceError.responseTooLarge }
                break
            }
            data.append(byte)
        }
        try Task.checkCancellation()
        if !success { throw Self.responseError(status: http.statusCode, data: data) }
        guard !data.isEmpty else { throw MediaServiceError.invalidResponse }
        return data
    }

    private static func responseError(status: Int, data: Data) -> MediaServiceError {
        // Only a bounded JSON code is inspected. Remote messages/details are
        // deliberately ignored, including for successful HTTP error envelopes.
        let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        let nested = root?["error"] as? [String: Any]
        let code = (nested?["code"] as? String) ?? (root?["code"] as? String) ?? ""
        switch code {
        case "UNAUTHORIZED", "INVALID_TOKEN", "TOKEN_EXPIRED": return .unauthorized
        case "INSUFFICIENT_BALANCE": return .paymentRequired
        case "DAILY_LIMIT_EXCEEDED", "MONTHLY_LIMIT_EXCEEDED", "TOKEN_LIMIT_EXCEEDED", "QUOTA_EXCEEDED": return .quotaExceeded
        case "MEDIA_MODEL_UNAVAILABLE", "MEDIA_UNAVAILABLE", "MODEL_NOT_FOUND", "NO_AVAILABLE_UPSTREAM": return .unavailable
        case "MEDIA_PRICE_CHANGED": return .priceChanged
        case "DUPLICATE_REQUEST", "REQUEST_IN_PROGRESS", "REQUEST_ALREADY_CHARGED": return .duplicateRequest
        case "MEDIA_BASE64_REQUIRED", "IMAGE_BASE64_REQUIRED", "B64_JSON_REQUIRED": return .base64Required
        case "EMPTY_TRANSCRIPTION": return .emptyTranscription
        case "MEDIA_TOO_LARGE", "PAYLOAD_TOO_LARGE": return .inputTooLarge
        default: break
        }
        switch status {
        case 401, 403: return .unauthorized
        case 402: return .paymentRequired
        case 404, 503: return .unavailable
        case 409: return .duplicateRequest
        case 413: return .inputTooLarge
        case 429: return .quotaExceeded
        case 408, 504: return .timeout
        default: return .rejected
        }
    }

    private static func object(_ data: Data) throws -> [String: Any] {
        try Task.checkCancellation()
        guard let value = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              value["error"] == nil, value["code"] == nil else {
            throw MediaServiceError.invalidResponse
        }
        return value
    }

    private static func decodeBase64(_ text: String) throws -> Data {
        try Task.checkCancellation()
        guard !text.isEmpty, text.utf8.count <= ((binaryLimit + 2) / 3) * 4 else {
            throw MediaServiceError.responseTooLarge
        }
        guard let data = Data(base64Encoded: text), !data.isEmpty else { throw MediaServiceError.invalidResponse }
        guard data.count <= binaryLimit else { throw MediaServiceError.responseTooLarge }
        try Task.checkCancellation()
        return data
    }

    private static func checkDeclaredMIME(_ declared: String?, actual: String) throws {
        guard let declared else { return }
        let mime = declared.lowercased().split(separator: ";", maxSplits: 1).first.map(String.init) ?? ""
        let valid = mime == actual || (actual == "audio/wav" && ["audio/x-wav", "audio/wave"].contains(mime))
        guard valid else { throw MediaServiceError.unsupportedMedia }
    }

    private static func multipart(audio: Data, type: MediaBytes.Format, model: String, boundary: String) throws -> Data {
        var result = Data()
        func append(_ text: String) { result.append(contentsOf: text.utf8) }
        append("--\(boundary)\r\nContent-Disposition: form-data; name=\"model\"\r\n\r\n\(model)\r\n")
        append("--\(boundary)\r\nContent-Disposition: form-data; name=\"response_format\"\r\n\r\njson\r\n")
        append("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"recording.\(type.ext)\"\r\nContent-Type: \(type.mime)\r\n\r\n")
        try Task.checkCancellation()
        result.append(audio)
        append("\r\n--\(boundary)--\r\n")
        try Task.checkCancellation()
        return result
    }
}

/// The owning wrapper releases/invalidates its private session with the client.
private final class MediaSession: @unchecked Sendable {
    let session: URLSession
    init(protocolClasses: [AnyClass]?) {
        let c = URLSessionConfiguration.ephemeral
        c.urlCache = nil
        c.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        c.httpCookieStorage = nil
        c.httpShouldSetCookies = false
        c.urlCredentialStorage = nil
        c.httpAdditionalHeaders = nil
        c.timeoutIntervalForRequest = 120
        c.timeoutIntervalForResource = 120
        c.waitsForConnectivity = false
        c.protocolClasses = protocolClasses
        session = URLSession(configuration: c, delegate: MediaRejectRedirects(), delegateQueue: nil)
    }
    deinit { session.invalidateAndCancel() }
}

private final class MediaRejectRedirects: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

private enum MediaBytes {
    struct Format { let mime: String; let ext: String }
    static func imageType(_ data: Data) throws -> Format {
        let format: Format
        if data.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]) {
            format = Format(mime: "image/png", ext: "png")
        } else if data.starts(with: [255, 216, 255]), data.suffix(2) == Data([255, 217]) {
            format = Format(mime: "image/jpeg", ext: "jpg")
        } else if data.count >= 20, data.starts(with: Array("RIFF".utf8)),
                  data.dropFirst(8).starts(with: Array("WEBP".utf8)),
                  Int(le32(data, 4)) + 8 == data.count {
            format = Format(mime: "image/webp", ext: "webp")
        } else { throw MediaServiceError.unsupportedMedia }
        // Signatures alone do not prove that an image is decodable. ImageIO
        // validates structure and a bounded thumbnail before a file is created.
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetStatus(source) == .statusComplete,
              CGImageSourceGetCount(source) >= 1,
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = props[kCGImagePropertyPixelWidth] as? Int,
              let height = props[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0, width <= 16_384, height <= 16_384,
              Int64(width) * Int64(height) <= 64_000_000 else { throw MediaServiceError.unsupportedMedia }
        try Task.checkCancellation()
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 256, kCGImageSourceShouldCacheImmediately: false]
        guard CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) != nil else {
            throw MediaServiceError.unsupportedMedia
        }
        try Task.checkCancellation()
        return format
    }

    static func outputAudioType(_ data: Data) throws -> Format {
        if validWAV(data) { return Format(mime: "audio/wav", ext: "wav") }
        if validMP3(data) { return Format(mime: "audio/mpeg", ext: "mp3") }
        throw MediaServiceError.unsupportedMedia
    }

    static func inputAudioType(_ data: Data) throws -> Format {
        if validM4A(data) { return Format(mime: "audio/mp4", ext: "m4a") }
        return try outputAudioType(data)
    }

    private static func le32(_ d: Data, _ i: Int) -> UInt32 {
        UInt32(d[i]) | UInt32(d[i + 1]) << 8 | UInt32(d[i + 2]) << 16 | UInt32(d[i + 3]) << 24
    }
    private static func be32(_ d: Data, _ i: Int) -> UInt32 {
        UInt32(d[i]) << 24 | UInt32(d[i + 1]) << 16 | UInt32(d[i + 2]) << 8 | UInt32(d[i + 3])
    }
    private static func validWAV(_ d: Data) -> Bool {
        guard d.count >= 44, d.starts(with: Array("RIFF".utf8)),
              d.dropFirst(8).starts(with: Array("WAVE".utf8)), Int(le32(d, 4)) + 8 == d.count else { return false }
        var offset = 12
        var hasFormat = false
        var hasSamples = false
        while offset + 8 <= d.count {
            let size = Int(le32(d, offset + 4))
            let start = offset + 8
            guard size <= d.count - start else { return false }
            let tag = d.subdata(in: offset..<(offset + 4))
            if tag == Data("fmt ".utf8) {
                guard size >= 16 else { return false }
                let encoding = Int(d[start]) | Int(d[start + 1]) << 8
                let channels = Int(d[start + 2]) | Int(d[start + 3]) << 8
                guard [1, 3, 0xfffe].contains(encoding), (1...8).contains(channels),
                      le32(d, start + 4) > 0, le32(d, start + 8) > 0 else { return false }
                hasFormat = true
            }
            if tag == Data("data".utf8), size > 0 { hasSamples = true }
            offset = start + size + (size % 2)
        }
        return hasFormat && hasSamples && offset == d.count
    }

    private static func validMP3(_ d: Data) -> Bool {
        guard d.count >= 4 else { return false }
        var start = 0
        if d.starts(with: Array("ID3".utf8)) {
            guard d.count >= 10, d[3] <= 4,
                  d[6...9].allSatisfy({ $0 < 128 }) else { return false }
            let tagSize = Int(d[6]) << 21 | Int(d[7]) << 14 | Int(d[8]) << 7 | Int(d[9])
            start = 10 + tagSize + ((d[5] & 0x10) == 0 ? 0 : 10)
        }
        guard start + 4 <= d.count else { return false }
        var offset = start
        var frames = 0
        while offset + 4 <= d.count {
            if d.count - offset == 128, d.dropFirst(offset).starts(with: Array("TAG".utf8)) { break }
            let b1 = d[offset + 1], b2 = d[offset + 2]
            let version = (b1 >> 3) & 3, layer = (b1 >> 1) & 3
            let rateIndex = Int((b2 >> 2) & 3), bitrateIndex = Int(b2 >> 4)
            guard d[offset] == 255, b1 & 0xe0 == 0xe0, version != 1, layer == 1,
                  rateIndex != 3, bitrateIndex > 0, bitrateIndex < 15 else { return false }
            let rates = [44_100, 48_000, 32_000]
            let bitrates = version == 3
                ? [0, 32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320]
                : [0, 8, 16, 24, 32, 40, 48, 56, 64, 80, 96, 112, 128, 144, 160]
            let sampleRate = rates[rateIndex] / (version == 3 ? 1 : (version == 2 ? 2 : 4))
            let frameSize = (version == 3 ? 144 : 72) * bitrates[bitrateIndex] * 1_000 / sampleRate + Int((b2 >> 1) & 1)
            guard frameSize >= 4, frameSize <= d.count - offset else { return false }
            offset += frameSize
            frames += 1
        }
        return frames > 0 && (offset == d.count || (d.count - offset == 128 && d.dropFirst(offset).starts(with: Array("TAG".utf8))))
    }

    private static func validM4A(_ d: Data) -> Bool {
        guard d.count >= 24 else { return false }
        var offset = 0
        var ftyp = false, moov = false, mdat = false
        while offset + 8 <= d.count {
            let small = UInt64(be32(d, offset))
            let tag = d.subdata(in: (offset + 4)..<(offset + 8))
            var size = small
            var header = 8
            if small == 1 {
                guard offset + 16 <= d.count else { return false }
                size = UInt64(be32(d, offset + 8)) << 32 | UInt64(be32(d, offset + 12))
                header = 16
            } else if small == 0 { size = UInt64(d.count - offset) }
            guard size >= UInt64(header), size <= UInt64(d.count - offset) else { return false }
            if tag == Data("ftyp".utf8) {
                guard offset == 0, size >= UInt64(header + 8) else { return false }
                ftyp = true
            }
            if tag == Data("moov".utf8), size > UInt64(header) { moov = true }
            if tag == Data("mdat".utf8), size > UInt64(header) { mdat = true }
            offset += Int(size)
        }
        return offset == d.count && ftyp && moov && mdat
    }
}

private enum MediaFiles {
    private static let limit = 24 * 1_024 * 1_024

    static func readAudio(_ url: URL) throws -> Data {
        try Task.checkCancellation()
        guard url.isFileURL else { throw MediaServiceError.fileAccess }
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        do {
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true,
                  let count = values.fileSize, count > 0 else { throw MediaServiceError.fileAccess }
            guard count <= limit else { throw MediaServiceError.inputTooLarge }
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            var result = Data()
            result.reserveCapacity(count)
            while true {
                try Task.checkCancellation()
                let part = try handle.read(upToCount: min(64 * 1_024, limit + 1 - result.count)) ?? Data()
                if part.isEmpty { break }
                result.append(part)
                guard result.count <= limit else { throw MediaServiceError.inputTooLarge }
            }
            guard !result.isEmpty else { throw MediaServiceError.fileAccess }
            try Task.checkCancellation()
            return result
        } catch is CancellationError { throw CancellationError() }
        catch let error as MediaServiceError { throw error }
        catch { throw MediaServiceError.fileAccess }
    }

    static func save(_ data: Data, mime: String, ext: String) throws -> GeneratedMedia {
        try Task.checkCancellation()
        var finalURL: URL?
        do {
            let fm = FileManager.default
            let support = try fm.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                     appropriateFor: nil, create: true)
            var directory = support.appendingPathComponent("GeneratedMedia", isDirectory: true)
            try fm.createDirectory(at: directory, withIntermediateDirectories: true,
                attributes: [.protectionKey: FileProtectionType.complete])
            try fm.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: directory.path)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try directory.setResourceValues(values)
            var url = directory.appendingPathComponent(UUID().uuidString).appendingPathExtension(ext)
            finalURL = url
            // Foundation creates an atomic protected staging file in this same
            // backup-excluded directory, then renames it. Never a profile path.
            try data.write(to: url, options: [.atomic, .completeFileProtection])
            try url.setResourceValues(values)
            try fm.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: url.path)
            try Task.checkCancellation()
            return GeneratedMedia(url: url, mime: mime)
        } catch {
            if let finalURL { try? FileManager.default.removeItem(at: finalURL) }
            if error is CancellationError { throw CancellationError() }
            throw MediaServiceError.fileAccess
        }
    }
}
