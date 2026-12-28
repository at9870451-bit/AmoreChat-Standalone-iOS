import AVFoundation
import Foundation
import Observation

/// 音色 / 远程公告 / TTS / 图片生成 / 模型能力标注的客户端。
/// 后端 base 统一走 BackendConfig（现有 BackendAPI 配置），不硬编码新域名；
/// 接口未上线时一律降级（本地默认音色 / 静默无公告 / 中文提示），不崩溃。

// MARK: - 音色

struct VoiceOption: Identifiable, Equatable, Sendable {
    let id: String
    var name: String
    var provider: String?
    var previewUrl: String?
    var gender: String?
    var language: String?
    var model: String?

    var subtitle: String {
        [provider, gender, language].compactMap { $0?.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }.joined(separator: " · ")
    }

    /// 接口未上线时的本地默认音色（id 与常见 TTS 服务的 voice 名对齐）。
    static let localDefaults: [VoiceOption] = [
        .init(id: "alloy", name: "Alloy（默认）", provider: "本地默认", previewUrl: nil, gender: nil, language: "多语言", model: nil),
        .init(id: "nova", name: "Nova（女声）", provider: "本地默认", previewUrl: nil, gender: "女", language: "多语言", model: nil),
        .init(id: "shimmer", name: "Shimmer（女声）", provider: "本地默认", previewUrl: nil, gender: "女", language: "多语言", model: nil),
        .init(id: "echo", name: "Echo（男声）", provider: "本地默认", previewUrl: nil, gender: "男", language: "多语言", model: nil),
        .init(id: "onyx", name: "Onyx（男声）", provider: "本地默认", previewUrl: nil, gender: "男", language: "多语言", model: nil),
        .init(id: "fable", name: "Fable（中性）", provider: "本地默认", previewUrl: nil, gender: nil, language: "多语言", model: nil),
    ]
}

// MARK: - 远程公告

struct RemoteAnnouncement: Identifiable, Equatable, Sendable {
    let id: String
    var title: String
    var body: String
    var level: String?
    var startsAt: String?
    var endsAt: String?
    var url: String?

    func isActive(now: Date = .now) -> Bool {
        if let start = Self.parseDate(startsAt), now < start { return false }
        if let end = Self.parseDate(endsAt), now > end { return false }
        return !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    static func parseDate(_ raw: String?) -> Date? {
        guard let raw, !raw.isEmpty else { return nil }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = iso.date(from: raw) { return date }
        iso.formatOptions = [.withInternetDateTime]
        if let date = iso.date(from: raw) { return date }
        let plain = DateFormatter()
        plain.locale = Locale(identifier: "en_US_POSIX")
        plain.timeZone = TimeZone.current
        for format in ["yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd"] {
            plain.dateFormat = format
            if let date = plain.date(from: raw) { return date }
        }
        return nil
    }
}

enum AnnouncementReadStore {
    private static let key = "amore.announcements.readIDs.v1"
    static var readIDs: Set<String> {
        Set(UserDefaults.standard.stringArray(forKey: key) ?? [])
    }
    static func markRead(_ id: String) {
        // 按阅读顺序保存，超限时丢最旧的（Set 无序，会随机丢记录）。
        var ids = UserDefaults.standard.stringArray(forKey: key) ?? []
        ids.removeAll { $0 == id }
        ids.append(id)
        // 只保留最近 200 条，避免无限增长。
        UserDefaults.standard.set(Array(ids.suffix(200)), forKey: key)
    }
}

// MARK: - 主动输出频率

enum ProactiveFrequency: String, Codable, CaseIterable, Identifiable, Sendable {
    case never, occasional, often, always
    var id: String { rawValue }
    var title: String {
        switch self {
        case .never: "从不"
        case .occasional: "偶尔"
        case .often: "经常"
        case .always: "每条"
        }
    }
    /// count 为该人设已完成的回复序号（从 1 起），确定性触发便于预期。
    func shouldTrigger(replyCount count: Int) -> Bool {
        guard count > 0 else { return false }
        switch self {
        case .never: return false
        case .occasional: return count % 4 == 0
        case .often: return count % 2 == 0
        case .always: return true
        }
    }
}

// MARK: - 模型能力标注

enum ModelCapabilities {
    /// 优先接口字段（capabilities / supportsImage / supportsVoice / supportsSearch /
    /// supportsReasoning / supportsThinking），缺失的类别按模型名本地兜底识别。
    static func tags(modelName: String, label: String = "",
                     capabilities: [String]? = nil,
                     supportsImage: Bool? = nil, supportsVoice: Bool? = nil,
                     supportsSearch: Bool? = nil, supportsReasoning: Bool? = nil,
                     supportsThinking: Bool = false) -> [String] {
        let name = (modelName + " " + label).lowercased()
        var image = supportsImage, voice = supportsVoice
        var search = supportsSearch, reasoning = supportsReasoning
        if let capabilities, !capabilities.isEmpty {
            let set = Set(capabilities.map { $0.lowercased() })
            func has(_ words: [String]) -> Bool { set.contains { cap in words.contains { cap.contains($0) } } }
            // capabilities 已下发时以它为准，不再用名字猜测未列出的类别。
            image = image ?? has(["image", "vision", "multimodal", "picture", "draw"])
            voice = voice ?? has(["voice", "audio", "tts", "speech"])
            search = search ?? has(["search", "web", "browse"])
            reasoning = reasoning ?? has(["reason", "think"])
        }
        if image == nil { image = nameHasImage(name) }
        if voice == nil { voice = ["tts", "audio", "voice", "speech"].contains { name.contains($0) } }
        if search == nil { search = ["search", "perplexity", "sonar"].contains { name.contains($0) } }
        if reasoning == nil {
            reasoning = ["reason", "think", "qwq", "deepseek-r"].contains { name.contains($0) }
                || name.split(whereSeparator: { "-_/ .".contains($0) }).contains("r1")
        }
        var tags: [String] = []
        if image == true { tags.append("支持图片") }
        if voice == true { tags.append("支持音色") }
        if search == true { tags.append("支持搜索") }
        if reasoning == true || supportsThinking { tags.append("支持推理") }
        return tags
    }

    private static func nameHasImage(_ name: String) -> Bool {
        if ["gpt-image", "dall", "flux", "imagen", "midjourney", "stable-diffusion",
            "sdxl", "image", "vision", "multimodal"].contains(where: { name.contains($0) }) {
            return true
        }
        // sd 作为独立词段才算图片模型，避免子串误判。
        let parts = name.split(whereSeparator: { "-_/ .".contains($0) }).map(String.init)
        return parts.contains("sd") || parts.contains("sd3") || parts.contains("vl")
    }
}

// MARK: - 网络客户端

enum BackendExtrasError: LocalizedError {
    case unavailable(String)
    var errorDescription: String? {
        switch self { case .unavailable(let message): message }
    }
}

enum BackendExtrasClient {
    /// GET {后端}/api/v1/public/voices；失败/未上线返回本地默认 + 中文提示。
    static func fetchVoices(token: String?) async -> (voices: [VoiceOption], notice: String?) {
        do {
            let json = try await requestJSON(path: "/api/v1/public/voices", method: "GET",
                                             body: nil, token: token)
            let voices = parseVoices(json)
            if voices.isEmpty {
                return (VoiceOption.localDefaults, "服务器暂未提供音色列表，已使用本地默认音色。")
            }
            return (voices, nil)
        } catch {
            return (VoiceOption.localDefaults, "音色接口暂未上线或无法连接，已使用本地默认音色。")
        }
    }

    /// GET {后端}/api/v1/public/announcements；未上线静默降级为空。
    static func fetchAnnouncements() async -> [RemoteAnnouncement] {
        guard let json = try? await requestJSON(path: "/api/v1/public/announcements",
                                                method: "GET", body: nil, token: nil) else { return [] }
        return parseAnnouncements(json).filter { $0.isActive() }
    }

    /// POST {后端}/api/v1/tts {text, voice}，失败再试 OpenAI 兼容
    /// POST {后端}/api/v1/audio/speech {model, input, voice}。返回可播放音频数据。
    static func synthesizeSpeech(text: String, voice: VoiceOption?, token: String?) async throws -> Data {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { throw BackendExtrasError.unavailable("没有可朗读的文字。") }
        // 未选音色时传空串，由服务器使用后台第一个启用的音色。
        let voiceID = voice?.id ?? ""
        let attempts: [(String, [String: Any])] = [
            ("/api/v1/tts", ["text": clean, "voice": voiceID]),
            ("/v1/audio/speech", ["model": voice?.model ?? "tts-1", "input": clean, "voice": voiceID]),
        ]
        var lastError: Error?
        for (path, body) in attempts {
            do {
                let (data, mime) = try await requestRaw(path: path, method: "POST", body: body,
                                                        token: token, timeout: 60)
                if mime.hasPrefix("audio/") || mime == "application/octet-stream" {
                    guard !data.isEmpty else { continue }
                    return data
                }
                // JSON 包裹：{url/audioUrl} 或 {data/audio: base64}
                if let json = try? JSONSerialization.jsonObject(with: data),
                   let audio = try await audioData(fromJSON: json) {
                    return audio
                }
                lastError = BackendExtrasError.unavailable("语音接口返回了无法识别的内容。")
            } catch { lastError = error }
        }
        throw BackendExtrasError.unavailable(
            "语音合成暂不可用（接口未上线或当前模型不支持音色）：\(lastError?.localizedDescription ?? "请稍后重试")")
    }

    /// 主动图片：POST {后端}/api/v1/images/generations，失败再试 /api/v1/images。
    /// 返回图片 URL 字符串；接口未上线抛中文提示由调用方降级展示。
    static func generateImage(prompt: String, token: String?) async throws -> String {
        let clean = String(prompt.trimmingCharacters(in: .whitespacesAndNewlines).prefix(1000))
        guard !clean.isEmpty else { throw BackendExtrasError.unavailable("没有可生成图片的描述。") }
        for path in ["/api/v1/images/generations", "/api/v1/images"] {
            guard let json = try? await requestJSON(path: path, method: "POST",
                                                    body: ["prompt": clean], token: token,
                                                    timeout: 90) else { continue }
            if let url = imageURL(fromJSON: json) { return url }
            if let base64 = imageBase64(fromJSON: json),
               let data = Data(base64Encoded: base64), !data.isEmpty {
                // 临时目录会被系统清理，聊天记录里的图片需放在持久目录。
                let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let file = folder
                    .appendingPathComponent("amore-generated-\(UUID().uuidString).png")
                if (try? data.write(to: file)) != nil { return file.absoluteString }
            }
        }
        throw BackendExtrasError.unavailable("图片生成暂不可用（接口未上线或当前模型不支持图片），已保留文字回复。")
    }

    // MARK: 解析（容错多种包裹格式）

    static func parseVoices(_ json: Any) -> [VoiceOption] {
        items(from: json, keys: ["voices", "data", "items", "list"]).compactMap { item in
            guard let id = stringValue(item["id"]) ?? stringValue(item["voice"])
                    ?? stringValue(item["voiceId"]) ?? stringValue(item["name"]) else { return nil }
            return VoiceOption(
                id: id,
                name: unescaped(stringValue(item["name"]) ?? id),
                provider: stringValue(item["provider"]),
                previewUrl: stringValue(item["previewUrl"]) ?? stringValue(item["preview_url"])
                    ?? stringValue(item["preview"]),
                gender: stringValue(item["gender"]),
                language: stringValue(item["language"]) ?? stringValue(item["locale"]),
                model: stringValue(item["model"]))
        }
    }

    static func parseAnnouncements(_ json: Any) -> [RemoteAnnouncement] {
        items(from: json, keys: ["announcements", "data", "items", "list"]).compactMap { item in
            let title = stringValue(item["title"]) ?? ""
            let body = stringValue(item["body"]) ?? stringValue(item["content"])
                ?? stringValue(item["message"]) ?? ""
            guard !title.isEmpty || !body.isEmpty else { return nil }
            return RemoteAnnouncement(
                id: stringValue(item["id"]) ?? "\(title)|\(body)",
                title: unescaped(title), body: unescaped(body),
                level: stringValue(item["level"]) ?? stringValue(item["type"]),
                startsAt: stringValue(item["startsAt"]) ?? stringValue(item["starts_at"])
                    ?? stringValue(item["startAt"]),
                endsAt: stringValue(item["endsAt"]) ?? stringValue(item["ends_at"])
                    ?? stringValue(item["endAt"]),
                url: stringValue(item["url"]) ?? stringValue(item["link"]))
        }
    }

    /// [ {...} ] / {voices:[...]} / {data:{voices:[...]}} / {data:[...]} 等包裹。
    private static func items(from json: Any, keys: [String]) -> [[String: Any]] {
        if let array = json as? [[String: Any]] { return array }
        if let dict = json as? [String: Any] {
            for key in keys {
                if let array = dict[key] as? [[String: Any]] { return array }
                if let nested = dict[key] as? [String: Any] {
                    let found = items(from: nested, keys: keys)
                    if !found.isEmpty { return found }
                }
            }
        }
        return []
    }

    /// 服务器公开接口会转义 & < >，展示前还原。
    private static func unescaped(_ text: String) -> String {
        text.replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&amp;", with: "&")
    }

    private static func stringValue(_ value: Any?) -> String? {
        if let text = value as? String {
            let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return clean.isEmpty ? nil : clean
        }
        if let number = value as? NSNumber { return number.stringValue }
        return nil
    }

    private static func imageURL(fromJSON json: Any) -> String? {
        if let dict = json as? [String: Any] {
            for key in ["url", "imageUrl", "image_url", "image"] {
                if let url = stringValue(dict[key]), url.hasPrefix("http") { return url }
            }
            for key in ["data", "images", "result"] {
                if let nested = dict[key], let url = imageURL(fromJSON: nested) { return url }
            }
        }
        if let array = json as? [Any] {
            for value in array {
                if let url = stringValue(value), url.hasPrefix("http") { return url }
                if let url = imageURL(fromJSON: value) { return url }
            }
        }
        return nil
    }

    private static func imageBase64(fromJSON json: Any) -> String? {
        if let dict = json as? [String: Any] {
            for key in ["b64_json", "base64", "imageBase64"] {
                if let value = stringValue(dict[key]), value.count > 100 { return value }
            }
            for key in ["data", "images", "result"] {
                if let nested = dict[key], let value = imageBase64(fromJSON: nested) { return value }
            }
        }
        if let array = json as? [Any] {
            for value in array {
                if let found = imageBase64(fromJSON: value) { return found }
            }
        }
        return nil
    }

    private static func audioData(fromJSON json: Any) async throws -> Data? {
        guard let dict = json as? [String: Any] else { return nil }
        for key in ["audio", "data", "base64", "audioBase64"] {
            if let value = stringValue(dict[key]), value.count > 100,
               let data = Data(base64Encoded: value), !data.isEmpty { return data }
        }
        for key in ["url", "audioUrl", "audio_url"] {
            if let raw = stringValue(dict[key]),
               let url = BackendConfig.absoluteURL(raw), url.scheme == "https" {
                let (data, _) = try await download(url)
                return data.isEmpty ? nil : data
            }
        }
        if let nested = dict["data"] as? [String: Any] { return try await audioData(fromJSON: nested) }
        return nil
    }

    // MARK: 请求

    private static func requestJSON(path: String, method: String, body: [String: Any]?,
                                    token: String?, timeout: TimeInterval = 25) async throws -> Any {
        let (data, _) = try await requestRaw(path: path, method: method, body: body,
                                             token: token, timeout: timeout)
        guard let json = try? JSONSerialization.jsonObject(with: data) else {
            throw BackendExtrasError.unavailable("服务器返回了无法识别的内容。")
        }
        return json
    }

    private static func requestRaw(path: String, method: String, body: [String: Any]?,
                                   token: String?, timeout: TimeInterval = 25) async throws -> (Data, String) {
        await BackendConfig.prepareOrigin()
        let url = BackendConfig.apiURL(path)
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData,
                                 timeoutInterval: timeout)
        request.httpMethod = method
        request.httpShouldHandleCookies = false
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        if let token, !token.isEmpty {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        request = await BackendCDNVerification.shared.apply(to: request)
        return try await perform(request, expectedHost: url.host)
    }

    private static func download(_ url: URL) async throws -> (Data, String) {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60)
        request.httpShouldHandleCookies = false
        return try await perform(request, expectedHost: nil)
    }

    private static func perform(_ request: URLRequest, expectedHost: String?) async throws -> (Data, String) {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        let session = URLSession(configuration: config, delegate: ModelNoRedirect.shared, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let data: Data, response: URLResponse
        do {
            (data, response) = try await session.data(for: request, delegate: ModelNoRedirect.shared)
        } catch {
            throw BackendExtrasError.unavailable("无法连接服务器，请稍后重试。")
        }
        guard let http = response as? HTTPURLResponse else {
            throw BackendExtrasError.unavailable("服务器返回了无法识别的内容。")
        }
        if let expectedHost, http.url?.host?.lowercased() != expectedHost.lowercased() {
            throw BackendExtrasError.unavailable("服务器返回了无法识别的内容。")
        }
        guard (200..<300).contains(http.statusCode) else {
            throw BackendExtrasError.unavailable("接口暂未上线或不可用（HTTP \(http.statusCode)）。")
        }
        guard data.count <= 32 * 1024 * 1024 else {
            throw BackendExtrasError.unavailable("服务器响应过大，已停止处理。")
        }
        return (data, http.mimeType?.lowercased() ?? "")
    }
}

// MARK: - TTS 播放

@MainActor @Observable final class VoicePlayer {
    static let shared = VoicePlayer()
    private var player: AVAudioPlayer?
    private(set) var isPlaying = false

    func stop() {
        player?.stop()
        player = nil
        isPlaying = false
    }

    func play(data: Data) throws {
        stop()
        try AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio)
        try AVAudioSession.sharedInstance().setActive(true)
        let audio = try AVAudioPlayer(data: data)
        audio.prepareToPlay()
        guard audio.play() else {
            throw BackendExtrasError.unavailable("音频播放失败，请稍后重试。")
        }
        player = audio
        isPlaying = true
        let duration = audio.duration
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(max(0.1, duration)))
            if self?.player === audio { self?.isPlaying = false }
        }
    }

    /// 按人设音色合成并播放；失败抛中文提示，调用方可降级本地朗读。
    func speak(text: String, voice: VoiceOption?, token: String?) async throws {
        let data = try await BackendExtrasClient.synthesizeSpeech(text: text, voice: voice, token: token)
        try play(data: data)
    }

    func playPreview(url raw: String) async throws {
        guard let url = BackendConfig.absoluteURL(raw), url.scheme == "https" else {
            throw BackendExtrasError.unavailable("该音色没有可播放的试听。")
        }
        let (data, _) = try await BackendExtrasClient.downloadPreview(url)
        try play(data: data)
    }
}

extension BackendExtrasClient {
    fileprivate static func downloadPreview(_ url: URL) async throws -> (Data, String) {
        try await download(url)
    }
}
