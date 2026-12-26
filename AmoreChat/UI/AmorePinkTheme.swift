import SwiftUI

/// 粉色 Q 版主题（效果图验收）：颜色、波点背景、虚线卡片、贴纸。
/// 仅当当前主题 category == "amore-pink" 时各页面套用贴纸/虚线样式；
/// 颜色本身走 ThemePresets/amore-pink.json 的主题机制。
enum AmorePink {
    @MainActor static var isActive: Bool { ThemeManager.shared.config.themeCategory == "amore-pink" }

    static let text = Color(red: 0x5B / 255, green: 0x23 / 255, blue: 0x33 / 255)
    static let muted = Color(red: 0xA0 / 255, green: 0x6A / 255, blue: 0x7A / 255)
    static let primary = Color(red: 0xFF / 255, green: 0x5C / 255, blue: 0x9A / 255)
    static let card = Color(red: 0xFF / 255, green: 0xF9 / 255, blue: 0xFB / 255)
    static let dash = Color(red: 0xFF / 255, green: 0x9E / 255, blue: 0xC4 / 255)
    static let iconPink = Color(red: 0xFF / 255, green: 0xB3 / 255, blue: 0xCD / 255)
    static let iconPurple = Color(red: 0xC4 / 255, green: 0xB5 / 255, blue: 0xFD / 255)
    static let iconBlue = Color(red: 0x93 / 255, green: 0xC5 / 255, blue: 0xFD / 255)
    static let iconCycle: [Color] = [iconPink, iconPurple, iconBlue]
}

/// 粉蓝紫渐变 + 白色波点背景（直径 4–8pt、间距 42、透明度 0.55）。
struct AmorePinkBackground: View {
    var body: some View {
        ZStack {
            LinearGradient(
                colors: [
                    Color(red: 0xFF / 255, green: 0xDC / 255, blue: 0xE9 / 255),
                    Color(red: 0xDC / 255, green: 0xEE / 255, blue: 0xFF / 255),
                    Color(red: 0xE9 / 255, green: 0xDF / 255, blue: 0xFF / 255),
                ],
                startPoint: .topLeading, endPoint: .bottomTrailing)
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
        .ignoresSafeArea()
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }
}

/// 虚线卡片：#FFF9FB 透明 0.96、圆角 28、1.5 粉虚线边框、粉阴影。
struct AmorePinkCard: ViewModifier {
    func body(content: Content) -> some View {
        content
            .background(AmorePink.card.opacity(0.96),
                        in: RoundedRectangle(cornerRadius: 28, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 28, style: .continuous)
                    .strokeBorder(AmorePink.dash,
                                  style: StrokeStyle(lineWidth: 1.5, dash: [7, 5]))
            }
            .shadow(color: AmorePink.dash.opacity(0.25), radius: 16, y: 6)
    }
}

extension View {
    @ViewBuilder
    func amorePinkCard() -> some View {
        if AmorePink.isActive { modifier(AmorePinkCard()) } else { self }
    }
}

/// 贴纸素材（Assets.xcassets 里的 amore_* 透明底原图，禁止 emoji 冒充）。
struct AmoreSticker: View {
    let name: String
    var width: CGFloat
    var body: some View {
        Image(name)
            .resizable()
            .scaledToFit()
            .frame(width: width)
            .accessibilityHidden(true)
            .allowsHitTesting(false)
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
