import SwiftUI

/// 玻璃质感（参考雪夜桌面）：毛玻璃半透明 + 主题色 tint + 高光描边 + 柔和阴影，
/// 背景壁纸/渐变透出。用系统 material blur（.ultraThinMaterial / .regularMaterial），
/// tint 只压低透明度一层，文字仍走主题 text 色，不糊字。
/// AI 自定义主题的边框样式（虚线/发光）也在这里生效，见 AIThemeRuntime。
struct AmoreGlassModifier: ViewModifier {
    var radius: CGFloat = 24
    /// 主题色 tint；nil 时取当前主题主色（非主题取系统 accent）。
    var tint: Color? = nil
    /// true = .ultraThinMaterial（图标/小组件，更透）；false = .regularMaterial（栏/卡片，字更稳）。
    var thin: Bool = false
    var shadowRadius: CGFloat = 10

    private var resolvedTint: Color {
        if let tint { return tint }
        return AmoreThemed.isActive ? AmoreThemed.primary : ChatTheme.accent
    }

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let borderStyle = AIThemeRuntime.borderStyle
        let glow = borderStyle == "glow"
        content
            .background {
                ZStack {
                    // 毛玻璃底：背景透出并被模糊。
                    shape.fill(thin ? Material.ultraThinMaterial : Material.regularMaterial)
                    // 主题色 tint：只染一层低透明度，适配各主题又不压字。
                    shape.fill(resolvedTint.opacity(thin ? 0.16 : 0.12))
                    // 顶部高光渐变：雪夜桌面那种玻璃反光。
                    shape.fill(
                        LinearGradient(
                            colors: [.white.opacity(AmoreThemed.isDark ? 0.20 : 0.42),
                                     .white.opacity(0.04),
                                     .clear],
                            startPoint: .top, endPoint: .bottom))
                }
                .shadow(color: glow ? resolvedTint.opacity(0.45)
                        : .black.opacity(AmoreThemed.isDark ? 0.32 : 0.12),
                        radius: glow ? shadowRadius + 4 : shadowRadius, y: 3)
            }
            .overlay {
                // 高光描边：上亮下淡的白边，虚线主题改虚线描边。
                if borderStyle == "dashed" {
                    shape.strokeBorder(
                        LinearGradient(colors: [.white.opacity(0.85),
                                                resolvedTint.opacity(0.55)],
                                       startPoint: .topLeading, endPoint: .bottomTrailing),
                        style: StrokeStyle(lineWidth: 1.2, dash: [6, 4]))
                        .allowsHitTesting(false)
                } else if borderStyle != "none" {
                    shape.strokeBorder(
                        LinearGradient(colors: [.white.opacity(0.90),
                                                .white.opacity(0.28),
                                                resolvedTint.opacity(0.35)],
                                       startPoint: .topLeading, endPoint: .bottomTrailing),
                        lineWidth: 1)
                        .allowsHitTesting(false)
                }
            }
    }
}

extension View {
    /// 玻璃表面：小手机桌面图标/小组件/卡片、底部 tab、dock 统一走这里。
    /// radius 传 999 即胶囊形。
    func amoreGlass(radius: CGFloat = 24, tint: Color? = nil,
                    thin: Bool = false, shadowRadius: CGFloat = 10) -> some View {
        modifier(AmoreGlassModifier(radius: radius, tint: tint,
                                    thin: thin, shadowRadius: shadowRadius))
    }
}
