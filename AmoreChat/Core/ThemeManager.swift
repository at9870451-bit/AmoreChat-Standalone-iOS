import Foundation
import SwiftUI
import os

/// Themes are downloaded anonymously and all applied/user state stays on-device.
@MainActor @Observable
final class ThemeManager {
    static let shared = ThemeManager()
    private var accountID: Int64?
    private var accountSelected = false
    var resourceScope: String { accountID.map(String.init) ?? "anonymous" }
    var operit: OperitThemeValues? { config.operit }
    func ownedURL(_ reference: String) -> URL? { store.ownedURL(reference) }
    func saveOwned(_ data: Data, extension ext: String) throws -> String { try store.saveOwned(data, extension: ext) }
    func discardStaged(_ references: Set<String>) {
        var protected = ThemeLocalStore.ownedReferences(sourceDocument).union(ThemeLocalStore.ownedReferences(localState.draft))
        for doc in (localState.personaApplied ?? [:]).values { protected.formUnion(ThemeLocalStore.ownedReferences(doc)) }
        for doc in (localState.personaDrafts ?? [:]).values { protected.formUnion(ThemeLocalStore.ownedReferences(doc)) }
        for ref in references.subtracting(protected) { store.removeOwned(ref) }
    }
    private var accountProvider: @MainActor () -> Int64? = { nil }
    private let client = BackendClient()
    private var store = ThemeLocalStore()
    private var downloaded = Set<Int64>()
    private var catalogueLoaded = false
    private let log = Logger(subsystem: "app.amorechat.standalone", category: "theme")
    private var sourceDocument: ThemeJSONValue?
    private var previewing = false
    private var automatic = false
    private var localOnly = true
    private let bundledThemes: [Int64: String] = [-1: "christmas", -2: "spring", -3: "amore-pink", -4: "amore-yujie",
        -5: "amore-shaonian", -6: "amore-guofeng", -7: "amore-cyber", -8: "amore-senxi",
        -9: "amore-bazong", -10: "amore-xuezhang", -11: "amore-gongzi", -12: "amore-saibo",
        -13: "amore-knight", -14: "amore-vampire", -15: "amore-doctor", -16: "amore-esports",
        -17: "amore-deepseek"]
    /// 「蜜桃云朵 · 粉蓝梦境」是默认主题：首次启动、无已选主题、重置后都套用它；
    /// 用户自己切走的主题保存在 localState.applied，不会被默认逻辑覆盖。
    static let defaultThemeID: Int64 = -17
    static let defaultThemeCode = "amore-deepseek"
    static let defaultThemeName = "DeepSeek · 纯黑"
    @ObservationIgnored private var presetCache: [Int64: (ThemeConfig, ThemeJSONValue)] = [:]
    @ObservationIgnored private var personaConfigCache: (personaID: String, config: ThemeConfig)?
    private var revision: UInt64 = 0
    /// 轻量主题类别：isActive 只读它，不再经 config 牵连 baseConfig/localState/
    /// ContextLibrary.library 三处观察（任一变化曾使全页读 isActive 的视图失效）。
    private(set) var activeCategory: String?
    /// RootView 高频读取的派生值，变更时算一次，避免 Root body 读整个 config。
    private(set) var chatHeaderOverlayMode = false
    private(set) var statusBarHidden = false
    private(set) var operitAppearance: AppearanceMode?
    /// config/localState 每次变更 +1，供视图侧缓存（输入栏外观等）做失效键。
    private(set) var configVersion = 0
    @ObservationIgnored private var lastCatalogueRefresh: Date?
    @ObservationIgnored private var lastGallerySource: [ThemeSummary]?
    private var localState = ThemeLocalState() {
        didSet { personaConfigCache = nil; configVersion &+= 1; refreshActiveCategory() }
    }

    /// 与 config getter 相同的 persona 优先规则，但只在变更时算一次。
    func refreshActiveCategory() {
        var resolved = baseConfig
        if let id = ContextLibraryStore.shared.library.selectedPersonaID?.uuidString,
           let doc = localState.personaApplied?[id],
           let decoded = ThemeProtocol.decode(doc)?.0,
           Self.localImagesExist(in: doc, store: store) {
            resolved = decoded.resolvingOperit()
        }
        if activeCategory != resolved.themeCategory { activeCategory = resolved.themeCategory }
        let overlay = resolved.operit?.bool("chat_header_overlay_mode") == true
        if chatHeaderOverlayMode != overlay { chatHeaderOverlayMode = overlay }
        let hidden = resolved.operit?.bool("status_bar_hidden") == true
        if statusBarHidden != hidden { statusBarHidden = hidden }
        let appearance = resolved.operit?.appearance
        if operitAppearance != appearance { operitAppearance = appearance }
    }

    private var baseConfig: ThemeConfig = .default
    var config: ThemeConfig {
        get {
            if previewing { return baseConfig }
            guard let id = ContextLibraryStore.shared.library.selectedPersonaID?.uuidString,
                  let doc = localState.personaApplied?[id] else { return baseConfig }
            // AmorePink.isActive 等每帧多次读 config；persona 主题只解码+验图一次，
            // localState 变化时 didSet 清缓存，避免每次访问都 JSON 解码+文件 stat。
            if let cached = personaConfigCache, cached.personaID == id { return cached.config }
            guard let decoded = ThemeProtocol.decode(doc)?.0,
                  Self.localImagesExist(in: doc, store: store) else { return baseConfig }
            let resolved = decoded.resolvingOperit()
            personaConfigCache = (id, resolved)
            return resolved
        }
        set { baseConfig = newValue; configVersion &+= 1; refreshActiveCategory() }
    }
    func targetDocument(_ target: String?) -> ThemeJSONValue {
        if let target { return localState.personaApplied?[target] ?? sourceDocument ?? .object([:]) }
        return sourceDocument ?? .object([:])
    }
    func targetDraft(_ target: String?) -> ThemeJSONValue? {
        if let target { return localState.personaDrafts?[target] }
        return localState.draft
    }
    func saveTargetDraft(_ document: ThemeJSONValue, target: String?, scope: String) -> Bool {
        guard scope == resourceScope else { return false }
        var next = localState
        if let target { var drafts = next.personaDrafts ?? [:]; drafts[target] = document; next.personaDrafts = drafts }
        else { next.draft = document }
        do { try store.save(next, account: accountID); localState = next; return true }
        catch { report(error); return false }
    }
    func applyTarget(_ document: ThemeJSONValue, target: String?, scope: String) async -> Bool {
        guard scope == resourceScope else { return false }
        guard let target else { return await applyDocument(document) }
        guard ThemeProtocol.decode(document) != nil, Self.localImagesExist(in: document, store: store),
              ContextLibraryStore.shared.library.personas.contains(where: { $0.id.uuidString == target }) else { return false }
        var next = localState
        var docs = next.personaApplied ?? [:]; docs[target] = document; next.personaApplied = docs
        var drafts = next.personaDrafts ?? [:]; drafts.removeValue(forKey: target); next.personaDrafts = drafts
        do { try store.save(next, account: accountID); localState = next; lastError = nil; return true }
        catch { report(error); return false }
    }
    private(set) var appliedThemeId: Int64?
    private(set) var appliedThemeName: String?
    private(set) var syncing = false
    private(set) var lastError: String?
    private(set) var gallery: [ThemeSummary] = []
    private(set) var favorites: [ThemeSummary] = []

    private init() { selectAccount() }

    /// Local-only integration seam: no credentials, migration or shared store.
    init(store: ThemeLocalStore, account: Int64? = nil) {
        self.store = store
        accountID = account
        accountProvider = { account }
        accountSelected = true
        downloaded = store.downloadedIDs()
        localState = store.state(account: account) ?? ThemeLocalState()
        favorites = localState.favorites.map(Self.normalizedName)
        restoreApplied()
    }

    func bind(token: @escaping @MainActor () -> String?, account: @escaping @MainActor () -> Int64?) {
        // Preserve the call-site signature; theme requests never read credentials.
        _ = token
        accountProvider = account
        selectAccount()
    }

    private func selectAccount() {
        let next = accountProvider()
        guard !accountSelected || accountID != next else { return }
        accountSelected = true
        accountID = next
        revision &+= 1
        store = ThemeLocalStore(account: next)
        downloaded = store.downloadedIDs()
        catalogueLoaded = true
        localState = store.state(account: next) ?? migratedState(account: next)
        gallery = mergeGallery(store.catalogue())
        favorites = localState.favorites.map(Self.normalizedName)
        restoreApplied()
        syncing = false
        lastError = nil
    }

    private func accountSuffix(_ account: Int64?) -> String { account.map(String.init) ?? "anonymous" }
    private func migratedState(account: Int64?) -> ThemeLocalState {
        let defaults = UserDefaults.standard
        let suffix = accountSuffix(account)
        let appliedData = defaults.data(forKey: "standalone.theme.document.v1.\(suffix)")
        let draft = defaults.data(forKey: "standalone.theme.document.v1.\(suffix).draft").flatMap(ThemeJSONValue.parse)
        let applied = appliedData.flatMap(ThemeJSONValue.parse)
        let favorites = (defaults.data(forKey: "standalone.theme.local-favorites.v1.\(suffix)")
            .flatMap { try? JSONDecoder().decode([ThemeSummary].self, from: $0) }) ?? []
        let state = ThemeLocalState(applied: applied, draft: draft, favorites: favorites)
        try? store.save(state, account: account)
        return state
    }

    func start() async {
        selectAccount()
        // 多个入口（启动/账号变化/90 秒轮询）共用：目录 4 分钟内不重复拉取，
        // 避免周期性网络+写盘+gallery 赋值打断交互。主题中心手动刷新走 refreshGallery 不受限。
        if let lastCatalogueRefresh, Date.now.timeIntervalSince(lastCatalogueRefresh) < 240 { return }
        lastCatalogueRefresh = .now
        await refreshFromServer()
    }

    private func restoreApplied() {
        guard let document = localState.applied,
              let (decoded, safe) = ThemeProtocol.decode(document),
              ThemeProtocol.available(decoded.themeStartTime, decoded.themeEndTime),
              Self.localImagesExist(in: safe, store: store) else {
            // 无已选主题（含旧版重置留下的 opt-out 标记）一律套用默认主题
            // 「蜜桃云朵 · 粉蓝梦境」；用户切走的主题在 applied 里，不走这里。
            UserDefaults.standard.removeObject(forKey: "standalone.theme.pinkDefaultOptOut")
            if localState.nativeAppearance != true, let (pink, pinkDoc) = preset(Self.defaultThemeID) {
                config = pink.resolvingOperit(); sourceDocument = pinkDoc
                appliedThemeId = Self.defaultThemeID; appliedThemeName = Self.defaultThemeName
            } else {
                config = .default; sourceDocument = nil; appliedThemeId = nil; appliedThemeName = nil
            }
            previewing = false
            return
        }
        config = decoded.resolvingOperit()
        sourceDocument = safe
        appliedThemeId = decoded.themeId
        appliedThemeName = decoded.themeCategory == Self.defaultThemeCode
            ? Self.defaultThemeName : decoded.themeName
        previewing = false
    }

    private func persist() {
        localState.applied = sourceDocument
        if sourceDocument != nil { localState.nativeAppearance = nil }
        do { try store.save(localState, account: accountID) }
        catch { report(error) }
    }

    private func persistFavorites() {
        localState.favorites = favorites
        do { try store.save(localState, account: accountID) }
        catch { report(error) }
    }

    private func persistDraft(_ document: ThemeJSONValue?) {
        localState.draft = document
        do { try store.save(localState, account: accountID) }
        catch { report(error) }
    }

    var draftDocument: ThemeJSONValue? { localState.draft }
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

    enum TokenKey { case canvas, userBubble, userBubbleText, assistantBubble, assistantBubbleText, inputBar, inputText, placeholder, accent, icon, navigation, navigationText, card, cardText, divider, muted }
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
        case .muted: config.typography?.muted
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

    private func preset(_ id: Int64) -> (ThemeConfig, ThemeJSONValue)? {
        // 预设 JSON 只读盘+解析一次；此前每次恢复/应用/建画廊都重复读。
        if let cached = presetCache[id] { return cached }
        guard let code = bundledThemes[id],
              let url = Bundle.main.url(forResource: code, withExtension: "json", subdirectory: "ThemePresets")
                ?? Bundle.main.url(forResource: code, withExtension: "json"),
              let data = try? Data(contentsOf: url), data.count < 64_000,
              var doc = ThemeJSONValue.parse(data)?.dictionary else { return nil }
        doc["themeId"] = .integer(id)
        guard let decoded = ThemeProtocol.decode(.object(doc)) else { return nil }
        presetCache[id] = decoded
        return decoded
    }

    @ObservationIgnored private lazy var builtInGallery: [ThemeSummary] = bundledThemes.keys.sorted(by: >).compactMap { id in
        guard let code = bundledThemes[id], let (cfg, _) = preset(id) else { return nil }
        return ThemeSummary(id: id, code: code,
                            name: code == Self.defaultThemeCode ? Self.defaultThemeName : (cfg.themeName ?? code),
                            category: code,
                            version: cfg.themeVersion ?? 1, previewUrl: cfg.assets?.preview)
    }
    /// 服务端/旧收藏里的 amore-pink 可能带旧名，主题中心统一显示「蜜桃云朵 · 粉蓝梦境」。
    private static func normalizedName(_ summary: ThemeSummary) -> ThemeSummary {
        guard summary.code == defaultThemeCode, summary.name != defaultThemeName else { return summary }
        var copy = summary
        copy.name = defaultThemeName
        return copy
    }
    private func mergeGallery(_ remote: [ThemeSummary]) -> [ThemeSummary] {
        remote.map(Self.normalizedName)
            .filter { row in !builtInGallery.contains { $0.code == row.code && $0.version > row.version } }
        + builtInGallery.filter { preset in !remote.contains { $0.code == preset.code && $0.version >= preset.version } }
    }

    func refreshGallery() async {
        let requestRevision = revision
        do {
            // The only catalogue request is the anonymous public GET.
            let items = try await client.themes(token: nil)
            guard requestRevision == revision else { return }
            let safeItems = items.filter { $0.id > 0 && $0.code.count <= 96 && $0.name.count <= 160 }
            if lastGallerySource != safeItems { try store.saveCatalogue(safeItems) }
            var complete: [ThemeSummary] = []
            for item in safeItems {
                guard requestRevision == revision else { return }
                if let cached = store.downloaded(item.id), cached.version == item.version {
                    complete.append(item); continue
                }
                guard let detail = try? await client.themeConfiguration(id: item.id, token: nil),
                      let payload = detail.dictionary,
                      let raw = payload["config"] ?? payload["theme"]?.dictionary?["config"],
                      let (_, normalized) = ThemeProtocol.decode(raw) else { continue }
                let localDocument = try await materializeImages(normalized)
                guard requestRevision == revision else { return }
                let record = ThemeDownloadRecord(id: item.id, version: item.version, detail: detail, document: localDocument)
                if (try? store.saveDownload(record)) != nil { complete.append(item) }
            }
            guard requestRevision == revision else { return }
            let missing = safeItems.count - complete.count
            lastGallerySource = safeItems
            let merged = mergeGallery(complete)
            if gallery != merged { gallery = merged }
            let message = missing > 0 ? "已下载可用主题；有 \(missing) 个主题详情暂不可用，点击刷新重试。" : nil
            if lastError != message { lastError = message }
        } catch { report(error) }
    }

    func refreshFavorites() async {
        selectAccount()
        let next = localState.favorites.map(Self.normalizedName)
        if favorites != next { favorites = next }
    }

    func refreshFromServer() async {
        selectAccount()
        guard !syncing else { return }
        syncing = true
        defer { syncing = false }
        await refreshGallery()
    }

    /// 全局主题应用/预览要看得见：清掉当前人设专属主题覆盖（其他人设不动）。
    private func clearSelectedPersonaThemeOverride() {
        guard let id = ContextLibraryStore.shared.library.selectedPersonaID?.uuidString,
              localState.personaApplied?[id] != nil else { return }
        var next = localState; next.personaApplied?.removeValue(forKey: id); localState = next
    }
    private func assign(_ value: ThemeConfig, _ document: ThemeJSONValue, id: Int64? = nil, name: String? = nil) {
        clearSelectedPersonaThemeOverride()
        config = value.resolvingOperit(); sourceDocument = document; previewing = false
        appliedThemeId = id ?? value.themeId
        appliedThemeName = value.themeCategory == Self.defaultThemeCode
            ? Self.defaultThemeName : (name ?? value.themeName)
        lastError = nil; persist()
    }

    /// 重置回默认主题「蜜桃云朵 · 粉蓝梦境」并持久化为已选主题，重启后仍是
    /// 蜜桃云朵；草稿与 persona 主题不动。旧版 opt-out 标记一并清掉。
    private func applyDefaultPresentation() {
        clearSelectedPersonaThemeOverride()
        UserDefaults.standard.removeObject(forKey: "standalone.theme.pinkDefaultOptOut")
        previewing = false; automatic = false; localOnly = true
        if let (pink, pinkDoc) = preset(Self.defaultThemeID) {
            config = pink.resolvingOperit(); sourceDocument = pinkDoc
            appliedThemeId = Self.defaultThemeID; appliedThemeName = Self.defaultThemeName
        } else {
            config = .default; sourceDocument = nil
            appliedThemeId = nil; appliedThemeName = nil
        }
        persist()
    }

    /// 默认粉色主题强制浅色；用户改选系统/深色时卸下它，重启后也保持。
    /// 其他主题不受影响；主题中心里重新应用或恢复默认即可换回。
    func useNativeAppearance() {
        guard baseConfig.themeCategory == Self.defaultThemeCode else { return }
        clearSelectedPersonaThemeOverride()
        previewing = false; automatic = false; localOnly = true; revision &+= 1
        config = .default; sourceDocument = nil
        appliedThemeId = nil; appliedThemeName = nil
        localState.applied = nil; localState.nativeAppearance = true
        do { try store.save(localState, account: accountID) }
        catch { report(error) }
    }

    func saveDraft(_ document: ThemeJSONValue?) { persistDraft(document) }
    func saveImageLocally(_ data: Data) throws -> String { try store.saveImage(data) }
    func localImageData(_ raw: String) -> Data? { try? store.imageData(raw) }

    private func report(_ error: Error) {
        lastError = error.localizedDescription
        log.debug("theme local/download operation failed: \(error.localizedDescription, privacy: .public)")
    }

    func previewLocal(_ draft: ThemeConfig, document: ThemeJSONValue? = nil) {
        guard document.map({ Self.localImagesExist(in: $0, store: store) }) ?? true else { return }
        config = draft
        sourceDocument = document ?? sourceDocument ?? Self.encode(draft)
        previewing = true
    }

    func previewDocument(_ document: ThemeJSONValue) {
        guard Self.localImagesExist(in: document, store: store), let (draft, safe) = ThemeProtocol.decode(document) else { return }
        previewLocal(draft, document: safe)
    }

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
        previewing = false; appliedThemeId = nil
        appliedThemeName = config.themeName ?? "本机草稿"
        persist()
    }

    func apply(themeId: Int64, name: String?) async {
        selectAccount()
        if let (next, document) = preset(themeId) {
            automatic = false; localOnly = true; revision &+= 1
            assign(next, document, id: themeId, name: name)
            return
        }
        guard themeId > 0 else { return }
        syncing = true
        defer { syncing = false }
        let owner = accountID, requestRevision = revision
        do {
            // A previously downloaded full detail is sufficient offline.
            let record: ThemeDownloadRecord
            if let cached = store.downloaded(themeId) {
                record = cached
            } else {
                let detail = try await client.themeConfiguration(id: themeId, token: nil)
                guard owner == accountID, requestRevision == revision else { return }
                guard let payload = detail.dictionary,
                      let raw = payload["config"] ?? payload["theme"]?.dictionary?["config"],
                      let (decoded, normalized) = ThemeProtocol.decode(raw) else { throw BackendError.invalidResponse }
                let doc = Self.withMetadata(normalized, id: themeId, name: name ?? Self.string(payload["name"]) ?? "主题")
                guard Self.localImagesExist(in: doc, store: store) else { throw ThemeLocalError.unsafeFile }
                let titled = ThemeProtocol.decode(doc)?.1 ?? normalized
                let localDocument = try await materializeImages(titled)
                record = ThemeDownloadRecord(id: themeId, version: Self.version(payload, decoded: decoded), detail: detail, document: localDocument)
                try store.saveDownload(record)
            }
            guard owner == accountID, requestRevision == revision,
                  let (next, safe) = ThemeProtocol.decode(record.document), Self.localImagesExist(in: safe, store: store) else { return }
            automatic = false; localOnly = true
            assign(next, safe, id: themeId, name: name ?? next.themeName)
        } catch { if owner == accountID { report(error) } }
    }

    func applyCustom(_ draft: ThemeConfig) async {
        guard let document = ThemeProtocol.merging(sourceDocument, Self.encode(draft)) else { return }
        _ = await applyDocument(document)
    }

    @discardableResult func applyDocument(_ document: ThemeJSONValue) async -> Bool {
        selectAccount()
        guard var raw = document.dictionary else { return false }
        for key in ["theme_id", "themeId", "theme_start_time", "themeStartTime", "theme_end_time", "themeEndTime", "themeStatus", "theme_status"] { raw.removeValue(forKey: key) }
        raw["themeCategory"] = .string("diy")
        if Self.string(raw["themeName"])?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false {
            raw["themeName"] = .string("Operit 本机主题")
        }
        guard let (value, safe) = ThemeProtocol.decode(.object(raw)), Self.localImagesExist(in: safe, store: store) else { return false }
        var next = localState; next.applied = safe; next.draft = nil; next.nativeAppearance = nil
        do { try store.save(next, account: accountID) }
        catch { report(error); return false }
        localState = next
        clearSelectedPersonaThemeOverride()
        revision &+= 1; automatic = false; localOnly = true
        config = value.resolvingOperit(); sourceDocument = safe; previewing = false
        appliedThemeId = value.themeId; appliedThemeName = value.themeName; lastError = nil
        return true
    }

    func resetToDefault() async {
        selectAccount(); revision &+= 1; applyDefaultPresentation(); syncing = false; lastError = nil
    }

    func toggleFavorite(_ theme: ThemeSummary) async {
        selectAccount()
        if favorites.contains(where: { $0.id == theme.id }) { favorites.removeAll { $0.id == theme.id } }
        else { favorites.append(theme) }
        persistFavorites()
    }

    private static func withMetadata(_ document: ThemeJSONValue, id: Int64, name: String) -> ThemeJSONValue {
        guard var root = document.dictionary else { return document }
        root["themeId"] = .integer(id)
        root["themeName"] = .string(String(name.prefix(160)))
        return .object(root)
    }
    private static func version(_ payload: [String: ThemeJSONValue], decoded: ThemeConfig) -> Int {
        if let n = integer(payload["version"]), n > 0 { return Int(min(n, Int64(Int.max))) }
        return max(1, decoded.themeVersion ?? 1)
    }
    private static func integer(_ value: ThemeJSONValue?) -> Int64? {
        guard case let .integer(n)? = value else { return nil }; return n
    }
    private static func string(_ value: ThemeJSONValue?) -> String? {
        guard case let .string(s)? = value else { return nil }; return s
    }
    private static func localImagesExist(in document: ThemeJSONValue, store: ThemeLocalStore) -> Bool {
        guard let refs = ThemeProtocol.localImageReferences(in: document) else { return false }
        return refs.allSatisfy(store.containsImage)
            && ThemeLocalStore.ownedReferences(document).allSatisfy { store.ownedURL($0) != nil }
    }

    private func materializeImages(_ document: ThemeJSONValue) async throws -> ThemeJSONValue {
        var result = document
        for (path, url) in ThemeProtocol.remoteImageFields(in: document) {
            let reference = try await store.downloadImage(url)
            result = ThemeProtocol.replacingImageReference(in: result, path: path, reference: reference)
        }
        return result
    }

    private static func encode(_ config: ThemeConfig) -> ThemeJSONValue? {
        guard let data = try? JSONEncoder().encode(config) else { return nil }
        return ThemeJSONValue.parse(data).flatMap { ThemeProtocol.decode($0)?.1 }
    }
}
