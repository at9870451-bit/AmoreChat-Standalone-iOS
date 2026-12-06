import Foundation
import SwiftUI
import os

/// Global, observable theme state. The chat, composer, bubbles and chrome read
/// tokens from here through `ChatTheme`, so switching a theme re-renders only
/// the views that depend on those tokens — no restart, no session reload.
/// Observable theme state. Reads happen while rendering SwiftUI on the main
/// actor; every mutation entry point below is `@MainActor` so the snapshot can
/// never be written from a background thread.
@Observable
final class ThemeManager {
    @MainActor static let shared = ThemeManager()

    private static let cacheKey = "standalone.theme.config.v1"
    private static let metaKey = "standalone.theme.meta.v1"
    private static let appliedKey = "standalone.theme.appliedId"

    private(set) var config: ThemeConfig
    private(set) var appliedThemeId: Int64?
    private(set) var appliedThemeName: String?
    private(set) var syncing = false
    private(set) var lastError: String?
    private(set) var gallery: [ThemeSummary] = []
    private(set) var favorites: [ThemeSummary] = []

    private let log = Logger(subsystem: "app.amorechat.standalone", category: "theme")
    private var tokenProvider: () -> String? = { nil }

    private init() {
        config = Self.loadCachedConfig() ?? .default
        appliedThemeId = (UserDefaults.standard.object(forKey: Self.appliedKey) as? NSNumber)?.int64Value
        appliedThemeName = UserDefaults.standard.string(forKey: Self.metaKey)
    }

    // MARK: - Wiring

    func bind(token: @escaping () -> String?) { tokenProvider = token }

    /// Reapplies the cached theme at launch (already loaded in `init`) and then
    /// refreshes from the server in the background. Network failure keeps cache.
    func start() {
        Task { await refreshFromServer() }
    }

    // MARK: - Tokens

    var hasCustomTheme: Bool { appliedThemeId != nil || config.schemaVersion != nil && config.themeName != nil }

    func color(_ key: TokenKey, fallback: Color) -> Color {
        ThemeColor.parse(rawValue(for: key), fallback: fallback)
    }

    private func rawValue(for key: TokenKey) -> String? {
        switch key {
        case .canvas: return config.background?.color
        case .userBubble: return config.userBubble?.bg
        case .userBubbleText: return config.userBubble?.fg
        case .assistantBubble: return config.assistantBubble?.bg
        case .assistantBubbleText: return config.assistantBubble?.fg
        case .inputBar: return config.inputBar?.bg
        case .inputText: return config.inputBar?.fg
        case .placeholder: return config.inputBar?.placeholder
        case .accent: return config.buttons?.primaryBg
        case .icon: return config.icons?.tint
        case .navigation: return config.navigation?.bg
        case .navigationText: return config.navigation?.fg
        case .card: return config.cards?.bg
        case .cardText: return config.cards?.fg
        case .divider: return config.navigation?.divider ?? config.cards?.borderColor
        }
    }

    enum TokenKey {
        case canvas, userBubble, userBubbleText, assistantBubble, assistantBubbleText
        case inputBar, inputText, placeholder, accent, icon
        case navigation, navigationText, card, cardText, divider
    }

    // MARK: - Input bar tokens

    var input: ThemeConfig.InputBar? { config.inputBar }

    /// Ambient animation flags (snow / fireworks) from the active theme.
    var animations: ThemeConfig.Animations? { hasCustomTheme ? config.animations : nil }

    func inputColor(_ hex: String?, fallback: Color) -> Color { ThemeColor.parse(hex, fallback: fallback) }

    var inputBackgroundColor: Color? {
        guard hasCustomTheme, let raw = input?.bg else { return nil }
        return ThemeColor.parse(raw, fallback: .clear)
    }

    var inputCornerRadius: CGFloat { CGFloat(input?.radius ?? 29) }
    var inputBorderWidth: CGFloat { CGFloat(input?.borderWidth ?? 0.7) }
    var inputBlur: Double { input?.blur ?? 0 }
    var inputAlpha: Double { input?.alpha ?? 1 }
    var inputHeight: CGFloat? { input?.height.map { CGFloat($0) } }
    var inputPaddingX: CGFloat { CGFloat(input?.paddingX ?? 16) }
    var inputPaddingY: CGFloat { CGFloat(input?.paddingY ?? 10) }
    var inputFontSize: CGFloat? { input?.fontSize.map { CGFloat($0) } }
    var inputCaretColor: Color? {
        guard hasCustomTheme, let raw = input?.caret else { return nil }
        return ThemeColor.parse(raw, fallback: .blue)
    }

    /// Button token lookup with fallback to the caller's default.
    func control(_ name: String) -> ThemeConfig.InputBar.Control? {
        hasCustomTheme ? input?.buttons?[name] : nil
    }

    func chipLabel(_ name: String) -> ThemeConfig.InputBar.Label? {
        hasCustomTheme ? input?.labels?[name] : nil
    }

    func state(_ name: String) -> ThemeConfig.InputBar.State? {
        hasCustomTheme ? input?.states?[name] : nil
    }

    var bubbleRadius: CGFloat { CGFloat(config.userBubble?.radius ?? 18) }
    var assistantBubbleRadius: CGFloat { CGFloat(config.assistantBubble?.radius ?? 18) }
    var inputRadius: CGFloat { CGFloat(config.inputBar?.radius ?? 20) }
    var chromeBlur: Double { config.glassEffect?.blur ?? 20 }

    // MARK: - Remote

    func refreshGallery() async {
        await load(path: "/api/v1/themes", into: \.gallery)
    }

    func refreshFavorites() async {
        guard tokenProvider() != nil else { favorites = []; return }
        await load(path: "/api/v1/user/themes/favorites", into: \.favorites)
    }

    private func load(path: String, into keyPath: ReferenceWritableKeyPath<ThemeManager, [ThemeSummary]>) async {
        guard let url = BackendConfig.apiURL(path) as URL? else { return }
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        if let token = tokenProvider() { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { return }
            let list = try JSONDecoder().decode([ThemeSummary].self, from: data)
            self[keyPath: keyPath] = list
            lastError = nil
        } catch {
            lastError = error.localizedDescription
            log.debug("theme list failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Applies the user's saved theme, else the last locally cached one.
    func refreshFromServer() async {
        guard let token = tokenProvider() else { return }
        await refreshGallery()
        var request = URLRequest(url: BackendConfig.apiURL("/api/v1/user/theme"))
        request.timeoutInterval = 15
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { return }
            let payload = try JSONSerialization.jsonObject(with: data) as? [String: Any]
            guard let raw = payload?["config"] else { return }
            let cfgData = try JSONSerialization.data(withJSONObject: raw)
            let decoded = try JSONDecoder().decode(ThemeConfig.self, from: cfgData)
            config = decoded
            appliedThemeId = (payload?["themeId"] as? NSNumber)?.int64Value
            appliedThemeName = payload?["themeName"] as? String
            cache()
        } catch {
            log.debug("theme sync failed, keeping cache: \(error.localizedDescription, privacy: .public)")
        }
    }

    // MARK: - Actions

    func apply(themeId: Int64, name: String?) async {
        syncing = true
        defer { syncing = false }
        guard let token = tokenProvider() else { lastError = "请先登录"; return }
        var request = URLRequest(url: BackendConfig.apiURL("/api/v1/user/theme"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.httpBody = try? JSONSerialization.data(withJSONObject: ["themeId": themeId])
        do {
            let (_, response) = try await URLSession.shared.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode ?? 0 < 300 else { lastError = "应用主题失败"; return }
            appliedThemeId = themeId
            appliedThemeName = name
            UserDefaults.standard.set(NSNumber(value: themeId), forKey: Self.appliedKey)
            UserDefaults.standard.set(name, forKey: Self.metaKey)
            await refreshFromServer()
        } catch { lastError = error.localizedDescription }
    }

    /// Editor preview: updates tokens only (no network, no persistence).
    func previewLocal(_ cfg: ThemeConfig) {
        config = cfg
    }

    /// DIY: applies immediately and stores on the server for cross-device use.
    func applyCustom(_ cfg: ThemeConfig) async {
        config = cfg
        appliedThemeId = nil
        cache()
        guard let token = tokenProvider(), let body = try? JSONEncoder().encode(cfg) else { return }
        var request = URLRequest(url: BackendConfig.apiURL("/api/v1/user/theme/custom"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.httpBody = try? JSONSerialization.data(withJSONObject: ["config": (try? JSONSerialization.jsonObject(with: body)) ?? [:]])
        _ = try? await URLSession.shared.data(for: request)
    }

    func resetToDefault() async {
        config = .default
        appliedThemeId = nil
        appliedThemeName = nil
        UserDefaults.standard.removeObject(forKey: Self.appliedKey)
        UserDefaults.standard.removeObject(forKey: Self.metaKey)
        UserDefaults.standard.removeObject(forKey: Self.cacheKey)
    }

    func toggleFavorite(_ theme: ThemeSummary) async {
        guard let token = tokenProvider() else { return }
        var request = URLRequest(url: BackendConfig.apiURL("/api/v1/user/themes/\(theme.id)/favorite"))
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        _ = try? await URLSession.shared.data(for: request)
        await refreshFavorites()
    }

    // MARK: - Cache

    private func cache() {
        if let data = try? JSONEncoder().encode(config) {
            UserDefaults.standard.set(data, forKey: Self.cacheKey)
        }
    }

    private static func loadCachedConfig() -> ThemeConfig? {
        guard let data = UserDefaults.standard.data(forKey: cacheKey) else { return nil }
        return try? JSONDecoder().decode(ThemeConfig.self, from: data)
    }
}