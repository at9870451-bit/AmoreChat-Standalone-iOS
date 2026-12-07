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
    var textHeight: CGFloat { number(original?.height, \.height, 32...220, 44) }
    var bottom: CGFloat { number(original?.bottomInset, \.bottomInset, 0...64, 10) }
    var horizontal: CGFloat { number(original?.paddingX, \.paddingX, 0...64, 16) }
    var paddingY: Double? {
        let value = number(original?.paddingY, \.paddingY, 0...64, -1)
        return value < 0 ? nil : value
    }

    func layer(defaultBackground: Color, defaultBorder: Color) -> some View {
        let fill = paint(original?.bg ?? navigation?.bg, \.bg, fallback: defaultBackground)
        let border = paint(original?.borderColor ?? navigation?.borderColor, \.borderColor, fallback: defaultBorder)
        let shadow = paint(original?.shadowColor, \.shadowColor, fallback: .black.opacity(0.25))
        let alpha = number(original?.alpha ?? navigation?.alpha, \.alpha, 0...1, 1)
        let glass = number(original?.glassAlpha, \.glassAlpha, 0...1, 1)
        let blur = number(original?.blur ?? navigation?.blur, \.blur, 0...64, 0)
        let stroke = number(original?.borderWidth, \.borderWidth, 0...8, 0.7)
        let depth = number(original?.shadow ?? navigation?.shadow, \.shadow, 0...64, 0)
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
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
                        .font(.system(size: 14)).padding(.trailing, 4).padding(.bottom, 2)
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
            }.clipShape(shape)
        .overlay { shape.strokeBorder(border, lineWidth: CGFloat(stroke)) }
        .shadow(color: shadow, radius: CGFloat(depth))
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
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

    func widget(side: String) -> some View {
        let mark = original?.decoration
        let glyph = side == "leading" ? (mark?.split(separator: ",").first.map(String.init) ?? "") : (mark?.split(separator: ",").dropFirst().first.map(String.init) ?? "")
        Group {
            switch glyph {
            case "sparkles": Image(systemName: "sparkles")
            case "star": Image(systemName: "star.fill")
            case "heart": Image(systemName: "heart.fill")
            case "music.note": Image(systemName: "music.note")
            case "leaf": Image(systemName: "leaf.fill")
            case "circle": Circle().fill(ThemeComposerAppearance.color(original?.caret, ChatTheme.accent)).frame(width: 8, height: 8)
            case "snowflake": Image(systemName: "snowflake")
            case "bell": Image(systemName: "bell.fill")
            case "lantern": Text("🏮").font(.system(size: 14))
            case "gift": Image(systemName: "gift.fill")
            case "candy": Text("🍬").font(.system(size: 14))
            default: EmptyView()
            }
        }.font(.system(size: 11, weight: .semibold))
            .foregroundStyle(ThemeComposerAppearance.color(original?.caret, ChatTheme.accent))
            .accessibilityHidden(true)
    }

    func widgetInset(for side: String) -> CGFloat {
        let mark = original?.decoration?.split(separator: ",").map(String.init) ?? []
        return mark.contains(side == "leading" ? "left" : "right") ? 16 : 0
    }

    func layer(defaultBackground: Color, defaultBorder: Color) -> some View {
        let variant = !enabled ? token?.disabled : (configuration.isPressed ? token?.pressed : nil)
        let color = ThemeComposerAppearance.color(variant?.icon ?? token?.icon, baseTint)
        let background = ThemeComposerAppearance.color(variant?.bg ?? token?.bg, baseBackground)
        let range = ThemeProtocol.clamped(token?.minSize, 36...64, fallback: 44)
        let hit = max(44, range)
        let size = ThemeProtocol.clamped(token?.iconSize ?? token?.size, 10...32, fallback: baseIconSize)
        let visual = max(30, hit - 14, size + 8)
        let radius = ThemeProtocol.clamped(token?.radius, 0...64, fallback: surfaceSized ? 19 : visual / 2)
        let line = ThemeProtocol.clamped(token?.borderWidth, 0...8, fallback: 0)
        let border = ThemeComposerAppearance.color(token?.borderColor, color)
        let alpha = ThemeProtocol.clamped(token?.alpha, 0...1, fallback: 1)
        let fallbackPress = ThemeProtocol.clamped(token?.pressedAlpha, 0...1, fallback: scaleOnPress ? 0.70 : 0.85)
        let opacity = ThemeProtocol.clamped(variant?.alpha, 0...1,
            fallback: alpha * (!enabled ? fallbackOpacity : (configuration.isPressed ? fallbackPress : 1)))
        let shape = RoundedRectangle(cornerRadius: CGFloat(radius), style: .continuous)
        configuration.label
            .font(.system(size: CGFloat(size), weight: .medium))
            .foregroundStyle(color)
            .frame(width: surfaceSized ? nil : CGFloat(visual), height: surfaceSized ? nil : CGFloat(visual))
            .background(background, in: shape)
            .overlay { shape.strokeBorder(border, lineWidth: CGFloat(line)).allowsHitTesting(false) }
            .opacity(opacity)
            .scaleEffect(configuration.isPressed && scaleOnPress && !reduceMotion ? 0.94 : 1)
            .frame(minWidth: CGFloat(hit), minHeight: CGFloat(hit))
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
