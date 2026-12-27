import SwiftUI
import UIKit

/// 粉色 Q 版主题（效果图验收）：颜色、波点背景、虚线卡片、贴纸。
/// 仅当当前主题 category == "amore-pink" 时各页面套用贴纸/虚线样式；
/// 颜色本身走 ThemePresets/amore-pink.json 的主题机制。
enum AmorePink {
    @MainActor static var isActive: Bool { ThemeManager.shared.activeCategory == "amore-pink" }

    static let text = Color(red: 0x5B / 255, green: 0x23 / 255, blue: 0x33 / 255)
    static let muted = Color(red: 0xA0 / 255, green: 0x6A / 255, blue: 0x7A / 255)
    static let primary = Color(red: 0xFF / 255, green: 0x5C / 255, blue: 0x9A / 255)
    static let accentText = Color(red: 0xE8 / 255, green: 0x3E / 255, blue: 0x7E / 255)
    static let tint = primary
    static let sheetBackground = Color(red: 0xFF / 255, green: 0xF3 / 255, blue: 0xF8 / 255)
    static let fieldBackground = Color.white
    static let card = Color(red: 0xFF / 255, green: 0xF9 / 255, blue: 0xFB / 255)
    static let dash = Color(red: 0xFF / 255, green: 0x9E / 255, blue: 0xC4 / 255)
    static let iconPink = Color(red: 0xFF / 255, green: 0xB3 / 255, blue: 0xCD / 255)
    static let iconPurple = Color(red: 0xC4 / 255, green: 0xB5 / 255, blue: 0xFD / 255)
    static let iconBlue = Color(red: 0x93 / 255, green: 0xC5 / 255, blue: 0xFD / 255)
    static let iconCycle: [Color] = [iconPink, iconPurple, iconBlue]
}


/// 背景共享光栅缓存：蜜桃波点/御姐金闪是静态整层，此前每个实例
/// （聊天/抽屉/市场/设置/sheet）各一份 drawingGroup 全屏离屏图层，
/// 父视图刷新或抽屉拖动时多层全屏合成。现按主题+尺寸只渲染一张 UIImage
/// 全实例共享，之后只是贴图合成。
@MainActor
enum AmoreBackgroundImageCache {
    private static let cache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 6
        cache.totalCostLimit = 72 * 1024 * 1024
        return cache
    }()

    static func image<Content: View>(theme: String, size: CGSize,
                                     @ViewBuilder content: () -> Content) -> UIImage? {
        let key = "\(theme)@\(Int(size.width.rounded()))x\(Int(size.height.rounded()))" as NSString
        if let cached = cache.object(forKey: key) { return cached }
        let renderer = ImageRenderer(content: content().frame(width: size.width, height: size.height))
        renderer.scale = min(UIScreen.main.scale, 3)
        guard let image = renderer.uiImage else { return nil }
        let cost = Int(size.width * renderer.scale * size.height * renderer.scale) * 4
        cache.setObject(image, forKey: key, cost: cost)
        return image
    }
}

struct AmoreBackgroundRaster<Content: View>: View {
    let theme: String
    @ViewBuilder let content: () -> Content
    /// 同一宽度下出现过的最大尺寸：键盘弹起时只裁掉底部，壁纸不跟着压缩、重绘。
    @State private var full: CGSize = .zero
    var body: some View {
        GeometryReader { geometry in
            let visible = geometry.size
            let size = CGSize(width: visible.width,
                              height: full.width == visible.width ? max(full.height, visible.height) : visible.height)
            Group {
            if size.width > 1, size.height > 1,
               let image = AmoreBackgroundImageCache.image(theme: theme, size: size, content: content) {
                Image(uiImage: image)
                    .resizable()
                    .frame(width: size.width, height: size.height)
            } else {
                content()
            }
            }
            .frame(width: visible.width, height: visible.height, alignment: .top)
            .clipped()
            .onChange(of: visible, initial: true) { _, new in
                full = CGSize(width: new.width,
                              height: full.width == new.width ? max(full.height, new.height) : new.height)
            }
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }
}

/// 粉色为主、右下小面积蓝的渐变 + 白色波点背景（直径 4–8pt、间距 42、透明度 0.55）。
struct AmorePinkBackground: View {
    var body: some View {
        AmoreBackgroundRaster(theme: "amore-pink") { AmorePinkBackgroundContent() }
    }
}

private struct AmorePinkBackgroundContent: View {
    var body: some View {
        ZStack {
            // 粉色占绝大部分，蓝色只在右下角收尾，避免整页发蓝。
            LinearGradient(
                stops: [
                    .init(color: Color(red: 0xFF / 255, green: 0xDC / 255, blue: 0xE9 / 255), location: 0),
                    .init(color: Color(red: 0xFC / 255, green: 0xE7 / 255, blue: 0xF3 / 255), location: 0.58),
                    .init(color: Color(red: 0xF8 / 255, green: 0xE9 / 255, blue: 0xF6 / 255), location: 0.84),
                    .init(color: Color(red: 0xE3 / 255, green: 0xF0 / 255, blue: 0xFF / 255), location: 1),
                ],
                startPoint: .topLeading, endPoint: .bottomTrailing)
            RadialGradient(
                colors: [Color(red: 0xDC / 255, green: 0xEE / 255, blue: 0xFF / 255).opacity(0.55), .clear],
                center: .bottomTrailing, startRadius: 0, endRadius: 320)
            Canvas { context, size in
                let spacing: CGFloat = 42
                var row = 0
                var y: CGFloat = spacing / 2
                while y < size.height + spacing {
                    var x: CGFloat = (row % 2 == 0) ? spacing / 2 : spacing
                    while x < size.width + spacing {
                        let diameter: CGFloat = ((row + Int(x / spacing)) % 3 == 0) ? 8 : 5
                        let rect = CGRect(x: x - diameter / 2, y: y - diameter / 2,
                                          width: diameter, height: diameter)
                        context.fill(Path(ellipseIn: rect), with: .color(.white.opacity(0.55)))
                        x += spacing
                    }
                    y += spacing
                    row += 1
                }
            }
        }
    }
}

/// 虚线卡片：#FFF9FB 透明 0.96、圆角 28、1.5 粉虚线边框、粉阴影。
struct AmorePinkCard: ViewModifier {
    var radius: CGFloat = 28
    func body(content: Content) -> some View {
        content
            .background(AmorePink.card.opacity(0.96),
                        in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(AmorePink.dash,
                                  style: StrokeStyle(lineWidth: 1.5, dash: [7, 5]))
            }
            // 小半径阴影且不做 compositingGroup 离屏压平：滚动列表里每卡一次
            // 离屏渲染比形状阴影更贵，视觉差可忽略。
            .shadow(color: AmorePink.dash.opacity(0.16), radius: 5, y: 2)
    }
}

extension View {
    @ViewBuilder
    func amorePinkCard(radius: CGFloat = 28) -> some View {
        if AmorePink.isActive { modifier(AmorePinkCard(radius: radius)) } else { self }
    }
}


/// 粉主题二级页/sheet 统一外壳：强制浅色、粉 tint、粉背景。
/// 只在粉主题激活时生效；切走主题后原样返回 content。
struct AmorePinkSheet: ViewModifier {
    func body(content: Content) -> some View {
        if AmorePink.isActive {
            content
                .preferredColorScheme(.light)
                .tint(AmorePink.tint)
                .foregroundStyle(AmorePink.text)
                .scrollContentBackground(.hidden)
                .background { AmorePinkBackground() }
                .presentationBackground(AmorePink.sheetBackground)
        } else {
            content
        }
    }
}

/// 粉主题 Form/List：隐藏系统黑/灰底，让粉背景透出，行分隔改粉虚线色。
struct AmorePinkListStyle: ViewModifier {
    func body(content: Content) -> some View {
        if AmorePink.isActive {
            content
                .scrollContentBackground(.hidden)
                .background { AmorePinkBackground() }
                .tint(AmorePink.tint)
                .foregroundStyle(AmorePink.text)
        } else {
            content
        }
    }
}

extension View {
    @ViewBuilder
    func amorePinkSheet() -> some View {
        if AmorePink.isActive { modifier(AmorePinkSheet()) } else { self }
    }

    @ViewBuilder
    func amorePinkListStyle() -> some View {
        if AmorePink.isActive { modifier(AmorePinkListStyle()) } else { self }
    }

    /// 粉主题行卡片：白粉底 + 虚线边；用于 List/Form 行时清掉系统行底。
    @ViewBuilder
    func amorePinkRow() -> some View {
        if AmorePink.isActive {
            self
                .foregroundStyle(AmorePink.text)
                .listRowBackground(AmorePink.card.opacity(0.96))
                .listRowSeparatorTint(AmorePink.dash.opacity(0.7))
        } else { self }
    }

    @ViewBuilder
    func amorePinkTint() -> some View {
        if AmorePink.isActive { self.tint(AmorePink.tint) } else { self }
    }
}

/// 贴纸素材（Assets.xcassets 里的 amore_* 透明底原图，禁止 emoji 冒充）。
struct AmoreSticker: View, Equatable {
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.name == rhs.name && lhs.width == rhs.width && lhs.maxHeight == rhs.maxHeight
    }
    let name: String
    var width: CGFloat
    /// 主图限高：各主题主图高宽比 0.66–1.61，只定宽会让高图溢出容器压住文字/按钮；
    /// 给了 maxHeight 后在宽×高盒内 scaledToFit，完整显示不溢出。
    var maxHeight: CGFloat? = nil

    /// 启动后后台预解码当前主题常用贴纸（按实际显示宽度降采样入缓存），
    /// 首帧/首次进设置页不再在主线程同步解大图。切主题后新贴纸仍走同步降采样一次。
    static func prewarm() {
        // 覆盖欢迎区/输入栏/设置页实际用到的全部尺寸，首帧不主线程解图。
        let items: [(String, CGFloat)] = AmoreThemed.palette.flatMap { palette -> [(String, CGFloat)]? in
            guard let hero = palette.heroImage,
                  !["amore-pink", "amore-yujie"].contains(palette.category) else { return nil }
            return [(hero, 200), (hero, 92)]
        } ?? (AmoreYujie.isActive
            ? [("yujie_rose", 20), ("yujie_bow", 20), ("yujie_woman", 180),
               ("yujie_crown", 48), ("yujie_cat", 38), ("yujie_woman", 92),
               ("yujie_rose", 40), ("yujie_lipstick", 30), ("yujie_pearl", 28),
               ("yujie_bow", 36), ("yujie_crown", 34), ("yujie_rose", 26),
               ("yujie_pearl", 24)]
            : AmorePink.isActive
            ? [("amore_bow_input", 24), ("amore_strawberry_input", 20),
               ("amore_girl_cloud", 220), ("amore_bow_big", 56),
               ("amore_cat_face", 40), ("amore_girl_settings", 110),
               ("amore_strawberry", 32), ("amore_heart_blue", 22),
               ("amore_butterfly_pink", 28), ("amore_bow_blue", 28),
               ("amore_paw_chat", 24), ("amore_bow_pink", 36)]
            : [])
        guard !items.isEmpty else { return }
        DispatchQueue.global(qos: .utility).async {
            for (name, width) in items { _ = AmoreStickerCache.image(named: name, displayWidth: width) }
        }
    }
    var body: some View {
        Group {
            if let image = AmoreStickerCache.image(named: name, displayWidth: width) {
                Image(uiImage: image).resizable().scaledToFit()
            } else {
                Image(name).resizable().scaledToFit()
            }
        }
        .frame(width: width, height: maxHeight)
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }
}

/// 主题小挂件：输入栏角/气泡角/设置标题旁的小标识。
/// 只用本主题符号+主题色，禁止再把主题主图缩小当小贴纸到处贴。
struct AmoreThemeMotif: View {
    var size: CGFloat = 22
    var body: some View {
        if let palette = AmoreThemed.palette {
            Image(systemName: Self.symbol(for: palette.category))
                .font(.system(size: size * 0.52, weight: .semibold))
                .foregroundStyle(palette.accentText)
                .frame(width: size, height: size)
                .background(palette.card.opacity(0.96), in: Circle())
                .overlay(Circle().strokeBorder(palette.dash.opacity(0.8), lineWidth: 1))
                .accessibilityHidden(true)
                .allowsHitTesting(false)
        }
    }

    static func symbol(for category: String) -> String {
        switch category {
        case "amore-pink": return "heart.fill"
        case "amore-yujie": return "crown.fill"
        case "amore-shaonian": return "paperplane.fill"
        case "amore-guofeng": return "tree.fill"
        case "amore-cyber": return "bolt.fill"
        case "amore-bazong": return "diamond.fill"
        case "amore-xuezhang": return "sun.max.fill"
        case "amore-gongzi": return "fan.fill"
        case "amore-saibo": return "gamecontroller.fill"
        case "amore-senxi": return "leaf.fill"
        case "amore-knight": return "shield.fill"
        case "amore-vampire": return "moon.stars.fill"
        case "amore-doctor": return "cross.case.fill"
        case "amore-esports": return "trophy.fill"
        default: return "sparkles"
        }
    }
}

/// 贴纸按显示宽度降采样后缓存：原图最大 1920px、只显示 26–232pt，
/// 全尺寸解码位图（girl_cloud 约 9.7MB）不再常驻，每种显示尺寸只解一次。
private enum AmoreStickerCache {
    private static let cache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 64
        cache.totalCostLimit = 24 * 1024 * 1024
        return cache
    }()

    static func image(named name: String, displayWidth: CGFloat) -> UIImage? {
        let key = "\(name)@\(Int(displayWidth.rounded()))" as NSString
        if let cached = cache.object(forKey: key) { return cached }
        guard let original = UIImage(named: name), original.size.width > 0 else { return nil }
        let scale = min(UIScreen.main.scale, 3)
        guard original.size.width * original.scale > displayWidth * scale else {
            cache.setObject(original, forKey: key,
                            cost: Int(original.size.width * original.scale * original.size.height * original.scale) * 4)
            return original
        }
        let target = CGSize(width: displayWidth,
                            height: displayWidth * original.size.height / original.size.width)
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = false
        let resized = UIGraphicsImageRenderer(size: target, format: format).image { _ in
            original.draw(in: CGRect(origin: .zero, size: target))
        }
        cache.setObject(resized, forKey: key,
                        cost: Int(target.width * scale * target.height * scale) * 4)
        return resized
    }
}

/// 设置页图标圆：直径 44，粉/紫/蓝交替底色，白图标。
struct AmorePinkIconCircle: View {
    let symbol: String
    var index: Int
    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 19, weight: .medium))
            .foregroundStyle(.white)
            .frame(width: 44, height: 44)
            .background(AmorePink.iconCycle[abs(index) % AmorePink.iconCycle.count], in: Circle())
            .accessibilityHidden(true)
    }
}

/// 御姐主题「御姐 · 玫瑰夜幕」：深酒红到墨紫渐变 + 金色细闪，深色半透明卡片金虚线边。
/// 仅当当前主题 category == "amore-yujie" 时套用；与蜜桃云朵互斥，切回蜜桃即恢复粉样式。
/// 颜色本身走 ThemePresets/amore-yujie.json 的主题机制，默认主题仍是蜜桃云朵。
enum AmoreYujie {
    @MainActor static var isActive: Bool { ThemeManager.shared.activeCategory == "amore-yujie" }

    static let text = Color(red: 0xFF / 255, green: 0xF6 / 255, blue: 0xE8 / 255)
    static let muted = Color(red: 0xCB / 255, green: 0xB5 / 255, blue: 0x9A / 255)
    static let primary = Color(red: 0x8E / 255, green: 0x24 / 255, blue: 0x34 / 255)
    static let gold = Color(red: 0xC9 / 255, green: 0xA2 / 255, blue: 0x27 / 255)
    static let accentText = Color(red: 0xE8 / 255, green: 0xC7 / 255, blue: 0x66 / 255)
    static let tint = gold
    static let sheetBackground = Color(red: 0x1E / 255, green: 0x0F / 255, blue: 0x22 / 255)
    static let fieldBackground = Color(red: 0x2A / 255, green: 0x14 / 255, blue: 0x2E / 255)
    static let card = Color(red: 0x24 / 255, green: 0x14 / 255, blue: 0x23 / 255)
    static let dash = gold
    static let iconWine = primary
    static let iconGold = gold
    static let iconPurple = Color(red: 0x3A / 255, green: 0x2A / 255, blue: 0x5E / 255)
    static let iconCycle: [Color] = [iconWine, iconGold, iconPurple]
}

/// 深酒红 → 墨紫渐变 + 酒红光晕 + 金色细闪点（确定性伪随机排布，静态光栅化一次）。
struct AmoreYujieBackground: View {
    var body: some View {
        AmoreBackgroundRaster(theme: "amore-yujie") { AmoreYujieBackgroundContent() }
    }
}

private struct AmoreYujieBackgroundContent: View {
    var body: some View {
        ZStack {
            LinearGradient(
                stops: [
                    .init(color: Color(red: 0x3D / 255, green: 0x0F / 255, blue: 0x1E / 255), location: 0),
                    .init(color: Color(red: 0x2A / 255, green: 0x10 / 255, blue: 0x26 / 255), location: 0.45),
                    .init(color: Color(red: 0x1E / 255, green: 0x0F / 255, blue: 0x2E / 255), location: 0.78),
                    .init(color: Color(red: 0x12 / 255, green: 0x0A / 255, blue: 0x1F / 255), location: 1),
                ],
                startPoint: .topLeading, endPoint: .bottomTrailing)
            RadialGradient(
                colors: [AmoreYujie.primary.opacity(0.45), .clear],
                center: .topTrailing, startRadius: 0, endRadius: 340)
            RadialGradient(
                colors: [AmoreYujie.iconPurple.opacity(0.5), .clear],
                center: .bottomLeading, startRadius: 0, endRadius: 320)
            Canvas { context, size in
                // 固定种子 LCG：细闪位置每帧一致，不闪烁、不依赖随机数。
                var seed: UInt64 = 0x9E3779B97F4A7C15
                func next() -> Double {
                    seed = seed &* 6364136223846793005 &+ 1442695040888963407
                    return Double(seed >> 33) / Double(UInt32.max)
                }
                let count = max(60, Int(size.width * size.height / 5200))
                for _ in 0..<count {
                    let x = next() * size.width
                    let y = next() * size.height
                    let diameter = 1.2 + next() * 2.6
                    let alpha = 0.25 + next() * 0.6
                    let rect = CGRect(x: x - diameter / 2, y: y - diameter / 2,
                                      width: diameter, height: diameter)
                    context.fill(Path(ellipseIn: rect),
                                 with: .color(AmoreYujie.accentText.opacity(alpha)))
                    if diameter > 3.1 {
                        // 大一点的闪点加十字星芒。
                        var star = Path()
                        let r = diameter * 2.4
                        star.move(to: CGPoint(x: x - r, y: y)); star.addLine(to: CGPoint(x: x + r, y: y))
                        star.move(to: CGPoint(x: x, y: y - r)); star.addLine(to: CGPoint(x: x, y: y + r))
                        context.stroke(star, with: .color(AmoreYujie.accentText.opacity(alpha * 0.55)),
                                       lineWidth: 0.7)
                    }
                }
            }
        }
    }
}

/// 深色半透明卡片：圆角 28、1.5 金虚线边框、酒红阴影。
struct AmoreYujieCard: ViewModifier {
    var radius: CGFloat = 28
    func body(content: Content) -> some View {
        content
            .background(AmoreYujie.card.opacity(0.88),
                        in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(AmoreYujie.dash,
                                  style: StrokeStyle(lineWidth: 1.5, dash: [7, 5]))
            }
            .shadow(color: AmoreYujie.primary.opacity(0.28), radius: 5, y: 2)
    }
}

/// 御姐二级页/sheet 统一外壳：强制深色、金 tint（开关/滑杆随之金色）、夜幕背景。
struct AmoreYujieSheet: ViewModifier {
    func body(content: Content) -> some View {
        if AmoreYujie.isActive {
            content
                .preferredColorScheme(.dark)
                .tint(AmoreYujie.tint)
                .foregroundStyle(AmoreYujie.text)
                .scrollContentBackground(.hidden)
                .background { AmoreYujieBackground() }
                .presentationBackground(AmoreYujie.sheetBackground)
        } else {
            content
        }
    }
}

/// 御姐 Form/List：隐藏系统底，让夜幕背景透出。
struct AmoreYujieListStyle: ViewModifier {
    func body(content: Content) -> some View {
        if AmoreYujie.isActive {
            content
                .scrollContentBackground(.hidden)
                .background { AmoreYujieBackground() }
                .tint(AmoreYujie.tint)
                .foregroundStyle(AmoreYujie.text)
        } else {
            content
        }
    }
}

/// 御姐图标圆：直径 44，酒红/金/墨紫交替底色；金底配深色图标，其余奶白图标。
struct AmoreYujieIconCircle: View {
    let symbol: String
    var index: Int
    var body: some View {
        let slot = abs(index) % AmoreYujie.iconCycle.count
        Image(systemName: symbol)
            .font(.system(size: 19, weight: .medium))
            .foregroundStyle(slot == 1 ? AmoreYujie.sheetBackground : AmoreYujie.text)
            .frame(width: 44, height: 44)
            .background(AmoreYujie.iconCycle[slot], in: Circle())
            .overlay(Circle().strokeBorder(AmoreYujie.gold.opacity(0.55), lineWidth: 1))
            .accessibilityHidden(true)
    }
}

/// 泛化主题调色板：蜜桃/御姐沿用上方原有常量与专属背景/卡片（不回归），
/// 新增四主题（少年·清风/国风·青竹/赛博·霓虹/森系·精灵）只提供一份数据，
/// 背景/虚线卡/sheet/图标圆走下方通用实现，不复制四份样式代码。
struct AmoreThemePalette {
    let category: String
    let isDark: Bool
    let text: Color
    let muted: Color
    let primary: Color
    let accentText: Color
    let tint: Color
    let sheetBackground: Color
    let fieldBackground: Color
    let card: Color
    let dash: Color
    let iconCycle: [Color]
    /// 聊天空状态主图 / 设置横幅素材名（Assets.xcassets）。
    let heroImage: String?
    let gradient: [Color]
    let glowTop: Color
    let glowBottom: Color
    let dot: Color
    /// 深色主题用星芒细闪，浅色用柔和波点。
    let sparkle: Bool
}

private func amoreHex(_ value: UInt32) -> Color {
    Color(red: Double((value >> 16) & 0xFF) / 255,
          green: Double((value >> 8) & 0xFF) / 255,
          blue: Double(value & 0xFF) / 255)
}

enum AmoreThemePalettes {
    static let all: [String: AmoreThemePalette] = [
        "amore-pink": AmoreThemePalette(
            category: "amore-pink", isDark: false,
            text: AmorePink.text, muted: AmorePink.muted, primary: AmorePink.primary,
            accentText: AmorePink.accentText, tint: AmorePink.tint,
            sheetBackground: AmorePink.sheetBackground, fieldBackground: AmorePink.fieldBackground,
            card: AmorePink.card, dash: AmorePink.dash, iconCycle: AmorePink.iconCycle,
            heroImage: "amore_girl_cloud",
            gradient: [amoreHex(0xFFDCE9), amoreHex(0xFCE7F3), amoreHex(0xF8E9F6), amoreHex(0xE3F0FF)],
            glowTop: amoreHex(0xFFDCE9), glowBottom: amoreHex(0xDCEEFF),
            dot: .white, sparkle: false),
        "amore-yujie": AmoreThemePalette(
            category: "amore-yujie", isDark: true,
            text: AmoreYujie.text, muted: AmoreYujie.muted, primary: AmoreYujie.primary,
            accentText: AmoreYujie.accentText, tint: AmoreYujie.tint,
            sheetBackground: AmoreYujie.sheetBackground, fieldBackground: AmoreYujie.fieldBackground,
            card: AmoreYujie.card, dash: AmoreYujie.dash, iconCycle: AmoreYujie.iconCycle,
            heroImage: "yujie_woman",
            gradient: [amoreHex(0x3D0F1E), amoreHex(0x2A1026), amoreHex(0x1E0F2E), amoreHex(0x120A1F)],
            glowTop: AmoreYujie.primary, glowBottom: AmoreYujie.iconPurple,
            dot: AmoreYujie.accentText, sparkle: true),
        // 少年 · 清风：蓝白清爽，浅色。
        "amore-shaonian": AmoreThemePalette(
            category: "amore-shaonian", isDark: false,
            text: amoreHex(0x173A5E), muted: amoreHex(0x5F7E9E), primary: amoreHex(0x2E8FE8),
            accentText: amoreHex(0x1B6FC4), tint: amoreHex(0x2E8FE8),
            sheetBackground: amoreHex(0xF2F8FF), fieldBackground: .white,
            card: amoreHex(0xFBFDFF), dash: amoreHex(0x7FB8E8),
            iconCycle: [amoreHex(0x5FA8E8), amoreHex(0x6FC7B8), amoreHex(0x8FB8F0)],
            heroImage: "shaonian_boy",
            gradient: [amoreHex(0xDCEEFF), amoreHex(0xEFF7FF), amoreHex(0xEAF6F1), amoreHex(0xDFF2FF)],
            glowTop: amoreHex(0xBFE0FF), glowBottom: amoreHex(0xC8F0E4),
            dot: .white, sparkle: false),
        // 国风 · 青竹：青绿宣纸，浅色。
        "amore-guofeng": AmoreThemePalette(
            category: "amore-guofeng", isDark: false,
            text: amoreHex(0x24382B), muted: amoreHex(0x6B7F6A), primary: amoreHex(0x3E7C59),
            accentText: amoreHex(0x2F6B4F), tint: amoreHex(0x3E7C59),
            sheetBackground: amoreHex(0xF7F3E6), fieldBackground: amoreHex(0xFFFCF2),
            card: amoreHex(0xFCFAF0), dash: amoreHex(0x8FB996),
            iconCycle: [amoreHex(0x6FA287), amoreHex(0xC2A96B), amoreHex(0x93BFA5)],
            heroImage: "guofeng_girl",
            gradient: [amoreHex(0xF3EFE0), amoreHex(0xEDF3E2), amoreHex(0xE2EEDB), amoreHex(0xF6F0DC)],
            glowTop: amoreHex(0xDCECCB), glowBottom: amoreHex(0xF0E3BC),
            dot: .white, sparkle: false),
        // 赛博 · 霓虹：深蓝紫霓虹，深色。
        "amore-cyber": AmoreThemePalette(
            category: "amore-cyber", isDark: true,
            text: amoreHex(0xEAF6FF), muted: amoreHex(0x9FB4D8), primary: amoreHex(0x7C3AED),
            accentText: amoreHex(0x67E8F9), tint: amoreHex(0x22D3EE),
            sheetBackground: amoreHex(0x0B1026), fieldBackground: amoreHex(0x141B3D),
            card: amoreHex(0x121A38), dash: amoreHex(0x22D3EE),
            iconCycle: [amoreHex(0x2563EB), amoreHex(0x7C3AED), amoreHex(0xDB2777)],
            heroImage: "cyber_girl",
            gradient: [amoreHex(0x0A1030), amoreHex(0x161040), amoreHex(0x200B3D), amoreHex(0x050818)],
            glowTop: amoreHex(0x7C3AED), glowBottom: amoreHex(0x0891B2),
            dot: amoreHex(0x67E8F9), sparkle: true),
        // 霸总 · 夜幕：黑金深色，强制深色。
        "amore-bazong": AmoreThemePalette(
            category: "amore-bazong", isDark: true,
            text: amoreHex(0xF7ECD7), muted: amoreHex(0xB8A888), primary: amoreHex(0xC9A227),
            accentText: amoreHex(0xE8C766), tint: amoreHex(0xC9A227),
            sheetBackground: amoreHex(0x171310), fieldBackground: amoreHex(0x221B14),
            card: amoreHex(0x1C1712), dash: amoreHex(0xC9A227),
            iconCycle: [amoreHex(0x8C6D1F), amoreHex(0x3A332A), amoreHex(0x5C1A24)],
            heroImage: "bazong_man",
            gradient: [amoreHex(0x14100C), amoreHex(0x1D1710), amoreHex(0x0E0C10), amoreHex(0x080708)],
            glowTop: amoreHex(0xC9A227), glowBottom: amoreHex(0x5C1A24),
            dot: amoreHex(0xE8C766), sparkle: true),
        // 阳光 · 学长：暖黄奶油，强制浅色。
        "amore-xuezhang": AmoreThemePalette(
            category: "amore-xuezhang", isDark: false,
            text: amoreHex(0x5C3D1E), muted: amoreHex(0x9A7B55), primary: amoreHex(0xF0A832),
            accentText: amoreHex(0xD9821E), tint: amoreHex(0xF0A832),
            sheetBackground: amoreHex(0xFFF8EA), fieldBackground: .white,
            card: amoreHex(0xFFFCF4), dash: amoreHex(0xF2C063),
            iconCycle: [amoreHex(0xF5B544), amoreHex(0x7FBF8E), amoreHex(0xF28B6C)],
            heroImage: "xuezhang_boy",
            gradient: [amoreHex(0xFFF3D6), amoreHex(0xFFF9EC), amoreHex(0xFDEFD2), amoreHex(0xEAF3FF)],
            glowTop: amoreHex(0xFFE1A8), glowBottom: amoreHex(0xD8F0C4),
            dot: .white, sparkle: false),
        // 公子 · 竹影：墨绿宣纸，强制浅色。
        "amore-gongzi": AmoreThemePalette(
            category: "amore-gongzi", isDark: false,
            text: amoreHex(0x22392C), muted: amoreHex(0x66796A), primary: amoreHex(0x2F5D46),
            accentText: amoreHex(0x24503A), tint: amoreHex(0x2F5D46),
            sheetBackground: amoreHex(0xF7F3E6), fieldBackground: amoreHex(0xFFFCF2),
            card: amoreHex(0xFCFAF0), dash: amoreHex(0x7FA98C),
            iconCycle: [amoreHex(0x3E7C59), amoreHex(0xB49B5E), amoreHex(0x6FA287)],
            heroImage: "gongzi_man",
            gradient: [amoreHex(0xF5F1E2), amoreHex(0xEDF2E2), amoreHex(0xE0EBD8), amoreHex(0xF8F3E4)],
            glowTop: amoreHex(0xDCECCB), glowBottom: amoreHex(0xEFE0B8),
            dot: .white, sparkle: false),
        // 赛博 · 少年：深蓝霓虹，强制深色。
        "amore-saibo": AmoreThemePalette(
            category: "amore-saibo", isDark: true,
            text: amoreHex(0xE6F2FF), muted: amoreHex(0x93A9D4), primary: amoreHex(0x2563EB),
            accentText: amoreHex(0x38BDF8), tint: amoreHex(0x38BDF8),
            sheetBackground: amoreHex(0x081228), fieldBackground: amoreHex(0x0E1E42),
            card: amoreHex(0x0B1836), dash: amoreHex(0x38BDF8),
            iconCycle: [amoreHex(0x2563EB), amoreHex(0x0891B2), amoreHex(0x7C3AED)],
            heroImage: "saibo_boy",
            gradient: [amoreHex(0x050D24), amoreHex(0x0A1A3D), amoreHex(0x071233), amoreHex(0x03061A)],
            glowTop: amoreHex(0x2563EB), glowBottom: amoreHex(0x0891B2),
            dot: amoreHex(0x7DD3FC), sparkle: true),
        // 森系 · 精灵：森绿奶油，浅色。
        "amore-senxi": AmoreThemePalette(
            category: "amore-senxi", isDark: false,
            text: amoreHex(0x2E4630), muted: amoreHex(0x6F8568), primary: amoreHex(0x5A9E5F),
            accentText: amoreHex(0x3F7D46), tint: amoreHex(0x5A9E5F),
            sheetBackground: amoreHex(0xF6FAEE), fieldBackground: amoreHex(0xFFFDF4),
            card: amoreHex(0xFCFEF6), dash: amoreHex(0x9CC79A),
            iconCycle: [amoreHex(0x7FBF8E), amoreHex(0xE8B96F), amoreHex(0x9FD3AE)],
            heroImage: "senxi_elf",
            gradient: [amoreHex(0xEFF7E2), amoreHex(0xE4F2DC), amoreHex(0xFFF6E3), amoreHex(0xEAF5E4)],
            glowTop: amoreHex(0xD8F0C4), glowBottom: amoreHex(0xFFE9BC),
            dot: .white, sparkle: false),
        // 骑士 · 银辉：银蓝浅色，强制浅色。
        "amore-knight": AmoreThemePalette(
            category: "amore-knight", isDark: false,
            text: amoreHex(0x24344D), muted: amoreHex(0x66788F), primary: amoreHex(0x5B84B8),
            accentText: amoreHex(0x3D6AA8), tint: amoreHex(0x5B84B8),
            sheetBackground: amoreHex(0xF4F7FC), fieldBackground: .white,
            card: amoreHex(0xFCFDFF), dash: amoreHex(0xA9BED8),
            iconCycle: [amoreHex(0x8FA9C8), amoreHex(0xC2A96B), amoreHex(0x6E8FB8)],
            heroImage: "knight_man",
            gradient: [amoreHex(0xE8EEF6), amoreHex(0xF5F8FC), amoreHex(0xEAF0F8), amoreHex(0xDFE9F5)],
            glowTop: amoreHex(0xD6E2F2), glowBottom: amoreHex(0xF0E3BC),
            dot: .white, sparkle: false),
        // 血族 · 夜宴：暗红黑深色，强制深色。
        "amore-vampire": AmoreThemePalette(
            category: "amore-vampire", isDark: true,
            text: amoreHex(0xF6E9E4), muted: amoreHex(0xB79A9E), primary: amoreHex(0x8E1F2F),
            accentText: amoreHex(0xE8A0AC), tint: amoreHex(0xC93A4A),
            sheetBackground: amoreHex(0x140A10), fieldBackground: amoreHex(0x211118),
            card: amoreHex(0x1A0E14), dash: amoreHex(0xC93A4A),
            iconCycle: [amoreHex(0x7A1E2E), amoreHex(0x3A2A3E), amoreHex(0x96283A)],
            heroImage: "vampire_man",
            gradient: [amoreHex(0x1C0A12), amoreHex(0x140A14), amoreHex(0x0E0710), amoreHex(0x07040A)],
            glowTop: amoreHex(0x8E1F2F), glowBottom: amoreHex(0x3A2A5E),
            dot: amoreHex(0xE8A0AC), sparkle: true),
        // 医生 · 温柔：白青浅色，强制浅色。
        "amore-doctor": AmoreThemePalette(
            category: "amore-doctor", isDark: false,
            text: amoreHex(0x1E3A3A), muted: amoreHex(0x64807E), primary: amoreHex(0x35A79B),
            accentText: amoreHex(0x1F8578), tint: amoreHex(0x35A79B),
            sheetBackground: amoreHex(0xF2FAF8), fieldBackground: .white,
            card: amoreHex(0xFCFEFD), dash: amoreHex(0x8FD0C4),
            iconCycle: [amoreHex(0x5FB8AC), amoreHex(0x7FB8E8), amoreHex(0xA8D8CE)],
            heroImage: "doctor_man",
            gradient: [amoreHex(0xE6F4F1), amoreHex(0xF7FBF9), amoreHex(0xEAF6F3), amoreHex(0xDEF0EE)],
            glowTop: amoreHex(0xCDEEE6), glowBottom: amoreHex(0xDCEEFF),
            dot: .white, sparkle: false),
        // 电竞 · 少年：紫蓝深色，强制深色。
        "amore-esports": AmoreThemePalette(
            category: "amore-esports", isDark: true,
            text: amoreHex(0xE9E6FF), muted: amoreHex(0xA39BD4), primary: amoreHex(0x6D28D9),
            accentText: amoreHex(0xA78BFA), tint: amoreHex(0x8B5CF6),
            sheetBackground: amoreHex(0x0D0A24), fieldBackground: amoreHex(0x171236),
            card: amoreHex(0x120E2E), dash: amoreHex(0x8B5CF6),
            iconCycle: [amoreHex(0x6D28D9), amoreHex(0x2563EB), amoreHex(0x0891B2)],
            heroImage: "esports_boy",
            gradient: [amoreHex(0x0B0824), amoreHex(0x160F3D), amoreHex(0x0E0A33), amoreHex(0x05031A)],
            glowTop: amoreHex(0x6D28D9), glowBottom: amoreHex(0x1D4ED8),
            dot: amoreHex(0xA78BFA), sparkle: true),
    ]

    static func palette(for category: String?) -> AmoreThemePalette? {
        guard let category else { return nil }
        return all[category]
    }
}

/// 新增主题通用背景：渐变 + 双光晕 + 波点/星芒，静态光栅化一次全实例共享。
struct AmorePaletteBackground: View {
    let palette: AmoreThemePalette
    var body: some View {
        AmoreBackgroundRaster(theme: palette.category) {
            ZStack {
                LinearGradient(colors: palette.gradient,
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                RadialGradient(colors: [palette.glowTop.opacity(palette.isDark ? 0.5 : 0.55), .clear],
                               center: .topTrailing, startRadius: 0, endRadius: 340)
                RadialGradient(colors: [palette.glowBottom.opacity(palette.isDark ? 0.45 : 0.5), .clear],
                               center: .bottomLeading, startRadius: 0, endRadius: 320)
                Canvas { context, size in
                    if palette.sparkle {
                        var seed: UInt64 = 0x2545F4914F6CDD1D
                        func next() -> Double {
                            seed = seed &* 6364136223846793005 &+ 1442695040888963407
                            return Double(seed >> 33) / Double(UInt32.max)
                        }
                        let count = max(60, Int(size.width * size.height / 5200))
                        for _ in 0..<count {
                            let x = next() * size.width
                            let y = next() * size.height
                            let diameter = 1.2 + next() * 2.6
                            let alpha = 0.25 + next() * 0.6
                            let rect = CGRect(x: x - diameter / 2, y: y - diameter / 2,
                                              width: diameter, height: diameter)
                            context.fill(Path(ellipseIn: rect),
                                         with: .color(palette.dot.opacity(alpha)))
                            if diameter > 3.1 {
                                var star = Path()
                                let r = diameter * 2.4
                                star.move(to: CGPoint(x: x - r, y: y)); star.addLine(to: CGPoint(x: x + r, y: y))
                                star.move(to: CGPoint(x: x, y: y - r)); star.addLine(to: CGPoint(x: x, y: y + r))
                                context.stroke(star, with: .color(palette.dot.opacity(alpha * 0.55)),
                                               lineWidth: 0.7)
                            }
                        }
                    } else {
                        let spacing: CGFloat = 42
                        var row = 0
                        var y: CGFloat = spacing / 2
                        while y < size.height + spacing {
                            var x: CGFloat = (row % 2 == 0) ? spacing / 2 : spacing
                            while x < size.width + spacing {
                                let diameter: CGFloat = ((row + Int(x / spacing)) % 3 == 0) ? 8 : 5
                                let rect = CGRect(x: x - diameter / 2, y: y - diameter / 2,
                                                  width: diameter, height: diameter)
                                context.fill(Path(ellipseIn: rect),
                                             with: .color(palette.dot.opacity(0.5)))
                                x += spacing
                            }
                            y += spacing
                            row += 1
                        }
                    }
                }
            }
        }
    }
}

/// 新增主题通用虚线卡片。
struct AmorePaletteCard: ViewModifier {
    let palette: AmoreThemePalette
    var radius: CGFloat = 28
    func body(content: Content) -> some View {
        content
            .background(palette.card.opacity(palette.isDark ? 0.88 : 0.96),
                        in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(palette.dash,
                                  style: StrokeStyle(lineWidth: 1.5, dash: [7, 5]))
            }
            .shadow(color: palette.dash.opacity(palette.isDark ? 0.28 : 0.16), radius: 5, y: 2)
    }
}

/// 新增主题通用二级页/sheet 外壳：强制浅/深色防污染、主题 tint 与背景。
struct AmorePaletteSheet: ViewModifier {
    let palette: AmoreThemePalette
    func body(content: Content) -> some View {
        content
            .preferredColorScheme(palette.isDark ? .dark : .light)
            .tint(palette.tint)
            .foregroundStyle(palette.text)
            .scrollContentBackground(.hidden)
            .background { AmorePaletteBackground(palette: palette) }
            .presentationBackground(palette.sheetBackground)
    }
}

/// 新增主题通用 Form/List 外壳。
struct AmorePaletteListStyle: ViewModifier {
    let palette: AmoreThemePalette
    func body(content: Content) -> some View {
        content
            .scrollContentBackground(.hidden)
            .background { AmorePaletteBackground(palette: palette) }
            .tint(palette.tint)
            .foregroundStyle(palette.text)
    }
}

/// 通用图标圆：蜜桃/御姐走原实现，新增主题按调色板三色轮换。
struct AmoreThemedIconCircle: View {
    let symbol: String
    var index: Int
    var body: some View {
        if AmoreYujie.isActive {
            AmoreYujieIconCircle(symbol: symbol, index: index)
        } else if AmorePink.isActive {
            AmorePinkIconCircle(symbol: symbol, index: index)
        } else if let palette = AmoreThemed.palette {
            let slot = abs(index) % palette.iconCycle.count
            Image(systemName: symbol)
                .font(.system(size: 19, weight: .medium))
                .foregroundStyle(.white)
                .frame(width: 44, height: 44)
                .background(palette.iconCycle[slot], in: Circle())
                .overlay(Circle().strokeBorder(palette.dash.opacity(0.55), lineWidth: 1))
                .accessibilityHidden(true)
        } else {
            Image(systemName: symbol)
                .font(.system(size: 19, weight: .medium))
                .frame(width: 44, height: 44)
                .accessibilityHidden(true)
        }
    }
}

/// 全部贴纸主题统一入口：按当前主题分发，蜜桃/御姐保持原实现，
/// 新增四主题走通用调色板实现，非主题原样返回。
extension View {
    @ViewBuilder
    func amoreThemedSheet() -> some View {
        if AmoreYujie.isActive { modifier(AmoreYujieSheet()) }
        else if AmorePink.isActive { modifier(AmorePinkSheet()) }
        else if let palette = AmoreThemed.palette { modifier(AmorePaletteSheet(palette: palette)) }
        else { self }
    }

    @ViewBuilder
    func amoreThemedListStyle() -> some View {
        if AmoreYujie.isActive { modifier(AmoreYujieListStyle()) }
        else if AmorePink.isActive { modifier(AmorePinkListStyle()) }
        else if let palette = AmoreThemed.palette { modifier(AmorePaletteListStyle(palette: palette)) }
        else { self }
    }

    @ViewBuilder
    func amoreThemedCard(radius: CGFloat = 28) -> some View {
        if AmoreYujie.isActive { modifier(AmoreYujieCard(radius: radius)) }
        else if AmorePink.isActive { modifier(AmorePinkCard(radius: radius)) }
        else if let palette = AmoreThemed.palette { modifier(AmorePaletteCard(palette: palette, radius: radius)) }
        else { self }
    }

    @ViewBuilder
    func amoreThemedRow() -> some View {
        if let palette = AmoreThemed.palette {
            self
                .foregroundStyle(palette.text)
                .listRowBackground(palette.card.opacity(palette.isDark ? 0.88 : 0.96))
                .listRowSeparatorTint(palette.dash.opacity(palette.isDark ? 0.55 : 0.7))
        } else { self }
    }

    /// 单一分支：主题切换时不改变视图身份，整个界面的状态不会被重置。
    func amoreThemedTint() -> some View {
        tint(AmoreThemed.palette?.tint)
    }
}

/// 当前是否任一贴纸主题（蜜桃/御姐/少年/国风/赛博/森系/霸总/学长/公子/赛博少年）。
/// 非主题时颜色回退蜜桃值（与旧行为一致，调用方多以 isActive 把关）。
@MainActor enum AmoreThemed {
    static var palette: AmoreThemePalette? {
        AmoreThemePalettes.palette(for: ThemeManager.shared.activeCategory)
    }
    static var isActive: Bool { palette != nil }
    static var isDark: Bool { palette?.isDark ?? false }
    static var heroImage: String? { palette?.heroImage }
    static var text: Color { palette?.text ?? AmorePink.text }
    static var muted: Color { palette?.muted ?? AmorePink.muted }
    static var primary: Color { palette?.primary ?? AmorePink.primary }
    static var accentText: Color { palette?.accentText ?? AmorePink.accentText }
    static var dash: Color { palette?.dash ?? AmorePink.dash }
    static var card: Color { palette?.card ?? AmorePink.card }
    static var tint: Color { palette?.tint ?? AmorePink.tint }
    static var sheetBackground: Color { palette?.sheetBackground ?? AmorePink.sheetBackground }
    static var fieldBackground: Color { palette?.fieldBackground ?? AmorePink.fieldBackground }
    static var iconCycle: [Color] { palette?.iconCycle ?? AmorePink.iconCycle }
    /// 主色底上的前景：金/暖橙主色配白字对比不足，改深色字；其余主题保持白。
    static var onPrimary: Color {
        switch palette?.category {
        case "amore-bazong": return amoreHex(0x171310)
        case "amore-xuezhang": return amoreHex(0x5C3D1E)
        default: return .white
        }
    }
}

/// 按主题分发的背景（蜜桃波点 / 御姐夜幕金闪 / 新增主题通用背景），非主题透明。
/// category 传 nil 时用当前激活主题；ThemeCanvas 预览时传配置的 category。
struct AmoreThemedBackground: View {
    var category: String? = nil
    var body: some View {
        let resolved = category ?? ThemeManager.shared.activeCategory
        if resolved == "amore-yujie" { AmoreYujieBackground() }
        else if resolved == "amore-pink" { AmorePinkBackground() }
        else if let palette = AmoreThemePalettes.palette(for: resolved) {
            AmorePaletteBackground(palette: palette)
        } else { Color.clear }
    }
}
