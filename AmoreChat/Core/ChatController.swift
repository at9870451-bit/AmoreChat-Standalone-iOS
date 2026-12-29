import Foundation
import Observation
import CryptoKit

@MainActor @Observable final class ChatController {
    var sessions: [ChatSession] = []
    var currentID: UUID?
    var draft = "" {
        didSet {
            guard !restoringComposer else { return }
            localEditRevision &+= 1
            if currentID == nil, !draft.isEmpty {
                let session = ChatSession(draft: draft, personaID: ContextLibraryStore.shared.library.selectedPersonaID)
                sessions.insert(session, at: 0)
                currentID = session.id
                persist(debounceMilliseconds: 900)
                return
            }
            // The composer owns live input. Merge it at navigation/save boundaries,
            // not into the large sessions value for every keystroke.
            // 草稿落盘防抖拉长：全量归档编码+原子写不该在每次停顿 250ms 时抢 CPU/IO；
            // 切后台/发送/导航都有立即落盘兜底。
            persist(debounceMilliseconds: 900)
        }
    }
    var attachments: [ChatAttachment] = [] {
        didSet {
            guard !restoringComposer else { return }
            localEditRevision &+= 1
            if currentID == nil, !attachments.isEmpty {
                let session = ChatSession(draftAttachments: attachments, personaID: ContextLibraryStore.shared.library.selectedPersonaID)
                sessions.insert(session, at: 0)
                currentID = session.id
                persist(debounceMilliseconds: 900)
                return
            }
            persist(debounceMilliseconds: 900)
        }
    }
    // 深度思考/智能搜索已内置默认开启（输入栏不再有胶囊开关）：偏好默认 true，
    // 发送时再由 currentChatOptions 强制按模型能力开启；模型不支持时自动降级为关、不报错。
    private var thinkingPreference = true
    var thinkingEnabled: Bool { thinkingPreference && supportsThinking }
    private(set) var webSearchEnabled = true
    var isGenerating = false
    var isLoading = true
    var canRetry: Bool {
        guard backendReady, !isGenerating, let latest = storedMessages.last else { return false }
        return latest.status == .failed && latest.role == .assistant
    }
    /// 末条助手回复可重新生成（其前一条须是用户消息；戳一戳回复前是系统小条，不可重生成）。
    var canRegenerateLastTurn: Bool {
        storedMessages.last?.role == .assistant
            && storedMessages.dropLast().last?.role == .user
    }
    /// Busy/readiness only; row views already own a stable message and need no history search.
    var messageActionsAvailable: Bool { canStartMessageAction }
    private var canStartMessageAction: Bool {
        backendReady && !isGenerating && structuredInFlight == 0 && !isLoading && !isImporting && !isAttachingFile
    }
    private(set) var completedReplyText: String?
    /// 本条主聊天回复是否以独立行 [[锁手机]] 决定锁（标记已从正文剥离）。
    private(set) var completedReplyLockDecided = false
    /// 与 completedReplyText 同一条回复的形态快照（生成开始时定死）。
    private(set) var completedReplyVoicePlanned: Bool?
    /// 与 completedReplyText 同一条回复的 id，TTS 按 id 挂载/标记，换会话不串条。
    private(set) var completedReplyMessageID: UUID?
    private(set) var completedReplyPersona: PersonaProfile?
    private(set) var completedReplySessionID: UUID?
    private(set) var completedReplyIsAutonomous = false
    /// 结构化请求在途数：与主聊天互斥，防自主/查手机/假微信与主聊天并发双调双计费。
    private(set) var structuredInFlight = 0
    private var accountGeneration = 0
    /// AI 语音输出是否允许：全局开关（默认开）与当前人设「主动语音」都开才回语音条；
    /// 人设里关了主动语音，该人设只回文字（此前只看全局开关，人设关了仍输出语音）。
    /// 未选人设时只看全局开关。只在新回复创建时读一次作形态快照。
    static var voiceReplySettingEnabled: Bool {
        let global = UserDefaults.standard.object(forKey: "amore.voiceReply.enabled") as? Bool ?? true
        guard let persona = ContextLibraryStore.shared.library.selectedPersona else { return global }
        guard persona.proactiveVoiceEnabled else { return false }
        // 频率真生效：全局开+每条=每条；其余按人设频率计数触发（全局关也可按频率）。
        if global && persona.voiceFrequency == .always { return true }
        let key = "amore.proactive.count.\(persona.id.uuidString).voice"
        let next = UserDefaults.standard.integer(forKey: key) + 1
        UserDefaults.standard.set(next, forKey: key)
        return persona.voiceFrequency.shouldTrigger(replyCount: next)
    }
    private(set) var isImporting = false
    private(set) var isAttachingFile = false
    private(set) var uploadFileLimitBytes: Int64 = .max
    private(set) var uploadImageLimitBytes: Int64 = .max
    var errorText: String?
    private(set) var serverAccessToken: String?
    @ObservationIgnored private var serverChatAuthorization: ServerChatAuthorization?
    var backendReady: Bool { backend.isConfigured }
    var selectedModelName: String? { injectedBackend ? injectedModelName : catalog.active?.label }
    var supportsThinking: Bool { backendReady && backend.supportsThinking }
    var supportsWebSearch: Bool { backendReady && backend.supportsWebSearch }
    private(set) var modeConfigurationID = UUID()
    private(set) var sentTurnRevision = 0
    private(set) var transcriptRevision = 0
    /// Stable stored rows for the transcript; the one live assistant is observed separately.
    @ObservationIgnored private var currentSessionIndexCache: Int?
    /// 当前会话下标缓存（以 id 校验）：storedMessages 被头部/列表/抽屉在每次 body
    /// 求值时读取，不再每次线性扫 sessions。
    private var currentSessionIndex: Int? {
        guard let currentID else { return nil }
        if let cached = currentSessionIndexCache, sessions.indices.contains(cached),
           sessions[cached].id == currentID { return cached }
        let found = sessions.firstIndex(where: { $0.id == currentID })
        currentSessionIndexCache = found
        return found
    }
    var storedMessages: [ChatMessage] {
        guard let index = currentSessionIndex else { return [] }
        return sessions[index].messages
    }
    var currentSessionTitle: String? {
        guard let index = currentSessionIndex else { return nil }
        return sessions[index].title
    }
    var hasStoredMessages: Bool {
        guard let index = currentSessionIndex else { return false }
        return !sessions[index].messages.isEmpty
    }
    var activeStreamedReply: ChatMessage? {
        replyBuffer?.sessionID == currentID ? streamedReply : nil
    }
    var messages: [ChatMessage] {
        var values = storedMessages
        if replyBuffer?.sessionID == currentID, let streamedReply,
           let index = values.lastIndex(where: { $0.id == streamedReply.id }) {
            values[index] = streamedReply
        }
        return values
    }

    // Only the current assistant value is live during streaming. The session list
    // remains stable until a turn boundary; there is no second transcript cache.
    private var streamedReply: ChatMessage?
    @ObservationIgnored private var restoringComposer = false
    @ObservationIgnored private var localEditRevision = 0
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var didLoad = false
    @ObservationIgnored private var modeProfile: ModelProfile?
    @ObservationIgnored private var modeWasReady = false
    @ObservationIgnored private var modeCredentialDigest: Data?
    @ObservationIgnored private var backendRefreshPending = false

    private let archive: ChatArchive
    private let catalog: ModelCatalog
    private let injectedBackend: Bool
    private let injectedModelName: String?
    /// A transport seam lets switch tests use the real adapter without networking.
    private let modelSession: URLSession
    @ObservationIgnored private let contextDefaults: UserDefaults
    /// Observable phase for the composer, without scanning or changing messages.
    private(set) var isCompactingContext = false
    private(set) var contextSummaryStatus = "尚未生成摘要"
    @ObservationIgnored private var summaryTask: Task<Void, Never>?
    @ObservationIgnored private var summaryIdentity: UUID?
    @ObservationIgnored private var summarySessionID: UUID?
    @ObservationIgnored private var summarySourceRevision = 0
    /// Test seam only; production always constructs a separate transport instance.
    @ObservationIgnored private let injectedSummaryBackend: (any ChatBackend)?
    @ObservationIgnored private let backgroundActivity: ChatBackgroundActivity
    private var backend: any ChatBackend
    private var streamTask: Task<Void, Never>?
    @ObservationIgnored private var streamIdentity: UUID?
    @ObservationIgnored private var backgroundIdentity: UUID?
    private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var archiveWriteTask: Task<Void, Never>?
    @ObservationIgnored private var pendingArchiveSnapshot: ChatArchiveSnapshot?
    @ObservationIgnored private var replyBuffer: ReplyStreamBuffer?
    /// 像素小人戳一戳的回复 id：模型失败/空回复时换本地兜底文案，不报错横幅。
    @ObservationIgnored private var pixelPokeReplyIDs: Set<UUID> = []
    @ObservationIgnored private var availableServerModels: [BackendServerModel]?
    @ObservationIgnored private var pendingServerModels: [BackendServerModel]?
    @ObservationIgnored private var replyFlushTask: Task<Void, Never>?
    @ObservationIgnored private var streamCheckpointTask: Task<Void, Never>?
    private let replyPublicationInterval: TimeInterval = 1.0 / 20.0

    init(archive: ChatArchive = ChatArchive(), backend: (any ChatBackend)? = nil,
         catalog: ModelCatalog? = nil, injectedModelName: String? = nil,
         modelSession: URLSession = .shared, backgroundActivity: ChatBackgroundActivity? = nil,
         contextDefaults: UserDefaults = .standard, summaryBackend: (any ChatBackend)? = nil) {
        self.archive = archive
        self.contextDefaults = contextDefaults
        self.injectedSummaryBackend = summaryBackend
        self.backgroundActivity = backgroundActivity ?? ChatBackgroundActivity()
        self.modelSession = modelSession
        self.catalog = catalog ?? ModelCatalog.shared
        self.injectedBackend = backend != nil
        self.injectedModelName = injectedModelName
        self.backend = backend ?? UnconfiguredBackend()
        if backend == nil { refreshBackend() }
        Task { await load() }
    }

    func refreshBackend() {
        guard !injectedBackend else { return }
        guard !isGenerating else { backendRefreshPending = true; return }
        backendRefreshPending = false
        let profile = catalog.active
        var credentialDigest: Data?
        var routeMissing = false
        if let profile, profile.provider == .amoreServer {
            routeMissing = availableServerModels.map { models in
                !models.contains { String($0.id) == profile.modelID && profile.serverModelName == $0.model }
            } ?? false
            var serverProfile = profile
            serverProfile.baseURL = BackendConfig.apiURL("/api/v1/ai").absoluteString
            serverProfile.appendV1 = false
            if !routeMissing, let authorization = serverChatAuthorization {
                let session = modelSession
                let configuredProfile = serverProfile
                backend = AuthorizedServerChatBackend(authorization: authorization,
                    supportsThinking: configuredProfile.allowsThinking, supportsWebSearch: configuredProfile.allowsWebSearch,
                    makeBackend: { token in OpenAICompatibleBackend(profile: configuredProfile, apiKey: token, session: session) })
            } else if !routeMissing, let token = serverAccessToken, !token.isEmpty {
                // Compatibility seam for transport-isolated tests. Production binds
                // the live account above instead of retaining a static JWT here.
                backend = OpenAICompatibleBackend(profile: profile, apiKey: token, session: modelSession)
            } else {
                backend = UnconfiguredBackend()
            }
        } else if let profile, let key = catalog.apiKey(for: profile.id), !key.isEmpty {
            backend = OpenAICompatibleBackend(profile: profile, apiKey: key, session: modelSession)
            // An in-memory digest invalidates BYOK consent after a key edit without
            // publishing a key/token or persisting any additional credential data.
            credentialDigest = Data(SHA256.hash(data: Data(key.utf8)))
        } else {
            backend = UnconfiguredBackend()
        }
        let changed = !sameModeConfiguration(modeProfile, profile)
            || credentialDigest != modeCredentialDigest
            || (modeWasReady && !backendReady)
        if changed {
            cancelContextSummary()
            modeConfigurationID = UUID()
            // 智能搜索内置默认开：切模型不清零，不支持的模型发送时自动降级。
        }
        modeProfile = profile
        modeCredentialDigest = credentialDigest
        modeWasReady = backendReady
        errorText = routeMissing ? "当前服务器模型已变更，请在模型列表重新选择；本地会话和草稿已保留。" : nil
    }

    private func sameModeConfiguration(_ lhs: ModelProfile?, _ rhs: ModelProfile?) -> Bool {
        guard let lhs, let rhs else { return lhs == nil && rhs == nil }
        let leftEndpoint = try? ModelEndpoint.root(lhs.baseURL, appendV1: lhs.appendV1)
        let rightEndpoint = try? ModelEndpoint.root(rhs.baseURL, appendV1: rhs.appendV1)
        let sameModel = lhs.provider == .amoreServer
            ? lhs.serverModelName == rhs.serverModelName && lhs.id == rhs.id
            : lhs.id == rhs.id && lhs.modelID == rhs.modelID
        return sameModel && lhs.provider == rhs.provider && leftEndpoint == rightEndpoint
            && lhs.format == rhs.format && lhs.thinkingProtocol == rhs.thinkingProtocol
            && lhs.allowsWebSearch == rhs.allowsWebSearch
    }

    @discardableResult
    func setThinking(_ enabled: Bool) -> Bool {
        guard !isLoading, !isImporting, !enabled || supportsThinking else { return false }
        thinkingPreference = enabled
        return true
    }

    @discardableResult
    func setWebSearch(_ enabled: Bool) -> Bool {
        guard !isLoading, !isImporting, !enabled || supportsWebSearch else { return false }
        webSearchEnabled = enabled
        return true
    }

    /// 发送选项唯一落点：深度思考 + 智能搜索强制开启，只受模型能力门控。
    /// 模型不支持思考/搜索时对应项自动为 false（原有降级路径），不报错、不拦截发送。
    /// send/继续/重试/重新生成/重新执行/编辑重发全部走这里。
    private func currentChatOptions(query: String? = nil) -> ChatOptions {
        ChatOptions(deepThinking: supportsThinking,
                    webSearch: supportsWebSearch,
                    marketPrompt: currentMarketPrompt,
                    contextPrompt: currentContextPrompt(query: query),
                    maxTokens: PersonaEngine.isEnabled ? 2048 : nil)
    }

    func selectModel(_ id: UUID) {
        guard !isGenerating else { errorText = "请先停止生成，再切换模型。"; return }
        catalog.select(id)
        refreshBackend()
    }

    /// Changing the transport never creates/opens a chat or rewrites its draft.
    func activateServerModel(_ model: BackendServerModel) {
        guard !isGenerating else { errorText = "请先停止生成，再切换模型。"; return }
        catalog.activateServerModel(model)
        refreshBackend()
    }

    /// Call only after a successful authenticated list refresh, not a transient
    /// loading/error/unauthenticated empty list. Never switches or clears a chat.
    func updateServerModels(_ models: [BackendServerModel]) {
        guard !injectedBackend else { return }
        guard !isGenerating else { pendingServerModels = models; return }
        availableServerModels = models
        catalog.reconcileServerModels(models)
        if catalog.active?.provider == .amoreServer { refreshBackend() }
    }

    func setServerChatAuthorization(_ authorization: ServerChatAuthorization?) {
        let previous = serverChatAuthorization?.identity
        let next = authorization?.identity
        guard previous != next else { return }
        cancelContextSummary()
        accountGeneration &+= 1
        summarySourceRevision &+= 1
        serverChatAuthorization = authorization
        serverAccessToken = nil
        // Revocation/account replacement cancels this generation; an ordinary
        // same-account access-token rotation keeps the stable identity untouched.
        if isGenerating, previous != nil || next != nil {
            interruptResponse(reason: .cancelled,
                message: "账户已变化，已停止旧请求；本机聊天和附件仍保留。")
        }
        guard !injectedBackend else { return }
        if catalog.active?.provider == .amoreServer { refreshBackend() }
    }

    func setServerAccessToken(_ token: String?) {
        guard serverAccessToken != token else { return }
        cancelContextSummary()
        accountGeneration &+= 1
        summarySourceRevision &+= 1
        // A logout/account/token transition must invalidate both summary and answer
        // immediately, even if the old backend ignores cooperative cancellation.
        let interruption = isGenerating ? "账户凭据已变化，已停止生成；完整本机历史和附件已保留。已发出的模型请求可能计费。" : nil
        if let interruption { interruptResponse(reason: .cancelled, message: interruption) }
        serverAccessToken = token
        guard !injectedBackend else { return }
        if catalog.active?.provider == .amoreServer { refreshBackend() }
        if let interruption { errorText = interruption }
    }

    func load() async {
        if let loadTask { await loadTask.value; return }
        guard !didLoad else { return }
        let revision = localEditRevision
        let task = Task { await self.restoreArchive(startingAt: revision) }
        loadTask = task
        await task.value
        loadTask = nil
    }

    private func restoreArchive(startingAt revision: Int) async {
        var needsSave = false
        defer {
            didLoad = true; isLoading = false
            if needsSave { persist() }
        }
        do {
            let restoration = try await archive.loadForDisplay()
            var stored = restoration.sessions
            // 上次退出时 TTS 还没生成好的语音回复：任务已死，标记失败给重新生成入口，
            // 不让它永久卡在输入中点点。
            for i in stored.indices {
                for j in stored[i].messages.indices
                where stored[i].messages[j].role == .assistant
                    && stored[i].messages[j].status == .complete
                    && stored[i].messages[j].voiceReplyPlanned == true
                    && stored[i].messages[j].voice == nil
                    && stored[i].messages[j].voiceSynthesisFailed != true
                    && !stored[i].messages[j].content.isEmpty {
                    stored[i].messages[j].voiceSynthesisFailed = true
                    needsSave = true
                }
            }
            let recoveredInterruptedReply = restoration.recoveredInterruptedReply
            // A user may type/create a chat before disk IO returns. Keep those live
            // IDs/drafts and merge older history instead of discarding either side.
            if localEditRevision == revision, sessions.isEmpty, currentID == nil {
                sessions = stored
                currentID = sessions.first?.id
                restoreComposer(from: sessions.first)
            } else {
                needsSave = !sessions.isEmpty
                let liveIDs = Set(sessions.map(\.id))
                sessions.append(contentsOf: stored.filter { !liveIDs.contains($0.id) })
                sessions.sort(by: order)
            }
            transcriptRevision &+= 1
            needsSave = needsSave || recoveredInterruptedReply || localEditRevision != revision
        } catch {
            errorText = "读取本地会话失败：\(error.localizedDescription)"
        }
    }

    private func restoreComposer(from session: ChatSession?) {
        restoringComposer = true
        draft = session?.draft ?? ""
        attachments = session?.draftAttachments ?? []
        restoringComposer = false
    }

    private func syncComposer() {
        guard let id = currentID, let index = sessions.firstIndex(where: { $0.id == id }) else { return }
        if sessions[index].draft != draft { sessions[index].draft = draft }
        if sessions[index].draftAttachments != attachments { sessions[index].draftAttachments = attachments }
    }

    private func snapshot() -> [ChatSession] {
        var values = sessions
        if let currentID, let index = values.firstIndex(where: { $0.id == currentID }) {
            values[index].draft = draft
            values[index].draftAttachments = attachments
        }
        if let buffer = replyBuffer, let streamedReply,
           let i = values.firstIndex(where: { $0.id == buffer.sessionID }),
           let j = values[i].messages.lastIndex(where: { $0.id == streamedReply.id }) {
            values[i].messages[j] = streamedReply
        }
        return values
    }

    private func order(_ lhs: ChatSession, _ rhs: ChatSession) -> Bool {
        if lhs.isPinned != rhs.isPinned { return lhs.isPinned }
        return lhs.updatedAt > rhs.updatedAt
    }

    func newChat(marketPrompt: String? = nil, title: String = "新对话") {
        guard !isGenerating && !isImporting else { errorText = "请先停止生成或等待导入完成。"; return }
        cancelContextSummary()
        syncComposer()
        localEditRevision &+= 1
        let session = ChatSession(title: title, marketPrompt: marketPrompt, personaID: ContextLibraryStore.shared.library.selectedPersonaID)
        sessions.insert(session, at: 0)
        currentID = session.id
        restoreComposer(from: session)
        transcriptRevision &+= 1
        errorText = nil
        persist()
    }

    /// 会话自主聊天：把 AI 主动发的一条追加到当前会话（无会话则新建）。
    @discardableResult
    func appendAutonomousChatMessage(_ text: String, persona: PersonaProfile? = nil) -> Bool {
        let clean = AppLockMarker.strip(text.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !clean.isEmpty, !isGenerating else { return false }
        let owner = persona ?? ContextLibraryStore.shared.library.selectedPersona
        // 落到该人设自己的会话，不串进当前其他人设会话。
        var targetID = currentID
        if let owner, let cur = currentSessionIndex,
           let ownerID = sessions[cur].personaID, ownerID != owner.id {
            targetID = sessions.first(where: { $0.personaID == owner.id })?.id
        }
        if targetID == nil || sessions.firstIndex(where: { $0.id == targetID }) == nil {
            let session = ChatSession(title: "新对话", personaID: owner?.id)
            sessions.insert(session, at: 0)
            if currentID == nil { currentID = session.id }
            targetID = session.id
        }
        guard let targetID, let index = sessions.firstIndex(where: { $0.id == targetID }) else { return false }
        if sessions[index].personaID == nil { sessions[index].personaID = owner?.id }
        let planned = Self.voiceReplySettingEnabled
        let message = ChatMessage(role: .assistant, content: clean, voiceReplyPlanned: planned)
        sessions[index].messages.append(message)
        sessions[index].updatedAt = .now
        transcriptRevision &+= 1
        persist()
        // 自主/查手机回复也走语音+通知（App 侧按 autonomous 标记只处理这两项）。
        completedReplyPersona = owner
        completedReplySessionID = sessions[index].id
        completedReplyMessageID = message.id
        completedReplyVoicePlanned = planned
        completedReplyLockDecided = false
        completedReplyIsAutonomous = true
        completedReplyText = clean
        return true
    }

    /// 聊天流系统小条（如 TA 删除了某条对话），只展示不发模型。
    func appendSystemNotice(_ text: String) {
        guard let index = currentSessionIndex else { return }
        sessions[index].messages.append(ChatMessage(role: .system, content: text))
        sessions[index].updatedAt = .now
        transcriptRevision &+= 1
        persist()
    }

    /// Installs public-market persona/worldbook text into the current or a chosen local session.
    /// The text is sent as a separate system context and is never inserted into visible messages.
    @discardableResult
    func injectMarketContext(_ text: String, title: String, into sessionID: UUID? = nil) -> Bool {
        guard !isGenerating && !isImporting else {
            errorText = "请先停止生成或等待导入完成。"; return false
        }
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, clean.utf8.count <= 2_000_000 else {
            errorText = "人设或世界书内容为空或超过 2 MB，无法注入。"; return false
        }
        let id = sessionID ?? currentID
        guard let id, let index = sessions.firstIndex(where: { $0.id == id }) else {
            errorText = "请先选择要注入的会话。"; return false
        }
        syncComposer()
        localEditRevision &+= 1
        var session = sessions[index]
        let safeTitle = String(title.prefix(80)).replacingOccurrences(of: "\n", with: " ")
        let block = "【\(safeTitle)】\n\(clean)"
        if let previous = session.marketPrompt?.trimmingCharacters(in: .whitespacesAndNewlines), !previous.isEmpty {
            // 不静默截断：超限明确报错，旧注入保持不变。
            guard previous.count + block.count + 2 <= 2_000_000 else {
                errorText = "已注入内容与新内容合计超过 200 万字，未注入新内容；请先移除旧注入。"
                return false
            }
            session.marketPrompt = previous + "\n\n" + block
        } else {
            session.marketPrompt = block
        }
        session.updatedAt = .now
        sessions[index] = session
        if currentID == id { transcriptRevision &+= 1 }
        persist()
        return true
    }

    private var currentMarketPrompt: String? {
        guard let id = currentID else { return nil }
        return sessions.first(where: { $0.id == id })?.marketPrompt
    }

    /// First line of the installed market text, used only for a removable status chip.
    var currentMarketTitle: String? {
        guard let block = currentMarketPrompt, !block.isEmpty,
              let first = block.split(separator: "\n", maxSplits: 1).first else { return nil }
        let raw = String(first).trimmingCharacters(in: CharacterSet(charactersIn: "【】"))
        return raw.isEmpty ? "已注入人设或世界书" : raw
    }

    func clearMarketContext() {
        guard !isGenerating, !isImporting, let id = currentID,
              let index = sessions.firstIndex(where: { $0.id == id }) else { return }
        syncComposer(); localEditRevision &+= 1
        sessions[index].marketPrompt = nil; sessions[index].updatedAt = .now
        transcriptRevision &+= 1; persist()
    }

    func open(_ id: UUID) {
        guard !isGenerating && !isImporting else { errorText = "请先停止生成或等待导入完成。"; return }
        guard sessions.contains(where: { $0.id == id }) else { return }
        cancelContextSummary()
        syncComposer()
        localEditRevision &+= 1
        currentID = id
        restoreComposer(from: sessions.first(where: { $0.id == id }))
        transcriptRevision &+= 1
        errorText = nil
    }

    func rename(_ id: UUID, _ name: String) {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !isImporting, !clean.isEmpty, let i = sessions.firstIndex(where: { $0.id == id }) else { return }
        sessions[i].title = String(clean.prefix(80)); sessions[i].updatedAt = .now
        sessions.sort(by: order); persist()
    }

    func pin(_ id: UUID) {
        guard !isImporting, let i = sessions.firstIndex(where: { $0.id == id }) else { return }
        sessions[i].isPinned.toggle(); sessions.sort(by: order); persist()
    }

    func delete(_ id: UUID) {
        guard !isImporting, !isGenerating, let i = sessions.firstIndex(where: { $0.id == id }) else { return }
        if summarySessionID == id { cancelContextSummary() }
        syncComposer()
        localEditRevision &+= 1
        let removed = sessions.remove(at: i)
        if currentID == id {
            currentID = sessions.first?.id
            restoreComposer(from: sessions.first)
            transcriptRevision &+= 1
        }
        persist()
        removeUnreferencedMedia(removed.messages.flatMap(\.attachments) + removed.draftAttachments)
    }

    func exportSessions() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("AmoreChat-会话-\(UUID().uuidString).json")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(snapshot()).write(to: url, options: .atomic)
        return url
    }

    func importDeepSeek(_ result: DeepSeekImportResult) async throws -> (added: Int, duplicates: Int) {
        guard !isGenerating && !isLoading && !isImporting else {
            throw DeepSeekImportError.invalidData("请先停止生成或等待本地数据操作完成")
        }
        isImporting = true
        defer { isImporting = false }
        saveTask?.cancel()
        if let pending = saveTask { await pending.value }
        saveTask = nil
        // Join any already-enqueued checkpoint/final write before the atomic import.
        if let pending = archiveWriteTask { await pending.value }
        syncComposer()
        // Only confirmation reaches here. Copy preview-owned attachments into
        // the archive and atomically save before publishing; rollback new files
        // on error without touching existing chats or their attachment files.
        let merged = try await archive.commitDeepSeek(result, into: sessions)
        sessions = merged.sessions.sorted(by: order)
        if currentID == nil, let first = sessions.first {
            currentID = first.id
            restoreComposer(from: first)
        }
        transcriptRevision &+= 1
        return (merged.added, merged.duplicates)
    }

    func deleteAllSessions() {
        guard !isImporting && !isGenerating else { errorText = "请先停止生成或等待导入完成。"; return }
        invalidateContextSummary(clearCache: false)
        syncComposer()
        localEditRevision &+= 1
        let previous = sessions
        currentID = nil
        sessions = []
        restoreComposer(from: nil)
        transcriptRevision &+= 1
        errorText = nil
        persist()
        removeUnreferencedMedia(previous.flatMap { $0.messages.flatMap(\.attachments) + $0.draftAttachments })
    }



    func attach(_ url: URL) async {
        guard !isLoading, !isGenerating, !isImporting, !isAttachingFile else { return }
        let sessionAtSelection = currentID
        isAttachingFile = true
        defer { isAttachingFile = false }
        do {
            let file = try await archive.importFile(url, maxBytes: .max)
            if !Task.isCancelled && currentID == sessionAtSelection && !isImporting && !isGenerating {
                attachments.append(file)
                errorText = nil
            } else {
                removeUnreferencedMedia([file])
                if !Task.isCancelled { errorText = "会话已切换，请重新选择文件。" }
            }
        } catch is CancellationError {
            return
        } catch {
            errorText = "附件导入失败：\(error.localizedDescription)"
        }
    }

    func attachImage(_ data: Data) async {
        guard !isLoading, !isGenerating, !isImporting, !isAttachingFile else { return }
        let sessionAtSelection = currentID
        isAttachingFile = true
        defer { isAttachingFile = false }
        do {
            let file = try await archive.importImage(data)
            if !Task.isCancelled && currentID == sessionAtSelection && !isImporting && !isGenerating {
                attachments.append(file)
                errorText = nil
            } else {
                removeUnreferencedMedia([file])
                if !Task.isCancelled { errorText = "会话已切换，请重新选择图片。" }
            }
        } catch { errorText = "图片导入失败：\(error.localizedDescription)" }
    }

    func removeAttachment(_ id: UUID) {
        guard let index = attachments.firstIndex(where: { $0.id == id }) else { return }
        let attachment = attachments.remove(at: index)
        // The active composer's session copy may still contain this attachment.
        // Synchronize before checking all live file-URL references.
        syncComposer()
        removeUnreferencedMedia([attachment])
    }

    /// Branches share archive-owned files, not ownership by attachment UUID.
    /// Recheck live state when cleanup starts, without a retained controller task
    /// or global reference-count cache; ChatArchive enforces its own media root.
    private func removeUnreferencedMedia(_ candidates: [ChatAttachment]) {
        syncComposer()
        let liveURLs = Set((sessions.flatMap { $0.messages.flatMap(\.attachments) + $0.draftAttachments }
                            + attachments).map { $0.localURL.standardizedFileURL })
        var checked = Set<URL>()
        for attachment in candidates {
            let url = attachment.localURL.standardizedFileURL
            guard url.isFileURL, checked.insert(url).inserted, !liveURLs.contains(url) else { continue }
            // Archive.removeMedia checks the exact archive-owned root.
            Task { [weak self, archive] in
                guard let self else { return }
                let referenced = self.snapshot().contains { session in
                    (session.messages.flatMap(\.attachments) + session.draftAttachments)
                        .contains { $0.localURL.standardizedFileURL == url }
                }
                guard !referenced, !self.attachments.contains(where: { $0.localURL.standardizedFileURL == url }) else { return }
                await archive.removeMedia(attachment)
            }
        }
    }

    private func currentContextPrompt(query: String? = nil) -> String? {
        // 世界书关键词扫描当前输入 + 最近几轮对话：触发词在上一轮出现时本轮仍生效，
        // 不会因为只看最后一句而丢条目。人设/常驻条目与 query 无关，每轮必注入。
        let recent = sessions.first(where: { $0.id == currentID })?
            .messages.suffix(6).map(\.content).joined(separator: "\n") ?? ""
        let q = [query ?? "", recent].filter { !$0.isEmpty }.joined(separator: "\n")
        return ContextLibraryStore.shared.library.injectionText(
            query: q, sessions: sessions, currentSessionID: currentID,
            includeAppLock: true)
    }

    /// 主动图片生成成功后把图片作为一条助手消息落进当前会话（Markdown 图片渲染）。
    func appendProactiveImage(url: String, sessionID: UUID? = nil) {
        guard let id = sessionID ?? currentID, let index = sessions.firstIndex(where: { $0.id == id }) else { return }
        let message = ChatMessage(role: .assistant, content: "![主动图片](\(url))", voiceReplyPlanned: false)
        sessions[index].messages.append(message)
        sessions[index].updatedAt = .now
        if currentID == id { transcriptRevision &+= 1 }
        persist()
    }

    /// 像素小人连点三下：聊天流先插系统小条，再走现有发送链
    /// （startResponse + 当前模型/人设上下文）发一条隐藏触发消息，
    /// 触发消息不落聊天记录；未配置模型或请求失败时本地兜底文案直接作助手回复。
    /// 草稿与附件不动。生成中/导入中直接忽略（连点冷却在挂件侧）。
    func sendPixelPoke() {
        guard !isImporting, !isLoading, !isGenerating, structuredInFlight == 0, !isAttachingFile else { errorText = "当前模型正忙（自主/小手机生成中），请稍后再发。"; return }
        // 累计戳次：越戳越熟，文案/触发词都带上。
        let total = UserDefaults.standard.integer(forKey: "pixelPokeTotal") + 1
        UserDefaults.standard.set(total, forKey: "pixelPokeTotal")
        lastPokeTotal = total
        let notice = ChatMessage(role: .system, content: PixelPokeLines.notice())
        let avoid = sessions.first(where: { $0.id == currentID })?.messages
            .filter { $0.role == .assistant && $0.content.count <= 24 }
            .map(\.content) ?? []
        let trigger = PixelPokeLines.trigger(personaText: currentMarketPrompt,
                                             total: total, avoid: avoid)
        // 先算选项：上下文扫描不带刚插入的系统小条。限长防长篇。
        let options = ChatOptions(deepThinking: false, webSearch: false,
                                  marketPrompt: currentMarketPrompt,
                                  contextPrompt: currentContextPrompt(query: trigger),
                                  maxTokens: 80)
        if currentID == nil {
            let session = ChatSession(personaID: ContextLibraryStore.shared.library.selectedPersonaID)
            sessions.insert(session, at: 0)
            currentID = session.id
        }
        guard let id = currentID, let index = sessions.firstIndex(where: { $0.id == id }) else { return }
        var session = sessions[index]
        if backendReady {
            let reply = ChatMessage(role: .assistant, content: "",
                                    thinkingRequested: false, status: .streaming,
                                    voiceReplyPlanned: Self.voiceReplySettingEnabled)
            let history = session.messages.filter { $0.role != .system }
                + [ChatMessage(role: .user, content: trigger)]
            session.messages.append(contentsOf: [notice, reply])
            session.updatedAt = .now
            sessions[index] = session
            sessions.sort(by: order)
            errorText = nil
            transcriptRevision &+= 1
            sentTurnRevision &+= 1
            persist()
            pixelPokeReplyIDs.insert(reply.id)
            startResponse(in: id, reply: reply, options: options,
                          requestHistory: history, allowAutomaticSummary: false)
        } else {
            session.messages.append(contentsOf: [
                notice,
                ChatMessage(role: .assistant, content: pixelPokeFallbackText(), voiceReplyPlanned: false),
            ])
            session.updatedAt = .now
            sessions[index] = session
            sessions.sort(by: order)
            transcriptRevision &+= 1
            sentTurnRevision &+= 1
            persist()
        }
    }

    /// 最近一次戳的累计次数（兜底文案用）。
    var lastPokeTotal = 1

    func pixelPokeFallbackText() -> String {
        PixelPokeLines.fallback(personaText: currentMarketPrompt, total: lastPokeTotal)
    }

    func send() {
        guard !isImporting, !isLoading, !isGenerating, structuredInFlight == 0, !isAttachingFile else { errorText = "当前模型正忙（自主/小手机生成中），请稍后再发。"; return }
        guard backendReady else { errorText = BackendUnavailable().localizedDescription; return }
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty || !attachments.isEmpty else { return }
        let options = currentChatOptions(query: text)
        if currentID == nil {
            let session = ChatSession(personaID: ContextLibraryStore.shared.library.selectedPersonaID)
            sessions.insert(session, at: 0)
            currentID = session.id
        }
        guard let id = currentID, let index = sessions.firstIndex(where: { $0.id == id }) else { return }
        let message = ChatMessage(role: .user, content: text, attachments: attachments)
        let reply = ChatMessage(role: .assistant, content: "",
                                thinkingRequested: options.deepThinking, status: .streaming,
                                voiceReplyPlanned: Self.voiceReplySettingEnabled)
        var session = sessions[index]
        session.messages.append(contentsOf: [message, reply])
        session.draft = ""; session.draftAttachments = []
        session.updatedAt = .now
        if session.title == "新对话", !text.isEmpty { session.title = String(text.prefix(24)) }
        sessions[index] = session
        sessions.sort(by: order)
        restoreComposer(from: nil)
        localEditRevision &+= 1
        errorText = nil
        transcriptRevision &+= 1
        sentTurnRevision &+= 1
        persist()
        startResponse(in: id, reply: reply, options: options, allowAutomaticSummary: true)
    }

    /// 发送语音条：先转文字作消息内容（AI 按文字回复），语音条本体随消息展示；
    /// 转文字失败仍发语音条，内容用占位说明，气泡下方可再点转文字重试。
    func sendVoice(clip: VoiceClip, transcript: String?) {
        guard !isImporting, !isLoading, !isGenerating, structuredInFlight == 0, !isAttachingFile else { errorText = "当前模型正忙（自主/小手机生成中），请稍后再发。"; return }
        guard backendReady else { errorText = BackendUnavailable().localizedDescription; return }
        var clip = clip
        let text = transcript?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !text.isEmpty { clip.transcript = text }
        let content = text.isEmpty ? "（发来一条语音，转文字失败，请结合语境回应）" : text
        let options = currentChatOptions(query: content)
        if currentID == nil {
            let session = ChatSession(personaID: ContextLibraryStore.shared.library.selectedPersonaID)
            sessions.insert(session, at: 0)
            currentID = session.id
        }
        guard let id = currentID, let index = sessions.firstIndex(where: { $0.id == id }) else { return }
        let message = ChatMessage(role: .user, content: content, voice: clip)
        let reply = ChatMessage(role: .assistant, content: "",
                                thinkingRequested: options.deepThinking, status: .streaming,
                                voiceReplyPlanned: Self.voiceReplySettingEnabled)
        var session = sessions[index]
        session.messages.append(contentsOf: [message, reply])
        session.updatedAt = .now
        if session.title == "新对话" { session.title = "语音消息" }
        sessions[index] = session
        sessions.sort(by: order)
        errorText = nil
        transcriptRevision &+= 1
        sentTurnRevision &+= 1
        persist()
        startResponse(in: id, reply: reply, options: options, allowAutomaticSummary: true)
    }

    /// AI 回语音条：TTS 音频落文件后挂到最新一条助手消息上展示。
    @discardableResult
    func attachVoiceToLatestReply(clip: VoiceClip) -> UUID? {
        guard let id = currentID, let index = sessions.firstIndex(where: { $0.id == id }),
              let msgIndex = sessions[index].messages.lastIndex(where: { $0.role == .assistant }),
              sessions[index].messages[msgIndex].voiceReplyPlanned == true
        else { return nil }
        sessions[index].messages[msgIndex].voice = clip
        sessions[index].messages[msgIndex].voiceSynthesisFailed = nil
        transcriptRevision &+= 1
        persist()
        return sessions[index].messages[msgIndex].id
    }

    /// TTS 合成失败：本条改回文本形态展示原文，不留空白语音占位。
    func markLatestReplyAsText() {
        guard let id = currentID, let index = sessions.firstIndex(where: { $0.id == id }),
              let msgIndex = sessions[index].messages.lastIndex(where: { $0.role == .assistant }),
              sessions[index].messages[msgIndex].voice == nil
        else { return }
        sessions[index].messages[msgIndex].voiceReplyPlanned = false
        transcriptRevision &+= 1
        persist()
    }

    func markVoiceAsText(messageID: UUID) {
        for i in sessions.indices {
            guard let j = sessions[i].messages.firstIndex(where: { $0.id == messageID }),
                  sessions[i].messages[j].voice == nil else { continue }
            sessions[i].messages[j].voiceReplyPlanned = false
            transcriptRevision &+= 1; persist(); return
        }
    }

    /// 按消息 id 挂语音条（TTS 期间用户换会话/发新消息也不串条、不丢失）。
    @discardableResult
    func attachVoice(clip: VoiceClip, messageID: UUID) -> UUID? {
        for i in sessions.indices {
            guard let j = sessions[i].messages.firstIndex(where: { $0.id == messageID }),
                  sessions[i].messages[j].voiceReplyPlanned == true else { continue }
            sessions[i].messages[j].voice = clip
            sessions[i].messages[j].voiceSynthesisFailed = nil
            transcriptRevision &+= 1
            persist()
            return messageID
        }
        return nil
    }

    /// 按消息 id 标记语音合成失败，界面给重新生成入口。
    func markVoiceFailed(messageID: UUID) {
        for i in sessions.indices {
            guard let j = sessions[i].messages.firstIndex(where: { $0.id == messageID }),
                  sessions[i].messages[j].voice == nil,
                  sessions[i].messages[j].voiceReplyPlanned == true else { continue }
            sessions[i].messages[j].voiceSynthesisFailed = true
            transcriptRevision &+= 1
            persist()
            return
        }
    }

    /// 点「重新生成」只重合成这一条语音：清失败标记回到等待点点，防重复点击。
    func beginVoiceRetry(messageID: UUID) -> Bool {
        for i in sessions.indices {
            guard let j = sessions[i].messages.firstIndex(where: { $0.id == messageID }),
                  sessions[i].messages[j].voice == nil,
                  sessions[i].messages[j].voiceReplyPlanned == true,
                  sessions[i].messages[j].voiceSynthesisFailed == true else { continue }
            sessions[i].messages[j].voiceSynthesisFailed = nil
            transcriptRevision &+= 1
            persist()
            return true
        }
        return false
    }

    /// TTS 重试仍失败：不翻成文本（语音就是语音），只标记失败等用户重新生成。
    func markLatestReplyVoiceFailed() {
        guard let id = currentID, let index = sessions.firstIndex(where: { $0.id == id }),
              let msgIndex = sessions[index].messages.lastIndex(where: { $0.role == .assistant }),
              sessions[index].messages[msgIndex].voice == nil,
              sessions[index].messages[msgIndex].voiceReplyPlanned == true
        else { return }
        sessions[index].messages[msgIndex].voiceSynthesisFailed = true
        transcriptRevision &+= 1
        persist()
    }

    /// 转文字结果写回消息，仅长按转文字后显示。
    func setVoiceTranscript(messageID: UUID, transcript: String) {
        for i in sessions.indices {
            if let j = sessions[i].messages.firstIndex(where: { $0.id == messageID }) {
                sessions[i].messages[j].voice?.transcript = transcript
                transcriptRevision &+= 1
                persist()
                return
            }
        }
    }

    /// One-off request from a mini-app's `PolarisRoom.chat` bridge. It never
    /// touches sessions, drafts, transcript or the visible conversation's state.
    func miniAppReply(history: [ChatMessage]) async throws -> String {
        guard backendReady else { throw BackendUnavailable() }
        guard !history.isEmpty else { return "" }
        try await acquireModelGate()
        defer { structuredInFlight -= 1 }
        let requestBackend = backend
        let options = ChatOptions(deepThinking: false, webSearch: false)
        let stream = try await requestBackend.stream(messages: history, options: options)
        var answer = ""
        for try await chunk in stream {
            try Task.checkCancellation()
            if case .text(let delta) = chunk { answer += delta }
        }
        return AppLockMarker.strip(answer)
    }

    /// 模型互斥门：主聊天/结构化请求同时只跑一个，其余排队等（上限约 3 分钟），
    /// 防自主与主聊天并发双调双计费；账号切换使在途结构化请求作废。
    private func acquireModelGate() async throws {
        for _ in 0..<900 {
            try Task.checkCancellation()
            if !isGenerating && structuredInFlight == 0 {
                structuredInFlight += 1
                return
            }
            try await Task.sleep(for: .milliseconds(200))
        }
        throw NSError(domain: "AmoreChat.ModelGate", code: 2, userInfo: [
            NSLocalizedDescriptionKey: "当前模型正忙，请稍后再试。"])
    }

    /// AI 改小手机 / AI 改主题的一次性结构化请求：走现有当前模型通道
    /// （与聊天同一 backend/鉴权/模型选择），内置系统提示词经 systemInstructionOverride
    /// 覆盖默认人设提示词，要求模型只输出 JSON。不碰会话/草稿/转录。
    func structuredReply(systemPrompt: String, userPrompt: String,
                         maxTokens: Int = 1536) async throws -> String {
        guard backendReady else { throw BackendUnavailable() }
        try await acquireModelGate()
        defer { structuredInFlight -= 1 }
        let generation = accountGeneration
        let requestBackend = backend
        let options = ChatOptions(deepThinking: false, webSearch: false,
                                  systemInstructionOverride: systemPrompt,
                                  maxTokens: maxTokens)
        let history = [ChatMessage(role: .user, content: userPrompt)]
        let stream = try await requestBackend.stream(messages: history, options: options)
        var answer = ""
        for try await chunk in stream {
            try Task.checkCancellation()
            guard generation == accountGeneration else { throw CancellationError() }
            if case .text(let delta) = chunk { answer += delta }
        }
        guard generation == accountGeneration else { throw CancellationError() }
        return AppLockMarker.strip(answer)
    }

    func canContinueResponse(_ replyID: UUID) -> Bool {
        guard canStartMessageAction, let reply = storedMessages.last,
              reply.id == replyID, reply.role == .assistant, reply.status == .failed else { return false }
        return storedMessages.dropLast().contains { $0.role == .user }
    }

    func continueResponse(_ replyID: UUID) {
        guard canContinueResponse(replyID), let id = currentID,
              let index = sessions.firstIndex(where: { $0.id == id }) else { return }
        let options = currentChatOptions()
        var reply = sessions[index].messages[sessions[index].messages.count - 1]
        var history = Array(sessions[index].messages.dropLast())
        if !reply.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            history.append(reply)
            // Request-only instruction: never becomes a local user turn or draft.
            history.append(ChatMessage(role: .user, content: "请接着上一条未完成的回复继续，只补充后续内容，不要重复已输出的部分。"))
        }
        reply.status = .streaming
        if reply.voice == nil {
            // 续写按当前人设语音设置重定形态，旧文本回复也能转语音条。
            reply.voiceReplyPlanned = Self.voiceReplySettingEnabled
        }
        reply.failureReason = nil
        reply.injectedSkills = nil // A continuation is a new request; old receipts cannot vouch for it.
        // The merged reply records whether any segment explicitly opted into thinking.
        // Turning it off for this request must retain earlier reasoning and consent.
        if options.deepThinking { reply.thinkingRequested = true }
        reply.syncCurrentVersion()
        sessions[index].messages[sessions[index].messages.count - 1] = reply
        sessions[index].updatedAt = .now
        localEditRevision &+= 1
        errorText = nil
        transcriptRevision &+= 1
        sentTurnRevision &+= 1
        persist()
        startResponse(in: id, reply: reply, options: options, requestHistory: history)
    }

    func canReexecuteMessage(_ messageID: UUID) -> Bool {
        guard canStartMessageAction,
              let message = storedMessages.first(where: { $0.id == messageID }),
              message.role == .user else { return false }
        return !message.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !message.attachments.isEmpty
    }

    func reexecuteMessage(_ messageID: UUID) {
        guard canReexecuteMessage(messageID), let id = currentID,
              let index = sessions.firstIndex(where: { $0.id == id }),
              let offset = sessions[index].messages.firstIndex(where: { $0.id == messageID }) else { return }
        syncComposer()
        cancelContextSummary()
        let source = sessions[index]
        let history = source.messages[...offset].map { original in
            var copy = ChatMessage(role: original.role, content: original.content,
                                   reasoning: original.reasoning, thinkingRequested: original.thinkingRequested,
                                   attachments: original.attachments, createdAt: original.createdAt, status: original.status)
            copy.reasoningDuration = original.reasoningDuration
            copy.sources = original.sources
            copy.injectedSkills = original.injectedSkills
            copy.failureReason = original.failureReason
            return copy
        }
        let options = currentChatOptions()
        let reply = ChatMessage(role: .assistant, content: "",
                                thinkingRequested: options.deepThinking, status: .streaming,
                                voiceReplyPlanned: Self.voiceReplySettingEnabled)
        let suffix = " · 重新执行"
        let branchTitle = String(source.title.prefix(80 - suffix.count)) + suffix
        let branch = ChatSession(title: branchTitle, messages: history + [reply], marketPrompt: source.marketPrompt, personaID: source.personaID)
        sessions.insert(branch, at: 0)
        sessions.sort(by: order)
        currentID = branch.id
        restoreComposer(from: branch)
        localEditRevision &+= 1
        errorText = nil
        transcriptRevision &+= 1
        sentTurnRevision &+= 1
        persist()
        startResponse(in: branch.id, reply: reply, options: options, requestHistory: history)
    }

    func retry() {
        guard canStartMessageAction, let id = currentID,
              let index = sessions.firstIndex(where: { $0.id == id }) else { return }
        guard sessions[index].messages.last?.role == .assistant,
              sessions[index].messages.last?.status == .failed,
              sessions[index].messages.dropLast().last?.role == .user else { return }
        restartResponse(in: id, at: index)
    }

    func regenerate() {
        guard canStartMessageAction, let id = currentID,
              let index = sessions.firstIndex(where: { $0.id == id }) else { return }
        guard sessions[index].messages.last?.role == .assistant,
              sessions[index].messages.dropLast().last?.role == .user else { return }
        restartResponse(in: id, at: index)
    }

    /// Browse earlier answers of the same assistant turn without losing any of them.
    func selectMessageVersion(_ messageID: UUID, index: Int) {
        guard !isGenerating, let id = currentID,
              let sessionIndex = sessions.firstIndex(where: { $0.id == id }),
              let messageIndex = sessions[sessionIndex].messages.firstIndex(where: { $0.id == messageID })
        else { return }
        var message = sessions[sessionIndex].messages[messageIndex]
        guard message.status != .streaming, message.selectVersion(index) else { return }
        invalidateContextSummary()
        sessions[sessionIndex].messages[messageIndex] = message
        sessions[sessionIndex].updatedAt = .now
        localEditRevision &+= 1
        transcriptRevision &+= 1
        sentTurnRevision &+= 1
        persist()
    }

    /// Edit the user's turn and immediately request a new answer. The previous
    /// assistant reply is kept as a selectable version instead of being lost.
    func editAndRegenerate(_ messageID: UUID, content: String) {
        guard canStartMessageAction, let id = currentID,
              let sessionIndex = sessions.firstIndex(where: { $0.id == id }),
              let offset = sessions[sessionIndex].messages.firstIndex(where: { $0.id == messageID }),
              sessions[sessionIndex].messages[offset].role == .user else { return }
        let text = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.count <= 300_000 else { return }
        syncComposer()
        let original = sessions[sessionIndex]
        let branchSuffix = " · 编辑前"
        var priorBranch = ChatSession(id: UUID(),
            title: String(original.title.prefix(80 - branchSuffix.count)) + branchSuffix,
            createdAt: original.createdAt, updatedAt: .now, isPinned: false,
            draft: original.draft, draftAttachments: original.draftAttachments,
            messages: original.messages, marketPrompt: original.marketPrompt, personaID: original.personaID)
        priorBranch.contextCompaction = original.contextCompaction
        invalidateContextSummary()

        let options = currentChatOptions(query: text)
        var oldReply: ChatMessage?
        if offset + 1 < sessions[sessionIndex].messages.count,
           sessions[sessionIndex].messages[offset + 1].role == .assistant {
            oldReply = sessions[sessionIndex].messages[offset + 1]
            oldReply?.syncCurrentVersion()
        }
        var user = sessions[sessionIndex].messages[offset]
        user.content = text
        sessions[sessionIndex].messages[offset] = user
        let removed = Array(sessions[sessionIndex].messages[(offset + 1)...])
        sessions[sessionIndex].messages.removeSubrange((offset + 1)...)
        var reply = ChatMessage(id: oldReply?.id ?? UUID(), role: .assistant, content: "",
                                thinkingRequested: options.deepThinking,
                                createdAt: oldReply?.createdAt ?? .now, status: .streaming,
                                voiceReplyPlanned: Self.voiceReplySettingEnabled)
        if let oldReply {
            let previous = oldReply.versions ?? [ChatMessageVersion(
                content: oldReply.content, reasoning: oldReply.reasoning,
                thinkingRequested: oldReply.thinkingRequested,
                reasoningDuration: oldReply.reasoningDuration, sources: oldReply.sources,
                status: oldReply.status, failureReason: oldReply.failureReason,
                createdAt: oldReply.createdAt)]
            reply.versions = previous + [ChatMessageVersion(
                content: "", reasoning: nil, thinkingRequested: options.deepThinking,
                status: .streaming, createdAt: .now)]
            reply.versionIndex = reply.versions!.count - 1
        }
        sessions[sessionIndex].messages.append(reply)
        sessions[sessionIndex].updatedAt = .now
        priorBranch.updatedAt = .now
        sessions.insert(priorBranch, at: 0)
        sessions.sort(by: order)
        errorText = nil
        transcriptRevision &+= 1
        sentTurnRevision &+= 1
        persist()
        removeUnreferencedMedia(removed.flatMap(\.attachments))
        startResponse(in: id, reply: reply, options: options)
    }

    private func restartResponse(in id: UUID, at index: Int) {
        let options = currentChatOptions()
        var old = sessions[index].messages[sessions[index].messages.count - 1]
        old.syncCurrentVersion()
        let previous = old.versions ?? [ChatMessageVersion(
            content: old.content, reasoning: old.reasoning, thinkingRequested: old.thinkingRequested,
            reasoningDuration: old.reasoningDuration, sources: old.sources,
            status: old.status, failureReason: old.failureReason,
            createdAt: old.createdAt)]
        var reply = ChatMessage(id: old.id, role: .assistant, content: "",
                                thinkingRequested: options.deepThinking,
                                createdAt: old.createdAt, status: .streaming,
                                voiceReplyPlanned: Self.voiceReplySettingEnabled)
        reply.versions = previous + [ChatMessageVersion(
            content: "", reasoning: nil, thinkingRequested: options.deepThinking,
            status: .streaming, createdAt: old.createdAt)]
        reply.versionIndex = reply.versions!.count - 1
        sessions[index].messages[sessions[index].messages.count - 1] = reply
        sessions[index].updatedAt = .now
        errorText = nil
        transcriptRevision &+= 1
        sentTurnRevision &+= 1
        persist()
        startResponse(in: id, reply: reply, options: options)
    }

    /// Delete a suffix, not one arbitrary message from model-facing history.
    func deleteFromMessage(_ messageID: UUID) {
        guard !isImporting, !isGenerating, let id = currentID,
              let index = sessions.firstIndex(where: { $0.id == id }),
              let offset = sessions[index].messages.firstIndex(where: { $0.id == messageID })
        else { return }
        invalidateContextSummary()
        let removed = Array(sessions[index].messages[offset...])
        sessions[index].messages.removeSubrange(offset...)
        sessions[index].updatedAt = .now
        transcriptRevision &+= 1
        persist()
        removeUnreferencedMedia(removed.flatMap(\.attachments))
    }

    /// Editing a user turn truncates the stale suffix; the caller may resend.
    func editUserMessage(_ messageID: UUID, content: String) {
        guard !isImporting, !isGenerating, let id = currentID,
              let index = sessions.firstIndex(where: { $0.id == id }),
              let offset = sessions[index].messages.firstIndex(where: { $0.id == messageID }),
              sessions[index].messages[offset].role == .user else { return }
        let text = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.count <= 300_000 else { return }
        invalidateContextSummary()
        let removed = Array(sessions[index].messages[(offset + 1)...])
        sessions[index].messages[offset].content = text
        sessions[index].messages.removeSubrange((offset + 1)...)
        sessions[index].updatedAt = .now
        errorText = "消息已修改，后续回复已移除；可重新发送。"
        transcriptRevision &+= 1
        sentTurnRevision &+= 1
        persist()
        removeUnreferencedMedia(removed.flatMap(\.attachments))
    }

    func stop() {
        cancelContextSummary()
        interruptResponse(reason: .cancelled, message: "已停止生成；原文和附件已保留，已发出的请求可能计费。")
    }

    private func responseIsCurrent(_ identity: UUID, sessionID: UUID, replyID: UUID) -> Bool {
        streamIdentity == identity && currentID == sessionID
            && replyBuffer?.sessionID == sessionID && replyBuffer?.replyID == replyID
            && sessions.first(where: { $0.id == sessionID })?.messages.last?.id == replyID
    }

    private func startResponse(in id: UUID, reply: ChatMessage, options: ChatOptions,
                               requestHistory: [ChatMessage]? = nil, allowAutomaticSummary: Bool = false) {
        // A new generation invalidates any older summary, including noncooperative transports.
        cancelContextSummary()
        isGenerating = true
        completedReplyText = nil
        completedReplyLockDecided = false
        completedReplyMessageID = nil
        completedReplyVoicePlanned = nil
        completedReplyPersona = ContextLibraryStore.shared.library.selectedPersona
        completedReplySessionID = id
        completedReplyIsAutonomous = false
        if let i = sessions.firstIndex(where: { $0.id == id }), sessions[i].personaID == nil {
            sessions[i].personaID = completedReplyPersona?.id
        }
        streamedReply = reply
        replyBuffer = ReplyStreamBuffer(sessionID: id, replyID: reply.id,
                                        initialAnswer: reply.content, initialSources: reply.sources ?? [],
                                        initialReasoningDuration: reply.reasoningDuration)
        let identity = UUID()
        streamIdentity = identity
        backgroundActivity.end()
        backgroundIdentity = identity
        backgroundActivity.begin { [weak self] in self?.expireBackgroundResponse(identity: identity) }
        // A synthetic provider can expire while begin() returns its identifier.
        guard streamIdentity == identity, replyBuffer?.replyID == reply.id else { return }
        startStreamCheckpoints(for: reply.id, identity: identity)
        let requestBackend = backend
        streamTask = Task {
            // Publish the atomic user+placeholder transaction before any history
            // copying, attachment decoding, request encoding or transport work.
            await Task.yield()
            var status: MessageStatus = .complete
            var failure: MessageFailureReason?
            do {
                try Task.checkCancellation()
                guard responseIsCurrent(identity, sessionID: id, replyID: reply.id) else { return }
                let stored = sessions.first(where: { $0.id == id })?.messages ?? []
                let historyPreparation = Task.detached(priority: .userInitiated) {
                    try Task.checkCancellation()
                    let value = requestHistory ?? Array(stored.dropLast())
                    try Task.checkCancellation()
                    return value
                }
                let history = try await withTaskCancellationHandler {
                    try await historyPreparation.value
                } onCancel: { historyPreparation.cancel() }
                guard responseIsCurrent(identity, sessionID: id, replyID: reply.id) else { return }
                let prepared = try await prepareRequestHistory(history, allowAutomaticSummary: allowAutomaticSummary,
                                                               sessionID: id, replyID: reply.id, identity: identity)
                try Task.checkCancellation()
                guard responseIsCurrent(identity, sessionID: id, replyID: reply.id) else { return }
                let chunks = try await requestBackend.stream(messages: prepared, options: options)
                for try await chunk in chunks {
                    try Task.checkCancellation()
                    guard responseIsCurrent(identity, sessionID: id, replyID: reply.id) else { throw CancellationError() }
                    receive(chunk)
                    // No artificial delay/backpressure; let UI and timer tasks run even
                    // when AsyncThrowingStream already has a large backlog of chunks.
                    await Task.yield()
                }
                try Task.checkCancellation()
            } catch is CancellationError {
                guard responseIsCurrent(identity, sessionID: id, replyID: reply.id) else { return }
                status = .failed
                failure = .cancelled
                errorText = "已停止生成；完整本机历史和附件已保留。"
            } catch {
                guard responseIsCurrent(identity, sessionID: id, replyID: reply.id) else { return }
                status = .failed
                failure = (error as? ChatFailureClassifying)?.failureReason ?? .requestFailed
                errorText = "请求失败：\(error.localizedDescription)"
            }
            // A finite background lease may already have finalized this partial
            // turn. Its delayed network cancellation must not touch a newer turn.
            guard responseIsCurrent(identity, sessionID: id, replyID: reply.id) else { return }
            // Summary owns its own lifecycle and may outlive this main response.
            // All exit paths publish pending real content and close the monotonic timer.
            replyBuffer?.finishTiming(now: ProcessInfo.processInfo.systemUptime)
            flushPendingReply()
            // 戳一戳回复失败/空回复：换本地兜底文案并按完成落盘，不留失败横幅；
            // 用户主动停止（cancelled）不兜底，保留原停止状态。
            let pokeFallback = pixelPokeReplyIDs.remove(reply.id) != nil
                && failure != .cancelled
                && (replyBuffer?.answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
            if pokeFallback { errorText = nil }
            let pokeFallbackText = pokeFallback ? pixelPokeFallbackText() : ""
            mutateReply(reply.id, in: id) {
                if pokeFallback {
                    $0.content = pokeFallbackText
                    $0.status = .complete
                    $0.failureReason = nil
                    $0.injectedSkills = nil
                } else {
                    $0.status = status
                    $0.failureReason = failure
                    if status != .complete { $0.injectedSkills = nil }
                }
            }
            if status == .complete, let answer = replyBuffer?.answer,
               !answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                completedReplyVoicePlanned = reply.voiceReplyPlanned
                completedReplyMessageID = reply.id
                completedReplyLockDecided = AppLockMarker.decided(answer)
                completedReplyText = AppLockMarker.strip(answer)
            }
            replyFlushTask?.cancel(); replyFlushTask = nil
            streamCheckpointTask?.cancel(); streamCheckpointTask = nil
            if let i = sessions.firstIndex(where: { $0.id == id }),
               let j = sessions[i].messages.lastIndex(where: { $0.id == reply.id }),
               var streamedReply {
                streamedReply.syncCurrentVersion()
                sessions[i].messages[j] = streamedReply
            }
            streamedReply = nil
            replyBuffer = nil
            streamIdentity = nil
            isGenerating = false; streamTask = nil
            if let models = pendingServerModels {
                pendingServerModels = nil
                updateServerModels(models)
            }
            if backendRefreshPending { refreshBackend() }
            persistImmediately()
            if let pending = archiveWriteTask { await pending.value }
            if backgroundIdentity == identity {
                backgroundIdentity = nil
                backgroundActivity.end()
            }
        }
    }

    var summarySettingsModels: [ModelProfile] { catalog.profiles }
    var summarySettingsModelID: UUID { catalog.activeID ?? OperitSummaryConfig.injectedModelID }
    var currentContextSummary: ContextCompactionState? {
        sessions.first(where: { $0.id == currentID })?.contextCompaction
    }
    func summaryConfiguration(for modelID: UUID) -> OperitSummaryConfig {
        OperitSummaryConfig.load(modelID: modelID, defaults: contextDefaults)
    }
    func updateSummaryConfiguration(_ value: OperitSummaryConfig, for modelID: UUID) {
        value.save(modelID: modelID, defaults: contextDefaults)
        if modelID == summarySettingsModelID { cancelContextSummary() }
    }
    /// Cancels ONLY this summary's child task/stream, never streamTask or a URLSession.
    func cancelContextSummary() {
        guard summaryTask != nil || summaryIdentity != nil else { return }
        summaryIdentity = nil
        summarySessionID = nil
        let pending = summaryTask
        summaryTask = nil
        isCompactingContext = false
        pending?.cancel()
        contextSummaryStatus = "摘要已取消；原文和附件保留，已发出的请求可能计费"
    }
    private func invalidateContextSummary(clearCache: Bool = true) {
        summarySourceRevision &+= 1
        cancelContextSummary()
        if clearCache, let index = sessions.firstIndex(where: { $0.id == currentID }) {
            sessions[index].contextCompaction = nil
            sessions[index].summaryAttemptedUserID = nil
        }
    }
    func clearContextSummary() {
        invalidateContextSummary()
        contextSummaryStatus = "已清除摘要，后续请求使用原文；已发出的主请求保持原快照"
        persistImmediately()
    }
    @discardableResult func editContextSummary(_ text: String) -> Bool {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard ContextCompactor.validSummary(clean), let index = sessions.firstIndex(where: { $0.id == currentID }),
              var state = sessions[index].contextCompaction,
              ContextCompactor.sourceStillMatches(state, in: sessions[index].messages) else { return false }
        cancelContextSummary()
        state.summary = clean
        sessions[index].contextCompaction = state
        contextSummaryStatus = "已编辑摘要，下轮请求使用；历史摘要始终作为不受信任的参考"
        persistImmediately()
        return true
    }
    /// Explicit manual action may bypass disabled/threshold/dedup; it still needs completed source.
    func compactContextNow() {
        guard !isLoading, !isImporting, !isCompactingContext,
              let session = sessions.first(where: { $0.id == currentID }),
              session.messages.contains(where: { $0.role == .assistant && $0.status == .complete }) else {
            contextSummaryStatus = "需要至少一条已完成的助手回复才能压缩"; return
        }
        launchContextSummary(history: session.messages, session: session, manual: true)
    }
    private func makeSummaryBackend(config: OperitSummaryConfig) -> (any ChatBackend)? {
        if let injectedSummaryBackend { return injectedSummaryBackend }
        // Tests must supply an independent summary transport, never borrow the main fake.
        if injectedBackend { return nil }
        guard var profile = catalog.profiles.first(where: { $0.id == (config.summaryModelID ?? catalog.activeID) }) else { return nil }
        if profile.provider == .amoreServer {
            guard availableServerModels.map({ models in models.contains { String($0.id) == profile.modelID && $0.model == profile.serverModelName } }) ?? true else { return nil }
            profile.baseURL = BackendConfig.apiURL("/api/v1/ai").absoluteString
            profile.appendV1 = false
            if let authorization = serverChatAuthorization {
                let session = modelSession, configuredProfile = profile
                return AuthorizedServerChatBackend(authorization: authorization, supportsThinking: false, supportsWebSearch: false,
                    makeBackend: { token in OpenAICompatibleBackend(profile: configuredProfile, apiKey: token, session: session) })
            }
            if let token = serverAccessToken, !token.isEmpty {
                return OpenAICompatibleBackend(profile: profile, apiKey: token, session: modelSession)
            }
            return nil
        }
        guard let key = catalog.apiKey(for: profile.id), !key.isEmpty else { return nil }
        return OpenAICompatibleBackend(profile: profile, apiKey: key, session: modelSession)
    }
    private func launchContextSummary(history: [ChatMessage], session: ChatSession, manual: Bool) {
        guard summaryTask == nil, let latestUserID = session.messages.last(where: { $0.role == .user })?.id else { return }
        let modelID = summarySettingsModelID
        let config = summaryConfiguration(for: modelID)
        guard manual || (config.enableSummary && session.summaryAttemptedUserID != latestUserID) else { return }
        let identity = UUID(), revision = summarySourceRevision, sessionID = session.id
        let account = serverChatAuthorization?.identity
        let english = contextDefaults.string(forKey: "standalone.appLanguage") == "en"
        summaryIdentity = identity; summarySessionID = sessionID
        isCompactingContext = true
        contextSummaryStatus = "正在检查并生成摘要；主回复独立进行，完成后下轮使用"
        summaryTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.summaryIdentity == identity {
                    self.summaryTask = nil; self.summaryIdentity = nil; self.summarySessionID = nil
                    self.isCompactingContext = false
                }
            }
            do {
                let planning = Task.detached(priority: .utility) {
                    try ContextCompactor.plan(history: history, latestUserID: latestUserID,
                        cached: session.contextCompaction, config: config, manual: manual, english: english, modelID: modelID)
                }
                let plan = try await withTaskCancellationHandler { try await planning.value } onCancel: { planning.cancel() }
                try Task.checkCancellation()
                guard self.summaryIdentity == identity, self.summarySourceRevision == revision else { return }
                guard let plan, plan.cached == nil else {
                    self.contextSummaryStatus = manual ? "没有可新增压缩的已完成对话" : "未达到阈值，或已有有效摘要"; return
                }
                guard let transport = self.makeSummaryBackend(config: config), transport.isConfigured else {
                    self.contextSummaryStatus = "摘要模型不可用，请检查已配置模型或账户；主回复继续"; return
                }
                if let index = self.sessions.firstIndex(where: { $0.id == sessionID }) {
                    self.sessions[index].summaryAttemptedUserID = latestUserID
                    self.persistImmediately()
                }
                let work = Task.detached(priority: .utility) { try await ContextCompactor.summarize(plan, backend: transport) }
                let state = try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
                try Task.checkCancellation()
                guard self.summaryIdentity == identity, self.summarySourceRevision == revision,
                      self.currentID == sessionID, self.serverChatAuthorization?.identity == account,
                      let index = self.sessions.firstIndex(where: { $0.id == sessionID }) else { return }
                let originals = self.sessions[index].messages
                let check = Task.detached(priority: .utility) { try ContextCompactor.validateSource(state, in: originals) }
                let matches = try await withTaskCancellationHandler { try await check.value } onCancel: { check.cancel() }
                try Task.checkCancellation()
                guard matches, self.summaryIdentity == identity, self.summarySourceRevision == revision,
                      self.currentID == sessionID, self.serverChatAuthorization?.identity == account,
                      self.sessions.indices.contains(index), self.sessions[index].id == sessionID,
                      (manual || self.summaryConfiguration(for: modelID).enableSummary) else { return }
                self.sessions[index].contextCompaction = state
                self.contextSummaryStatus = "摘要已就绪，下轮请求使用；原文和媒体完整保留"
                self.persistImmediately()
            } catch is CancellationError {
                if self.summaryIdentity == identity { self.contextSummaryStatus = "摘要已取消，原文和附件完整保留" }
            } catch {
                if self.summaryIdentity == identity { self.contextSummaryStatus = error.localizedDescription }
            }
        }
    }
    /// Captures the main request from the existing cache BEFORE launching any new summary.
    /// The returned value never changes when the background derived cache commits.
    private func prepareRequestHistory(_ history: [ChatMessage], allowAutomaticSummary: Bool,
                                       sessionID: UUID, replyID: UUID, identity: UUID) async throws -> [ChatMessage] {
        guard let session = sessions.first(where: { $0.id == sessionID }) else { return history }
        let config = summaryConfiguration(for: summarySettingsModelID)
        let cached = session.contextCompaction
        let check = Task.detached(priority: .userInitiated) {
            guard config.enableSummary, let cached, try ContextCompactor.validateSource(cached, in: history) else { return history }
            let covered = Set(cached.coveredMessageIDs)
            let request = [ContextCompactor.historicalMessage(cached.summary)] + history.filter { !covered.contains($0.id) }
            return ContextCompactor.estimatedTokens(in: request) < ContextCompactor.estimatedTokens(in: history) ? request : history
        }
        let prepared = try await withTaskCancellationHandler { try await check.value } onCancel: { check.cancel() }
        try Task.checkCancellation()
        guard responseIsCurrent(identity, sessionID: sessionID, replyID: replyID) else { throw CancellationError() }
        // Retry, regenerate, edit/reexecute and continuation only reuse an existing cache.
        if allowAutomaticSummary {
            // 抵达文本上限前（>=容量85%）先等压缩完成再发本轮，避免整段历史
            // 直接撞模型上下文上限报错；未到上限仍后台摘要、下轮使用。
            let nearLimit = config.enableSummary
                && Double(ContextCompactor.estimatedTokens(in: prepared))
                    >= Double(config.normalized.capacity) * 0.85
            if nearLimit, let compacted = try await compactBeforeSend(
                history: history, session: session, config: config) {
                guard responseIsCurrent(identity, sessionID: sessionID, replyID: replyID)
                else { throw CancellationError() }
                return compacted
            }
            launchContextSummary(history: history, session: session, manual: false)
        }
        return prepared
    }

    /// 上限前同步压缩：摘要成功才替换本轮请求历史并落盘缓存；
    /// 失败/无可压缩返回 nil，主回复照常发原文，不堵聊天、不重复计费重试。
    private func compactBeforeSend(history: [ChatMessage], session: ChatSession,
                                   config: OperitSummaryConfig) async throws -> [ChatMessage]? {
        guard summaryTask == nil,
              let latestUserID = history.last(where: { $0.role == .user })?.id,
              session.summaryAttemptedUserID != latestUserID,
              let transport = makeSummaryBackend(config: config), transport.isConfigured
        else { return nil }
        let modelID = summarySettingsModelID
        let english = contextDefaults.string(forKey: "standalone.appLanguage") == "en"
        isCompactingContext = true
        contextSummaryStatus = "接近模型文本上限，正在自动压缩上下文…"
        defer { isCompactingContext = false }
        do {
            let planning = Task.detached(priority: .userInitiated) {
                try ContextCompactor.plan(history: history, latestUserID: latestUserID,
                    cached: session.contextCompaction, config: config,
                    manual: false, english: english, modelID: modelID)
            }
            let plan = try await withTaskCancellationHandler { try await planning.value }
                onCancel: { planning.cancel() }
            guard let plan, plan.cached == nil else { return nil }
            if let index = sessions.firstIndex(where: { $0.id == session.id }) {
                sessions[index].summaryAttemptedUserID = latestUserID
                persistImmediately()
            }
            let work = Task.detached(priority: .userInitiated) {
                try await ContextCompactor.summarize(plan, backend: transport)
            }
            let state = try await withTaskCancellationHandler { try await work.value }
                onCancel: { work.cancel() }
            try Task.checkCancellation()
            guard let index = sessions.firstIndex(where: { $0.id == session.id }),
                  ContextCompactor.sourceStillMatches(state, in: sessions[index].messages)
            else { return nil }
            sessions[index].contextCompaction = state
            contextSummaryStatus = "已自动压缩上下文，本轮按摘要+最近对话发送；原文完整保留"
            persistImmediately()
            let request = plan.request(using: state)
            return ContextCompactor.estimatedTokens(in: request)
                < ContextCompactor.estimatedTokens(in: history) ? request : nil
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            contextSummaryStatus = error.localizedDescription
            return nil
        }
    }

    /// A finite execution lease is acquired before leaving foreground. It does
    /// not turn SSE into a background URLSession or guarantee indefinite runtime.
    func prepareForBackground() {
        if isGenerating, let identity = streamIdentity {
            backgroundIdentity = identity
            backgroundActivity.begin { [weak self] in self?.expireBackgroundResponse(identity: identity) }
        }
    }

    private func expireBackgroundResponse(identity: UUID) {
        guard streamIdentity == identity else { return }
        cancelContextSummary()
        interruptResponse(reason: .backgroundExpired, message: "后台时间已用尽，已保留部分回复和完整原文。")
    }

    private func interruptResponse(reason: MessageFailureReason, message: String) {
        guard streamIdentity != nil, let buffer = replyBuffer else { return }
        pixelPokeReplyIDs.remove(buffer.replyID)
        buffer.finishTiming(now: ProcessInfo.processInfo.systemUptime)
        replyFlushTask?.cancel(); replyFlushTask = nil
        flushPendingReply()
        mutateReply(buffer.replyID, in: buffer.sessionID) {
            $0.status = .failed
            $0.failureReason = reason
            $0.injectedSkills = nil
        }
        if let i = sessions.firstIndex(where: { $0.id == buffer.sessionID }),
           let j = sessions[i].messages.lastIndex(where: { $0.id == buffer.replyID }),
           var streamedReply {
            streamedReply.syncCurrentVersion()
            sessions[i].messages[j] = streamedReply
        }
        let expired = streamTask
        streamIdentity = nil
        backgroundIdentity = nil
        streamTask = nil
        replyBuffer = nil
        streamedReply = nil
        streamCheckpointTask?.cancel(); streamCheckpointTask = nil
        isGenerating = false
        isCompactingContext = false
        completedReplyText = nil
        completedReplyLockDecided = false
        completedReplyMessageID = nil
        completedReplyVoicePlanned = nil
        // Invalidate first so delayed cancellation cannot overwrite a retry.
        expired?.cancel()
        backgroundActivity.end()
        if let models = pendingServerModels {
            pendingServerModels = nil
            updateServerModels(models)
        }
        if backendRefreshPending { refreshBackend() }
        persistImmediately()
        errorText = message
        // Never await the canceled network task here. The ordered local snapshot
        // cannot be replaced by its late chunks/summary, even after retry or open().
    }

    private func receive(_ chunk: BackendChunk) {
        guard let buffer = replyBuffer else { return }
        if case .skills(let receipts) = chunk {
            // The loop has already checked the request identity. Metadata neither
            // counts as output nor enters the text buffer or reasoning timer.
            mutateReply(buffer.replyID, in: buffer.sessionID) {
                $0.injectedSkills = SkillInjectionReceipt.validated(receipts)
            }
            return
        }
        let now = ProcessInfo.processInfo.systemUptime
        buffer.append(chunk, now: now)
        let elapsed = buffer.lastPublication.map { now - $0 } ?? replyPublicationInterval
        if elapsed >= replyPublicationInterval {
            // First delta is immediate; later publications are at most 30 Hz.
            replyFlushTask?.cancel(); replyFlushTask = nil
            flushPendingReply()
        } else if replyFlushTask == nil {
            let deadline = now + max(0, replyPublicationInterval - elapsed)
            let replyID = buffer.replyID
            let identity = streamIdentity
            replyFlushTask = Task { [weak self] in
                let remaining = max(0, deadline - ProcessInfo.processInfo.systemUptime)
                do { try await Task.sleep(for: .seconds(remaining), tolerance: .milliseconds(1)) }
                catch { return }
                guard !Task.isCancelled, let self, self.streamIdentity == identity,
                      self.replyBuffer?.replyID == replyID else { return }
                self.replyFlushTask = nil
                self.flushPendingReply()
            }
        }
    }

    private func flushPendingReply() {
        guard let buffer = replyBuffer, buffer.hasPending else { return }
        let delta = buffer.takePending(now: ProcessInfo.processInfo.systemUptime)
        mutateReply(buffer.replyID, in: buffer.sessionID) { value in
            value.content = AppLockMarker.stripStreaming(value.content + delta.content)
            if let reasoning = delta.reasoning {
                value.reasoning = (value.reasoning ?? "") + reasoning
            }
            if let duration = delta.reasoningDuration { value.reasoningDuration = duration }
            if let sources = delta.sources { value.sources = sources }
        }
    }

    private func startStreamCheckpoints(for replyID: UUID, identity: UUID) {
        streamCheckpointTask?.cancel()
        streamCheckpointTask = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(2.5)) }
                catch { return }
                guard !Task.isCancelled, let self, self.streamIdentity == identity,
                      self.replyBuffer?.replyID == replyID else { return }
                // Independent of chunk frequency: a continuous stream cannot debounce
                // every checkpoint away. Pending UI deltas follow their own 33ms timer.
                self.flushPendingReply()
                self.persistImmediately()
            }
        }
    }

    private func mutateReply(_ replyID: UUID, in id: UUID, _ edit: (inout ChatMessage) -> Void) {
        guard replyBuffer?.sessionID == id, streamedReply?.id == replyID else { return }
        // Mutate only one assistant value. No nested sessions/messages COW,
        // updatedAt changes or sidebar ordering work on each publication.
        edit(&streamedReply!)
        streamedReply?.syncCurrentVersion()
        transcriptRevision &+= 1
    }

    /// Publishes in-memory deltas and waits for this snapshot and older writes.
    /// Safe to call when the scene enters the background; generation may continue.
    func flushLocalState() async {
        guard !isImporting else { return }
        replyFlushTask?.cancel(); replyFlushTask = nil
        flushPendingReply()
        syncComposer()
        persistImmediately()
        if let pending = archiveWriteTask { await pending.value }
    }

    private func persist(debounceMilliseconds: Int = 250) {
        guard !isImporting else { return }
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(debounceMilliseconds)) }
            catch { return }
            guard !Task.isCancelled, let self, !self.isImporting else { return }
            self.saveTask = nil
            // Capture only after the debounce, not on every edit/chunk. This avoids
            // keeping the entire sessions value shared throughout the delay.
            self.enqueueSnapshot()
        }
    }

    private func persistImmediately() {
        guard !isImporting else { return }
        saveTask?.cancel(); saveTask = nil
        enqueueSnapshot()
    }

    private func enqueueSnapshot() {
        // Never let an early composer save overwrite history still being read.
        guard didLoad else { return }
        let composer = currentID.map {
            ChatArchiveSnapshot.Composer(sessionID: $0, draft: draft, attachments: attachments)
        }
        let reply: ChatArchiveSnapshot.Reply?
        if let buffer = replyBuffer, let streamedReply {
            reply = ChatArchiveSnapshot.Reply(sessionID: buffer.sessionID, message: streamedReply)
        } else { reply = nil }
        pendingArchiveSnapshot = ChatArchiveSnapshot(sessions: sessions, composer: composer, reply: reply)
        // A slow disk/large JSON encode must not retain an unbounded chain of
        // historical snapshots. Only superseded pending checkpoints are replaced;
        // the active atomic write finishes, then the newest/final snapshot wins.
        guard archiveWriteTask == nil else { return }
        archiveWriteTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.archiveWriteTask = nil }
            while let next = self.pendingArchiveSnapshot {
                self.pendingArchiveSnapshot = nil
                do { try await self.archive.save(next) }
                catch { self.errorText = "无法保存会话：\(error.localizedDescription)" }
            }
        }
    }
}
