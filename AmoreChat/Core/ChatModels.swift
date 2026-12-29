import Foundation

// This project intentionally has no Amore/OpenMinis runtime or copied models.
/// system 只用于聊天流里的本地系统小条（如像素小人互动提示）：
/// 只展示、不作为模型历史发送（后端编码时过滤），旧存档无此值不受影响。
enum ChatRole: String, Codable, Sendable { case user, assistant, system }
enum MessageStatus: String, Codable, Sendable { case complete, streaming, failed }

/// Stored locally and optional on old archives; never substitutes partial output for success.
enum MessageFailureReason: String, Codable, Sendable {
    case cancelled, outputLimit, filtered, busy, timedOut, contextLimit, authentication
    case unavailable, interrupted, invalidResponse, unsupportedTool, requestFailed, backgroundExpired
    case serverAuthentication, providerAuthentication, gatewayVerification, accessDenied

    var label: String {
        switch self {
        case .cancelled: "已停止"
        case .outputLimit: "已达输出上限"
        case .filtered: "回复被服务商中止"
        case .busy: "模型繁忙"
        case .timedOut: "响应超时"
        case .contextLimit: "超出模型上下文"
        case .authentication: "请求授权未通过，请检查账号或接口配置"
        case .serverAuthentication: "服务器登录需要续期，请在设置中重新连接账号"
        case .providerAuthentication: "自有 API 密钥未通过验证，请检查模型配置"
        case .gatewayVerification: "网络安全验证未通过，请在账号管理中完成验证"
        case .accessDenied: "访问被拒绝，请检查账户权限或接口配置"
        case .unavailable: "模型暂不可用"
        case .interrupted: "连接中断"
        case .invalidResponse: "返回格式异常"
        case .unsupportedTool: "当前不支持工具回复"
        case .requestFailed: "请求未成功"
        case .backgroundExpired: "后台时间已用尽，已保留部分回复"
        }
    }
}

protocol ChatFailureClassifying: Error {
    var failureReason: MessageFailureReason { get }
}

struct ChatAttachment: Codable, Identifiable, Sendable, Equatable {
    let id: UUID
    let name: String
    let localURL: URL
    let type: String
    let byteCount: Int?
    /// Optional for old archives. Import metadata is shareable locally, never model context.
    var localOnly: Bool? = nil
    /// Optional extracted text, including imported attachments.text. Raw media stays owned locally.
    var text: String? = nil

    init(id: UUID = UUID(), name: String, localURL: URL, type: String, byteCount: Int? = nil,
         localOnly: Bool? = nil, text: String? = nil) {
        self.id = id; self.name = name; self.localURL = localURL; self.type = type
        self.byteCount = byteCount; self.localOnly = localOnly; self.text = text
    }
}

/// Server-reported request metadata, not proof that a model followed the instructions.
/// Never sent as model history or uploaded as a chat record.
struct SkillInjectionReceipt: Codable, Identifiable, Sendable, Equatable {
    let id: Int
    let name: String
    let version: Int

    private var isValid: Bool {
        id > 0 && version > 0 && !name.isEmpty && name.unicodeScalars.count <= 64
            && name == name.trimmingCharacters(in: .whitespacesAndNewlines)
            && !name.unicodeScalars.contains {
                CharacterSet.controlCharacters.contains($0) || CharacterSet.illegalCharacters.contains($0)
                    || $0.properties.generalCategory == .format
            }
    }

    /// Fail the whole optional receipt closed, never turn malformed data into [].
    static func validated(_ receipts: [Self]) -> [Self]? {
        guard receipts.count <= 8, receipts.allSatisfy(\.isValid),
              Set(receipts.map(\.id)).count == receipts.count else { return nil }
        return receipts
    }

    static func parse(_ raw: Any?) -> [Self]? {
        guard let array = raw as? [Any], array.count <= 8,
              let data = try? JSONSerialization.data(withJSONObject: array),
              let receipts = try? JSONDecoder().decode([Self].self, from: data)
        else { return nil }
        return validated(receipts)
    }
}

/// One selectable answer/edit version. Kept inside ChatMessage so old archives
/// decode unchanged (the whole property is optional and absent there).
struct ChatMessageVersion: Codable, Sendable, Equatable {
    var content: String
    var reasoning: String?
    /// nil preserves legacy inference from this version's own reasoning.
    var thinkingRequested: Bool? = nil
    var reasoningDuration: TimeInterval? = nil
    var sources: [WebSource]? = nil
    var status: MessageStatus
    var failureReason: MessageFailureReason? = nil
    var createdAt: Date
}

struct ChatMessage: Codable, Identifiable, Sendable, Equatable {
    let id: UUID
    let role: ChatRole
    var content: String
    var reasoning: String?
    /// true if any segment of this reply explicitly opted into thinking.
    /// nil identifies legacy/imported messages; infer only from their own nonempty reasoning.
    var thinkingRequested: Bool? = nil
    var reasoningDuration: TimeInterval? = nil
    /// Explicit backend citations only; optional for archives predating source support.
    var sources: [WebSource]? = nil
    /// nil = no trustworthy receipt (including old archives); [] = evaluated, none attached.
    var injectedSkills: [SkillInjectionReceipt]? = nil
    var attachments: [ChatAttachment]
    let createdAt: Date
    var status: MessageStatus
    var failureReason: MessageFailureReason? = nil
    /// All versions of this message in chronological order, including the one
    /// currently shown. nil means a legacy single version.
    var versions: [ChatMessageVersion]? = nil
    var versionIndex: Int? = nil
    /// 语音条（用户录音或 AI TTS）；nil 为普通文字消息，旧存档不受影响。
    var voice: VoiceClip? = nil
    /// AI 回复形态在生成开始时定死：true=整条语音，false=整条文本，nil=旧存档。
    /// 生成中途改设置不影响本条，避免文本流到一半突然变语音（或反之）。
    var voiceReplyPlanned: Bool? = nil
    /// TTS 多次重试仍失败：保持语音形态不自动翻文本，界面给重新生成入口。
    var voiceSynthesisFailed: Bool? = nil

    init(id: UUID = UUID(), role: ChatRole, content: String,
         reasoning: String? = nil, thinkingRequested: Bool? = nil,
         attachments: [ChatAttachment] = [],
         createdAt: Date = .now, status: MessageStatus = .complete,
         voice: VoiceClip? = nil, voiceReplyPlanned: Bool? = nil) {
        self.id = id; self.role = role; self.content = content
        self.reasoning = reasoning; self.thinkingRequested = thinkingRequested
        self.attachments = attachments
        self.createdAt = createdAt; self.status = status
        self.voice = voice
        self.voiceReplyPlanned = voiceReplyPlanned
    }

    var versionCount: Int { max(versions?.count ?? 1, 1) }

    var currentVersionIndex: Int {
        guard let versions, !versions.isEmpty else { return 0 }
        return min(max(versionIndex ?? versions.count - 1, 0), versions.count - 1)
    }

    /// Snapshot the live fields into the selected version slot.
    mutating func syncCurrentVersion() {
        guard var versions, !versions.isEmpty else { return }
        let index = min(max(versionIndex ?? versions.count - 1, 0), versions.count - 1)
        versions[index] = ChatMessageVersion(content: content, reasoning: reasoning,
                                             thinkingRequested: thinkingRequested, reasoningDuration: reasoningDuration,
                                             sources: sources, status: status,
                                             failureReason: failureReason, createdAt: createdAt)
        self.versions = versions
        self.versionIndex = index
    }

    /// Append a snapshot of the current fields as a new selected version.
    mutating func pushCurrentVersion() {
        var versions = versions ?? [ChatMessageVersion(content: content, reasoning: reasoning,
                                                        thinkingRequested: thinkingRequested, reasoningDuration: reasoningDuration,
                                                        sources: sources, status: status,
                                                        failureReason: failureReason, createdAt: createdAt)]
        versions.append(ChatMessageVersion(content: content, reasoning: reasoning,
                                           thinkingRequested: thinkingRequested, reasoningDuration: reasoningDuration,
                                           sources: sources, status: status,
                                           failureReason: failureReason, createdAt: createdAt))
        self.versions = versions
        self.versionIndex = versions.count - 1
    }

    /// Switch the visible content to another version. Returns false for a bad index.
    @discardableResult
    mutating func selectVersion(_ index: Int) -> Bool {
        guard let versions, versions.indices.contains(index) else { return false }
        let version = versions[index]
        content = version.content
        reasoning = version.reasoning
        thinkingRequested = version.thinkingRequested
        reasoningDuration = version.reasoningDuration
        sources = version.sources
        status = version.status
        failureReason = version.failureReason
        versionIndex = index
        return true
    }
}

struct ChatSession: Codable, Identifiable, Sendable, Equatable {
    let id: UUID
    var title: String
    var createdAt: Date
    var updatedAt: Date
    var isPinned: Bool
    var draft: String
    var draftAttachments: [ChatAttachment]
    var messages: [ChatMessage]
    /// Optional, derived local cache; never substitutes for the original transcript.
    var contextCompaction: ContextCompactionState? = nil
    /// Includes failed/cancelled attempts, preventing retry/continuation from buying another summary.
    var summaryAttemptedUserID: UUID? = nil
    /// User-installed persona/worldbook text. Sent as a separate system context;
    /// never mixed into transcript messages or the public market upload.
    var marketPrompt: String? = nil
    /// 会话所属人设（记忆隔离）；旧存档 nil 不归任何人设，不跨人设注入。
    var personaID: UUID? = nil

    init(id: UUID = UUID(), title: String = "新对话", createdAt: Date = .now,
         updatedAt: Date = .now, isPinned: Bool = false, draft: String = "",
         draftAttachments: [ChatAttachment] = [], messages: [ChatMessage] = [],
         marketPrompt: String? = nil, personaID: UUID? = nil) {
        self.id = id; self.title = title; self.createdAt = createdAt
        self.updatedAt = updatedAt; self.isPinned = isPinned; self.draft = draft
        self.draftAttachments = draftAttachments; self.messages = messages
        self.marketPrompt = marketPrompt; self.personaID = personaID
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, createdAt, updatedAt, isPinned, draft, draftAttachments, messages, contextCompaction, marketPrompt, summaryAttemptedUserID, personaID
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(UUID.self, forKey: .id)
        title = try values.decode(String.self, forKey: .title)
        createdAt = try values.decode(Date.self, forKey: .createdAt)
        updatedAt = try values.decode(Date.self, forKey: .updatedAt)
        isPinned = try values.decode(Bool.self, forKey: .isPinned)
        draft = try values.decode(String.self, forKey: .draft)
        draftAttachments = try values.decode([ChatAttachment].self, forKey: .draftAttachments)
        messages = try values.decode([ChatMessage].self, forKey: .messages)
        // Corrupt/future derived data must never make the original archive unreadable.
        contextCompaction = try? values.decodeIfPresent(ContextCompactionState.self, forKey: .contextCompaction)
        summaryAttemptedUserID = try? values.decodeIfPresent(UUID.self, forKey: .summaryAttemptedUserID)
        marketPrompt = try? values.decodeIfPresent(String.self, forKey: .marketPrompt)
        personaID = try? values.decodeIfPresent(UUID.self, forKey: .personaID)
    }
}

struct ChatOptions: Sendable {
    let deepThinking: Bool
    let webSearch: Bool
    var marketPrompt: String? = nil
    var contextPrompt: String? = nil
    /// Summary generation only. Prior summaries remain untrusted user DATA.
    var summaryInstruction: String? = nil
    /// AI 改小手机/主题等一次性结构化请求：覆盖默认人设系统提示词，
    /// 但不像摘要那样强制要求 stop 结束标记（部分网关只发 [DONE]）。
    var systemInstructionOverride: String? = nil
    /// 输出上限（人设引擎开启时主聊天 2048、结构化生成 1024-2048）；nil 不下发。
    var maxTokens: Int? = nil
}

enum BackendChunk: Sendable {
    case text(String)
    case reasoning(String)
    case sources([WebSource])
    case skills([SkillInjectionReceipt])
}

/// Streams model text/reasoning from a selected user-provided service.
protocol ChatBackend: Sendable {
    var isConfigured: Bool { get }
    var supportsThinking: Bool { get }
    var supportsWebSearch: Bool { get }
    func stream(messages: [ChatMessage], options: ChatOptions) async throws -> AsyncThrowingStream<BackendChunk, Error>
}

extension ChatBackend {
    var supportsThinking: Bool { false }
    var supportsWebSearch: Bool { false }
}

struct BackendUnavailable: LocalizedError {
    var errorDescription: String? { "尚未配置 AI 模型。请在设置中添加服务商地址、模型 ID 和 API Key。" }
}

struct UnconfiguredBackend: ChatBackend {
    let isConfigured = false
    func stream(messages: [ChatMessage], options: ChatOptions) async throws -> AsyncThrowingStream<BackendChunk, Error> {
        throw BackendUnavailable()
    }
}
