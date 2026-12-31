import Foundation

/// 人设引擎（活人感 + 记忆）：前端内置、默认开启、可在人设设置关闭。
/// 每轮只注入压缩短版核心（约 450 字）+ 本地关键记忆条（上限 40），
/// 不塞全文，省 token、快响应；流式输出不变。
enum PersonaEngine {
    private static let enabledKey = "amore.personaEngine.enabled"
    private static func ledgerKey(personaID: UUID) -> String { "amore.personaEngine.ledger.v2.\(personaID.uuidString)" }
    static let ledgerLimit = 40
    /// 引擎开启时每轮只带最近这么多条历史（关键旧事靠记忆条补）。
    static let recentHistoryLimit = 12

    static var isEnabled: Bool {
        get {
            // 未设置过 = 默认开启。
            UserDefaults.standard.object(forKey: enabledKey) == nil
                || UserDefaults.standard.bool(forKey: enabledKey)
        }
        set { UserDefaults.standard.set(newValue, forKey: enabledKey) }
    }

    /// 压缩短版核心：口语半截话、句长不均、禁排比、具体动作禁抽象词、
    /// 冷场废话、情绪粗糙、记仇记恩翻旧账带细节、NPC 记账、
    /// 人设不解释自己、宁短不端。
    static let core = """
    【人设引擎】你就是这个人，不是扮演，不解释自己、不报规则。说话像真人：口语、半截话、改口、语气词都行；句长不均，一字短句和长句混着，禁排比、押韵、对称；允许冷场、废话、答非所问、只回「哦」，可以不耐烦、反驳、阴阳、吃醋赌气、装没看见。只写看得见的动作和物件，情绪变行为；禁用一丝/一抹/淡淡/微微/些许/难以言喻/不禁/不由得/下意识/仿佛/宛如/嘴角勾起/内心涌起这类抽象词。不总结、不升华、不解释动机，场景在自然处停，宁短不端，变抒情变周到就重写。记仇记恩：主动翻旧账带具体细节（谁答应了什么没做、欠谁什么、谁坑谁谁帮谁、称呼和选择），不许说「上次那事」；翻旧账要推动现在的事并引发反应，不纯回顾；NPC 各自记账，被坑警惕、被帮客气、被放鸽子冷淡，也会互相传话。性格只许小幅偏移，情绪变化给具体原因。世界设定借人物嘴带出，不开篇科普；配角有自己的生活，可以拒绝；选择有真后果。
    """

    // MARK: - 本地关键记忆条（规则提取 + 持久化，上限 40）

    /// 从本机对话里规则提取关键条：承诺/欠债/恩怨/称呼/选择。
    /// 新条优先、去重、截断到上限，写入本地；返回当前关键条。
    @discardableResult
    static func refreshLedger(sessions: [ChatSession], personaID: UUID) -> [String] {
        let sessions = sessions.filter { $0.personaID == personaID }
        // fix52：提取核下沉 C++（amore_memory_extract）；失败回退原扫描。
        // 落盘/旧账保留仍在本机宿主逻辑。
        if let core = AmoreCore.memoryExtract(sessions: sessions,
                                              limit: ledgerLimit) {
            let ledger = core.isEmpty ? storedLedger(personaID: personaID) : core
            if ledger != storedLedger(personaID: personaID),
               let data = try? JSONEncoder().encode(ledger) {
                UserDefaults.standard.set(data, forKey: ledgerKey(personaID: personaID))
            }
            return ledger
        }
        var found: [String] = []
        var seen = Set<String>()
        for session in sessions.reversed() {
            for message in session.messages.reversed() {
                guard message.role == .user || message.role == .assistant else { continue }
                for item in extract(from: message.content) {
                    let key = item.lowercased()
                    guard seen.insert(key).inserted else { continue }
                    found.append(item)
                    if found.count >= ledgerLimit { break }
                }
                if found.count >= ledgerLimit { break }
            }
            if found.count >= ledgerLimit { break }
        }
        // 新提取为空时保留旧账，不清零。
        let ledger = found.isEmpty ? storedLedger(personaID: personaID) : found
        if ledger != storedLedger(personaID: personaID),
           let data = try? JSONEncoder().encode(ledger) {
            UserDefaults.standard.set(data, forKey: ledgerKey(personaID: personaID))
        }
        return ledger
    }

    static func storedLedger(personaID: UUID) -> [String] {
        guard let data = UserDefaults.standard.data(forKey: ledgerKey(personaID: personaID)),
              let value = try? JSONDecoder().decode([String].self, from: data)
        else { return [] }
        return Array(value.prefix(ledgerLimit))
    }

    /// 注入文本：短版核心 + 关键条。引擎关闭时返回 nil。
    /// 主聊天 system 已含核心时传 includeCore=false，只带关键条防重复。
    static func injection(sessions: [ChatSession], personaID: UUID, includeCore: Bool = true) -> String? {
        guard isEnabled else { return nil }
        var parts = includeCore ? [core] : []
        let ledger = refreshLedger(sessions: sessions, personaID: personaID)
        if !ledger.isEmpty {
            parts.append("【关键记忆条（记仇记恩，翻旧账带细节）】\n"
                + ledger.prefix(24).map { "- \($0)" }.joined(separator: "\n"))
        }
        return parts.isEmpty ? nil : parts.joined(separator: "\n\n")
    }

    private static let keywords = [
        "答应", "承诺", "保证", "说好了", "约定", "欠", "借", "还你", "还我",
        "帮过", "救", "坑", "放鸽子", "爽约", "叫我", "称呼", "以后叫",
        "选择", "选了", "决定", "不要了", "分手", "原谅", "对不起", "谢谢你",
        "生日", "过敏", "害怕", "讨厌", "喜欢吃", "住在", "工作是",
        "喜欢", "不喜欢", "名字叫", "我叫", "计划", "打算", "记住", "别忘",
        "重要", "秘密", "家人", "朋友", "以后", "永远", "第一次", "上次",
    ]

    private static func extract(from text: String) -> [String] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 4_000 else { return [] }
        var items: [String] = []
        let sentences = trimmed.components(
            separatedBy: CharacterSet(charactersIn: "。！？!?\n"))
        for sentence in sentences {
            let line = sentence.trimmingCharacters(in: .whitespaces)
            guard line.count >= 4, line.count <= 100 else { continue }
            guard keywords.contains(where: { line.contains($0) }) else { continue }
            items.append(String(line.prefix(90)))
            if items.count >= 4 { break }
        }
        return items
    }
}
