import Foundation
import Observation

enum GlobalInjectionType: String, Codable, CaseIterable, Identifiable {
    case identity = "IDENTITY"
    case tone = "TONE"
    case instruction = "INSTRUCTION"
    case auto = "AUTO"
    var id: String { rawValue }
    var title: String {
        switch self {
        case .identity: return "身份"
        case .tone: return "语气"
        case .instruction: return "指令"
        case .auto: return "自动"
        }
    }
}

/// 世界书条目：constant 常驻每轮必注入；否则 keywords 任一命中当前上下文才注入。
struct WorldBookEntry: Codable, Identifiable, Equatable, Sendable {
    var id = UUID()
    var title = ""
    var keywords: [String] = []
    var content = ""
    var enabled = true
    var constant = false

    func isTriggered(by context: String) -> Bool {
        guard enabled, !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        if constant { return true }
        let haystack = context.lowercased()
        return keywords.contains {
            let key = $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return !key.isEmpty && haystack.contains(key)
        }
    }
}

struct WorldBook: Codable, Identifiable, Equatable, Sendable {
    var id = UUID()
    var name = ""
    var description = ""
    var content = ""
    var enabled = true
    /// 可选以兼容旧存档；有条目时按条目注入（常驻+关键词），无条目时全文常驻。
    var entries: [WorldBookEntry]? = nil
}

struct PersonaProfile: Codable, Identifiable, Equatable, Sendable {
    var id = UUID()
    var name = ""
    var description = ""
    var basic = ""
    var systemPrompt = ""
    var independentPrompt = ""
    var independentEnabled = true
    var instruction = ""
    var instructionEnabled = true
    var appendTime = false
    var memoryEnabled = false
    var recallPast = false
    var memoryCount = 8
    /// 旧字段保留兼容存档；注入不再按条数截断世界书（见 injectionText）。
    var worldBookCount = 8
    var globalInjectionType: GlobalInjectionType = .identity
    // 以下均为可选字段，旧存档缺键时按 nil 解码，不丢整库。
    var voiceId: String? = nil
    var voiceName: String? = nil
    var proactiveVoice: Bool? = nil
    var proactiveImage: Bool? = nil
    var proactiveVoiceFrequency: ProactiveFrequency? = nil
    var proactiveImageFrequency: ProactiveFrequency? = nil
    /// 「TA的小手机」日记/动态（本地生成，只存本机人设配置，不注入聊天上下文）。
    /// 可选字段，旧存档缺键按 nil 解码。
    var phoneEntries: [PhoneDiaryEntry]? = nil
    /// 自主模式：主人离线没对话时人设也能自己写笔记/日记/假微信消息。
    /// 可选字段，旧存档缺键按 nil 解码（默认关）。
    var autonomousMode: Bool? = nil
    /// 自主生成间隔（小时），预设 1/3/6/12/24，也可自定义分钟（5 分钟–7 天），默认 6。
    var autonomousIntervalHours: Double? = nil
    /// 会话自主聊天：按频率在当前会话主动发一条。旧存档缺键默认关。
    var chatAutonomousMode: Bool? = nil
    /// 会话自主聊天频率（分钟），预设 15/30/60/180/360，也可自定义（1 分钟–7 天），默认 60。
    var chatAutonomousIntervalMinutes: Double? = nil
    /// 给 AI 锁手机权利：开关只授权，不立即锁；AI 自己决定锁时才在 AmoreChat 内出锁卡。默认关。
    var appLockMode: Bool? = nil
    /// 旧白名单字段仅保留存档兼容（iOS 锁不了其他 App，不再读写）。
    var appLockWhitelistIDs: [String]? = nil

    var autonomousEnabled: Bool {
        get { autonomousMode ?? false }
        set { autonomousMode = newValue }
    }
    var autonomousInterval: Double {
        get {
            return min(max(autonomousIntervalHours ?? 6, 5.0 / 60), 24 * 7)
        }
        set { autonomousIntervalHours = min(max(newValue, 5.0 / 60), 24 * 7) }
    }

    var chatAutonomousEnabled: Bool {
        get { chatAutonomousMode ?? false }
        set { chatAutonomousMode = newValue }
    }
    var chatAutonomousInterval: Double {
        get {
            return min(max(chatAutonomousIntervalMinutes ?? 60, 1), 60 * 24 * 7)
        }
        set { chatAutonomousIntervalMinutes = min(max(newValue, 1), 60 * 24 * 7) }
    }
    var appLockEnabled: Bool {
        get { appLockMode ?? false }
        set { appLockMode = newValue }
    }

    var proactiveVoiceEnabled: Bool {
        get { proactiveVoice ?? false }
        set { proactiveVoice = newValue }
    }
    var proactiveImageEnabled: Bool {
        get { proactiveImage ?? false }
        set { proactiveImage = newValue }
    }
    var voiceFrequency: ProactiveFrequency {
        get { proactiveVoiceFrequency ?? .occasional }
        set { proactiveVoiceFrequency = newValue }
    }
    var imageFrequency: ProactiveFrequency {
        get { proactiveImageFrequency ?? .occasional }
        set { proactiveImageFrequency = newValue }
    }
    var selectedVoice: VoiceOption? {
        guard let voiceId, !voiceId.isEmpty else { return nil }
        return VoiceOption(id: voiceId, name: voiceName ?? voiceId, provider: nil,
                           previewUrl: nil, gender: nil, language: nil, model: nil)
    }
}

struct ContextLibrary: Codable, Equatable, Sendable {
    var personas: [PersonaProfile] = []
    var worldBooks: [WorldBook] = []
    var selectedPersonaID: UUID?

    var selectedPersona: PersonaProfile? {
        guard let id = selectedPersonaID else { return nil }
        return personas.first { $0.id == id }
    }

    /// includeAppLock 只主聊天传 true；自主/小手机/结构化请求不注入锁权利，
    /// 避免标记漏进日记/假微信/卡片文案。
    func injectionText(query: String, sessions: [ChatSession], currentSessionID: UUID?,
                       now: Date = .now, includeAppLock: Bool = false,
                       includeWorldBooks: Bool = true) -> String? {
        var parts: [String] = []
        if let p = selectedPersona {
            var block = ""
            if !p.name.trimmed.isEmpty { block += "人设名称：\(p.name.trimmed)\n" }
            if !p.description.trimmed.isEmpty { block += "简介：\(p.description.trimmed)\n" }
            if !p.basic.trimmed.isEmpty { block += "基础设定：\n\(p.basic.trimmed)\n" }
            if !p.systemPrompt.trimmed.isEmpty { block += "系统提示词：\n\(p.systemPrompt.trimmed)\n" }
            if p.independentEnabled && !p.independentPrompt.trimmed.isEmpty {
                block += "独立对话系统提示：\n\(p.independentPrompt.trimmed)\n"
            }
            if p.instructionEnabled && !p.instruction.trimmed.isEmpty {
                block += "指令注入：\n\(p.instruction.trimmed)\n"
            }
            if !block.trimmed.isEmpty {
                let label = p.globalInjectionType == .auto ? "人设" : "人设（\(p.globalInjectionType.title)）"
                parts.append("【\(label)】\n\(block.trimmed)")
            }
            if p.appendTime {
                let formatter = DateFormatter()
                formatter.locale = Locale.current
                formatter.dateFormat = "yyyy-MM-dd HH:mm:ss ZZZZZ"
                parts.append("【当前时间】\n\(formatter.string(from: now))")
            }
            if p.memoryEnabled, p.recallPast, p.memoryCount > 0 {
                let memory = recall(query: query, sessions: sessions.filter { $0.personaID == p.id }, current: currentSessionID,
                                    count: min(max(p.memoryCount, 1), 50))
                if !memory.isEmpty {
                    parts.append("【长期记忆（来自本机过去对话）】\n" + memory.joined(separator: "\n\n"))
                }
            }
        }
        // 锁手机权利：开关只是授权，锁不锁由 AI 自己决定；决定锁才写标记触发锁卡。
        if includeAppLock, let p = selectedPersona, p.appLockEnabled {
            parts.append("【锁手机权利】\n主人已把锁手机的权利交给你，但这不等于现在就锁。"
                + "只有你按人设和当下情况自己决定要锁时，才在回复末尾单独一行写 [[锁手机]]；"
                + "不想锁就不要写，也不要每条都锁。决定锁后 AmoreChat 出锁卡，"
                + "主人已授权屏幕时间时其他应用会被系统盾拦下十分钟。")
        }
        // 主动图片走提示词注入：让支持图片的模型按频率在回复里附图；
        // 不支持时客户端回复后另行请求图片接口（见 App 主动输出处理）。
        if let p = selectedPersona, p.proactiveImageEnabled, p.imageFrequency != .never {
            let cadence: String
            switch p.imageFrequency {
            case .never: cadence = ""
            case .occasional: cadence = "偶尔（大约每四条回复一次）"
            case .often: cadence = "经常（大约每两条回复一次）"
            case .always: cadence = "每条回复都"
            }
            parts.append("【主动图片】\n\(cadence)在回复中附带一张与当前场景相关的图片"
                + "（用 Markdown 图片语法 ![描述](图片URL) 给出真实可访问的图片 URL）；"
                + "无法生成图片时不要编造 URL，正常文字回复即可。")
        }
        // 人设引擎关键记忆条（上限 20，本地规则提取维护）；核心短版已在
        // 内置系统提示词里，这里只带关键条不重复。
        // 记忆只归当前人设且其开关开着才注入；没选/关了/旧会话一律不带，防串人设串账号。
        if let p = selectedPersona, p.memoryEnabled {
            let own = sessions.filter { $0.personaID == p.id }
            if let ledger = PersonaEngine.injection(sessions: own, personaID: p.id, includeCore: false) {
                parts.append(ledger)
            }
            let ledger = PersonaEngine.refreshLedger(sessions: own, personaID: p.id)
            // fix52：建图+子图召回合并下沉 C++（amore_memory_graph_prompt）；
            // 失败回退原 build+promptText，注入文本等价。
            if let core = AmoreCore.memoryGraphPrompt(
                personaName: p.name, sessions: own, ledger: ledger, query: query) {
                if let graphText = core.prompt { parts.append(graphText) }
            } else {
                let graph = MemoryGraphBuilder.build(
                    personaName: p.name, sessions: own, ledger: ledger)
                if let graphText = MemoryGraphBuilder.promptText(graph: graph, query: query) {
                    parts.append(graphText)
                }
            }
        }
        // 世界书百分百注入：启用的书全部进入，不按本数/条数截断、不丢启用条目；
        // 有条目的书注入全部常驻条目 + 关键词命中条目（常驻在前、命中数多在前
        // 做相关性排序），无条目的书全文常驻。
        for book in worldBooks where includeWorldBooks && book.enabled {
            let name = book.name.trimmed.isEmpty ? "世界书" : "世界书：\(book.name.trimmed)"
            let desc = book.description.trimmed.isEmpty ? "" : "简介：\(book.description.trimmed)\n"
            if let entries = book.entries, !entries.isEmpty {
                // fix52：触发选择下沉 C++；失败回退原 filter+sorted。
                let hit: [WorldBookEntry]
                if let indices = AmoreCore.memoryWorldbookSelect(
                    query: query, entries: entries),
                   indices.allSatisfy({ entries.indices.contains($0) }) {
                    hit = indices.map { entries[$0] }
                } else {
                    hit = entries.filter { $0.isTriggered(by: query) }
                        .sorted { a, b in
                            if a.constant != b.constant { return a.constant }
                            let hitsA = a.keywords.filter { query.contains($0) }.count
                            let hitsB = b.keywords.filter { query.contains($0) }.count
                            return hitsA > hitsB
                        }
                }
                guard !hit.isEmpty else { continue }
                let body = hit.map { entry -> String in
                    entry.title.trimmed.isEmpty ? entry.content.trimmed
                        : "【条目：\(entry.title.trimmed)】\n\(entry.content.trimmed)"
                }.joined(separator: "\n\n")
                parts.append("【\(name)】\n\(desc)\(body)")
            } else if !book.content.trimmed.isEmpty {
                parts.append("【\(name)】\n\(desc)\(book.content.trimmed)")
            }
        }
        // 不截断：人设全文 + 世界书全文每轮完整进入 system 上下文。
        let joined = parts.joined(separator: "\n\n").trimmed
        return joined.isEmpty ? nil : joined
    }

    private func recall(query: String, sessions: [ChatSession], current: UUID?, count: Int) -> [String] {
        // fix52：召回主路径下沉 C++（amore_memory_recall_ios，中文二元组分词+
        // 子串匹配打分）；失败回退原实现。
        if let core = AmoreCore.memoryRecall(query: query, sessions: sessions,
                                             currentSessionID: current, count: count) {
            return core
        }
        let words = tokens(query)
        guard !words.isEmpty else { return [] }
        struct Hit { let score: Int; let text: String }
        var hits: [Hit] = []
        var scanned = 0
        for session in sessions {
            for message in session.messages.reversed() {
                guard message.role == .user || message.role == .assistant else { continue }
                let text = message.content.trimmed
                guard !text.isEmpty, text.count <= 12_000 else { continue }
                scanned += text.utf8.count
                if scanned > 3_000_000 { break }
                var score = words.reduce(0) { $0 + (text.localizedCaseInsensitiveContains($1) ? 1 : 0) }
                if session.id == current { score -= 1 }
                guard score > 0 else { continue }
                let role = message.role == .user ? "用户" : "助手"
                hits.append(Hit(score: score, text: "\(role)：\(String(text.prefix(1_200)))"))
            }
            if scanned > 3_000_000 { break }
        }
        return hits.sorted { $0.score == $1.score ? $0.text < $1.text : $0.score > $1.score }
            .prefix(count).map(\.text)
    }

    private func tokens(_ text: String) -> [String] {
        // 整词 + 中文二元组一起匹配：中文无空格时整句成词命中率太低，
        // 二元组让「上次答应的猫粮」能召回含「猫粮/答应」的旧消息。
        var result: [String] = []
        var seen = Set<String>()
        let cleaned = text.lowercased().components(separatedBy: CharacterSet.punctuationCharacters
            .union(.whitespacesAndNewlines)).filter { $0.count >= 2 }
        for word in cleaned where seen.insert(String(word.prefix(24))).inserted {
            result.append(String(word.prefix(24)))
        }
        for topic in MemoryGraphBuilder.topics(in: text) where seen.insert(topic).inserted {
            result.append(topic)
        }
        return Array(result.prefix(40))
    }
}

@MainActor
@Observable
final class ContextLibraryStore {
    static let shared = ContextLibraryStore()
    private static let key = "amore.contextLibrary.v1"

    private(set) var library: ContextLibrary

    private init() {
        if let data = UserDefaults.standard.data(forKey: Self.key),
           let value = try? JSONDecoder().decode(ContextLibrary.self, from: data) {
            library = value
        } else {
            library = ContextLibrary()
        }
    }

    func replace(_ value: ContextLibrary) {
        // 无变化不赋值/不写盘：避免整库观察者（主题 config 等）无谓失效。
        guard value != library else { return }
        let personaChanged = value.selectedPersonaID != library.selectedPersonaID
        library = value
        if let data = try? JSONEncoder().encode(value) { UserDefaults.standard.set(data, forKey: Self.key) }
        if personaChanged { ThemeManager.shared.refreshActiveCategory() }
    }

    func save() { replace(library) }
}

private extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}