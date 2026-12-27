import SwiftUI
import UIKit

/// 粉色 Q 版主题（效果图验收）：颜色、波点背景、虚线卡片、贴纸。
/// 仅当当前主题 category == "amore-pink" 时各页面套用贴纸/虚线样式；
/// 颜色本身走 ThemePresets/amore-pink.json 的主题机制。
enum AmorePink {
    @MainActor static var isActive: Bool { ThemeManager.shared.config.themeCategory == "amore-pink" }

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

/// 粉色为主、右下小面积蓝的渐变 + 白色波点背景（直径 4–8pt、间距 42、透明度 0.55）。
struct AmorePinkBackground: View {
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
            // 波点是静态层：光栅化一次后复用，父视图刷新（流式/滚动）不再重绘 Canvas。
            .drawingGroup()
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
        .allowsHitTesting(false)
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
            // 先压平卡片层再算阴影，滚动时复用缓存图层，不对内容逐帧离屏模糊。
            .compositingGroup()
            .shadow(color: AmorePink.dash.opacity(0.25), radius: 16, y: 6)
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
struct AmoreSticker: View {
    let name: String
    var width: CGFloat
    var body: some View {
        Group {
            if let image = AmoreStickerCache.image(named: name, displayWidth: width) {
                Image(uiImage: image).resizable().scaledToFit()
            } else {
                Image(name).resizable().scaledToFit()
            }
        }
        .frame(width: width)
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }
}

/// 贴纸按显示宽度降采样后缓存：原图最大 1920px、只显示 26–232pt，
/// 全尺寸解码位图（girl_cloud 约 9.7MB）不再常驻，每种显示尺寸只解一次。
private enum AmoreStickerCache {
    private static let cache = NSCache<NSString, UIImage>()

    static func image(named name: String, displayWidth: CGFloat) -> UIImage? {
        let key = "\(name)@\(Int(displayWidth.rounded()))" as NSString
        if let cached = cache.object(forKey: key) { return cached }
        guard let original = UIImage(named: name), original.size.width > 0 else { return nil }
        let scale = min(UIScreen.main.scale, 3)
        guard original.size.width * original.scale > displayWidth * scale else {
            cache.setObject(original, forKey: key)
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
        cache.setObject(resized, forKey: key)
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
