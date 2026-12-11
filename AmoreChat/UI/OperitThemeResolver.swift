// Operit native adaptation, LGPL-3.0-only, pinned a3613c86176c555dce34e0274c997e3ffdc4ad3e.
// Modified for AmoreChat 2026-12-12. No override is synthesized until explicit apply.
import SwiftUI

extension ThemeConfig {
    func resolvingOperit() -> ThemeConfig {
        guard let o = operit else { return self }
        var result = self
        if o.bool("use_custom_colors") {
            result.buttons = result.buttons ?? Buttons()
            result.buttons?.primaryBg = o.hex("custom_primary_color")
            result.icons = result.icons ?? Icons(); result.icons?.tint = o.hex("custom_secondary_color")
        }
        result.userBubble = resolveBubble(user: true, old: userBubble, values: o)
        result.assistantBubble = resolveBubble(user: false, old: assistantBubble, values: o)
        if let floating = o.explicitInputFloating {
            var input = result.inputBar ?? InputBar()
            input.radius = floating ? 28 : 8
            input.shadow = floating ? 8 : 0
            result.inputBar = input
        }
        if o.explicitInputTransparent {
            var input = result.inputBar ?? InputBar()
            input.bg = "#00000000"; input.borderWidth = 0
            result.inputBar = input
        }
        var nav = result.navigation ?? Navigation()
        if o.bool("toolbar_transparent") || o.bool("chat_header_transparent") { nav.bg = "#00000000" }
        else if o.bool("use_custom_app_bar_color") { nav.bg = o.hex("custom_app_bar_color") }
        if o.bool("force_app_bar_content_color_enabled") { nav.fg = o.string("app_bar_content_color_mode") == "dark" ? "#000000" : "#FFFFFF" }
        if o.bool("use_custom_navigation_drawer_background_color") {
            nav.drawer = nav.drawer ?? Navigation.Surface(); nav.drawer?.bg = o.hex("custom_navigation_drawer_background_color")
        }
        result.navigation = nav
        return result
    }
    private func resolveBubble(user: Bool, old: Bubble?, values o: OperitThemeValues) -> Bubble {
        var b = old ?? Bubble()
        let side = user ? "user" : "ai"
        let bubbleStyle = o.string("chat_style") == "bubble"
        let colorKey = user && !bubbleStyle ? "cursor_user_bubble_color" : "bubble_\(side)_bubble_color"
        if bubbleStyle || user {
            if user && !bubbleStyle && o.bool("cursor_user_bubble_follow_theme") {
                b.bg = o.hex("custom_primary_color") ?? "#E8EAF6"
            } else { b.bg = o.hex(colorKey) ?? (user ? "#E8EAF6" : "#F0F1F4") }
            b.fg = o.hex("bubble_\(side)_text_color") ?? autoText(b.bg, mode: o.string("on_color_mode"))
            b.radius = o.bool(user ? "bubble_rounded_corners_enabled" : "bubble_ai_rounded_corners_enabled") ? 18 : 0
            b.paddingX = o.bounded(user ? "bubble_content_padding_left" : "bubble_ai_content_padding_left", 0...32)
            b.paddingY = 12
        } else { b.bg = nil; b.paddingX = 0; b.paddingY = 0; b.radius = 0 }
        b.maxWidthRatio = o.bool("bubble_wide_layout_enabled") ? 1 : (user ? 0.82 : 0.94)
        b.imageUrl = nil // Native nine-slice surface owns the original PNG.
        return b
    }
    private func autoText(_ raw: String?, mode: String) -> String {
        if mode == "light" { return "#FFFFFF" }; if mode == "dark" { return "#000000" }
        let s = (raw ?? "#FFFFFF").replacingOccurrences(of: "#", with: "")
        let n = UInt64(String(s.prefix(6)), radix: 16) ?? 0xFFFFFF
        let luma = 0.299 * Double((n >> 16) & 255) + 0.587 * Double((n >> 8) & 255) + 0.114 * Double(n & 255)
        return luma > 127.5 ? "#000000" : "#FFFFFF"
    }
}

@MainActor enum OperitRuntime {
    static var values: OperitThemeValues? { ThemeManager.shared.config.operit }
    static func show(_ key: String) -> Bool { values?.bool(key) ?? true }
    static func font(_ size: CGFloat, user: Bool? = nil, values: OperitThemeValues? = nil) -> Font {
        guard let o = values ?? self.values else { return .system(size: size) }
        let side = user.map { $0 ? "bubble_user_" : "bubble_ai_" } ?? ""
        let prefix = o.bool(side + "use_custom_font") ? side : ""
        guard o.bool(prefix + "use_custom_font") else { return .system(size: size) }
        let scaled = size * o.bounded("font_scale", 0.8...1.5)
        if o.string(prefix + "font_type") == "file",
           let name = OperitFontRegistry.name(o.string(prefix + "custom_font_path")) { return .custom(name, size: scaled) }
        switch o.string(prefix + "system_font_name") {
        case "serif": return .system(size: scaled, design: .serif)
        case "monospace": return .system(size: scaled, design: .monospaced)
        case "cursive": return .custom("SnellRoundhand", size: scaled)
        default: return .system(size: scaled)
        }
    }
}

extension OperitThemeValues {
    var appearance: AppearanceMode {
        bool("use_system_theme") ? .system : (string("theme_mode") == "dark" ? .dark : .light)
    }
}
