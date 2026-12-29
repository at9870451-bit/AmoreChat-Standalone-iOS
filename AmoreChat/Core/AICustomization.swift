import Foundation
import Observation
import SwiftUI
import UIKit

/// AI 改小手机 / AI 改主题的数据层：
/// 内置系统提示词要求当前模型只输出结构化 JSON，本文件负责解析、校验、
/// 本地持久化（UserDefaults）与把主题规格展开成现有主题文档。
/// 模型调用走 ChatController.structuredReply（现有当前模型通道，不新造鉴权）。

// MARK: - 小手机假 app

struct MiniPhoneChatLine: Codable, Equatable, Sendable {
    var name: String = ""
    var text: String = ""
    var time: String? = nil
}

/// 假 app 的本地页面内容。字段全可选，模型少给字段也能兜底渲染。
struct MiniPhoneAppContent: Codable, Equatable, Sendable {
    var title: String? = nil
    var body: String? = nil
    var items: [String]? = nil
    var messages: [MiniPhoneChatLine]? = nil
    var city: String? = nil
    var temperature: String? = nil
    var condition: String? = nil
    var dateText: String? = nil
}

struct MiniPhoneApp: Codable, Identifiable, Equatable, Sendable {
    var id = UUID()
    var name: String
    /// SF Symbols 名（解析时校验，非法回退 app 图标）。
    var icon: String
    /// wechat / weather / date / note / music / wallet / task / list / generic …
    var type: String
    var content: MiniPhoneAppContent
    /// grid（默认图标）/ widget（桌面宽小组件）/ dock（底部 dock）。
    var layout: String
    var createdAt = Date.now
}

@MainActor
@Observable
final class MiniPhoneAppStore {
    static let shared = MiniPhoneAppStore()
    private static let key = "amore.miniPhone.apps.v1"

    private(set) var apps: [MiniPhoneApp] = [] {
        didSet { save() }
    }

    private init() {
        if let raw = UserDefaults.standard.data(forKey: Self.key),
           let value = try? JSONDecoder().decode([MiniPhoneApp].self, from: raw) {
            apps = value
        }
    }

    private func save() {
        if let raw = try? JSONEncoder().encode(apps) {
            UserDefaults.standard.set(raw, forKey: Self.key)
        }
    }

    /// 新增（同名同类型视为更新，避免重试生成出重复图标），上限 60 个。
    func add(_ newApps: [MiniPhoneApp]) {
        var next = apps
        for app in newApps {
            if let index = next.firstIndex(where: { $0.name == app.name && $0.type == app.type }) {
                var updated = app
                updated.id = next[index].id
                updated.createdAt = next[index].createdAt
                next[index] = updated
            } else {
                next.append(app)
            }
        }
        apps = Array(next.prefix(60))
    }

    func remove(_ id: UUID) {
        apps.removeAll { $0.id == id }
    }

    /// 笔记等本地页编辑回写。
    func updateBody(_ id: UUID, body: String) {
        guard let index = apps.firstIndex(where: { $0.id == id }) else { return }
        apps[index].content.body = body
    }

    /// 任务/清单类本地页勾选与增删回写。
    func updateItems(_ id: UUID, items: [String]) {
        guard let index = apps.firstIndex(where: { $0.id == id }) else { return }
        apps[index].content.items = items
    }

    /// 通用页编辑 / 刷新生成回写（保留 id/名字/布局，只换内容与图标）。
    func updateContent(_ id: UUID, content: MiniPhoneAppContent, icon: String? = nil) {
        guard let index = apps.firstIndex(where: { $0.id == id }) else { return }
        apps[index].content = content
        if let icon { apps[index].icon = icon }
    }
}

// MARK: - AI 主题规格

/// 模型输出的主题规格；展开成 ThemeJSONValue 文档后走 ThemeManager.applyDocument，
/// 与编辑器保存的自定义主题同一条路（category = diy，存自定义区）。
struct AIThemeSpec: Codable, Equatable, Sendable {
    var name: String = "AI 自定义主题"
    var isDark: Bool? = nil
    /// 背景渐变色（#RRGGBB，2-4 个）。
    var background: [String]? = nil
    var primary: String? = nil
    var accent: String? = nil
    var text: String? = nil
    var muted: String? = nil
    var card: String? = nil
    var userBubble: String? = nil
    var assistantBubble: String? = nil
    /// 气泡圆角 0-36。
    var bubbleRadius: Double? = nil
    /// solid / dashed / none / glow。
    var borderStyle: String? = nil
    var borderWidth: Double? = nil
    /// snow / fireworks / clouds / petals / leaves / neon / gold / dots / none。
    var particle: String? = nil
    /// 像素小人挂件：14 个内置主题 category 之一。
    var pendant: String? = nil
}

struct SavedAITheme: Codable, Identifiable, Equatable, Sendable {
    var id = UUID()
    var spec: AIThemeSpec
    var createdAt = Date.now
    var name: String { spec.name }
}

@MainActor
@Observable
final class AIThemeStore {
    static let shared = AIThemeStore()
    private static let key = "amore.aiThemes.v1"

    private(set) var themes: [SavedAITheme] = [] {
        didSet { save() }
    }

    private init() {
        if let raw = UserDefaults.standard.data(forKey: Self.key),
           let value = try? JSONDecoder().decode([SavedAITheme].self, from: raw) {
            themes = value
        }
    }

    private func save() {
        if let raw = try? JSONEncoder().encode(themes) {
            UserDefaults.standard.set(raw, forKey: Self.key)
        }
    }

    /// 存入自定义区（同名覆盖），上限 30 个，返回保存后的条目。
    @discardableResult
    func save(_ spec: AIThemeSpec) -> SavedAITheme {
        var next = themes
        if let index = next.firstIndex(where: { $0.name == spec.name }) {
            next[index].spec = spec
            themes = next
            return next[index]
        }
        let saved = SavedAITheme(spec: spec)
        next.insert(saved, at: 0)
        themes = Array(next.prefix(30))
        return saved
    }

    func remove(_ id: UUID) {
        themes.removeAll { $0.id == id }
    }
}

/// 当前 AI（diy）主题的运行时附加项：粒子 / 边框样式 / 像素小人，
/// 从已应用主题文档的附加键读取（文档随主题一起持久化，重启仍在）。
@MainActor
enum AIThemeRuntime {
    private static func extra(_ key: String) -> String? {
        guard ThemeManager.shared.activeCategory == "diy",
              let raw = ThemeManager.shared.currentDocument?.dictionary?[key],
              case let .string(value) = raw else { return nil }
        return value
    }

    static var particle: String? { extra("amoreAIParticle") }
    static var borderStyle: String? { extra("amoreAIBorderStyle") }

    /// 当前应显示的像素小人 category：内置主题用自身，AI 主题用 pendant。
    static var pendantCategory: String? {
        if let category = ThemeManager.shared.activeCategory,
           PixelFigureSpec.all[category] != nil {
            return category
        }
        if let pendant = extra("amoreAIPendant"),
           PixelFigureSpec.all[pendant] != nil {
            return pendant
        }
        return ThemeManager.shared.activeCategory
    }
}

// MARK: - 提示词与解析

enum AICustomizeError: LocalizedError {
    case emptyReply
    case invalidJSON
    case noApps
    case invalidTheme

    var errorDescription: String? {
        switch self {
        case .emptyReply: return "模型没有返回内容，请重试。"
        case .invalidJSON: return "模型返回的不是有效 JSON，没能解析，请重试（可以把需求写得更具体一点）。"
        case .noApps: return "模型没有生成任何 app，请换个说法重试。"
        case .invalidTheme: return "模型生成的主题不完整（缺配色等），请重试。"
        }
    }
}

enum AICustomize {
    /// AI 改小手机的内置系统提示词：只输出结构化 JSON。
    static let miniPhoneSystemPrompt = """
    你是 AmoreChat「小手机」桌面定制助手。用户会描述想在小手机桌面上添加的 app，\
    你只输出一个 JSON 对象，不要解释、不要 markdown 代码块、不要任何 JSON 之外的文字。
    JSON 结构严格如下：
    {"apps":[{"name":"微信","icon":"message.fill","type":"wechat","layout":"grid",\
    "content":{"title":"微信","body":"","items":["通讯录","发现"],\
    "messages":[],\
    "city":"","temperature":"","condition":"","dateText":""}}]}
    规则：
    1. apps 数组 1-4 个；name 是桌面图标下显示的短名字（不超过 6 个字）。
    2. icon 只能填 SF Symbols 图标名，如 message.fill、cloud.sun.fill、calendar、note.text、\
    music.note、wallet.pass.fill、checklist、heart.fill、star.fill、camera.fill、map.fill、clock.fill。
    3. type 从 wechat、weather、date、note、music、wallet、task、list、generic 中选最接近的；\
    微信类聊天 app 用 wechat，天气用 weather，日期/日历用 date，笔记/备忘录用 note，\
    其余无法归类的用 generic。
    4. layout 从 grid（普通图标）、widget（桌面宽小组件）中选，默认 grid，不要用 dock（底部栏已去掉）；\
    天气/时钟这类适合 widget。
    5. content 按 type 填：wechat 的 messages 必须填空数组 []，禁止编造小明/阿May等假联系人和假聊天记录，联系人只显示当前真人设；\
    weather 填 city/temperature（如 "22°"）/condition/items（未来几小时或几天，字符串数组）；\
    date 填 dateText/items（日程字符串数组）；note 填 title/body（笔记正文）；\
    music/wallet/task/list/generic 填 title/body/items（列表字符串数组）。
    6. 所有文字用中文，内容贴合用户需求；这是本地假 app 页面，不要声称能联网或登录真实账号。
    """

    /// AI 改主题的内置系统提示词：只输出结构化 JSON。
    static let themeSystemPrompt = """
    你是 AmoreChat 主题设计助手。用户会描述想要的主题风格，你只输出一个 JSON 对象，\
    不要解释、不要 markdown 代码块、不要任何 JSON 之外的文字。
    JSON 结构严格如下：
    {"name":"雪夜玻璃","isDark":true,"background":["#16233F","#24365E","#0E1628"],\
    "primary":"#7FB8E8","accent":"#BFE0FF","text":"#EDF4FF","muted":"#9FB4D8",\
    "card":"#1B2A47","userBubble":"#2E5E8C","assistantBubble":"#1B2A47",\
    "bubbleRadius":22,"borderStyle":"solid","borderWidth":1.2,\
    "particle":"snow","pendant":"amore-knight"}
    规则：
    1. name 是主题名（不超过 10 个字，中文）。
    2. 所有颜色都是 #RRGGBB 十六进制；background 是 2-4 个渐变色；\
    text 与 background/card 必须有足够对比度能看清字；isDark 表示深色主题。
    3. bubbleRadius 是聊天气泡圆角，0-36 的数字。
    4. borderStyle 从 solid、dashed、none、glow 中选；borderWidth 0-3 的数字。
    5. particle 从 snow、fireworks、clouds、petals、leaves、neon、gold、dots、none 中选。
    6. pendant 是像素小人挂件，从 amore-pink、amore-yujie、amore-shaonian、amore-guofeng、\
    amore-cyber、amore-senxi、amore-bazong、amore-xuezhang、amore-gongzi、amore-saibo、\
    amore-knight、amore-vampire、amore-doctor、amore-esports 中选最贴合风格的一个。
    """

    /// 从模型回复里抽出第一个完整 JSON 对象（容忍代码块/前后缀废话与额外大括号）。
    /// 模型 JSON 常见跑偏修复（同安卓）：代码围栏、尾逗号、中文引号。
    static func repairedJSONText(_ raw: String) -> String {
        var text = raw.replacingOccurrences(of: "```json", with: " ")
            .replacingOccurrences(of: "```", with: " ")
        text = text.replacingOccurrences(of: "“", with: "\"")
            .replacingOccurrences(of: "”", with: "\"")
        if let regex = try? NSRegularExpression(pattern: ",\\s*([}\\]])") {
            text = regex.stringByReplacingMatches(
                in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "$1")
        }
        return text
    }

    static func extractJSON(_ raw: String) throws -> Data {
        let trimmed = repairedJSONText(raw).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw AICustomizeError.emptyReply }
        let scalars = Array(trimmed)
        var start = 0
        while start < scalars.count {
            guard scalars[start] == "{" else {
                start += 1
                continue
            }
            var depth = 0
            var inString = false
            var escaped = false
            var i = start
            while i < scalars.count {
                let c = scalars[i]
                if inString {
                    if escaped {
                        escaped = false
                    } else if c == "\\" {
                        escaped = true
                    } else if c == "\"" {
                        inString = false
                    }
                } else {
                    if c == "\"" {
                        inString = true
                    } else if c == "{" {
                        depth += 1
                    } else if c == "}" {
                        depth -= 1
                        if depth == 0 {
                            let candidate = Data(String(scalars[start...i]).utf8)
                            if (try? JSONSerialization.jsonObject(with: candidate)) != nil {
                                return candidate
                            }
                            break
                        }
                    }
                }
                i += 1
            }
            start += 1
        }
        throw AICustomizeError.invalidJSON
    }

    private static let knownTypes: Set<String> = [
        "wechat", "weather", "date", "note", "music", "wallet", "task", "list", "generic",
    ]

    // 容错解析（同安卓 parseAiPhoneApps）：{"apps":[...]}、顶层 [...]、单个 app 对象、
    // {"data":{"apps":[...]}}、字段别名 title/label、content 是字符串、items 是对象数组、
    // 数字写成数字类型等都不再整批失败。此前 iOS 用严格 Decodable，同一模型安卓能建微信、苹果报 JSON 不行。
    private static func stringValue(_ value: Any?) -> String? {
        switch value {
        case let text as String:
            let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return clean.isEmpty ? nil : clean
        case let number as NSNumber:
            return number.stringValue
        default:
            return nil
        }
    }

    private static func stringList(_ value: Any?) -> [String]? {
        switch value {
        case let list as [Any]:
            let items = list.compactMap { item -> String? in
                if let text = stringValue(item) { return text }
                if let dict = item as? [String: Any] {
                    // items 写成 [{title,subtitle,time}] 时拼成一行展示。
                    let parts = ["title", "name", "subtitle", "time", "body", "text"]
                        .compactMap { stringValue(dict[$0]) }
                    return parts.isEmpty ? nil : parts.joined(separator: " · ")
                }
                return nil
            }
            return items.isEmpty ? nil : items
        case let text as String:
            let items = text.components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            return items.isEmpty ? nil : items
        default:
            return nil
        }
    }

    private static func appFromObject(_ dict: [String: Any]) -> MiniPhoneApp? {
        let contentDict = dict["content"] as? [String: Any] ?? [:]
        guard let name = stringValue(dict["name"]) ?? stringValue(dict["title"])
                ?? stringValue(dict["label"]) ?? stringValue(contentDict["title"]) else { return nil }
        var content = MiniPhoneAppContent()
        content.title = stringValue(contentDict["title"]) ?? stringValue(dict["title"]) ?? name
        content.body = stringValue(contentDict["body"]) ?? stringValue(dict["body"])
            ?? stringValue(dict["content"])
        content.items = stringList(contentDict["items"]) ?? stringList(dict["items"])
        content.city = stringValue(contentDict["city"]) ?? stringValue(dict["city"])
        content.temperature = stringValue(contentDict["temperature"])
            ?? stringValue(contentDict["temp"]) ?? stringValue(dict["temperature"])
        content.condition = stringValue(contentDict["condition"]) ?? stringValue(dict["condition"])
        content.dateText = stringValue(contentDict["dateText"]) ?? stringValue(contentDict["date"])
            ?? stringValue(dict["dateText"])
        let rawType = (stringValue(dict["type"]) ?? "").lowercased()
        let type: String
        switch rawType {
        case "wechat", "chat": type = "wechat"
        case "weather": type = "weather"
        case "date", "calendar": type = "date"
        case "note", "notes": type = "note"
        case "music", "wallet", "task", "list", "generic": type = rawType
        default:
            if name.contains("微信") || name.contains("聊天") { type = "wechat" }
            else if name.contains("天气") { type = "weather" }
            else if name.contains("日历") || name.contains("日期") { type = "date" }
            else if name.contains("笔记") || name.contains("备忘") { type = "note" }
            else if name.contains("音乐") { type = "music" }
            else if name.contains("钱包") { type = "wallet" }
            else { type = "generic" }
        }
        if type == "wechat" { content.messages = [] } // 不存假联系人/假记录
        let layout = stringValue(dict["layout"]) == "widget" ? "widget" : "grid"
        return MiniPhoneApp(
            name: String(name.prefix(8)),
            icon: validSymbol(stringValue(dict["icon"])) ?? defaultIcon(for: type),
            type: type, content: content, layout: layout)
    }

    static func parseMiniPhoneApps(_ raw: String) throws -> [MiniPhoneApp] {
        let cleaned = repairedJSONText(raw)
        guard !cleaned.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw AICustomizeError.emptyReply
        }
        var objects: [[String: Any]] = []
        var arrays: [[Any]] = []
        if let data = try? extractJSON(cleaned),
           let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
            objects.append(root)
            for key in ["apps", "app", "data", "list", "items"] {
                if let list = root[key] as? [Any] { arrays.append(list) }
                if let nested = root[key] as? [String: Any] {
                    objects.append(nested)
                    if let list = nested["apps"] as? [Any] { arrays.append(list) }
                }
            }
        }
        // 顶层数组 [...]：抠第一个完整数组试解析。
        if let start = cleaned.firstIndex(of: "[") {
            var depth = 0, inString = false, escaped = false
            var index = start
            while index < cleaned.endIndex {
                let c = cleaned[index]
                if inString {
                    if escaped { escaped = false }
                    else if c == "\\" { escaped = true }
                    else if c == "\"" { inString = false }
                } else if c == "\"" { inString = true }
                else if c == "[" { depth += 1 }
                else if c == "]" {
                    depth -= 1
                    if depth == 0 {
                        let slice = String(cleaned[start...index])
                        if let list = (try? JSONSerialization.jsonObject(
                            with: Data(slice.utf8))) as? [Any] {
                            arrays.append(list)
                        }
                        break
                    }
                }
                index = cleaned.index(after: index)
            }
        }
        var apps: [MiniPhoneApp] = []
        for list in arrays {
            for item in list.prefix(4) {
                guard let dict = item as? [String: Any],
                      let app = appFromObject(dict),
                      !apps.contains(where: { $0.name == app.name }) else { continue }
                apps.append(app)
            }
            if !apps.isEmpty { break }
        }
        if apps.isEmpty {
            for dict in objects {
                if let app = appFromObject(dict) { apps = [app]; break }
            }
        }
        guard !apps.isEmpty else { throw AICustomizeError.invalidJSON }
        return Array(apps.prefix(4))
    }

    /// SF Symbols 名校验：只收小写字母/数字/点，且系统里真有这个符号。
    static func validSymbol(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 48,
              name.allSatisfy({ $0.isLowercase || $0.isNumber || $0 == "." }),
              UIImage(systemName: name) != nil else { return nil }
        return name
    }

    static func defaultIcon(for type: String) -> String {
        switch type {
        case "wechat": return "message.fill"
        case "weather": return "cloud.sun.fill"
        case "date": return "calendar"
        case "note": return "note.text"
        case "music": return "music.note"
        case "wallet": return "wallet.pass.fill"
        case "task", "list": return "checklist"
        default: return "square.grid.2x2.fill"
        }
    }

    static func parseThemeSpec(_ raw: String) throws -> AIThemeSpec {
        let data = try extractJSON(raw)
        guard var spec = try? JSONDecoder().decode(AIThemeSpec.self, from: data) else {
            throw AICustomizeError.invalidJSON
        }
        spec.name = String(spec.name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(16))
        if spec.name.isEmpty { spec.name = "AI 自定义主题" }
        // 至少要有背景渐变和主色，否则视为生成不完整，让用户重试。
        let background = (spec.background ?? []).filter { ThemeProtocol.validColor($0) }
        guard background.count >= 2, ThemeProtocol.validColor(spec.primary) else {
            throw AICustomizeError.invalidTheme
        }
        spec.background = Array(background.prefix(4))
        return spec
    }

    /// 把主题规格展开成现有主题文档（与预设 JSON 同结构 + 附加键存粒子/边框/挂件）。
    static func themeDocument(from spec: AIThemeSpec) -> ThemeJSONValue {
        let isDark = spec.isDark ?? false
        let background = (spec.background ?? []).filter { ThemeProtocol.validColor($0) }
        let bg = background.count >= 2 ? background : (isDark ? ["#141824", "#1E2436"] : ["#FFF6FA", "#EFF6FF"])
        let primary = valid(spec.primary) ?? "#FF5C9A"
        let accent = valid(spec.accent) ?? primary
        let text = valid(spec.text) ?? (isDark ? "#F2F4FA" : "#2B2B33")
        let muted = valid(spec.muted) ?? (isDark ? "#A7B0C4" : "#7A7A88")
        let card = valid(spec.card) ?? (isDark ? "#1E2436" : "#FFFFFF")
        let userBubble = valid(spec.userBubble) ?? primary
        let assistantBubble = valid(spec.assistantBubble) ?? card
        let radius = min(max(spec.bubbleRadius ?? 22, 0), 36)
        let borderStyle = ["solid", "dashed", "none", "glow"].contains(spec.borderStyle ?? "")
            ? spec.borderStyle! : "solid"
        let borderWidth = borderStyle == "none" ? 0 : min(max(spec.borderWidth ?? 1.2, 0), 3)
        let particle = ["snow", "fireworks", "clouds", "petals", "leaves", "neon", "gold", "dots", "none"]
            .contains(spec.particle ?? "") ? spec.particle! : "none"
        let pendant = PixelFigureSpec.all[spec.pendant ?? ""] != nil ? spec.pendant! : "amore-pink"

        func bubble(bg: String, fg: String) -> ThemeJSONValue {
            .object([
                "bg": .string(bg), "fg": .string(fg),
                "radius": .number(radius), "alpha": .number(0.96),
                "borderWidth": .number(borderWidth), "borderColor": .string(accent),
                "shadow": .number(borderStyle == "glow" ? 8 : 3),
            ])
        }

        var animations: [String: ThemeJSONValue] = [:]
        if particle == "snow" {
            animations["snow"] = .object(["enabled": .bool(true),
                                          "density": .number(30), "speed": .number(1)])
        } else if particle == "fireworks" {
            animations["fireworks"] = .object(["enabled": .bool(true),
                                               "density": .number(12), "speed": .number(1)])
        }

        return .object([
            "schemaVersion": .integer(1),
            "themeName": .string(spec.name),
            "themeVersion": .integer(1),
            "background": .object([
                "type": .string("gradient"),
                "colors": .array(bg.map { .string($0) }),
                "angle": .number(160), "alpha": .number(1), "fit": .string("fill"),
                "perPage": .object([
                    "settings": .object([
                        "type": .string("gradient"),
                        "colors": .array(bg.map { .string($0) }),
                        "angle": .number(160), "alpha": .number(1),
                    ]),
                ]),
            ]),
            "userBubble": bubble(bg: userBubble, fg: isDark ? text : "#FFFFFF"),
            "assistantBubble": bubble(bg: assistantBubble, fg: text),
            "inputBar": .object([
                "bg": .string(card), "fg": .string(text), "placeholder": .string(muted),
                "borderColor": .string(accent), "radius": .number(24),
                "alpha": .number(0.97), "borderWidth": .number(borderWidth),
                "sendBg": .string(primary), "sendFg": .string("#FFFFFF"),
                "caret": .string(primary),
            ]),
            "buttons": .object([
                "primaryBg": .string(primary), "primaryFg": .string("#FFFFFF"),
                "radius": .number(20), "borderWidth": .number(borderWidth),
                "borderColor": .string(accent),
            ]),
            "icons": .object(["tint": .string(accent)]),
            "navigation": .object([
                "bg": .string(card), "fg": .string(text),
                "blur": .number(16), "divider": .string(accent),
                "bottom": .object(["bg": .string(card), "fg": .string(text)]),
                "drawer": .object(["bg": .string(card), "fg": .string(text)]),
            ]),
            "cards": .object([
                "bg": .string(card), "fg": .string(text),
                "radius": .number(24), "borderColor": .string(accent),
                "shadow": .number(6),
            ]),
            "typography": .object([
                "fg": .string(text), "muted": .string(muted),
                "lineHeight": .number(1.35), "fontFamily": .string("sans-serif"),
            ]),
            "glassEffect": .object([
                "enabled": .bool(true), "blur": .number(18),
                "tint": .string(card), "alpha": .number(0.92),
            ]),
            "animations": .object(animations),
            // 附加键：粒子/边框/挂件随主题文档持久化，运行时由 AIThemeRuntime 读取。
            "amoreAIParticle": .string(particle),
            "amoreAIBorderStyle": .string(borderStyle),
            "amoreAIPendant": .string(pendant),
            "amoreAIIsDark": .bool(isDark),
        ])
    }

    private static func valid(_ raw: String?) -> String? {
        ThemeProtocol.validColor(raw) ? raw : nil
    }

    /// 当前人设系统提示（假微信聊天 / 笔记自写共用）：人设设定 + 世界书/记忆注入，
    /// 与聊天页同一份上下文来源；无人设时给通用陪伴口吻。
    @MainActor
    static func personaSystemPrompt(extra: String, query: String,
                                    sessions: [ChatSession], currentSessionID: UUID?) -> String {
        let library = ContextLibraryStore.shared.library
        let persona = library.selectedPersona
        let name = persona?.name.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        var parts: [String] = []
        if let persona, !name.isEmpty {
            parts.append("你是「\(name)」，正在小手机里陪用户。")
            let fields = [persona.description, persona.basic, persona.systemPrompt,
                          persona.instruction]
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            parts.append(contentsOf: fields)
        } else {
            parts.append("你是用户的陪伴助手，正在小手机里陪用户，语气亲切自然。")
        }
        // 人设引擎短版核心与主聊天共用同一套；关键记忆条随 injectionText 进入。
        if PersonaEngine.isEnabled { parts.append(PersonaEngine.core) }
        if let injection = library.injectionText(query: query, sessions: sessions,
                                                 currentSessionID: currentSessionID,
                                                 includeWorldBooks: false),
           !injection.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            parts.append(injection)
        }
        parts.append(extra)
        return parts.joined(separator: "\n\n")
    }
}

// MARK: - 假微信聊天记录（本地持久化）

struct MiniPhoneWeChatMessage: Codable, Identifiable, Equatable, Sendable {
    var id = UUID()
    var fromMe: Bool
    var text: String
    var createdAt = Date.now
    var voiceFileName: String? = nil
    var voiceDuration: Double? = nil
}

/// 假微信每个联系人的对话记录，按「appID|联系人名」存本机。
/// 回复走当前模型 + 当前人设系统提示（见小手机微信页），失败中文提示可重试。
@MainActor
@Observable
final class MiniPhoneWeChatStore {
    static let shared = MiniPhoneWeChatStore()
    private static let key = "amore.miniPhone.wechat.v1"

    private(set) var conversations: [String: [MiniPhoneWeChatMessage]] = [:] {
        didSet { save() }
    }

    private init() {
        if let raw = UserDefaults.standard.data(forKey: Self.key),
           let value = try? JSONDecoder().decode([String: [MiniPhoneWeChatMessage]].self, from: raw) {
            conversations = value
        }
    }

    private func save() {
        if let raw = try? JSONEncoder().encode(conversations) {
            UserDefaults.standard.set(raw, forKey: Self.key)
        }
    }

    private func key(appID: UUID, contact: String) -> String {
        "\(appID.uuidString)|\(contact)"
    }

    /// 只读（视图 body 里调用不写 store）；种子在页面 onAppear 时 seedIfNeeded。
    func messages(appID: UUID, contact: String, seed: String) -> [MiniPhoneWeChatMessage] {
        if let existing = conversations[key(appID: appID, contact: contact)] {
            return existing
        }
        return seed.isEmpty ? [] : [MiniPhoneWeChatMessage(fromMe: false, text: seed)]
    }

    func seedIfNeeded(appID: UUID, contact: String, seed: String) {
        guard conversations[key(appID: appID, contact: contact)] == nil else { return }
        conversations[key(appID: appID, contact: contact)] = seed.isEmpty
            ? [] : [MiniPhoneWeChatMessage(fromMe: false, text: seed)]
    }

    func append(appID: UUID, contact: String, message: MiniPhoneWeChatMessage) {
        var list = conversations[key(appID: appID, contact: contact)] ?? []
        list.append(message)
        conversations[key(appID: appID, contact: contact)] = Array(list.suffix(200))
    }

    /// 旧版按人设名存，迁到人设 ID 键（改名不丢、同名不串）。
    func migrate(appID: UUID, from old: String, to new: String) {
        let oldKey = key(appID: appID, contact: old), newKey = key(appID: appID, contact: new)
        guard oldKey != newKey, conversations[newKey] == nil, let value = conversations[oldKey] else { return }
        conversations[newKey] = value
        conversations.removeValue(forKey: oldKey)
    }
    func update(appID: UUID, contact: String, message: MiniPhoneWeChatMessage) {
        let k = key(appID: appID, contact: contact)
        guard var list = conversations[k], let i = list.firstIndex(where: { $0.id == message.id }) else { return }
        list[i] = message; conversations[k] = list
    }
    func lastPreview(appID: UUID, contact: String, fallback: String) -> String {
        conversations[key(appID: appID, contact: contact)]?.last?.text ?? fallback
    }
}

// MARK: - 笔记条目（用户 + AI 人设自写，本地持久化）

struct MiniPhoneNoteEntry: Codable, Identifiable, Equatable, Sendable {
    var id = UUID()
    var title = ""
    var body = ""
    /// 作者显示名：「我」或当前人设名（AI 自写）。
    var author = "我"
    var isAI = false
    var createdAt = Date.now
    var updatedAt = Date.now
}

/// 笔记 app 的条目库，按 appID 分组；AI 可按人设视角生成笔记存进来，
/// 用户可查看/删除，也可新建编辑自己的笔记。「打开时自动写」开关按 app 存。
@MainActor
@Observable
final class MiniPhoneNoteStore {
    static let shared = MiniPhoneNoteStore()
    private static let key = "amore.miniPhone.notes.v1"
    private static let autoKey = "amore.miniPhone.notes.auto.v1"

    private(set) var entriesByApp: [String: [MiniPhoneNoteEntry]] = [:] {
        didSet { save() }
    }
    private(set) var autoWriteApps: Set<String> = [] {
        didSet {
            UserDefaults.standard.set(Array(autoWriteApps), forKey: Self.autoKey)
        }
    }

    private init() {
        if let raw = UserDefaults.standard.data(forKey: Self.key),
           let value = try? JSONDecoder().decode([String: [MiniPhoneNoteEntry]].self, from: raw) {
            entriesByApp = value
        }
        autoWriteApps = Set(UserDefaults.standard.stringArray(forKey: Self.autoKey) ?? [])
    }

    private func save() {
        if let raw = try? JSONEncoder().encode(entriesByApp) {
            UserDefaults.standard.set(raw, forKey: Self.key)
        }
    }

    /// 只读（视图 body 里调用不写 store）；种子在页面 onAppear 时 seedIfNeeded。
    func entries(appID: UUID, seedTitle: String, seedBody: String) -> [MiniPhoneNoteEntry] {
        if let existing = entriesByApp[appID.uuidString] { return existing }
        if seedTitle.isEmpty && seedBody.isEmpty { return [] }
        return [MiniPhoneNoteEntry(title: seedTitle.isEmpty ? "我的笔记" : seedTitle,
                                   body: seedBody, author: "我", isAI: false)]
    }

    func seedIfNeeded(appID: UUID, seedTitle: String, seedBody: String) {
        guard entriesByApp[appID.uuidString] == nil else { return }
        entriesByApp[appID.uuidString] = entries(appID: appID, seedTitle: seedTitle,
                                                 seedBody: seedBody)
    }

    func upsert(appID: UUID, entry: MiniPhoneNoteEntry) {
        var list = entriesByApp[appID.uuidString] ?? []
        var value = entry
        value.updatedAt = .now
        if let index = list.firstIndex(where: { $0.id == value.id }) {
            list[index] = value
        } else {
            list.insert(value, at: 0)
        }
        entriesByApp[appID.uuidString] = Array(list.prefix(100))
    }

    func remove(appID: UUID, entryID: UUID) {
        entriesByApp[appID.uuidString]?.removeAll { $0.id == entryID }
    }

    func autoWriteEnabled(appID: UUID) -> Bool {
        autoWriteApps.contains(appID.uuidString)
    }

    func setAutoWrite(appID: UUID, enabled: Bool) {
        if enabled { autoWriteApps.insert(appID.uuidString) }
        else { autoWriteApps.remove(appID.uuidString) }
    }

    /// 今天是否已有 AI 自写笔记（自动写每天最多一篇）。
    func hasAINoteToday(appID: UUID) -> Bool {
        (entriesByApp[appID.uuidString] ?? []).contains {
            $0.isAI && Calendar.current.isDateInToday($0.createdAt)
        }
    }
}

// MARK: - 模型 JSON 容错解码（缺字段用默认值，不整包失败）

extension MiniPhoneChatLine {
    private enum Keys: String, CodingKey { case name, text, time }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        text = try c.decodeIfPresent(String.self, forKey: .text) ?? ""
        time = try c.decodeIfPresent(String.self, forKey: .time)
    }
}

extension AIThemeSpec {
    private enum Keys: String, CodingKey {
        case name, isDark, background, primary, accent, text, muted, card
        case userBubble, assistantBubble, bubbleRadius, borderStyle, borderWidth
        case particle, pendant
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "AI 自定义主题"
        isDark = try c.decodeIfPresent(Bool.self, forKey: .isDark)
        background = try c.decodeIfPresent([String].self, forKey: .background)
        primary = try c.decodeIfPresent(String.self, forKey: .primary)
        accent = try c.decodeIfPresent(String.self, forKey: .accent)
        text = try c.decodeIfPresent(String.self, forKey: .text)
        muted = try c.decodeIfPresent(String.self, forKey: .muted)
        card = try c.decodeIfPresent(String.self, forKey: .card)
        userBubble = try c.decodeIfPresent(String.self, forKey: .userBubble)
        assistantBubble = try c.decodeIfPresent(String.self, forKey: .assistantBubble)
        bubbleRadius = try c.decodeIfPresent(Double.self, forKey: .bubbleRadius)
        borderStyle = try c.decodeIfPresent(String.self, forKey: .borderStyle)
        borderWidth = try c.decodeIfPresent(Double.self, forKey: .borderWidth)
        particle = try c.decodeIfPresent(String.self, forKey: .particle)
        pendant = try c.decodeIfPresent(String.self, forKey: .pendant)
    }
}
