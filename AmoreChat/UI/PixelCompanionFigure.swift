import SwiftUI

/// 每主题一个像素小人：纯 Canvas 像素网格绘制（数据生成格子、逐格填色），
/// 不用 emoji、不依赖贴纸素材。14 个内置主题各有发型/配色/服装/配饰，
/// 自定义（AI）主题按其 pendant 字段借用对应小人，无匹配回退蜜桃云朵小人。
/// 输入栏挂件（PixelPokeCompanion）与小手机桌面小组件共用本视图。
struct PixelCompanionFigure: View {
    /// 主题 category；nil 时取当前主题（含 AI 主题 pendant 解析）。
    var category: String? = nil
    var height: CGFloat = 44

    private var spec: PixelFigureSpec {
        PixelFigureSpec.forCategory(category ?? AIThemeRuntime.pendantCategory)
    }

    var body: some View {
        Canvas { context, size in
            let grid = spec.grid()
            let cols = PixelFigureSpec.columns
            let rows = PixelFigureSpec.rows
            let cell = min(size.width / CGFloat(cols), size.height / CGFloat(rows))
            let originX = (size.width - cell * CGFloat(cols)) / 2
            let originY = (size.height - cell * CGFloat(rows)) / 2
            for (y, row) in grid.enumerated() {
                for (x, pixel) in row.enumerated() {
                    guard let color = pixel else { continue }
                    // 格子略放大 0.5pt 消除像素间发丝缝。
                    let rect = CGRect(x: originX + CGFloat(x) * cell,
                                      y: originY + CGFloat(y) * cell,
                                      width: cell + 0.5, height: cell + 0.5)
                    context.fill(Path(rect), with: .color(color))
                }
            }
        }
        .frame(width: height * CGFloat(PixelFigureSpec.columns) / CGFloat(PixelFigureSpec.rows),
               height: height)
        .accessibilityHidden(true)
    }
}

/// 一个主题小人的数据：发型、配色、服装、配饰。grid() 把数据展开成像素网格。
struct PixelFigureSpec {
    static let columns = 16
    static let rows = 20

    enum HairStyle {
        case longStraight   // 长直发（蜜桃/森系）
        case longWavy       // 长卷发（御姐）
        case twinTails      // 双马尾（赛博）
        case shortSpiky     // 短刺头（少年/赛博少年/电竞）
        case messyShort     // 蓬松短发（学长）
        case bun            // 发髻（国风）
        case topknot        // 束发（公子）
        case slicked        // 背头（霸总/血族）
        case silverLong     // 银长发（骑士）
        case neatShort      // 整齐短发（医生）
    }

    enum Accessory {
        case bow        // 蝴蝶结
        case crown      // 王冠 + 玫瑰
        case scarf      // 围巾
        case hairpin    // 发簪
        case visor      // 霓虹护目镜
        case leafEars   // 精灵耳 + 叶饰
        case tie        // 领带
        case book       // 抱书
        case fan        // 折扇
        case headphones // 耳机
        case shield     // 盾牌
        case cape       // 披风领 + 尖牙
        case stethoscope// 听诊器 + 眼镜
        case headsetMic // 电竞耳机麦
    }

    let hair: Color
    let hairStyle: HairStyle
    let outfit: Color
    let outfitAlt: Color
    let accent: Color
    let accessory: Accessory
    var skin: Color = Color(red: 1.0, green: 0.87, blue: 0.76)
    var eye: Color = Color(red: 0.16, green: 0.12, blue: 0.14)
    var mouth: Color = Color(red: 0.85, green: 0.35, blue: 0.45)
    /// 裙装（下身展开）还是裤装（双腿分开）。
    var dress: Bool = true

    private static func hex(_ value: UInt32) -> Color {
        Color(red: Double((value >> 16) & 0xFF) / 255,
              green: Double((value >> 8) & 0xFF) / 255,
              blue: Double(value & 0xFF) / 255)
    }

    /// 14 主题小人表，key 与 AmoreThemePalettes 的 category 一一对应。
    static let all: [String: PixelFigureSpec] = [
        "amore-pink": PixelFigureSpec(
            hair: hex(0xFF9EC4), hairStyle: .longStraight,
            outfit: hex(0xFF7BAC), outfitAlt: hex(0xFFF0F6),
            accent: hex(0xFF5C9A), accessory: .bow),
        "amore-yujie": PixelFigureSpec(
            hair: hex(0x4A1E2E), hairStyle: .longWavy,
            outfit: hex(0x7A1E3A), outfitAlt: hex(0x2A1026),
            accent: hex(0xE8C766), accessory: .crown,
            mouth: hex(0xC2183A)),
        "amore-shaonian": PixelFigureSpec(
            hair: hex(0x2E5E8C), hairStyle: .shortSpiky,
            outfit: hex(0x3E8FE0), outfitAlt: hex(0xEFF7FF),
            accent: hex(0x6FC7B8), accessory: .scarf, dress: false),
        "amore-guofeng": PixelFigureSpec(
            hair: hex(0x2B2B26), hairStyle: .bun,
            outfit: hex(0x5E9271), outfitAlt: hex(0xF3EFE0),
            accent: hex(0xC2A96B), accessory: .hairpin),
        "amore-cyber": PixelFigureSpec(
            hair: hex(0x8B5CF6), hairStyle: .twinTails,
            outfit: hex(0x1B2347), outfitAlt: hex(0x22D3EE),
            accent: hex(0xDB2777), accessory: .visor),
        "amore-senxi": PixelFigureSpec(
            hair: hex(0x7FBF8E), hairStyle: .longStraight,
            outfit: hex(0x5A9E5F), outfitAlt: hex(0xFFF6E3),
            accent: hex(0xE8B96F), accessory: .leafEars),
        "amore-bazong": PixelFigureSpec(
            hair: hex(0x1C1712), hairStyle: .slicked,
            outfit: hex(0x2A241C), outfitAlt: hex(0xF7ECD7),
            accent: hex(0xC9A227), accessory: .tie, dress: false),
        "amore-xuezhang": PixelFigureSpec(
            hair: hex(0x8A5A33), hairStyle: .messyShort,
            outfit: hex(0xF5C56B), outfitAlt: hex(0xFFF8EA),
            accent: hex(0xD9821E), accessory: .book, dress: false),
        "amore-gongzi": PixelFigureSpec(
            hair: hex(0x22392C), hairStyle: .topknot,
            outfit: hex(0xEDF2E2), outfitAlt: hex(0x2F5D46),
            accent: hex(0xB49B5E), accessory: .fan, dress: false),
        "amore-saibo": PixelFigureSpec(
            hair: hex(0x2563EB), hairStyle: .shortSpiky,
            outfit: hex(0x0E2A5E), outfitAlt: hex(0x38BDF8),
            accent: hex(0x7DD3FC), accessory: .headphones, dress: false),
        "amore-knight": PixelFigureSpec(
            hair: hex(0xC9D4E4), hairStyle: .silverLong,
            outfit: hex(0x8FA9C8), outfitAlt: hex(0xF4F7FC),
            accent: hex(0xC2A96B), accessory: .shield, dress: false),
        "amore-vampire": PixelFigureSpec(
            hair: hex(0x140A10), hairStyle: .slicked,
            outfit: hex(0x3A1020), outfitAlt: hex(0xF6E9E4),
            accent: hex(0xC93A4A), accessory: .cape,
            skin: hex(0xF6E9E4), eye: hex(0xC2183A), dress: false),
        "amore-doctor": PixelFigureSpec(
            hair: hex(0x33413F), hairStyle: .neatShort,
            outfit: hex(0xFCFEFD), outfitAlt: hex(0x35A79B),
            accent: hex(0x1F8578), accessory: .stethoscope, dress: false),
        "amore-esports": PixelFigureSpec(
            hair: hex(0x6D28D9), hairStyle: .shortSpiky,
            outfit: hex(0x241457), outfitAlt: hex(0xA78BFA),
            accent: hex(0x38BDF8), accessory: .headsetMic, dress: false),
    ]

    static func forCategory(_ category: String?) -> PixelFigureSpec {
        if let category, let spec = all[category] { return spec }
        return all["amore-pink"]!
    }

    // MARK: - 网格生成（16 列 x 20 行）

    func grid() -> [[Color?]] {
        var g = [[Color?]](repeating: [Color?](repeating: nil, count: Self.columns),
                           count: Self.rows)
        func set(_ x: Int, _ y: Int, _ color: Color) {
            guard g.indices.contains(y), g[y].indices.contains(x) else { return }
            g[y][x] = color
        }
        func rect(_ x0: Int, _ x1: Int, _ y0: Int, _ y1: Int, _ color: Color) {
            for y in y0...y1 { for x in x0...x1 { set(x, y, color) } }
        }

        // 长发/双马尾先铺在身后。
        switch hairStyle {
        case .longStraight, .silverLong:
            rect(3, 4, 4, 14, hair); rect(11, 12, 4, 14, hair)
        case .longWavy:
            rect(3, 4, 4, 15, hair); rect(11, 12, 4, 15, hair)
            set(2, 8, hair); set(13, 8, hair); set(2, 12, hair); set(13, 12, hair)
        case .twinTails:
            rect(1, 3, 4, 13, hair); rect(12, 14, 4, 13, hair)
            set(1, 14, hair); set(14, 14, hair)
        default:
            break
        }

        // 脸与五官。
        rect(5, 10, 4, 9, skin)
        set(6, 7, eye); set(9, 7, eye)
        set(5, 8, accent.opacity(0.55)); set(10, 8, accent.opacity(0.55)) // 腮红
        set(7, 9, mouth); set(8, 9, mouth)

        // 发型顶层。
        switch hairStyle {
        case .longStraight, .silverLong, .longWavy, .twinTails:
            rect(4, 11, 2, 3, hair)
            set(4, 4, hair); set(11, 4, hair)
            rect(5, 10, 4, 4, hair) // 刘海
            set(7, 5, hair); set(8, 5, hair)
        case .shortSpiky:
            rect(4, 11, 3, 4, hair)
            set(4, 2, hair); set(6, 2, hair); set(9, 2, hair); set(11, 2, hair)
            set(4, 5, hair); set(11, 5, hair)
        case .messyShort:
            rect(4, 11, 2, 4, hair)
            set(3, 3, hair); set(12, 3, hair); set(5, 5, hair); set(10, 5, hair)
        case .bun:
            rect(4, 11, 3, 4, hair)
            rect(7, 8, 1, 2, hair) // 发髻
            set(4, 5, hair); set(11, 5, hair)
        case .topknot:
            rect(4, 11, 3, 4, hair)
            set(7, 1, hair); set(8, 1, hair); set(7, 2, hair); set(8, 2, hair)
            rect(6, 9, 2, 2, accent) // 束发带
        case .slicked:
            rect(4, 11, 2, 3, hair)
            set(4, 4, hair); set(11, 4, hair)
            rect(5, 8, 4, 4, hair)
        case .neatShort:
            rect(4, 11, 2, 4, hair)
            set(4, 5, hair); set(11, 5, hair)
        }

        // 身体：领口、躯干、腰带/条纹、手臂。
        rect(7, 8, 10, 10, skin) // 脖子
        rect(5, 10, 11, 14, outfit)
        rect(7, 8, 11, 12, outfitAlt) // 领口/内搭
        rect(5, 10, 14, 14, accent) // 腰带/下摆条纹
        rect(3, 4, 11, 13, outfit); rect(11, 12, 11, 13, outfit) // 袖
        set(3, 14, skin); set(12, 14, skin) // 手

        // 下身：裙装展开，裤装双腿。
        if dress {
            rect(4, 11, 15, 16, outfit)
            rect(3, 12, 17, 17, outfitAlt)
            rect(6, 6, 18, 18, skin); rect(9, 9, 18, 18, skin)
            rect(5, 6, 19, 19, accent); rect(9, 10, 19, 19, accent) // 鞋
        } else {
            rect(5, 7, 15, 17, outfitAlt); rect(8, 10, 15, 17, outfitAlt)
            rect(5, 7, 18, 18, outfit); rect(8, 10, 18, 18, outfit)
            rect(4, 6, 19, 19, accent); rect(9, 11, 19, 19, accent)
        }

        // 配饰（每主题标志物）。
        switch accessory {
        case .bow:
            rect(9, 10, 1, 1, accent); rect(12, 13, 1, 1, accent)
            rect(9, 10, 2, 2, accent); set(11, 1, outfitAlt); set(11, 2, accent)
            rect(12, 13, 2, 2, accent)
        case .crown:
            set(6, 0, accent); set(8, 0, accent); set(10, 0, accent)
            rect(6, 10, 1, 1, accent)
            set(3, 13, mouth); set(2, 12, PixelFigureSpec.hex(0x3E7C59)) // 手边玫瑰
        case .scarf:
            rect(5, 10, 10, 10, accent); set(9, 11, accent); set(9, 12, accent)
        case .hairpin:
            rect(9, 12, 1, 1, accent); set(12, 0, accent); set(12, 2, mouth)
            // 交领汉服
            set(6, 11, outfitAlt); set(9, 11, outfitAlt); set(6, 12, accent); set(9, 12, accent)
        case .visor:
            rect(5, 10, 6, 6, outfitAlt) // 霓虹护目镜带
            set(6, 7, outfitAlt); set(9, 7, outfitAlt)
            set(4, 3, accent); set(11, 3, accent) // 双马尾发圈
        case .leafEars:
            set(3, 6, skin); set(12, 6, skin) // 精灵耳
            set(4, 2, accent); set(5, 1, PixelFigureSpec.hex(0x5A9E5F)); set(11, 2, accent)
        case .tie:
            set(7, 11, accent); set(8, 11, accent); set(7, 12, accent); set(8, 13, accent)
            set(6, 12, accent.opacity(0.8)) // 口袋巾
        case .book:
            rect(6, 9, 13, 15, accent); rect(7, 8, 13, 15, outfitAlt)
        case .fan:
            set(12, 12, outfitAlt); set(13, 11, outfitAlt); set(13, 12, accent); set(12, 13, accent)
        case .headphones:
            rect(3, 4, 5, 8, accent); rect(11, 12, 5, 8, accent)
            rect(4, 11, 2, 2, accent.opacity(0.85))
        case .shield:
            rect(12, 14, 11, 14, outfitAlt); rect(13, 13, 12, 15, accent)
            set(12, 15, outfitAlt); set(14, 15, outfitAlt)
            set(8, 0, accent); set(8, 1, accent) // 头盔缨
        case .cape:
            rect(3, 4, 10, 16, outfit); rect(11, 12, 10, 16, outfit)
            set(4, 9, accent); set(11, 9, accent) // 高领
            set(7, 10, .white); set(8, 10, .white) // 尖牙（嘴下）
            set(7, 9, mouth); set(8, 9, mouth)
        case .stethoscope:
            set(5, 6, eye); set(6, 6, eye); set(9, 6, eye); set(10, 6, eye) // 眼镜框上沿
            set(5, 7, eye); set(10, 7, eye)
            set(6, 11, accent); set(9, 11, accent); set(6, 12, accent); set(9, 12, accent)
            set(8, 13, accent) // 听诊头
            set(5, 13, mouth); set(6, 13, mouth); set(5, 14, mouth) // 红十字徽
        case .headsetMic:
            rect(3, 4, 5, 8, accent); rect(11, 12, 5, 8, accent)
            set(11, 9, accent); set(10, 9, accent); set(9, 10, accent) // 麦克风
            set(7, 12, outfitAlt); set(8, 12, outfitAlt) // 队服号码块
        }
        return g
    }
}
