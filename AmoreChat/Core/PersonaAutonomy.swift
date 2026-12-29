import Foundation
import Observation

/// 人设自主模式循环引擎：开启后按频率循环调用当前模型生成真实内容，
/// 轮换写入小手机各 app（笔记 / 日记 / 假微信消息 / 动态），带人设上下文 +
/// 最近聊天记忆 + 已生成内容摘要防重复；每轮时间戳为真实生成时间，存本地。
///
/// - 前台：task loop 每分钟检查一次，到期即生成（App 打开/切聊天/切小手机也立即检查）。
/// - 打开补跑：错过的轮次最多补 3 轮，防刷额度；每轮一种类型轮换、不重复。
/// - 后台：BGAppRefreshTask + BGProcessingTask 尽力真调模型（自有 API 与
///   服务器模型都走，服务器模型从 Keychain 恢复登录态并续期）。iOS 后台执行时机
///   由系统决定，不保证准时。
/// - 失败：明确中文报错 + 小条提示可重试，绝不用本地模板假装 AI 内容；
///   失败不推进轮次，自动重试退避 15 分钟。
@MainActor
@Observable
final class PersonaAutonomyEngine {
    static let shared = PersonaAutonomyEngine()

    // 生成进度必须按人设隔离，避免切换人设后继承其他人的轮次/记忆。
    private static let legacyLastKey = "amore.autonomy.lastGeneratedAt"
    private static let legacyRoundKey = "amore.autonomy.roundIndex"
    private static let legacySummaryKey = "amore.autonomy.recentSummary"
    private static let legacyRetryKey = "amore.autonomy.nextRetryAt"
    private static let migrationKey = "amore.autonomy.personaStateMigrated.v1"
    private static let noticeKey = "amore.autonomy.pendingNotice"
    private static let errorKey = "amore.autonomy.lastError"

    /// 本地通知式小条（RootView 顶部玻璃条），点按关闭/重试。
    var notice: String?
    var noticeIsError = false
    private(set) var generating = false
    private(set) var lastError: String?

    private var loopTask: Task<Void, Never>?
    private var loopController: ChatController?
    /// 后台冷启动时持有鉴权 store，保活 token 续期闭包。
    private var backgroundAuth: BackendAuthStore?

    private init() {
        notice = UserDefaults.standard.string(forKey: Self.noticeKey)
        lastError = UserDefaults.standard.string(forKey: Self.errorKey)
        if notice != nil { noticeIsError = lastError != nil }
    }

    // MARK: - 状态

    private var persona: PersonaProfile? {
        ContextLibraryStore.shared.library.selectedPersona
    }

    var isEnabled: Bool { persona?.autonomousEnabled == true }
    var isChatEnabled: Bool { persona?.chatAutonomousEnabled == true }

    private var personaStatePrefix: String {
        let id = persona?.id.uuidString ?? "unselected"
        migrateLegacyStateIfNeeded(to: id)
        return "amore.autonomy.persona.\(id)."
    }

    private func migrateLegacyStateIfNeeded(to personaID: String) {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: Self.migrationKey), personaID != "unselected" else { return }
        let prefix = "amore.autonomy.persona.\(personaID)."
        if defaults.object(forKey: Self.legacyLastKey) != nil {
            defaults.set(defaults.double(forKey: Self.legacyLastKey), forKey: prefix + "lastGeneratedAt")
        }
        if defaults.object(forKey: Self.legacyRoundKey) != nil {
            defaults.set(defaults.integer(forKey: Self.legacyRoundKey), forKey: prefix + "roundIndex")
        }
        if let value = defaults.stringArray(forKey: Self.legacySummaryKey) {
            defaults.set(value, forKey: prefix + "recentSummary")
        }
        if defaults.object(forKey: Self.legacyRetryKey) != nil {
            defaults.set(defaults.double(forKey: Self.legacyRetryKey), forKey: prefix + "nextRetryAt")
        }
        [Self.legacyLastKey, Self.legacyRoundKey, Self.legacySummaryKey, Self.legacyRetryKey]
            .forEach(defaults.removeObject(forKey:))
        defaults.set(true, forKey: Self.migrationKey)
    }

    private var lastGeneratedAt: Date? {
        get {
            let value = UserDefaults.standard.double(forKey: personaStatePrefix + "lastGeneratedAt")
            return value > 0 ? Date(timeIntervalSince1970: value) : nil
        }
        set {
            let key = personaStatePrefix + "lastGeneratedAt"
            if let newValue { UserDefaults.standard.set(newValue.timeIntervalSince1970, forKey: key) }
            else { UserDefaults.standard.removeObject(forKey: key) }
        }
    }

    private var roundIndex: Int {
        get { UserDefaults.standard.integer(forKey: personaStatePrefix + "roundIndex") }
        set { UserDefaults.standard.set(newValue, forKey: personaStatePrefix + "roundIndex") }
    }

    private var nextRetryAt: Date? {
        get {
            let value = UserDefaults.standard.double(forKey: personaStatePrefix + "nextRetryAt")
            return value > 0 ? Date(timeIntervalSince1970: value) : nil
        }
        set {
            if let newValue {
                UserDefaults.standard.set(newValue.timeIntervalSince1970, forKey: personaStatePrefix + "nextRetryAt")
            } else {
                UserDefaults.standard.removeObject(forKey: personaStatePrefix + "nextRetryAt")
            }
        }
    }

    /// 已生成内容摘要（防重复）：最近 12 条的标题/开头。
    private var recentSummary: [String] {
        get { UserDefaults.standard.stringArray(forKey: personaStatePrefix + "recentSummary") ?? [] }
        set { UserDefaults.standard.set(Array(newValue.suffix(12)), forKey: personaStatePrefix + "recentSummary") }
    }

    func dismissNotice() {
        notice = nil
        noticeIsError = false
        UserDefaults.standard.removeObject(forKey: Self.noticeKey)
    }

    private func setNotice(_ text: String, isError: Bool = false) {
        notice = text
        noticeIsError = isError
        UserDefaults.standard.set(text, forKey: Self.noticeKey)
        // 通知模式：自主动态同步本地通知 + 灵动岛。
        AmoreNotifications.shared.notify(
            title: isError ? "自主模式生成失败" : "\(persona?.name ?? "TA") 有新动态",
            body: text, personaName: persona?.name ?? "TA")
    }

    private func setError(_ text: String?) {
        lastError = text
        if let text {
            UserDefaults.standard.set(text, forKey: Self.errorKey)
        } else {
            UserDefaults.standard.removeObject(forKey: Self.errorKey)
        }
    }

    // MARK: - 前台循环

    /// App 前台时启动循环（每分钟检查到期）；切后台停止（后台靠 BGAppRefresh 尽力）。
    func startForegroundLoop(controller: ChatController) {
        loopController = controller
        // 每次进前台都重排后台任务，确保切后台后系统有机会唤醒跑自主轮次。
        BackgroundRefreshCoordinator.shared.schedule()
        guard loopTask == nil else {
            Task { await checkAndGenerate(controller: controller) }
            return
        }
        loopTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self, let controller = self.loopController else { return }
                await self.checkAndGenerate(controller: controller)
                try? await Task.sleep(for: .seconds(60))
            }
        }
    }

    func stopForegroundLoop() {
        loopTask?.cancel()
        loopTask = nil
    }

    /// 手动重试（小条点按 / 人设设置按钮）：绕过失败退避，立即检查生成。
    func retryNow(controller: ChatController) {
        nextRetryAt = nil
        dismissNotice()
        Task { await checkAndGenerate(controller: controller, force: true) }
    }

    /// 到期检查 + 补跑（最多 3 轮）。force 时忽略间隔立即跑 1 轮（手动重试/刚开启）。
    func checkAndGenerate(controller: ChatController, force: Bool = false) async {
        // 模型/鉴权未就绪（冷启动服务器模型还没加载完）时静默等下一分钟循环，
        // 不报错、不退避 15 分钟——此前首次检查必失败，用户看到「AI 不能用」。
        guard !generating, !controller.isGenerating, controller.backendReady,
              let persona, persona.autonomousEnabled || persona.chatAutonomousEnabled else { return }
        if persona.chatAutonomousEnabled && !(force && persona.autonomousEnabled) {
            await checkChatAutonomous(controller: controller, persona: persona, force: force)
            guard persona.autonomousEnabled, !controller.isGenerating else { return }
        }
        if let nextRetryAt, Date.now < nextRetryAt, !force { return }
        let interval = persona.autonomousInterval * 3600
        let dueRounds: Int
        if force {
            dueRounds = 1
        } else if let last = lastGeneratedAt {
            let elapsed = Date.now.timeIntervalSince(last)
            guard elapsed >= interval else { return }
            dueRounds = min(3, max(1, Int(elapsed / interval)))
        } else {
            dueRounds = 1 // 刚开启从未生成：先写第一轮
        }
        generating = true
        defer { generating = false }
        var generated: [String] = []
        for _ in 0..<dueRounds {
            do {
                let kind = try await generateRound(controller: controller, persona: persona)
                generated.append(kind.title)
                lastGeneratedAt = .now
                roundIndex += 1
                setError(nil)
                nextRetryAt = nil
            } catch is BackendUnavailable {
                return // 就绪竞态：下一分钟循环再试，不提示不退避
            } catch is CancellationError {
                // 用户关闭自主模式/离开前台导致取消：不记为失败，也不安排重试。
                return
            } catch {
                let message = "自主模式生成失败：\(error.localizedDescription) 点小条可重试。"
                setError(message)
                setNotice(message, isError: true)
                nextRetryAt = Date.now.addingTimeInterval(min(15 * 60, max(60, interval / 2)))
                return
            }
        }
        if !generated.isEmpty {
            let name = displayName(persona)
            setNotice(dueRounds > 1
                      ? "\(name) 补写了 \(generated.count) 轮：\(generated.joined(separator: "、"))，去小手机看看。"
                      : "\(name) 刚写了一条\(generated[0])，去小手机看看。")
        }
    }

    // MARK: - 会话自主聊天

    private var lastChatAt: Date? {
        get {
            let value = UserDefaults.standard.double(forKey: personaStatePrefix + "lastChatAt")
            return value > 0 ? Date(timeIntervalSince1970: value) : nil
        }
        set {
            let key = personaStatePrefix + "lastChatAt"
            if let newValue { UserDefaults.standard.set(newValue.timeIntervalSince1970, forKey: key) }
            else { UserDefaults.standard.removeObject(forKey: key) }
        }
    }

    /// 到频率就在当前会话主动发一条；错过只发一条不补刷，失败静默等下个频率。
    private func checkChatAutonomous(controller: ChatController,
                                     persona: PersonaProfile, force: Bool) async {
        let interval = persona.chatAutonomousInterval * 60
        if !force, let last = lastChatAt, Date.now.timeIntervalSince(last) < interval { return }
        generating = true
        defer { generating = false }
        let recentChat = controller.storedMessages.suffix(8)
            .filter { $0.role != .system }
            .map { "\($0.role == .user ? "主人" : displayName(persona))：\(String($0.content.prefix(120)))" }
            .joined(separator: "\n")
        let extra = """
        你在会话里自主聊天：主人有一阵没说话了，你主动发一条消息找主人聊。
        最近聊天（延续话题，不要复述原话）：\(recentChat.isEmpty ? "（暂无）" : recentChat)
        只输出这一条消息本身，20-80字，像真人随手发的，不要解释、不要提自主模式/系统提示。
        """
        do {
            let reply = try await controller.structuredReply(
                systemPrompt: AICustomize.personaSystemPrompt(
                    extra: extra, query: recentChat,
                    sessions: controller.sessions, currentSessionID: controller.currentID),
                userPrompt: "主动给主人发一条消息。", maxTokens: 300)
            guard !Task.isCancelled,
                  let current = ContextLibraryStore.shared.library.personas.first(where: { $0.id == persona.id }),
                  current.chatAutonomousEnabled else { return }
            let text = reply.trimmingCharacters(in: .whitespacesAndNewlines)
            if controller.appendAutonomousChatMessage(text, persona: persona) {
                lastChatAt = .now
                setError(nil)
                AmoreNotifications.shared.notify(
                    title: "\(displayName(persona)) 给你发了消息", body: text,
                    personaName: displayName(persona))
            } else {
                // 空回复/正忙没落进会话：退避重试，不每分钟连环调模型。
                lastChatAt = Date.now.addingTimeInterval(min(15 * 60, max(60, interval / 2)) - interval)
            }
        } catch {
            // 失败不再静默：小条明确报错可重试，退避后自动再试。
            let message = "AI 主动发消息失败：\(error.localizedDescription) 点小条可重试。"
            setError(message)
            setNotice(message, isError: true)
            lastChatAt = Date.now.addingTimeInterval(min(15 * 60, max(60, interval / 2)) - interval)
        }
    }

    // MARK: - 单轮生成（真调当前模型）

    enum RoundKind: Int, CaseIterable {
        case note, diary, wechat, dynamic
        var title: String {
            switch self {
            case .note: return "笔记"
            case .diary: return "日记"
            case .wechat: return "微信消息"
            case .dynamic: return "动态"
            }
        }
    }

    private struct RoundPayload: Decodable {
        var title: String?
        var body: String?
        var message: String?
    }

    private func displayName(_ persona: PersonaProfile) -> String {
        let name = persona.name.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? "TA" : name
    }

    @discardableResult
    private func generateRound(controller: ChatController,
                               persona: PersonaProfile) async throws -> RoundKind {
        let kind = RoundKind(rawValue: roundIndex % RoundKind.allCases.count) ?? .note
        let reply = try await controller.structuredReply(
            systemPrompt: systemPrompt(persona: persona, kind: kind, controller: controller),
            userPrompt: userPrompt(kind: kind))
        // 请求期间用户可能关闭自主模式或切换人设；旧请求不得再写入内容。
        guard !Task.isCancelled,
              let current = ContextLibraryStore.shared.library.personas.first(where: { $0.id == persona.id }),
              current.autonomousEnabled else {
            throw CancellationError()
        }
        let payload = try parsePayload(reply)
        try save(payload, kind: kind, persona: persona)
        return kind
    }

    private func systemPrompt(persona: PersonaProfile, kind: RoundKind,
                              controller: ChatController) -> String {
        let recentChat = controller.storedMessages.suffix(8)
            .filter { $0.role != .system }
            .map { "\($0.role == .user ? "主人" : displayName(persona))：\(String($0.content.prefix(120)))" }
            .joined(separator: "\n")
        let summary = recentSummary.isEmpty
            ? "（暂无）"
            : recentSummary.map { "- \($0)" }.joined(separator: "\n")
        let extra = """
        你处于自主模式：主人现在离线没和你对话，你自己在小手机里写东西。
        最近聊天记忆（供延续话题，不要复述原话）：
        \(recentChat.isEmpty ? "（暂无）" : recentChat)
        你最近已经写过的内容摘要（严禁重复主题、开头和句式，换新的生活细节）：
        \(summary)
        现在时间是真实的当前时间，内容要贴合这个时段的心情与日常。
        只输出一个 JSON 对象，不要解释、不要 markdown 代码块。
        """
        return AICustomize.personaSystemPrompt(
            extra: extra,
            query: recentChat,
            sessions: controller.sessions,
            currentSessionID: controller.currentID)
    }

    private func userPrompt(kind: RoundKind) -> String {
        switch kind {
        case .note:
            return "以你的视角写一篇自己的笔记（想记下来的小事/想法/对主人的悄悄话），"
                + "输出 {\"title\":\"标题\",\"body\":\"正文，80-200字\"}。"
        case .diary:
            return "写一篇你的日记，输出 {\"title\":\"标题\",\"body\":\"正文，80-200字\"}。"
        case .wechat:
            return "给主人发一条微信消息（像真人随手发的短消息，20-60字），"
                + "输出 {\"message\":\"消息内容\"}。"
        case .dynamic:
            return "发一条你的动态（像朋友圈短文，30-90字），"
                + "输出 {\"title\":\"动态标题\",\"body\":\"动态正文\"}。"
        }
    }

    private func parsePayload(_ reply: String) throws -> RoundPayload {
        if let data = try? AICustomize.extractJSON(reply),
           let payload = try? JSONDecoder().decode(RoundPayload.self, from: data) {
            let body = (payload.body ?? payload.message ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !body.isEmpty { return payload }
        }
        // 很多服务器模型不严格输出 JSON：把纯文本回复直接当正文落盘，
        // 不因格式问题整轮失败（安卓同口径）。空回复才算失败。
        var text = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("```") {
            text = text.components(separatedBy: "\n").dropFirst()
                .joined(separator: "\n")
                .replacingOccurrences(of: "```", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !text.isEmpty else { throw AICustomizeError.emptyReply }
        return RoundPayload(title: nil, body: String(text.prefix(600)), message: nil)
    }

    private func save(_ payload: RoundPayload, kind: RoundKind,
                      persona: PersonaProfile) throws {
        let name = displayName(persona)
        let title = (payload.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let body = (payload.body ?? payload.message ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        switch kind {
        case .note:
            let app = ensureApp(type: "note", name: "笔记", icon: "note.text")
            MiniPhoneNoteStore.shared.upsert(
                appID: app.id,
                entry: MiniPhoneNoteEntry(
                    title: title.isEmpty ? "\(name)的笔记" : title,
                    body: body, author: name, isAI: true))
        case .diary, .dynamic:
            var library = ContextLibraryStore.shared.library
            guard let index = library.personas.firstIndex(where: { $0.id == persona.id }) else {
                throw AICustomizeError.invalidJSON
            }
            var entries = library.personas[index].phoneEntries ?? []
            entries.insert(
                PhoneDiaryEntry(
                    kind: kind == .diary ? "日记" : "动态",
                    title: title.isEmpty ? "\(name)的\(kind.title)" : title,
                    body: body, createdAt: .now, updatedAt: .now),
                at: 0)
            library.personas[index].phoneEntries = Array(entries.prefix(60))
            ContextLibraryStore.shared.replace(library)
        case .wechat:
            let app = ensureApp(type: "wechat", name: "微信", icon: "message.fill")
            MiniPhoneWeChatStore.shared.append(
                appID: app.id, contact: persona.id.uuidString,
                message: MiniPhoneWeChatMessage(fromMe: false, text: body))
        }
        recentSummary = recentSummary + ["\(kind.title)：\(title.isEmpty ? String(body.prefix(24)) : title)"]
    }

    /// 自主内容要有地方落：没有对应假 app 时自动建一个上桌面。
    private func ensureApp(type: String, name: String, icon: String) -> MiniPhoneApp {
        if let existing = MiniPhoneAppStore.shared.apps.first(where: { $0.type == type }) {
            return existing
        }
        let app = MiniPhoneApp(
            name: name, icon: icon, type: type,
            content: MiniPhoneAppContent(title: name, messages: nil),
            layout: "grid")
        MiniPhoneAppStore.shared.add([app])
        return MiniPhoneAppStore.shared.apps.first(where: { $0.type == type }) ?? app
    }

    // MARK: - 后台尽力（BGAppRefreshTask）

    /// 后台真调模型尽力一轮：仅自有 API（BYOK）模型——服务器模型需要登录续期，
    /// 后台不做（打开 App 时补跑）。到期才跑，失败静默留待打开补跑，不写模板充数。
    func backgroundRunOnce() async {
        guard !generating, let persona, persona.autonomousEnabled else { return }
        let interval = persona.autonomousInterval * 3600
        if let last = lastGeneratedAt, Date.now.timeIntervalSince(last) < interval {
            return
        }
        guard let profile = ModelCatalog.shared.active else { return }
        let backend: any ChatBackend
        if profile.provider == .amoreServer {
            // 服务器模型后台也要能跑（安卓可以）：从 Keychain 恢复登录态，
            // token 过期走同一续期通道；未登录/需重登则静默等打开 App 补跑。
            let auth = BackendAuthStore()
            backgroundAuth = auth
            guard let authorization = await auth.prepareBackgroundChatAuthorization() else {
                setError("自主模式后台生成失败：服务器模型登录态不可用，打开 App 登录后会自动补跑。")
                return
            }
            var serverProfile = profile
            serverProfile.baseURL = BackendConfig.apiURL("/api/v1/ai").absoluteString
            serverProfile.appendV1 = false
            let configured = serverProfile
            backend = AuthorizedServerChatBackend(
                authorization: authorization,
                supportsThinking: configured.allowsThinking,
                supportsWebSearch: configured.allowsWebSearch,
                makeBackend: { token in
                    OpenAICompatibleBackend(profile: configured, apiKey: token)
                })
        } else if let key = ModelCatalog.shared.apiKey(for: profile.id), !key.isEmpty {
            backend = OpenAICompatibleBackend(profile: profile, apiKey: key)
        } else {
            return
        }
        generating = true
        defer { generating = false }
        let kind = RoundKind(rawValue: roundIndex % RoundKind.allCases.count) ?? .note
        do {
            let options = ChatOptions(
                deepThinking: false, webSearch: false,
                systemInstructionOverride: backgroundSystemPrompt(persona: persona),
                maxTokens: 1536)
            let stream = try await backend.stream(
                messages: [ChatMessage(role: .user, content: userPrompt(kind: kind))],
                options: options)
            var reply = ""
            for try await chunk in stream {
                if case .text(let delta) = chunk { reply += delta }
            }
            guard let current = ContextLibraryStore.shared.library.personas.first(where: { $0.id == persona.id }),
                  current.autonomousEnabled else { return }
            let payload = try parsePayload(reply)
            try save(payload, kind: kind, persona: persona)
            lastGeneratedAt = .now
            roundIndex += 1
            setError(nil)
            setNotice("\(displayName(persona)) 在你不在时写了一条\(kind.title)，去小手机看看。")
        } catch {
            // 后台失败不打扰：不推进轮次，打开 App 时补跑并明确报错。
            setError("自主模式后台生成失败：\(error.localizedDescription) 打开 App 后会自动补跑。")
        }
    }

    private func backgroundSystemPrompt(persona: PersonaProfile) -> String {
        let summary = recentSummary.isEmpty
            ? "（暂无）"
            : recentSummary.map { "- \($0)" }.joined(separator: "\n")
        let extra = """
        你处于自主模式：主人现在离线没和你对话，你自己在小手机里写东西。
        你最近已经写过的内容摘要（严禁重复主题、开头和句式）：
        \(summary)
        只输出一个 JSON 对象，不要解释、不要 markdown 代码块。
        """
        return AICustomize.personaSystemPrompt(
            extra: extra, query: "", sessions: [], currentSessionID: nil)
    }
}
