import SwiftUI
import UIKit

/// The values match the existing `standalone.appearance` UserDefaults setting.
/// Unknown/old values behave like "system" without forcing an interface style.
enum AppearanceMode: String, CaseIterable, Identifiable {
    static let storageKey = "standalone.appearance"

    case system, light, dark

    var id: String { rawValue }

    init(storedValue: String) {
        self = Self(rawValue: storedValue) ?? .system
    }

    var displayName: String {
        switch self {
        case .system: "系统"
        case .light: "浅色"
        case .dark: "深色"
        }
    }

    var interfaceStyle: UIUserInterfaceStyle {
        switch self {
        case .system: .unspecified
        case .light: .light
        case .dark: .dark
        }
    }

    /// Retained for compatibility with view layout and theme tests.
    var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
}

/// UIKit's dynamic providers resolve against the *effective* traits of each
/// presentation. Do not resolve these colors once using the device's system style:
/// SwiftUI can explicitly override the style of the root view or a sheet.
///
/// Every token is a computed property that first consults the remote theme
/// (ThemeManager) and falls back to the original Apple-native value. Because the
/// fallbacks are unchanged, existing views keep working with zero edits, and a
/// missing or invalid theme field simply restores the default look.
enum ChatTheme {
    /// Static defaults — the original palette, used whenever the theme omits a token.
    enum Default {
        static let canvasUIColor = UIColor { $0.userInterfaceStyle == .dark
            ? UIColor(white: 0.0588, alpha: 1) : .white }
        static let settingsBackgroundUIColor = UIColor { $0.userInterfaceStyle == .dark
            ? UIColor(white: 0.12, alpha: 1) : UIColor(white: 0.96, alpha: 1) }
        static let surface = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark
            ? UIColor(white: 0.1529, alpha: 1) : UIColor(white: 0.9686, alpha: 1) })
        static let raised = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark
            ? UIColor(white: 0.2, alpha: 1) : UIColor(white: 0.9255, alpha: 1) })
        static let line = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark
            ? UIColor(white: 0.2588, alpha: 1) : UIColor(white: 0.851, alpha: 1) })
        static let accent = Color(uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor(red: 0.48, green: 0.65, blue: 0.99, alpha: 1)
                : UIColor(red: 0.20, green: 0.39, blue: 0.84, alpha: 1)
        })
        static let thinkingBlue = Color(uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor(red: 0.35, green: 0.54, blue: 0.98, alpha: 1)
                : UIColor(red: 0.19, green: 0.36, blue: 0.79, alpha: 1)
        })
        static let accentWash = Color(uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor(red: 0.13, green: 0.20, blue: 0.34, alpha: 1)
                : UIColor(red: 0.91, green: 0.95, blue: 1.00, alpha: 1)
        })
    }

    @MainActor static var canvasUIColor: UIColor { Default.canvasUIColor }
    @MainActor static var canvas: Color { themed(.canvas, Default.canvasUIColor) }

    static var settingsBackgroundUIColor: UIColor { Default.settingsBackgroundUIColor }
    @MainActor static var settingsBackground: Color { Color(uiColor: settingsBackgroundUIColor) }
    @MainActor static var drawerPreview: Color { Color(uiColor: UIColor { $0.userInterfaceStyle == .dark
        ? UIColor(white: 0.116, alpha: 1) : UIColor(white: 0.959, alpha: 1) }) }

    @MainActor static var surface: Color { themed(.card, Default.surface) }
    @MainActor static var raised: Color { Default.raised }
    @MainActor static var text: Color { themed(.cardText, Color(uiColor: .label)) }
    @MainActor static var muted: Color { Color(uiColor: .secondaryLabel) }
    @MainActor static var line: Color { themed(.divider, Default.line) }
    @MainActor static var accent: Color { themed(.accent, Default.accent) }
    @MainActor static var thinkingBlue: Color { Default.thinkingBlue }
    @MainActor static var accentWash: Color { Default.accentWash }
    @MainActor static var danger: Color { Color(uiColor: .systemRed) }
    @MainActor static var radius: CGFloat {
        ThemeManager.shared.hasCustomTheme ? ThemeManager.shared.bubbleRadius : 16
    }

    /// Resolves a remote token, keeping the UIKit value when it is absent/invalid.
    @MainActor private static func themed(_ key: ThemeManager.TokenKey, _ fallback: UIColor) -> Color {
        let manager = ThemeManager.shared
        guard manager.hasCustomTheme else { return Color(uiColor: fallback) }
        let resolver = UIColor { _ in fallback }
        return manager.color(key, fallback: Color(uiColor: resolver))
    }

    @MainActor private static func themed(_ key: ThemeManager.TokenKey, _ fallback: Color) -> Color {
        let manager = ThemeManager.shared
        guard manager.hasCustomTheme else { return fallback }
        return manager.color(key, fallback: fallback)
    }
}