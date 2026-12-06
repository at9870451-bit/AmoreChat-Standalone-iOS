import SwiftUI

/// Theme protocol v1 (see docs/theme-protocol-v1.md on the server).
/// Every field is optional: a missing or malformed value falls back to the
/// built-in default, so an older client can still render a newer theme.
struct ThemeConfig: Codable, Sendable, Equatable {
    var schemaVersion: Int? = nil
    var themeId: Int64? = nil
    var themeName: String? = nil
    var themeVersion: Int? = nil
    var themeCategory: String? = nil
    var themeStartTime: String? = nil
    var themeEndTime: String? = nil
    var background: Background? = nil
    var userBubble: Bubble? = nil
    var assistantBubble: Bubble? = nil
    var inputBar: InputBar? = nil
    var buttons: Buttons? = nil
    var icons: Icons? = nil
    var navigation: Navigation? = nil
    var cards: Cards? = nil
    var typography: Typography? = nil
    var glassEffect: GlassEffect? = nil
    var animations: Animations? = nil
    var assets: Assets? = nil

    struct Background: Codable, Sendable, Equatable {
        var type: String?          // color | gradient | image
        var color: String? = nil
        var colors: [String]? = nil
        var angle: Double? = nil
        var imageUrl: String? = nil
        var blur: Double? = nil
        var overlayAlpha: Double? = nil
    }

    struct Bubble: Codable, Sendable, Equatable {
        var bg: String? = nil
        var fg: String? = nil
        var radius: Double? = nil
        var alpha: Double? = nil
        var borderWidth: Double? = nil
        var borderColor: String? = nil
        var shadow: Double? = nil
        var paddingX: Double? = nil
        var paddingY: Double? = nil
        var maxWidthRatio: Double? = nil
        var imageUrl: String? = nil
    }

    struct InputBar: Codable, Sendable, Equatable {
        var bg: String? = nil
        var fg: String? = nil
        var placeholder: String? = nil
        var borderColor: String? = nil
        var radius: Double? = nil
        var alpha: Double? = nil
        var blur: Double? = nil
        var shadow: Double? = nil
        var sendBg: String? = nil
        var sendFg: String? = nil
        var voiceBg: String? = nil
        var voiceFg: String? = nil

        // Extended input-bar theming (all optional, defaults keep the old look).
        var imageUrl: String? = nil
        var borderWidth: Double? = nil
        var height: Double? = nil
        var paddingX: Double? = nil
        var paddingY: Double? = nil
        var bottomInset: Double? = nil
        var fontSize: Double? = nil
        var fontWeight: String? = nil
        var lineHeight: Double? = nil
        var caret: String? = nil
        var innerBg: String? = nil
        var innerAlpha: Double? = nil
        var buttons: [String: Control]? = nil
        var labels: [String: Label]? = nil
        var states: [String: State]? = nil

        /// One functional button (attach / send / voice / call / thinking / search).
        struct Control: Codable, Sendable, Equatable {
            var icon: String? = nil
            var bg: String? = nil
            var size: Double? = nil
            var minSize: Double? = nil
            var radius: Double? = nil
            var borderWidth: Double? = nil
            var borderColor: String? = nil
            var alpha: Double? = nil
            var pressedAlpha: Double? = nil
        }

        /// Toggle chip such as 深度思考 / 智能搜索.
        struct Label: Codable, Sendable, Equatable {
            var bg: String? = nil
            var onBg: String? = nil
            var fg: String? = nil
            var onFg: String? = nil
            var icon: String? = nil
            var onIcon: String? = nil
            var radius: Double? = nil
            var borderColor: String? = nil
            var gap: Double? = nil
            var alpha: Double? = nil
        }

        /// default / focus / typing / expanded / recording / sending.
        struct State: Codable, Sendable, Equatable {
            var bg: String? = nil
            var borderColor: String? = nil
            var alpha: Double? = nil
            var shadow: Double? = nil
        }
    }

    struct Buttons: Codable, Sendable, Equatable {
        var primaryBg: String? = nil
        var primaryFg: String? = nil
        var radius: Double? = nil
        var iconSize: Double? = nil
        var borderWidth: Double? = nil
        var borderColor: String? = nil
    }

    struct Icons: Codable, Sendable, Equatable {
        var tint: String? = nil
        var size: Double? = nil
    }

    struct Navigation: Codable, Sendable, Equatable {
        var bg: String? = nil
        var fg: String? = nil
        var blur: Double? = nil
        var divider: String? = nil
        var titleSize: Double? = nil
    }

    struct Cards: Codable, Sendable, Equatable {
        var bg: String? = nil
        var fg: String? = nil
        var radius: Double? = nil
        var borderColor: String? = nil
        var shadow: Double? = nil
    }

    struct Typography: Codable, Sendable, Equatable {
        var fontFamily: String? = nil
        var titleSize: Double? = nil
        var bodySize: Double? = nil
        var captionSize: Double? = nil
        var lineHeight: Double? = nil
    }

    struct GlassEffect: Codable, Sendable, Equatable {
        var enabled: Bool? = nil
        var blur: Double? = nil
        var tint: String? = nil
        var alpha: Double? = nil
    }

    struct Animations: Codable, Sendable, Equatable {
        var snow: Effect? = nil
        var fireworks: Effect? = nil
        var splash: Splash? = nil

        struct Effect: Codable, Sendable, Equatable {
            var enabled: Bool? = nil
            var density: Double? = nil
            var speed: Double? = nil
        }
        struct Splash: Codable, Sendable, Equatable {
            var enabled: Bool? = nil
            var imageUrl: String? = nil
        }
    }

    struct Assets: Codable, Sendable, Equatable {
        var background: String? = nil
        var splash: String? = nil
        var preview: String? = nil
    }

    static let `default` = ThemeConfig(schemaVersion: 1)

    /// Unknown keys are ignored by Codable automatically; this mapping only
    /// translates snake_case from the server.
    enum CodingKeys: String, CodingKey {
        case schemaVersion = "schema_version"
        case themeId = "theme_id", themeName = "theme_name", themeVersion = "theme_version"
        case themeCategory = "theme_category", themeStartTime = "theme_start_time"
        case themeEndTime = "theme_end_time"
        case background, userBubble = "user_bubble", assistantBubble = "assistant_bubble"
        case inputBar = "input_bar", buttons, icons, navigation, cards, typography
        case glassEffect = "glass_effect", animations, assets
    }
}

/// One row in the theme gallery.
struct ThemeSummary: Codable, Identifiable, Sendable, Equatable {
    let id: Int64
    let code: String
    let name: String
    let category: String
    let status: String
    let version: Int
    let schemaVersion: Int
    let previewUrl: String?
    let startAt: String?
    let endAt: String?
    let official: Bool
}

/// #RRGGBB / #RRGGBBAA parsing with a safe fallback.
enum ThemeColor {
    static func parse(_ hex: String?, fallback: Color) -> Color {
        guard let hex else { return fallback }
        var s = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("#") { s.removeFirst() }
        guard (s.count == 6 || s.count == 8), let value = UInt64(s, radix: 16) else { return fallback }
        let r, g, b, a: Double
        if s.count == 8 {
            r = Double((value >> 24) & 0xFF) / 255
            g = Double((value >> 16) & 0xFF) / 255
            b = Double((value >> 8) & 0xFF) / 255
            a = Double(value & 0xFF) / 255
        } else {
            r = Double((value >> 16) & 0xFF) / 255
            g = Double((value >> 8) & 0xFF) / 255
            b = Double(value & 0xFF) / 255
            a = 1
        }
        return Color(.sRGB, red: r, green: g, blue: b, opacity: a)
    }
}