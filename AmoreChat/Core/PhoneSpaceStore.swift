import Foundation
import Observation

/// 「小手机」页一条日记/动态。我的日记存 PhoneSpaceStore，
/// TA 的日记/动态存当前人设配置（PersonaProfile.phoneEntries），均只在本机。
struct PhoneDiaryEntry: Codable, Identifiable, Equatable, Sendable {
    var id = UUID()
    /// "日记" / "动态"；可选以兼容旧数据，缺省按日记显示。
    var kind: String? = nil
    var title = ""
    var body = ""
    var createdAt = Date.now
    var updatedAt = Date.now

    var kindTitle: String { kind ?? "日记" }
}

struct PhoneTodoItem: Codable, Identifiable, Equatable, Sendable {
    var id = UUID()
    var title = ""
    var done = false
    var createdAt = Date.now
}

/// 我的小手机本地数据：日记 / 待办 / 专属空间便签，UserDefaults JSON 落盘。
struct PhoneSpaceData: Codable, Equatable, Sendable {
    var diary: [PhoneDiaryEntry] = []
    var todos: [PhoneTodoItem] = []
    var spaceNote = ""
}

@MainActor
@Observable
final class PhoneSpaceStore {
    static let shared = PhoneSpaceStore()
    private static let key = "amore.phoneSpace.v1"

    var data: PhoneSpaceData {
        didSet { save() }
    }

    private init() {
        if let raw = UserDefaults.standard.data(forKey: Self.key),
           let value = try? JSONDecoder().decode(PhoneSpaceData.self, from: raw) {
            data = value
        } else {
            data = PhoneSpaceData()
        }
    }

    private func save() {
        if let raw = try? JSONEncoder().encode(data) {
            UserDefaults.standard.set(raw, forKey: Self.key)
        }
    }

    // MARK: - 我的日记

    func upsertDiary(_ entry: PhoneDiaryEntry) {
        var value = entry
        value.updatedAt = .now
        if let index = data.diary.firstIndex(where: { $0.id == value.id }) {
            data.diary[index] = value
        } else {
            data.diary.insert(value, at: 0)
        }
    }

    func deleteDiary(_ id: UUID) {
        data.diary.removeAll { $0.id == id }
    }

    // MARK: - 待办

    func addTodo(_ title: String) {
        let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        data.todos.insert(PhoneTodoItem(title: clean), at: 0)
    }

    func toggleTodo(_ id: UUID) {
        guard let index = data.todos.firstIndex(where: { $0.id == id }) else { return }
        data.todos[index].done.toggle()
    }

    func renameTodo(_ id: UUID, title: String) {
        let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty,
              let index = data.todos.firstIndex(where: { $0.id == id }) else { return }
        data.todos[index].title = clean
    }

    func deleteTodo(_ id: UUID) {
        data.todos.removeAll { $0.id == id }
    }
}

/// TA 的手机本地文案生成：只用本机模板 + 人设名/简介拼一条，
/// 不请求模型、不上传；生成结果由调用方存回人设配置。
enum PhonePersonaCopy {
    static func makeEntry(persona: PersonaProfile, now: Date = .now) -> PhoneDiaryEntry {
        let name = persona.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let displayName = name.isEmpty ? "我" : name
        let hour = Calendar.current.component(.hour, from: now)
        let moment: String
        switch hour {
        case 5..<9: moment = "清晨"
        case 9..<12: moment = "上午"
        case 12..<14: moment = "午间"
        case 14..<18: moment = "下午"
        case 18..<23: moment = "夜里"
        default: moment = "深夜"
        }
        let intro = persona.description.trimmingCharacters(in: .whitespacesAndNewlines)
        let introHint = intro.isEmpty ? "" : "（\(String(intro.prefix(24)))）"
        let diaryBodies = [
            "\(moment)把手机翻出来看了一眼，又想起你了。今天也要好好跟你说话。",
            "写给自己的小记：\(moment)的风很轻，心情也跟着轻了一点。要是你在就好了。",
            "\(moment)偷偷记一笔——刚才发了会儿呆，脑子里全是和你聊过的话。",
            "今天的\(moment)过得慢慢的。把想说的话先存在这里，等你来再慢慢讲给你听。",
            "\(moment)给自己泡了杯热的，坐在窗边想了想你。嗯，还是想你。",
        ]
        let dynamicBodies = [
            "\(moment)打卡：\(displayName)在线，想你了，来聊天呀。",
            "刚把\(moment)的心情整理好，就差你来戳一下我了。",
            "\(moment)小动态：今天也要做你专属的那个人。",
            "手机电量满格，心情也满格。\(moment)等你消息中。",
        ]
        let isDynamic = Bool.random()
        let body = (isDynamic ? dynamicBodies : diaryBodies).randomElement() ?? diaryBodies[0]
        return PhoneDiaryEntry(
            kind: isDynamic ? "动态" : "日记",
            title: isDynamic ? "\(displayName)的动态\(introHint)" : "\(moment)小记",
            body: body,
            createdAt: now,
            updatedAt: now)
    }
}

/// 小手机内置 app 的本地数据：任务勾选 / 钱包流水 / 收藏 / 小号分身 /
/// 记忆墙 / 营养小票 / 音乐喜好。全部只存本机 UserDefaults，可增删改。
struct MiniPhoneCheckItem: Codable, Identifiable, Equatable, Sendable {
    var id = UUID()
    var title = ""
    var done = false
}

struct MiniPhoneWalletEntry: Codable, Identifiable, Equatable, Sendable {
    var id = UUID()
    var title = ""
    /// 正数收入、负数支出（元）。
    var amount: Double = 0
    var createdAt = Date.now
}

struct MiniPhoneMemoryNote: Codable, Identifiable, Equatable, Sendable {
    var id = UUID()
    var text = ""
    var createdAt = Date.now
}

struct MiniPhoneNutritionEntry: Codable, Identifiable, Equatable, Sendable {
    var id = UUID()
    var name = ""
    var kcal: Int = 0
    var createdAt = Date.now
}

struct MiniPhoneLocalData: Codable, Equatable, Sendable {
    var tasks: [MiniPhoneCheckItem] = []
    var wallet: [MiniPhoneWalletEntry] = []
    var favorites: [String] = []
    var clones: [String] = []
    var activeClone: String? = nil
    var memoryNotes: [MiniPhoneMemoryNote] = []
    var nutrition: [MiniPhoneNutritionEntry] = []
    var musicLikes: [String] = []

    /// 新安装默认空白；旧版本已保存的数据仍由 MiniPhoneLocalStore 解码保留。
    static var seeded: MiniPhoneLocalData { MiniPhoneLocalData() }
}

@MainActor
@Observable
final class MiniPhoneLocalStore {
    static let shared = MiniPhoneLocalStore()
    private static let key = "amore.miniPhone.local.v1"

    var data: MiniPhoneLocalData {
        didSet { save() }
    }

    private init() {
        if let raw = UserDefaults.standard.data(forKey: Self.key),
           let value = try? JSONDecoder().decode(MiniPhoneLocalData.self, from: raw) {
            data = value
        } else {
            data = .seeded
        }
    }

    private func save() {
        if let raw = try? JSONEncoder().encode(data) {
            UserDefaults.standard.set(raw, forKey: Self.key)
        }
    }

    var walletBalance: Double { data.wallet.reduce(0) { $0 + $1.amount } }
    var todayKcal: Int {
        data.nutrition
            .filter { Calendar.current.isDateInToday($0.createdAt) }
            .reduce(0) { $0 + $1.kcal }
    }
}
