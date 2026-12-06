import Foundation
import SwiftUI
import os

/// Account-scoped theme state with a lossless, local-first JSON draft.
@MainActor @Observable
final class ThemeManager {
    static let shared = ThemeManager()
    private static let cacheKey = "standalone.theme.document.v1"
    private var accountID: Int64?
    private var tokenProvider: @MainActor () -> String? = { nil }
    private var accountProvider: @MainActor () -> Int64? = { nil }
    private let client = BackendClient()
    private let log = Logger(subsystem: "app.amorechat.standalone", category: "theme")
    private var sourceDocument: ThemeJSONValue?
    private var previewing = false
    private var revision: UInt64 = 0

    private(set) var config: ThemeConfig = .default
    private(set) var appliedThemeId: Int64?
    private(set) var appliedThemeName: String?
    private(set) var syncing = false
    private(set) var lastError: String?
    private(set) var gallery: [ThemeSummary] = []
    private(set) var favorites: [ThemeSummary] = []

    private init() { restore() }

    func bind(token: @escaping @MainActor () -> String?, account: @escaping @MainActor () -> Int64?) {
        tokenProvider = token
        accountProvider = account
        selectAccount()
    }

    private func selectAccount() {
        let next = accountProvider()
        guard accountID != next else { return }
        accountID = next
        revision &+= 1
        gallery = []
        favorites = []
        syncing = false
        lastError = nil
        restore()
    }

    func start() async { selectAccount(); await refreshFromServer() }

    private var cacheAccountKey: String {
        "\(Self.cacheKey).\(accountID.map(String.init) ?? "anonymous")"
    }

    private func restore() {
        let defaults = UserDefaults.standard
        if let data = defaults.data(forKey: cacheAccountKey),
           let document = ThemeJSONValue.parse(data),
           let (decoded, safe) = ThemeProtocol.decode(document) {
            config = decoded
            sourceDocument = safe
            appliedThemeId = decoded.themeId
            appliedThemeName = decoded.themeName
        } else {
            config = .default
            sourceDocument = nil
            appliedThemeId = nil
            appliedThemeName = nil
        }
        previewing = false
    }

    private func persist() {
        guard let data = sourceDocument?.encoded() else { return }
        UserDefaults.standard.set(data, forKey: cacheAccountKey)
    }

    var hasCustomTheme: Bool { appliedThemeId != nil || config.themeName != nil }
    var currentDocument: ThemeJSONValue? { sourceDocument }
    var input: ThemeConfig.InputBar? { config.inputBar }
    var animations: ThemeConfig.Animations? { hasCustomTheme ? config.animations : nil }
    func presetAssetName(_ key: String, page: String = "chat") -> String? {
        guard let festival = config.themeCategory, ["christmas", "spring"].contains(festival) else { return nil }
        if key == "background" && page != "chat" { return nil }
        return ["background", "splash", "cover"].contains(key) ? "\(festival)-\(key)" : nil
    }
    var inputCornerRadius: CGFloat { CGFloat(ThemeProtocol.clamped(input?.radius, 0...64, fallback: 29)) }
    var inputRadius: CGFloat { CGFloat(ThemeProtocol.clamped(input?.radius, 0...64, fallback: 20)) }
    var inputBorderWidth: CGFloat { CGFloat(ThemeProtocol.clamped(input?.borderWidth, 0...8, fallback: 0.7)) }
    var inputBlur: Double { ThemeProtocol.clamped(input?.blur, 0...64, fallback: 0) }
    var inputAlpha: Double { ThemeProtocol.clamped(input?.alpha, 0...1, fallback: 1) }
    var inputHeight: CGFloat? { input?.height.flatMap { 32...220 ~= $0 ? CGFloat($0) : nil } }
    var inputPaddingX: CGFloat { CGFloat(ThemeProtocol.clamped(input?.paddingX, 0...64, fallback: 16)) }
    var inputPaddingY: CGFloat { CGFloat(ThemeProtocol.clamped(input?.paddingY, 0...64, fallback: 10)) }
    var inputFontSize: CGFloat? { input?.fontSize.flatMap { 10...36 ~= $0 ? CGFloat($0) : nil } }
    var inputCaretColor: Color? { hasCustomTheme && ThemeProtocol.validColor(input?.caret) ? ThemeColor.parse(input?.caret, fallback: .blue) : nil }
    var bubbleRadius: CGFloat { CGFloat(ThemeProtocol.clamped(config.userBubble?.radius, 0...64, fallback: 18)) }
    var assistantBubbleRadius: CGFloat { CGFloat(ThemeProtocol.clamped(config.assistantBubble?.radius, 0...64, fallback: 18)) }
    var chromeBlur: Double { ThemeProtocol.clamped(config.glassEffect?.blur, 0...64, fallback: 20) }

    enum TokenKey { case canvas, userBubble, userBubbleText, assistantBubble, assistantBubbleText, inputBar, inputText, placeholder, accent, icon, navigation, navigationText, card, cardText, divider }

    private func rawValue(for key: TokenKey) -> String? {
        switch key {
        case .canvas: config.background?.color
        case .userBubble: config.userBubble?.bg
        case .userBubbleText: config.userBubble?.fg
        case .assistantBubble: config.assistantBubble?.bg
        case .assistantBubbleText: config.assistantBubble?.fg
        case .inputBar: config.inputBar?.bg
        case .inputText: config.inputBar?.fg
        case .placeholder: config.inputBar?.placeholder
        case .accent: config.buttons?.primaryBg
        case .icon: config.icons?.tint
        case .navigation: config.navigation?.bg
        case .navigationText: config.navigation?.fg
        case .card: config.cards?.bg
        case .cardText: config.cards?.fg
        case .divider: config.navigation?.divider ?? config.cards?.borderColor
        }
    }

    func color(_ key: TokenKey, fallback: Color) -> Color {
        let raw = rawValue(for: key)
        return ThemeColor.parse(ThemeProtocol.validColor(raw) ? raw : nil, fallback: fallback)
    }
    func inputColor(_ hex: String?, fallback: Color) -> Color {
        ThemeColor.parse(ThemeProtocol.validColor(hex) ? hex : nil, fallback: fallback)
    }
    var inputBackgroundColor: Color? {
        guard hasCustomTheme, ThemeProtocol.validColor(input?.bg) else { return nil }
        return ThemeColor.parse(input?.bg, fallback: .clear)
    }
    func control(_ name: String) -> ThemeConfig.InputBar.Control? { hasCustomTheme ? input?.buttons?[name] : nil }
    func chipLabel(_ name: String) -> ThemeConfig.InputBar.Label? { hasCustomTheme ? input?.labels?[name] : nil }
    func state(_ name: String) -> ThemeConfig.InputBar.State? { hasCustomTheme ? input?.states?[name] : nil }

    func refreshGallery() async {
        let requestRevision = revision
        do {
            let items = try await client.themes(token: nil)
            guard requestRevision == revision else { return }
            gallery = items
            lastError = nil
        } catch { report(error) }
    }

    func refreshFavorites() async {
        selectAccount()
        guard let token = tokenProvider() else { favorites = []; return }
        let owner = accountID, requestRevision = revision
        do {
            let items = try await client.favoriteThemes(token: token)
            guard owner == accountID, requestRevision == revision, tokenProvider() == token else { return }
            favorites = items
        } catch { report(error) }
    }

    func refreshFromServer() async {
        selectAccount()
        let owner = accountID
        guard let token = tokenProvider() else { return }
        let requestRevision = revision
        syncing = true
        defer { if requestRevision == revision { syncing = false } }
        await refreshGallery()
        do {
            let response = try await client.userTheme(token: token)
            guard let payload = response.dictionary, let raw = payload["config"],
                  owner == accountID, requestRevision == revision,
                  tokenProvider() == token, accountProvider() == owner else { return }
            guard let (decoded, document) = ThemeProtocol.decode(raw) else { throw BackendError.invalidResponse }
            config = decoded
            sourceDocument = document
            previewing = false
            appliedThemeId = Self.integer(payload["themeId"]) ?? decoded.themeId
            appliedThemeName = Self.string(payload["themeName"]) ?? decoded.themeName
            lastError = nil
            persist()
        } catch {
            guard requestRevision == revision else { return }
            report(error)
        }
    }

    private static func integer(_ value: ThemeJSONValue?) -> Int64? {
        guard case let .integer(n)? = value else { return nil }; return n
    }
    private static func string(_ value: ThemeJSONValue?) -> String? {
        guard case let .string(s)? = value else { return nil }; return s
    }
    private func report(_ error: Error) {
        lastError = error.localizedDescription
        log.debug("theme request failed: \(error.localizedDescription, privacy: .public)")
    }

    /// A visible preview never writes caches or changes an account's applied theme.
    func previewLocal(_ draft: ThemeConfig, document: ThemeJSONValue? = nil) {
        config = draft
        sourceDocument = document ?? sourceDocument ?? Self.encode(draft)
        previewing = true
    }

    func previewDocument(_ document: ThemeJSONValue) {
        guard let (draft, safe) = ThemeProtocol.decode(document) else { return }
        previewLocal(draft, document: safe)
    }

    /// Modify one protocol path while preserving every unrelated / future key.
    func editField(_ path: [String], value: ThemeJSONValue?) {
        guard !path.isEmpty, path.allSatisfy({ !$0.isEmpty }) else { return }
        var root = sourceDocument?.dictionary ?? [:]
        Self.set(value, at: ArraySlice(path), in: &root)
        previewDocument(.object(root))
    }

    private static func set(_ value: ThemeJSONValue?, at path: ArraySlice<String>, in object: inout [String: ThemeJSONValue]) {
        guard let key = path.first else { return }
        if path.count == 1 {
            if let value { object[key] = value } else { object.removeValue(forKey: key) }
            return
        }
        var child = object[key]?.dictionary ?? [:]
        set(value, at: path.dropFirst(), in: &child)
        object[key] = .object(child)
    }

    func saveDraftLocally() {
        guard !previewing else { return }
        previewing = false
        appliedThemeId = nil
        appliedThemeName = config.themeName ?? "本机草稿"
        persist()
    }

    func apply(themeId: Int64, name: String?) async {
        selectAccount()
        guard let token = tokenProvider() else { lastError = "请先登录"; return }
        syncing = true
        defer { syncing = false }
        let owner = accountID, requestRevision = revision
        do {
            let response = try await client.themeConfiguration(id: themeId, token: nil)
            guard owner == accountID, requestRevision == revision else { return }
            guard let payload = response.dictionary,
                  let raw = payload["config"] ?? payload["theme"]?.dictionary?["config"],
                  let (next, document) = ThemeProtocol.decode(raw) else { throw BackendError.invalidResponse }
            try await client.applyTheme(themeId, token: token)
            guard owner == accountID, requestRevision == revision, tokenProvider() == token else { return }
            config = next
            sourceDocument = document
            previewing = false
            appliedThemeId = themeId
            appliedThemeName = name ?? Self.string(payload["name"]) ?? next.themeName
            lastError = nil
            persist()
        } catch { report(error) }
    }

    func applyCustom(_ draft: ThemeConfig) async {
        let document = ThemeProtocol.merging(sourceDocument, Self.encode(draft))
        guard let document else { lastError = "主题配置不可保存"; return }
        config = draft
        sourceDocument = document
        previewing = false
        guard let token = tokenProvider() else {
            appliedThemeId = nil
            appliedThemeName = draft.themeName ?? "本机草稿"
            persist()
            lastError = "未登录：已保存在本机"
            return
        }
        let owner = accountID, requestRevision = revision
        syncing = true
        defer { if requestRevision == revision { syncing = false } }
        do {
            try await client.saveCustomTheme(document, token: token)
            guard owner == accountID, requestRevision == revision, tokenProvider() == token else { return }
            sourceDocument = document
            previewing = false
            appliedThemeId = nil
            appliedThemeName = draft.themeName ?? "我的 DIY 主题"
            lastError = nil
            persist()
        } catch {
            guard requestRevision == revision else { return }
            // Network failure retains and applies the locally saved draft.
            sourceDocument = document
            previewing = false
            appliedThemeId = nil
            appliedThemeName = draft.themeName ?? "本机草稿"
            persist()
            report(error)
        }
    }

    func resetToDefault() async {
        selectAccount()
        if let token = tokenProvider() {
            do { try await client.applyTheme(nil, token: token) }
            catch { report(error); return }
        }
        revision &+= 1
        UserDefaults.standard.removeObject(forKey: cacheAccountKey)
        config = .default
        sourceDocument = nil
        previewing = false
        appliedThemeId = nil
        appliedThemeName = nil
        syncing = false
    }

    func toggleFavorite(_ theme: ThemeSummary) async {
        guard let token = tokenProvider() else { lastError = "请先登录以收藏主题"; return }
        let owner = accountID, requestRevision = revision
        do {
            try await client.toggleThemeFavorite(id: theme.id, token: token)
            guard owner == accountID, requestRevision == revision, tokenProvider() == token else { return }
            await refreshFavorites()
        } catch { report(error) }
    }

    private static func encode(_ config: ThemeConfig) -> ThemeJSONValue? {
        guard let data = try? JSONEncoder().encode(config) else { return nil }
        return ThemeJSONValue.parse(data).flatMap { ThemeProtocol.decode($0)?.1 }
    }
}
