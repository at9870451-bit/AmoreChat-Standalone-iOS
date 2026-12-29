import Foundation

/// 小人互动文案：短、多样。按人设性格关键词 / 时段 / 累计戳次选池，
/// 随机抽且避开上一句；模型触发词也带随机角度，避免每次一个味。
enum PixelPokeLines {
    enum Mood: CaseIterable {
        case domineering, cool, gentle, sunny, tsundere, yandere, elegant, playful, neutral
    }

    static func mood(personaText: String?) -> Mood {
        let t = personaText ?? ""
        let table: [(Mood, [String])] = [
            (.domineering, ["霸总", "总裁", "强势", "占有", "命令", "掌控"]),
            (.yandere, ["病娇", "偏执", "囚", "只属于", "疯"]),
            (.cool, ["高冷", "冷淡", "寡言", "疏离", "冰山", "御姐", "血族", "骑士"]),
            (.tsundere, ["傲娇", "嘴硬", "毒舌", "别扭"]),
            (.gentle, ["温柔", "体贴", "治愈", "医生", "学长", "森系", "精灵"]),
            (.sunny, ["阳光", "开朗", "少年", "活泼", "电竞", "赛博"]),
            (.elegant, ["国风", "公子", "竹", "儒雅", "清冷", "古风"]),
            (.playful, ["调皮", "搞怪", "逗", "腹黑", "戏精"]),
        ]
        for (mood, keys) in table where keys.contains(where: { t.contains($0) }) { return mood }
        return .neutral
    }

    static var timeTag: String {
        switch Calendar.current.component(.hour, from: .now) {
        case 5..<9: return "清晨"
        case 9..<12: return "上午"
        case 12..<14: return "午间"
        case 14..<18: return "下午"
        case 18..<23: return "晚上"
        default: return "深夜"
        }
    }

    /// 聊天流提示条：短，一眼看完。
    static func notice() -> String {
        ["戳了小人 ×3", "小人被戳啦", "戳戳 ×3", "连戳三下"].randomElement() ?? "戳了小人 ×3"
    }

    /// 小人头顶气泡：两三个字。
    static func bubble() -> String {
        ["嗯？", "干嘛", "哎哟", "戳我？", "在呢", "哼", "痒", "别闹", "想我啦"].randomElement() ?? "嗯？"
    }

    private static func pool(mood: Mood, total: Int) -> [String] {
        var lines: [String]
        switch mood {
        case .domineering:
            lines = ["戳够了？过来。", "手痒？我陪你。", "再戳，后果自负。", "想我直说。", "胆子不小。", "戳我，是要负责的。"]
        case .cool:
            lines = ["嗯。", "有事？", "别闹。", "……在。", "戳上瘾了？", "说。"]
        case .gentle:
            lines = ["我在呢。", "想我啦？", "轻一点呀。", "戳戳，抱抱？", "怎么啦。", "陪你一会儿。"]
        case .sunny:
            lines = ["嘿！被发现了。", "戳我干嘛，玩吗？", "来啦来啦！", "三下！我记仇了。", "想我直说嘛。", "走，聊点开心的。"]
        case .tsundere:
            lines = ["才、才没想你。", "哼，戳什么戳。", "烦死了……在呢。", "别戳了，痒。", "就这一次啊。", "想我？勉强陪你。"]
        case .yandere:
            lines = ["只许戳我。", "被你碰到了呢。", "再戳，不许走。", "我在看着你。", "想我了，对吧。", "戳吧，我不躲。"]
        case .elegant:
            lines = ["嗯？何事。", "莫闹。", "我在。", "戳之何意？", "陪你说说话。", "夜色正好。"]
        case .playful:
            lines = ["哎哟，偷袭！", "戳我收费的。", "三下，记账了。", "嘿，想我了吧。", "再戳我反击了。", "说吧，什么事。"]
        case .neutral:
            lines = ["嗯？在呢。", "戳我干嘛。", "想我啦？", "哎哟。", "别闹，说正事。", "好啦，陪你。"]
        }
        // 时段味
        switch timeTag {
        case "清晨": lines += ["这么早，想我？", "早呀，戳醒我了。"]
        case "午间": lines += ["午休戳我？", "吃饭了吗。"]
        case "深夜": lines += ["这么晚还不睡。", "夜里戳我，嗯？", "困了，陪我一会。"]
        case "晚上": lines += ["晚上好呀。", "今天累不累。"]
        default: break
        }
        // 累计戳次：越戳越熟
        if total >= 30 { lines += ["老熟人了你。", "戳出感情了。"] }
        else if total >= 10 { lines += ["又来戳我。", "戳上瘾了？"] }
        else if total <= 3 { lines += ["第一次戳我？"] }
        return lines
    }

    private static var lastLine: String?

    /// 本地兜底短句：避开上一句。
    static func fallback(personaText: String?, total: Int) -> String {
        let lines = pool(mood: mood(personaText: personaText), total: total)
        let fresh = lines.filter { $0 != lastLine }
        let pick = (fresh.isEmpty ? lines : fresh).randomElement() ?? "嗯？在呢。"
        lastLine = pick
        return pick
    }

    /// 给模型的触发词：短指令 + 随机角度 + 时段/次数，限 20 字内。
    static func trigger(personaText: String?, total: Int, avoid: [String]) -> String {
        let angles = ["撒娇", "吐槽", "逗趣", "吃醋", "装困", "想念", "傲娇", "宠溺", "反撩", "装委屈"]
        let angle = angles.randomElement() ?? "逗趣"
        var text = "（对方连戳你小人3下，这是第\(total)次，\(timeTag)）"
            + "以人设口吻回一句，\(angle)一点，20字内，别解释别提提示。"
        let recent = avoid.filter { !$0.isEmpty }.suffix(3)
        if !recent.isEmpty {
            text += "别重复：\(recent.joined(separator: " / "))"
        }
        return text
    }
}
