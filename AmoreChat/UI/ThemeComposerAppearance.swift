import SwiftUI

/// Presentation only: no message, focus, picker or speech action is owned by a theme.
struct ThemeComposerAppearance {
    typealias Bar = ThemeConfig.InputBar
    var original: Bar?
    var navigation: ThemeConfig.Navigation.Surface?
    var active: [String] = []

    private var states: [Bar.State] {
        (["recording", "sending", "expanded", "typing", "focus", "keyboard"].filter { active.contains($0) } + ["default"])
            .compactMap { original?.states?[$0] }
    }

    func number(_ base: Double?, _ key: KeyPath<Bar.State, Double?>, _ range: ClosedRange<Double>, _ fallback: Double) -> Double {
        for state in states {
            if let value = state[keyPath: key], value.isFinite && range.contains(value) { return value }
        }
        return ThemeProtocol.clamped(base, range, fallback: fallback)
    }

    func paint(_ raw: String?, _ key: KeyPath<Bar.State, String?>, fallback: Color) -> Color {
        let override = states.lazy.compactMap { $0[keyPath: key] }.first(where: ThemeProtocol.validColor)
        return Self.color(override ?? raw, fallback)
    }

    static func color(_ raw: String?, _ fallback: Color) -> Color {
        ThemeColor.parse(ThemeProtocol.validColor(raw) ? raw : nil, fallback: fallback)
    }

    static func weight(_ value: String?) -> Font.Weight {
        switch value {
        case "medium": .medium
        case "semibold": .semibold
        case "bold": .bold
        default: .regular
        }
    }

    var alignment: TextAlignment {
        switch original?.alignment {
        case "center": .center
        case "end": .trailing
        default: .leading
        }
    }

    var radius: CGFloat { number(original?.radius ?? navigation?.radius, \.radius, 0...64, 29) }
    var textHeight: CGFloat { number(original?.height, \.height, 32...220, 40) }
    func widget(side: String) -> some View {
        let decoration = original?.decoration ?? ""
        return Group {
            switch (decoration, side) {
            case ("christmas", "leading"): Text("❄︎")
            case ("christmas", "trailing"): Image(systemName: "sparkles")
            case ("spring", "leading"): Text("🌸")
            case ("spring", "trailing"): Text("🧧")
            default: EmptyView()
            }
        }.font(.system(size: 14, weight: .semibold))
            .foregroundStyle(Self.color(original?.caret, ChatTheme.accent))
            .accessibilityHidden(true)
    }
    func widgetInset(for side: String) -> CGFloat {
        guard let decoration = original?.decoration,
              ["christmas", "spring"].contains(decoration),
              side == "leading" || side == "trailing" else { return 0 }
        return 18
    }
    var bottom: CGFloat { number(original?.bottomInset, \.bottomInset, 0...64, 10) }
    var horizontal: CGFloat { number(original?.paddingX, \.paddingX, 0...64, 16) }
    var paddingY: Double? {
        let value = number(original?.paddingY, \.paddingY, 0...64, -1)
        return value < 0 ? nil : value
    }

    func layer(defaultBackground: Color, defaultBorder: Color, expanded: Bool = false) -> some View {
        let fill = paint(original?.bg ?? navigation?.bg, \.bg, fallback: defaultBackground)
        let border = paint(original?.borderColor ?? navigation?.borderColor, \.borderColor, fallback: defaultBorder)
        let shadow = paint(original?.shadowColor, \.shadowColor, fallback: .black.opacity(0.25))
        let alpha = number(original?.alpha ?? navigation?.alpha, \.alpha, 0...1, 1)
        let glass = number(original?.glassAlpha, \.glassAlpha, 0...1, 1)
        let blur = number(original?.blur ?? navigation?.blur, \.blur, 0...64, 0)
        let stroke = number(original?.borderWidth, \.borderWidth, 0...8, 0.7)
        // 阴影半径封顶 6：大模糊在输入/滚动时逐帧离屏合成，降级后视觉差很小。
        let depth = min(6, number(original?.shadow ?? navigation?.shadow, \.shadow, 0...64, 0))
        // 单行胶囊；展开附件/多行时改圆角矩形，避免高度变大后胶囊变大椭圆。
        let shape = expanded ? AnyShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
                             : AnyShape(Capsule(style: .continuous))
        return ZStack(alignment: .bottomTrailing) {
                ZStack {
                    if blur > 0 { shape.fill(.ultraThinMaterial).opacity(1 - glass * 0.75) }
                    shape.fill(fill.opacity(alpha * glass))
                    if let reference = original?.imageUrl ?? navigation?.imageUrl {
                        ThemeImageLayer(raw: reference, bundledName: nil, fit: false, alpha: alpha * glass, blur: CGFloat(blur))
                    }
                }.clipShape(shape)
                if let widget = original?.decoration, ["christmas","spring"].contains(widget) {
                    Text(widget == "christmas" ? "🎄" : "🧧")
                        .font(.system(size: 14)).padding(.trailing, 16).padding(.bottom, 4)
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
            }.clipShape(shape)
        .overlay { shape.stroke(border, lineWidth: CGFloat(stroke)) }
        .shadow(color: shadow, radius: CGFloat(depth), y: 2)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Only explicit Operit input choices may change native geometry or control order.
struct ThemeComposerPresentation {
    var values: OperitThemeValues?
    enum Layout: Equatable { case original, classic, agent }
    var layout: Layout {
        switch values?.explicitInputStyle {
        case "agent": .agent
        case "classic": .classic
        default: .original
        }
    }
    // Retained for compatibility with existing presentation tests. Layout is now
    // selected as a whole, rather than by exchanging two toolbar controls.
    var attachmentFirst: Bool { layout == .agent }
    var horizontalInset: CGFloat {
        guard let floating = values?.explicitInputFloating else { return 20 }
        return floating ? 20 : 0
    }
    func bottomInset(appearance: ThemeComposerAppearance, safeArea: CGFloat) -> CGFloat {
        max(appearance.bottom, safeArea) + (values?.explicitInputFloating == true ? 8 : 0)
    }
    var transparent: Bool { values?.explicitInputTransparent == true }
    var waterGlass: Bool { transparent && values?.booleans["chat_input_water_glass"] == true }
    var liquidGlass: Bool { transparent && values?.booleans["chat_input_liquid_glass"] == true }
}

/// ButtonStyle keeps the very same native Button/PhotosPicker action and hit target.
struct ThemeComposerButtonStyle: ButtonStyle {
    typealias Control = ThemeConfig.InputBar.Control
    var token: Control?
    var baseTint: Color
    var baseBackground: Color = .clear
    var baseIconSize: CGFloat = 19
    var fallbackOpacity = 0.42
    var surfaceSized = false
    var scaleOnPress = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        let variant = !enabled ? token?.disabled : (configuration.isPressed ? token?.pressed : nil)
        let tint = ThemeComposerAppearance.color(variant?.icon ?? token?.icon, baseTint)
        let fill = ThemeComposerAppearance.color(variant?.bg ?? token?.bg, baseBackground)
        let hit = max(40, ThemeProtocol.clamped(token?.minSize, 36...64, fallback: 40))
        let size = ThemeProtocol.clamped(token?.iconSize ?? token?.size, 10...32, fallback: baseIconSize)
        let visual = max(30, hit - 14, size + 8)
        let radius = ThemeProtocol.clamped(token?.radius, 0...64, fallback: surfaceSized ? 19 : visual / 2)
        let width = ThemeProtocol.clamped(token?.borderWidth, 0...8, fallback: 0)
        let border = ThemeComposerAppearance.color(token?.borderColor, tint)
        let alpha = ThemeProtocol.clamped(token?.alpha, 0...1, fallback: 1)
        let pressedAlpha = ThemeProtocol.clamped(token?.pressedAlpha, 0...1, fallback: scaleOnPress ? 0.70 : 0.85)
        let opacity = ThemeProtocol.clamped(variant?.alpha, 0...1,
            fallback: alpha * (!enabled ? fallbackOpacity : (configuration.isPressed ? pressedAlpha : 1)))
        // 附件瓷砖用圆角矩形，小按钮保持胶囊，避免瓷砖变椭圆。
        let shape = surfaceSized ? AnyShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                                 : AnyShape(Capsule(style: .continuous))
        configuration.label
            .font(.system(size: size, weight: .medium))
            .foregroundStyle(tint)
            .frame(width: surfaceSized ? nil : visual, height: surfaceSized ? nil : visual)
            .background(fill, in: shape)
            .overlay { shape.stroke(border, lineWidth: width).allowsHitTesting(false) }
            .opacity(opacity)
            .scaleEffect(configuration.isPressed && scaleOnPress && !reduceMotion ? 0.94 : 1)
            .frame(minWidth: hit, minHeight: hit)
            .contentShape(Rectangle())
    }

    static func symbol(_ glyph: String?, fallback: String) -> String {
        switch glyph {
        case "circle": "circle.fill"
        case "star": "star.fill"
        case "heart": "heart.fill"
        case "sparkle": "sparkles"
        default: fallback
        }
    }
}
