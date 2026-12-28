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

    func injectionText(query: String, sessions: [ChatSession], currentSessionID: UUID?,
                       now: Date = .now) -> String? {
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
                let memory = recall(query: query, sessions: sessions, current: currentSessionID,
                                    count: min(max(p.memoryCount, 1), 50))
                if !memory.isEmpty {
                    parts.append("【长期记忆（来自本机过去对话）】\n" + memory.joined(separator: "\n\n"))
                }
            }
        }
        // 世界书百分百注入：启用的书全部进入，不按本数/条数截断；
        // 有条目的书注入全部常驻条目 + 关键词命中条目，无条目的书全文常驻。
        for book in worldBooks where book.enabled {
            let name = book.name.trimmed.isEmpty ? "世界书" : "世界书：\(book.name.trimmed)"
            let desc = book.description.trimmed.isEmpty ? "" : "简介：\(book.description.trimmed)\n"
            if let entries = book.entries, !entries.isEmpty {
                let hit = entries.filter { $0.isTriggered(by: query) }
                // 全书正文与条目并存时正文常驻；导入的书正文是条目的拼接，避免重复注入。
                let main = book.content.trimmed
                let copied = entries.contains { !$0.content.trimmed.isEmpty && main.contains($0.content.trimmed) }
                let extra = main.isEmpty || copied ? [] : [main]
                guard !hit.isEmpty || !extra.isEmpty else { continue }
                let body = (extra + hit.map { entry -> String in
                    entry.title.trimmed.isEmpty ? entry.content.trimmed
                        : "【条目：\(entry.title.trimmed)】\n\(entry.content.trimmed)"
                }).joined(separator: "\n\n")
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
        let cleaned = text.lowercased().components(separatedBy: CharacterSet.punctuationCharacters
            .union(.whitespacesAndNewlines)).filter { $0.count >= 2 }.prefix(30)
        if !cleaned.isEmpty { return cleaned.map { String($0.prefix(24)) } }
        let chars = Array(text.lowercased())
        if chars.count <= 2 { return chars.isEmpty ? [] : [String(chars)] }
        return (0..<(chars.count - 1)).prefix(30).map { String(chars[$0...$0 + 1]) }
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