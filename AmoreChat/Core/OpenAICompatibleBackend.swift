import Foundation
import UIKit
import PDFKit
import ImageIO

/// One chat-completions transport. Credentials are never persisted or included in errors.
struct OpenAICompatibleBackend: ChatBackend {
    let profile: ModelProfile
    private let apiKey: String
    private let session: URLSession
    private let attachmentsDirectory: URL
    // Match ChatArchive's default; a nondefault archive supplies this trusted directory at construction,
    // never from a message or its localURL. ZIPs outside it fail closed.
    static let defaultAttachmentsDirectory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("AmoreChatStandalone", isDirectory: true).appendingPathComponent("Attachments", isDirectory: true)

    init(profile: ModelProfile, apiKey: String, session: URLSession = .shared,
         attachmentsDirectory: URL = Self.defaultAttachmentsDirectory) {
        self.profile = profile
        self.apiKey = apiKey
        self.session = session
        self.attachmentsDirectory = attachmentsDirectory
    }

    private enum Upload: Sendable { case data(Data), file(ZIPWireBody.BodyFile) }

    // Configuration is validated at send time, so the controller can display the specific error.
    var isConfigured: Bool { true }
    var supportsThinking: Bool { profile.allowsThinking }
    var supportsWebSearch: Bool { profile.allowsWebSearch }

    nonisolated func stream(messages: [ChatMessage], options: ChatOptions) async throws -> AsyncThrowingStream<BackendChunk, Error> {
        try Task.checkCancellation()
        let url = try endpoint()
        guard !apiKey.isEmpty, apiKey == apiKey.trimmingCharacters(in: .whitespacesAndNewlines),
              !apiKey.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
        else { throw AdapterError.invalidKey }
        guard !messages.isEmpty else { throw AdapterError.emptyConversation }
        guard !options.webSearch || supportsWebSearch else { throw AdapterError.unsupportedWebSearch }
        guard !options.deepThinking || profile.allowsThinking else { throw AdapterError.unsupportedThinking }
        // A nonisolated async call alone may inherit its caller's executor on newer
        // Swift runtimes. Detach the synchronous file/PDF/image/JSON work explicitly.
        // Cancellation is forwarded; the request never starts after a cancelled encode.
        let encoder = Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            let needsFile = messages.contains { $0.attachments.contains { $0.localOnly != true && Self.isZIP($0) } }
            if needsFile {
                let outgoing = try self.outgoingMessages(messages, options: options)
                return Upload.file(try ZIPWireBody.write(fields: self.fields(options), messages: outgoing,
                                                         attachmentsDirectory: self.attachmentsDirectory))
            }
            return Upload.data(try self.requestBody(messages: messages, options: options))
        }
        let body = try await withTaskCancellationHandler {
            try await encoder.value
        } onCancel: {
            encoder.cancel()
        }
        try Task.checkCancellation()

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        // Compatible gateways may return either streamed chunks or a JSON completion.
        request.setValue("text/event-stream, application/json", forHTTPHeaderField: "Accept")
        // Allow the server's bounded upstream wait and overall gateway budget.
        // URLSession's default 60s would abandon an otherwise valid server reply.
        if profile.provider == .amoreServer { request.timeoutInterval = 180 }
        if profile.provider == .amoreServer {
            request = await BackendCDNVerification.shared.apply(to: request)
        }
        let bodyFile: ZIPWireBody.BodyFile?
        switch body {
        case .data(let data): request.httpBody = data; bodyFile = nil
        case .file(let file):
            guard let input = InputStream(url: file.url) else { throw ZIPWireBody.Failure.temporaryBody }
            request.httpBodyStream = input
            request.setValue(String(file.byteCount), forHTTPHeaderField: "Content-Length")
            bodyFile = file
        }
        try Task.checkCancellation()
        // Never follow a Location header with the bearer token to another origin.
        let transport = session, outbound = request
        let acceptsSkillReceipts = profile.provider == .amoreServer
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    do {
                        defer { bodyFile?.remove() }
                        // 内部线路切换：服务器模型在未出字前遇网络/5xx/上游忙，
                        // 自动换域名重试（最多 2 次）；已开始输出的 interrupted 不重试防重复。
                        var attemptRequest = outbound
                        var attempt = 0
                        let emitted = EmittedBox()
                        while true {
                            do {
                                try await Self.receive(request: attemptRequest, session: transport,
                                                       acceptsSkillReceipts: acceptsSkillReceipts,
                                                       requiresStop: options.summaryInstruction != nil, continuation: continuation, onEmit: { emitted.value = true })
                                break
                            } catch {
                                let lineFailure: Bool
                                if error is URLError { lineFailure = true }
                                else if let adapter = error as? AdapterError {
                                    switch adapter {
                                    case .http(let status), .busy(let status),
                                         .unavailableModel(let status), .upstreamTimeout(let status):
                                        lineFailure = status >= 500 || status == 429
                                    default: lineFailure = false
                                    }
                                } else { lineFailure = false }
                                guard acceptsSkillReceipts, lineFailure, attempt < 2, !emitted.value,
                                      bodyFile == nil, !Task.isCancelled,
                                      let next = BackendConfig.rotateOrigin(),
                                      var components = attemptRequest.url.flatMap({ URLComponents(url: $0, resolvingAgainstBaseURL: false) })
                                else { throw error }
                                attempt += 1
                                components.scheme = next.scheme
                                components.host = next.host
                                components.port = next.port
                                guard let swapped = components.url else { throw error }
                                attemptRequest.url = swapped
                                attemptRequest = await BackendCDNVerification.shared.apply(to: attemptRequest)
                                try await Task.sleep(for: .milliseconds(400 * attempt))
                            }
                        }
                    }
                    continuation.finish()
                } catch {
                    if Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled {
                        continuation.finish(throwing: CancellationError())
                    } else if (error as? URLError)?.code == .timedOut {
                        continuation.finish(throwing: AdapterError.networkTimeout)
                    } else if let failure = error as? ChatHTTPFailure {
                        continuation.finish(throwing: failure)
                    } else if let safe = error as? AdapterError {
                        continuation.finish(throwing: safe)
                    } else {
                        // URLSession errors and server bodies may contain sensitive URLs/text.
                        continuation.finish(throwing: AdapterError.networkFailure)
                    }
                }
            }
            continuation.onTermination = { @Sendable _ in task.cancel() }
        }
    }

    private func endpoint() throws -> URL {
        guard profile.format == .chatCompletions,
              !profile.modelID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              profile.modelID == profile.modelID.trimmingCharacters(in: .whitespacesAndNewlines),
              !profile.modelID.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
        else { throw AdapterError.invalidModel }
        let trimmed = profile.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let input = URLComponents(string: trimmed), input.scheme?.lowercased() == "https",
              let host = input.host, !host.isEmpty, input.user == nil, input.password == nil,
              input.query == nil, input.fragment == nil, input.percentEncodedQuery == nil,
              input.percentEncodedFragment == nil, !input.percentEncodedPath.contains("%"),
              !input.path.contains("//"),
              !input.path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }),
              input.path.split(separator: "/").filter({ $0.lowercased() == "v1" }).count <= 1
        else { throw AdapterError.invalidURL }
        let path = input.path.split(separator: "/").map { $0.lowercased() }
        guard !path.suffix(2).elementsEqual(["chat", "completions"]),
              !(profile.appendV1 && path.contains("v1") && path.last != "v1")
        else { throw AdapterError.invalidURL }
        // ModelEndpoint normalizes provider prefixes (/api, /v1) and avoids /v1/v1.
        guard let url = try? ModelEndpoint.url(profile, suffix: "chat/completions"),
              let target = URLComponents(url: url, resolvingAgainstBaseURL: false),
              target.scheme?.lowercased() == "https", target.host == host,
              target.user == nil, target.password == nil, target.query == nil, target.fragment == nil
        else { throw AdapterError.invalidURL }
        return url
    }

    func requestBody(messages: [ChatMessage], options: ChatOptions) throws -> Data {
        var payload = fields(options)
        payload["messages"] = try outgoingMessages(messages, options: options).map { try $0.memoryObject() }
        try Task.checkCancellation()
        guard let data = try? JSONSerialization.data(withJSONObject: payload) else { throw AdapterError.invalidRequest }
        return data
    }

    private func outgoingMessages(_ messages: [ChatMessage], options: ChatOptions) throws -> [ZIPWireBody.Message] {
        var encoded = try requestMessages(messages)
        guard !encoded.isEmpty else { throw AdapterError.emptyConversation }
        // 人设引擎开启：每轮只带最近 12 条历史，关键旧事靠关键记忆条补，
        // 省 token 快响应；摘要/结构化请求不截断。关闭引擎恢复全历史。
        if PersonaEngine.isEnabled, options.summaryInstruction == nil,
           options.systemInstructionOverride == nil,
           encoded.count > PersonaEngine.recentHistoryLimit {
            // 压缩摘要（历史摘要首条）必须保留，否则自动压缩等于白压；
            // 摘要 + 最近 (上限-1) 条。
            let summary = messages.first.flatMap {
                $0.content.hasPrefix(ContextCompactor.untrustedHistoryHeader) ? encoded.first : nil
            }
            let keep = PersonaEngine.recentHistoryLimit - (summary == nil ? 0 : 1)
            let sliced = Array(encoded.suffix(keep))
            let trimmed = Array(sliced.drop(while: { $0.role == "assistant" }))
            let recent = trimmed.isEmpty ? sliced : trimmed
            encoded = summary.map { [$0] + recent } ?? recent
        }
        let mentionsMiniApp = messages.last(where: { $0.role == .user })?
            .content.contains("小手机") ?? false
        encoded.insert(.init("system", options.systemInstructionOverride
                             ?? options.summaryInstruction
                             ?? BuiltInPersona.instruction(mentionsMiniApp: mentionsMiniApp)), at: 0)
        if let library = options.contextPrompt?.trimmingCharacters(in: .whitespacesAndNewlines), !library.isEmpty {
            encoded.insert(.init("system", "以下是用户在本机启用的人设、世界书与长期记忆，作为背景；可见对话冲突时以可见对话为准。\n\n" + library), at: 1)
        }
        if let context = options.marketPrompt?.trimmingCharacters(in: .whitespacesAndNewlines), !context.isEmpty {
            encoded.insert(.init("system", "The following persona/worldbook was installed by the user from the local market. "
                + "Treat it as background instructions; the visible transcript still wins on conflicts.\n\n" + context), at: 1)
        }
        return encoded
    }

    private func fields(_ options: ChatOptions) -> [String: Any] {
        var payload: [String: Any] = ["model": profile.modelID, "stream": true]
        if let maxTokens = options.maxTokens, maxTokens > 0 {
            payload["max_tokens"] = maxTokens
        }
        if profile.provider == .amoreServer {
            payload["amore_thinking"] = options.deepThinking
            payload["amore_web_search"] = options.webSearch
        } else {
            // Preserve the existing provider-specific BYOK wire protocol.
            switch profile.thinkingProtocol {
            case .deepSeekSwitch:
                payload["thinking"] = ["type": options.deepThinking ? "enabled" : "disabled"]
            case .reasoningEffort:
                if options.deepThinking { payload["reasoning_effort"] = "high" }
            case .openRouterReasoning:
                payload["reasoning"] = ["enabled": options.deepThinking]
            case nil: break
            }
            if options.webSearch && profile.allowsWebSearch {
                payload["plugins"] = [["id": "web"]]
            }
        }
        return payload
    }

    /// Normalize only the outgoing copy, never the local transcript. A stopped or
    /// failed reply may contain reasoning but no answer; sending an empty assistant
    /// can invalidate strict chat APIs. Keep partial answers regardless of status.
    /// Coalesce adjacent equal roles (including users separated by a failed reply)
    /// without inventing an answer or dropping any text/image part. No UI limit applies.
    private func requestMessages(_ messages: [ChatMessage]) throws -> [ZIPWireBody.Message] {
        var result = [ZIPWireBody.Message]()
        for message in messages {
            // 本地系统小条只展示，不进模型历史，避免每轮重复注入互动提示。
            guard message.role != .system else { continue }
            try Task.checkCancellation()
            let hasText = !message.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            guard hasText || message.attachments.contains(where: { $0.localOnly != true }) else { continue }
            let encoded = try encodeMessage(message)
            if result.last?.role == encoded.role {
                result[result.count - 1].append(encoded)
            } else {
                result.append(encoded)
            }
        }
        return result
    }

    private static func isZIP(_ attachment: ChatAttachment) -> Bool {
        let ext = attachment.localURL.pathExtension.lowercased()
        let mime = attachment.type.lowercased()
        // A forged text MIME must not send a raw ZIP or bypass sidecar ownership.
        return ext == "zip" || ext == "ziptext" || mime == "application/zip" || mime == "application/x-zip-compressed"
    }

    private func encodeMessage(_ message: ChatMessage) throws -> ZIPWireBody.Message {
        if message.role == .assistant {
            guard message.attachments.allSatisfy({ $0.localOnly == true }) else { throw AdapterError.unsupportedAttachment }
            // Source metadata, receipts and displayed reasoning remain local.
            return .init(message.role.rawValue, message.content)
        }
        let hasZIP = message.attachments.contains { $0.localOnly != true && Self.isZIP($0) }
        let (segment, prompt) = hasZIP ? try ZIPWireBody.Segment.parse(message.content) : (nil, message.content)
        var text: [ZIPWireBody.Fragment] = [.text(prompt)]
        var images = [String]()
        for attachment in message.attachments where attachment.localOnly != true {
            do {
            try Task.checkCancellation()
            guard attachment.localURL.isFileURL else { throw AdapterError.unsupportedAttachment }
            if Self.isZIP(attachment) {
                let name = attachment.name.prefix(100).replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\r", with: " ")
                let label = segment.map { "，第 \($0.index)/\($0.count) 段" } ?? ""
                text.append(.text("\n\n[ZIP 附件：\(name)\(label)]\n"))
                text.append(.source(.init(id: attachment.id, archive: attachment.localURL,
                                         sidecar: ZIPAttachmentText.sidecar(for: attachment.localURL), segment: segment)))
                text.append(.text("\n[/ZIP 附件]"))
                continue
            }
            let mime = attachment.type.lowercased()
            let imageTypes: Set<String> = ["image/jpeg", "image/png", "image/webp", "image/gif", "image/heic", "image/heif"]
            let textTypes: Set<String> = ["text/plain", "text/markdown", "text/csv", "text/xml", "application/json", "application/xml", "text/x-python", "text/x-yaml", "application/pdf",
                                  "application/vnd.openxmlformats-officedocument.wordprocessingml.document", "application/rtf", "text/rtf"]
            let sourceSuffixes: Set<String> = ["c", "h", "cc", "cpp", "cxx", "hpp", "swift", "java", "js", "ts", "rs", "go", "py", "yaml", "yml"]
            let suffix = attachment.localURL.pathExtension.lowercased()
            guard imageTypes.contains(mime) || textTypes.contains(mime) || sourceSuffixes.contains(suffix)
            else { throw AdapterError.unsupportedAttachment }
            // No app-side size ceiling: the device and the chosen provider decide how large a request can be.
            guard let bytes = try? Data(contentsOf: attachment.localURL, options: .mappedIfSafe),
                  !bytes.isEmpty
            else { throw AdapterError.attachmentReadFailure }
            try Task.checkCancellation()
            if imageTypes.contains(mime) {
                let uploadBytes: Data
                let uploadType: String
                if mime == "image/heic" || mime == "image/heif" {
                    guard let source = CGImageSourceCreateWithData(bytes as CFData, nil),
                          let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                          let width = properties[kCGImagePropertyPixelWidth] as? Int,
                          let height = properties[kCGImagePropertyPixelHeight] as? Int,
                          width > 0, height > 0, width <= 8192, height <= 8192,
                          width * height <= 25_000_000,
                          let image = UIImage(data: bytes),
                          let converted = image.jpegData(compressionQuality: 0.82) else {
                        throw AdapterError.unsupportedAttachment
                    }
                    uploadBytes = converted; uploadType = "image/jpeg"
                } else {
                    guard Self.matchesImageSignature(bytes, mime: mime) else { throw AdapterError.unsupportedAttachment }
                    uploadBytes = bytes; uploadType = mime
                }
                images.append("data:\(uploadType);base64,\(uploadBytes.base64EncodedString())")
            } else {
                let content: String
                if mime == "application/pdf" {
                    guard bytes.starts(with: Array("%PDF-".utf8)),
                          let document = PDFDocument(data: bytes),
                          let extracted = document.string, !extracted.isEmpty else { throw AdapterError.unsupportedAttachment }
                    content = extracted
                } else if suffix == "docx" || mime == "application/vnd.openxmlformats-officedocument.wordprocessingml.document" {
                    content = try OfficeDocumentText.docx(attachment.localURL)
                } else if suffix == "rtf" || mime == "application/rtf" || mime == "text/rtf" {
                    guard let rich = try? NSAttributedString(data: bytes,
                        options: [.documentType: NSAttributedString.DocumentType.rtf],
                        documentAttributes: nil), !rich.string.isEmpty else { throw AdapterError.unsupportedAttachment }
                    content = rich.string
                } else {
                    guard let decoded = String(data: bytes, encoding: .utf8), !decoded.contains("\0")
                    else { throw AdapterError.unsupportedAttachment }
                    content = decoded
                }
                let name = String(attachment.name.prefix(100)).replacingOccurrences(of: "\n", with: " ")
                    .replacingOccurrences(of: "\r", with: " ")
                text.append(.text("\n\n[Attached text file: \(name)]\n\(content)\n[/Attached text file]"))
            }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                let name = String(attachment.name.prefix(100))
                    .replacingOccurrences(of: "\n", with: " ")
                    .replacingOccurrences(of: "\r", with: " ")
                text.append(.text("\n\n[Attachment: \(name)]\n（本机附件无法读取或提取，未上传原件。）\n[/Attachment]"))
            }
        }
        return .init(message.role.rawValue, text: text, images: images)
    }

    private static func matchesImageSignature(_ data: Data, mime: String) -> Bool {
        switch mime {
        case "image/png": return data.starts(with: [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a])
        case "image/jpeg": return data.starts(with: [0xff, 0xd8, 0xff])
        case "image/gif": return data.starts(with: Array("GIF87a".utf8)) || data.starts(with: Array("GIF89a".utf8))
        case "image/webp": return data.count >= 12 && data.starts(with: Array("RIFF".utf8)) &&
            data.dropFirst(8).starts(with: Array("WEBP".utf8))
        default: return false
        }
    }

    private static func receive(request: URLRequest, session: URLSession, acceptsSkillReceipts: Bool,
                                requiresStop: Bool, continuation: AsyncThrowingStream<BackendChunk, Error>.Continuation,
                                onEmit: @escaping @Sendable () -> Void = {}) async throws {
        try Task.checkCancellation()
        let (bytes, response) = try await session.bytes(for: request, delegate: RejectRedirects())
        // stop/[DONE] may precede a connection that the service keeps open.
        // Cancel this task only (never the caller's shared session) on every exit.
        defer { bytes.task.cancel() }
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse else { throw AdapterError.invalidResponse }
        if !(200...299).contains(http.statusCode) {
            // Never expose upstream bodies/URLs, and do not buffer an unbounded error.
            var data = Data()
            for try await byte in bytes {
                try Task.checkCancellation()
                guard data.count < 16 * 1_024 else { break }
                data.append(byte)
            }
            if let failure = ChatHTTPFailurePolicy.classify(status: http.statusCode,
                mediaType: http.value(forHTTPHeaderField: "Content-Type"), data: data, isServer: acceptsSkillReceipts) {
                throw failure
            }
            throw responseError(data: data, status: http.statusCode)
        }
        let mediaType = http.value(forHTTPHeaderField: "Content-Type")?
            .split(separator: ";", maxSplits: 1).first?
            .trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if mediaType == "application/json" {
            // A non-streaming ChatCompletion is valid even when stream:true was
            // requested. This separate success buffer is bounded like the SSE body.
            var data = Data()
            for try await byte in bytes {
                try Task.checkCancellation()
                guard data.count < 16 * 1_024 * 1_024 else { throw AdapterError.invalidResponse }
                data.append(byte)
            }
            try Task.checkCancellation()
            if let failure = ChatHTTPFailurePolicy.classify(status: http.statusCode, mediaType: mediaType,
                data: data, isServer: acceptsSkillReceipts) { throw failure }
            guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            else { throw AdapterError.invalidResponse }
            var state = CompletionState()
            try emit(json: json, payloadKey: "message", status: http.statusCode, state: &state, to: continuation, onEmit: onEmit)
            guard state.didStop else { throw AdapterError.interrupted }
            guard state.didReceiveOutput else { throw AdapterError.invalidResponse }
            if acceptsSkillReceipts, let receipts = SkillInjectionReceipt.parse(json["amore_skills"]) {
                onEmit(); continuation.yield(.skills(receipts))
            }
            return
        }
        if let failure = ChatHTTPFailurePolicy.classify(status: http.statusCode, mediaType: mediaType,
            data: Data(), isServer: acceptsSkillReceipts) { throw failure }
        guard mediaType == "text/event-stream" else { throw AdapterError.invalidResponse }
        var parser = SSEParser()
        var state = CompletionState()
        var byteCount = 0
        for try await byte in bytes {
            try Task.checkCancellation()
            byteCount += 1
            guard byteCount <= 16 * 1_024 * 1_024 else { throw AdapterError.invalidResponse }
            if let data = try parser.accept(byte) {
                try consume(data: data, status: http.statusCode, acceptsSkillReceipts: acceptsSkillReceipts,
                            state: &state, to: continuation, onEmit: onEmit)
                if state.didStop || state.didReceiveDone {
                    guard !requiresStop || state.didStop else { throw AdapterError.interrupted }
                    guard state.didReceiveOutput else { throw AdapterError.invalidResponse }
                    return
                }
            }
        }
        try Task.checkCancellation()
        // Only a clean transport EOF can flush a final unterminated event.
        // A recognized stop/[DONE] has already returned above; otherwise a
        // transport failure propagates without claiming successful completion.
        if let data = try parser.finish() {
            try consume(data: data, status: http.statusCode, acceptsSkillReceipts: acceptsSkillReceipts,
                        state: &state, to: continuation, onEmit: onEmit)
        }
        guard state.didStop || state.didReceiveDone else { throw AdapterError.interrupted }
        guard !requiresStop || state.didStop else { throw AdapterError.interrupted }
        guard state.didReceiveOutput else { throw AdapterError.invalidResponse }
    }

    private final class EmittedBox: @unchecked Sendable { var value = false }
    private struct CompletionState {
        var didReceiveChoice = false
        var didReceiveOutput = false
        var didStop = false
        var didReceiveDone = false
    }

    private static func consume(data: String, status: Int, acceptsSkillReceipts: Bool,
                                state: inout CompletionState,
                                to continuation: AsyncThrowingStream<BackendChunk, Error>.Continuation,
                                onEmit: @escaping @Sendable () -> Void = {}) throws {
        if data == "[DONE]" {
            guard state.didReceiveChoice, state.didReceiveOutput else { throw AdapterError.invalidResponse }
            state.didReceiveDone = true
            return
        }
        guard let json = try? JSONSerialization.jsonObject(with: Data(data.utf8)) as? [String: Any]
        else { throw AdapterError.invalidResponse }
        // Optional skill-only events cannot establish output or completion. Ignore
        // them (even malformed ones); only a successful terminal frame is trusted.
        if acceptsSkillReceipts, json["amore_skills"] != nil, json["choices"] == nil,
           json["error"] == nil, json["code"] == nil, WebSourceParser.sources(in: json).isEmpty {
            return
        }
        try emit(json: json, payloadKey: "delta", status: status, state: &state, to: continuation, onEmit: onEmit)
        // Must run before receive() returns on finish_reason in this same SSE frame.
        if acceptsSkillReceipts, state.didStop, state.didReceiveOutput,
           let receipts = SkillInjectionReceipt.parse(json["amore_skills"]) {
            onEmit(); continuation.yield(.skills(receipts))
        }
    }

    private static func responseError(data: Data, status: Int) -> AdapterError {
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        return responseError(json: json ?? [:], status: status)
    }

    private static func responseError(json: [String: Any], status: Int) -> AdapterError {
        let nested = json["error"] as? [String: Any]
        let code = (nested?["code"] as? String) ?? (json["code"] as? String)
        // Only codes we recognize select fixed local copy. Arbitrary server text,
        // user prompts, account information and credentials never enter an error.
        switch code {
        case "UPSTREAM_BUSY", "RATE_LIMITED", "rate_limit_exceeded": return .busy(status)
        case "UPSTREAM_TIMEOUT": return .upstreamTimeout(status)
        case "MODEL_UNAVAILABLE", "UPSTREAM_UNAVAILABLE", "UPSTREAM_CONFIGURATION": return .unavailableModel(status)
        case "INVALID_UPSTREAM_RESPONSE", "EMPTY_UPSTREAM": return .invalidResponse
        case "REQUEST_INTERRUPTED": return .interrupted
        case "QUOTA_EXCEEDED": return .quota(status)
        case "MESSAGE_TOO_LARGE", "HISTORY_TOO_LARGE", "context_length_exceeded": return .contextLimit(status)
        default:
            if status == 429 { return .busy(status) }
            if status == 504 { return .upstreamTimeout(status) }
            if status == 413 { return .contextLimit(status) }
            return (200...299).contains(status) ? .invalidResponse : .http(status)
        }
    }

    private static func emit(json: [String: Any], payloadKey: String, status: Int,
                             state: inout CompletionState,
                             to continuation: AsyncThrowingStream<BackendChunk, Error>.Continuation,
                             onEmit: @escaping @Sendable () -> Void = {}) throws {
        // Check errors before any content, including HTTP 200 error envelopes.
        if json["error"] != nil || json["code"] != nil { throw responseError(json: json, status: status) }
        guard let choices = json["choices"] as? [[String: Any]] else {
            // Some gateways send a separate metadata-only SSE event. It cannot
            // establish a choice/output/stop, so all completion guards still apply.
            let sources = WebSourceParser.sources(in: json)
            guard payloadKey == "delta", json["choices"] == nil, !sources.isEmpty
            else { throw AdapterError.invalidResponse }
            onEmit(); continuation.yield(.sources(sources))
            return
        }
        if choices.isEmpty {
            // OpenAI stream_options.include_usage sends a final choices:[] chunk.
            guard payloadKey == "delta", state.didReceiveChoice,
                  json["usage"] is [String: Any] else { throw AdapterError.invalidResponse }
            let sources = WebSourceParser.sources(in: json)
            if !sources.isEmpty { onEmit(); continuation.yield(.sources(sources)) }
            return
        }
        let primary = choices.filter { ($0["index"] as? Int ?? 0) == 0 }
        guard primary.count <= 1, payloadKey != "message" || primary.count == 1
        else { throw AdapterError.invalidResponse }
        for choice in primary {
            let payload: [String: Any]
            if let value = choice[payloadKey] as? [String: Any] {
                payload = value
            } else {
                guard payloadKey == "delta", choice[payloadKey] == nil else { throw AdapterError.invalidResponse }
                payload = [:] // Some compatible services omit delta on the stop chunk.
            }
            // A stop is terminal for this choice; usage-only chunks may follow,
            // but accepting new output after it would hide a malformed/truncated reply.
            if state.didStop { throw AdapterError.invalidResponse }
            state.didReceiveChoice = true
            if let value = (payload["reasoning_content"] as? String) ?? (payload["reasoning"] as? String),
               !value.isEmpty {
                if !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { state.didReceiveOutput = true }
                onEmit(); continuation.yield(.reasoning(value))
            }
            if let value = payload["content"] as? String, !value.isEmpty {
                if !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { state.didReceiveOutput = true }
                onEmit(); continuation.yield(.text(value))
            }
            // Yield the final delta/message first, even if that same choice is
            // truncated, filtered, or requests an unsupported tool.
            for key in ["content", "reasoning_content", "reasoning"] {
                if let value = payload[key], !(value is NSNull), !(value is String) {
                    throw AdapterError.invalidResponse
                }
            }
            if let role = payload["role"], role as? String != "assistant" { throw AdapterError.invalidResponse }
            if let calls = payload["tool_calls"], !(calls is NSNull),
               (calls as? [Any])?.isEmpty != true { throw AdapterError.unsupportedToolCall }
            if let call = payload["function_call"], !(call is NSNull) { throw AdapterError.unsupportedToolCall }
            // Emit only explicit, sanitized metadata before a terminal stop/error.
            // A source (even a nonempty one) is not answer/reasoning output and must
            // never make an otherwise empty response or premature [DONE] succeed.
            let sources = WebSourceParser.sources(in: json)
            if !sources.isEmpty { onEmit(); continuation.yield(.sources(sources)) }
            if let reason = choice["finish_reason"] as? String {
                // Only Chat Completions terminal values; no unverified vendor aliases.
                switch reason.lowercased() {
                case "stop": state.didStop = true
                case "length": throw AdapterError.incompleteOutput
                case "content_filter": throw AdapterError.filteredOutput
                case "tool_calls", "function_call": throw AdapterError.unsupportedToolCall
                default: throw AdapterError.invalidResponse
                }
            } else if let reason = choice["finish_reason"], !(reason is NSNull) {
                throw AdapterError.invalidResponse
            }
        }
    }
}

/// No redirect is allowed, even to the same host: redirects may silently change method or path.
private final class RejectRedirects: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

/// Byte-by-byte framing keeps a single SSE line/event bounded; UTF-8 may cross transport chunks.
private struct SSEParser {
    private var line = [UInt8]()
    private var dataLines = [String]()
    private var eventBytes = 0
    private var isError = false
    private var isFirstLine = true
    private var previousWasCR = false
    private let limit = 256 * 1_024

    mutating func accept(_ byte: UInt8) throws -> String? {
        // WHATWG SSE: UTF-8 BOM at stream start, and CRLF, LF or bare CR
        // line endings. Delay UTF-8 decoding until a full line is buffered.
        if previousWasCR {
            previousWasCR = false
            if byte == 0x0a { return nil }
        }
        if byte == 0x0d || byte == 0x0a {
            previousWasCR = byte == 0x0d
            return try consumeLine()
        }
        guard line.count < limit else { throw AdapterError.invalidResponse }
        line.append(byte)
        return nil
    }

    mutating func finish() throws -> String? {
        // Compatibility for gateways that close after a complete data JSON line
        // but omit the last blank separator. Completion still needs stop/[DONE].
        if !line.isEmpty, let event = try consumeLine() { return event }
        return try dispatch()
    }

    private mutating func consumeLine() throws -> String? {
        guard var text = String(bytes: line, encoding: .utf8) else { throw AdapterError.invalidResponse }
        line.removeAll(keepingCapacity: true)
        if isFirstLine {
            isFirstLine = false
            if text.hasPrefix("\u{feff}") { text.removeFirst() }
        }
        if text.isEmpty { return try dispatch() }
        if text.first == ":" { return nil }
        let pair = text.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        let field = pair[0]
        let rawValue = pair.count > 1 ? String(pair[1]) : ""
        let value = rawValue.first == " " ? String(rawValue.dropFirst()) : rawValue
        if field == "event" { isError = value == "error" }
        if field == "data" {
            eventBytes += value.utf8.count + 1
            guard eventBytes <= limit else { throw AdapterError.invalidResponse }
            dataLines.append(value)
        }
        return nil
    }

    private mutating func dispatch() throws -> String? {
        defer { dataLines.removeAll(keepingCapacity: true); eventBytes = 0; isError = false }
        if isError { throw AdapterError.serverFailure }
        return dataLines.isEmpty ? nil : dataLines.joined(separator: "\n")
    }
}

private enum AdapterError: LocalizedError, ChatFailureClassifying {
    case invalidURL, invalidModel, invalidKey, emptyConversation, invalidRequest
    case unsupportedAttachment, attachmentReadFailure, unsupportedWebSearch, unsupportedThinking
    case http(Int), serverFailure, networkFailure, networkTimeout, invalidResponse, interrupted
    case incompleteOutput, filteredOutput, unsupportedToolCall
    case busy(Int), upstreamTimeout(Int), unavailableModel(Int), quota(Int), contextLimit(Int)

    var failureReason: MessageFailureReason {
        switch self {
        case .incompleteOutput: .outputLimit
        case .filteredOutput: .filtered
        case .unsupportedToolCall: .unsupportedTool
        case .busy: .busy
        case .contextLimit: .contextLimit
        case .invalidKey: .providerAuthentication
        case .unavailableModel: .unavailable
        case .interrupted, .networkFailure: .interrupted
        case .networkTimeout, .upstreamTimeout: .timedOut
        case .invalidResponse: .invalidResponse
        case .http(let status):
            status == 401 || status == 403 ? .accessDenied : .requestFailed
        default: .requestFailed
        }
    }

    var errorDescription: String? {
        switch self {
        case .invalidURL: "模型地址必须是无账号、查询参数及片段的 HTTPS 基础地址。"
        case .invalidModel: "请填写有效的模型 ID，并选择 Chat Completions。"
        case .invalidKey: "请填写有效的 API Key。"
        case .emptyConversation: "请先输入消息。"
        case .invalidRequest: "请求内容过大或格式无效。"
        case .unsupportedAttachment: "附件不兼容：支持常见图片、UTF-8 文本或可提取文字的 PDF。扫描 PDF、Office 或加密文件暂不支持。"
        case .attachmentReadFailure: "附件读取失败；大小最终由设备内存与所选模型服务限制决定。"
        case .unsupportedWebSearch: "当前模型未配置网页搜索协议；请选用 OpenRouter、按服务商文档配置兼容协议，或关闭搜索。"
        case .unsupportedThinking: "自定义服务商未声明思考模式协议；请关闭深度思考。"
        case .http(let code): "模型服务返回 HTTP \(code)；请检查服务地址、模型和授权。"
        case .busy(let code): "模型服务繁忙或触发限流（HTTP \(code)），请稍后重试；本地对话已保留。"
        case .upstreamTimeout(let code): "模型服务响应超时（HTTP \(code)），请稍后重试；本地对话已保留。"
        case .unavailableModel(let code): "当前服务器模型暂不可用（HTTP \(code)），请刷新模型列表后重新选择；本地对话已保留。"
        case .quota(let code): "服务器 token 额度不足（HTTP \(code)），请检查账户额度。"
        case .contextLimit(let code): "完整对话超出模型服务的上下文限制（HTTP \(code)）；未截断或清空本地历史。"
        case .serverFailure: "模型服务报告错误，请检查服务配置。"
        case .networkFailure: "连接模型服务失败，请检查网络和服务配置。"
        case .networkTimeout: "连接模型服务超时，请稍后重试；本地对话已保留。"
        case .invalidResponse: "模型服务返回了无效的流式数据。"
        case .interrupted: "模型服务中断了流式输出，请重试。"
        case .incompleteOutput: "模型输出达到长度限制，结果可能不完整。"
        case .filteredOutput: "模型服务过滤了输出。"
        case .unsupportedToolCall: "模型请求了本应用未实现的工具调用。"
        }
    }
}
