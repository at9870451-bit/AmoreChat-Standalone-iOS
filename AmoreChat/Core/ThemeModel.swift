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
    var operit: OperitThemeValues? = nil

    struct Background: Codable, Sendable, Equatable {
        var type: String?          // color | gradient | image
        var color: String? = nil
        var colors: [String]? = nil
        var angle: Double? = nil
        var imageUrl: String? = nil
        var blur: Double? = nil
        var overlayAlpha: Double? = nil
        var alpha: Double? = nil
        var scale: Double? = nil
        var fit: String? = nil
        var cropX: Double? = nil
        var cropY: Double? = nil
        var perPage: [String: Background]? = nil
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
        var fontSize: Double? = nil
        var fontWeight: String? = nil
        var lineSpacing: Double? = nil
        var shadowColor: String? = nil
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
        var glassAlpha: Double? = nil
        var shadowColor: String? = nil
        var lineSpacing: Double? = nil
        var alignment: String? = nil
        var decoration: String? = nil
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
            var glyph: String? = nil
            var iconSize: Double? = nil
            var pressed: Variant? = nil
            var disabled: Variant? = nil
            struct Variant: Codable, Sendable, Equatable { var bg: String? = nil; var icon: String? = nil; var alpha: Double? = nil }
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
            var bg: String? = nil; var borderColor: String? = nil; var borderWidth: Double? = nil
            var radius: Double? = nil; var glassAlpha: Double? = nil; var blur: Double? = nil
            var shadow: Double? = nil; var shadowColor: String? = nil; var alpha: Double? = nil
            var height: Double? = nil; var paddingX: Double? = nil; var paddingY: Double? = nil; var bottomInset: Double? = nil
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
        var bottom: Surface? = nil; var drawer: Surface? = nil
        struct Surface: Codable, Sendable, Equatable { var bg: String? = nil; var fg: String? = nil; var radius: Double? = nil; var borderColor: String? = nil; var shadow: Double? = nil; var blur: Double? = nil; var alpha: Double? = nil; var imageUrl: String? = nil }
    }

    struct Cards: Codable, Sendable, Equatable {
        var bg: String? = nil
        var fg: String? = nil
        var radius: Double? = nil
        var borderColor: String? = nil
        var shadow: Double? = nil
        var actionBar: Navigation.Surface? = nil; var avatar: Navigation.Surface? = nil
    }

    struct Typography: Codable, Sendable, Equatable {
        var fontFamily: String? = nil
        var titleSize: Double? = nil
        var bodySize: Double? = nil
        var captionSize: Double? = nil
        var lineHeight: Double? = nil
        var muted: String? = nil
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
            var festival: String? = nil
        }
    }

    struct Assets: Codable, Sendable, Equatable {
        var background: String? = nil
        var splash: String? = nil
        var preview: String? = nil
    }

    static let `default` = ThemeConfig(schemaVersion: 1)

    init(schemaVersion: Int? = nil) {
        self.schemaVersion = schemaVersion
    }

    /// Decode each top-level known field independently: an unknown type in one
    /// optional field must not discard the rest of a valid theme document.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try? c.decode(Int.self, forKey: .schemaVersion)
        themeId = try? c.decode(Int64.self, forKey: .themeId)
        themeName = try? c.decode(String.self, forKey: .themeName)
        themeVersion = try? c.decode(Int.self, forKey: .themeVersion)
        themeCategory = try? c.decode(String.self, forKey: .themeCategory)
        themeStartTime = try? c.decode(String.self, forKey: .themeStartTime)
        themeEndTime = try? c.decode(String.self, forKey: .themeEndTime)
        background = try? c.decode(Background.self, forKey: .background)
        userBubble = try? c.decode(Bubble.self, forKey: .userBubble)
        assistantBubble = try? c.decode(Bubble.self, forKey: .assistantBubble)
        inputBar = try? c.decode(InputBar.self, forKey: .inputBar)
        buttons = try? c.decode(Buttons.self, forKey: .buttons)
        icons = try? c.decode(Icons.self, forKey: .icons)
        navigation = try? c.decode(Navigation.self, forKey: .navigation)
        cards = try? c.decode(Cards.self, forKey: .cards)
        typography = try? c.decode(Typography.self, forKey: .typography)
        glassEffect = try? c.decode(GlassEffect.self, forKey: .glassEffect)
        animations = try? c.decode(Animations.self, forKey: .animations)
        assets = try? c.decode(Assets.self, forKey: .assets)
        operit = try? c.decode(OperitThemeValues.self, forKey: .operit)
    }

    /// Snake-case aliases are normalized by ThemeProtocol; canonical editor keys stay camelCase.
    private enum CodingKeys: String, CodingKey {
        case schemaVersion, themeId, themeName, themeVersion, themeCategory, themeStartTime, themeEndTime
        case background, userBubble, assistantBubble, inputBar, buttons, icons, navigation, cards, typography
        case glassEffect, animations, assets, operit
    }
}

/// One row in the theme gallery.
struct ThemeSummary: Codable, Identifiable, Sendable, Equatable {
    let id: Int64
    let code: String
    var name: String
    let category: String
    let status: String
    let version: Int
    let schemaVersion: Int
    let previewUrl: String?
    let startAt: String?
    let endAt: String?
    let official: Bool

    init(id: Int64, code: String, name: String, category: String, version: Int, previewUrl: String?) {
        self.id = id; self.code = code; self.name = name; self.category = category
        self.version = version; self.previewUrl = previewUrl
        self.status = "PUBLISHED"; self.schemaVersion = 1; self.official = true
        self.startAt = nil; self.endAt = nil
    }

    var scheduled: Bool {
        official && ["christmas", "spring", "festival", "valentine", "summer"].contains(category) &&
        startAt != nil && endAt != nil && ThemeProtocol.available(startAt, endAt)
    }

    private enum CodingKeys: String, CodingKey {
        case id, code, name, category, status, version, schemaVersion, previewUrl, startAt, endAt, official
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(Int64.self, forKey: .id)
        code = try c.decode(String.self, forKey: .code)
        name = try c.decode(String.self, forKey: .name)
        category = try c.decode(String.self, forKey: .category)
        status = try c.decode(String.self, forKey: .status)
        version = try c.decode(Int.self, forKey: .version)
        schemaVersion = try c.decode(Int.self, forKey: .schemaVersion)
        previewUrl = try c.decodeIfPresent(String.self, forKey: .previewUrl)
        startAt = try c.decodeIfPresent(String.self, forKey: .startAt)
        endAt = try c.decodeIfPresent(String.self, forKey: .endAt)
        official = try c.decodeIfPresent(Bool.self, forKey: .official) ?? false
    }
}

/// #RRGGBB / #RRGGBBAA parsing with a safe fallback.
enum ThemeColor {
    /// hex 解析在每行/每控件 body 里被反复调用（trim+扫描）；合法 hex 缓存解析结果。
    private final class Box { let color: Color; init(_ color: Color) { self.color = color } }
    private static let cache: NSCache<NSString, Box> = {
        let cache = NSCache<NSString, Box>(); cache.countLimit = 256; return cache
    }()

    static func parse(_ hex: String?, fallback: Color) -> Color {
        guard let hex else { return fallback }
        if let cached = cache.object(forKey: hex as NSString) { return cached.color }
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
        let color = Color(.sRGB, red: r, green: g, blue: b, opacity: a)
        cache.setObject(Box(color), forKey: hex as NSString)
        return color
    }
}