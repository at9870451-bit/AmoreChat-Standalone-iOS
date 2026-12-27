import SwiftUI

@main
struct AmoreChatStandaloneApp: App {
    @UIApplicationDelegateAdaptor(BackgroundRefreshAppDelegate.self) private var appDelegate
    @State private var auth = BackendAuthStore()
    @State private var controller = AppControllerFactory.make()
    @State private var speech = SpeechInput()
    @State private var reader = SpeechReader()
    @State private var localProfile = LocalProfileStore()
    @State private var theme = ThemeManager.shared

    var body: some Scene {
        WindowGroup {
            BackendGateView(auth: auth, controller: controller, speech: speech, reader: reader)
                .environment(controller)
                .environment(localProfile)
                .environment(theme)
                .overlay {
                    #if DEBUG
                    if ThemeCoverageUITestFixture.enabled { ThemeCoverageUITestControls() }
                    if DrawerBackgroundUITestFixture.enabled {
                        DrawerBackgroundWindowProbe()
                            .frame(width: 2, height: 2)
                            .allowsHitTesting(false)
                    }
                    #endif
                }
                .task {
                    // Theme tokens are cached locally and applied before any network
                    // call, so the first frame already matches the user's theme.
                    theme.bind(token: { [auth] in auth.currentAccessToken }, account: { [auth] in auth.user?.id })
                    #if DEBUG
                    if HeaderChromeUITestFixture.enabled {
                        do { try await HeaderChromeUITestFixture.applyTheme() }
                        catch { fatalError("Unable to apply isolated header fixture: \(error)") }
                        return
                    }
                    if DrawerBackgroundUITestFixture.enabled {
                        do { try await DrawerBackgroundUITestFixture.applyTheme() }
                        catch { fatalError("Unable to apply isolated drawer wallpaper fixture: \(error)") }
                        return
                    }
                    if ThemeCoverageUITestFixture.enabled {
                        do { try await ThemeCoverageUITestFixture.applyTheme() }
                        catch { fatalError("Unable to apply isolated theme coverage fixture: \(error)") }
                        return
                    }
                    if ProcessInfo.processInfo.arguments.contains("--isolated-ui-test") && ProcessInfo.processInfo.arguments.contains("--message-layout-ui-test") {
                        await MessageLayoutUITestFixture.applyTheme()
                        return
                    }
                    #endif
                    await theme.start()
                }
        }
    }
}

@MainActor
struct BackendGateView: View {
    @Bindable var auth: BackendAuthStore
    @Bindable var controller: ChatController
    @Bindable var speech: SpeechInput
    @Bindable var reader: SpeechReader
    @Environment(LocalProfileStore.self) private var localProfile
    @Environment(\.scenePhase) private var scenePhase

    private var avatarSetupPresented: Binding<Bool> {
        Binding(get: {
            auth.isSignedIn && !auth.isTestMode && localProfile.needsAvatarSetup
        }, set: { _ in })
    }

    var body: some View {
        // Local chat, imports, settings and BYOK never depend on a CDN or an
        // account check. Server credentials remain optional and server-validated.
        RootView(controller: controller, speech: speech, reader: reader)
        .environment(auth)
        .task(id: scenePhase) {
            // A BGAppRefresh-only launch must not restore accounts or start auth
            // rotation; the anonymous refresher owns that background opportunity.
            auth.setForegroundActive(scenePhase == .active)
            guard scenePhase == .active else { return }
            await BackendConfig.refreshEndpoints()
            await auth.start()
        }
        .onChange(of: scenePhase, initial: true) { _, phase in
            auth.setForegroundActive(phase == .active)
        }
        .task(id: auth.user?.id) {
            await localProfile.selectAccount(auth.isSignedIn ? auth.user?.id : nil)
            if scenePhase == .active && !auth.isTestMode { await ThemeManager.shared.start() }
        }
        .task(id: scenePhase == .active && !auth.isTestMode ? auth.sessionRevision : nil) {
            guard scenePhase == .active, !auth.isTestMode else { return }
            while !Task.isCancelled {
                await ThemeManager.shared.start()
                try? await Task.sleep(for: .seconds(300))
            }
        }
        .fullScreenCover(isPresented: avatarSetupPresented) {
            AvatarSetupView(isInitialSetup: true)
                .environment(localProfile)
        }
    }
}

/// 底部 3 tab：会话 / 市场 / 设置。
private enum RootTab: String, CaseIterable {
    case chat, market, settings
    var title: String {
        switch self {
        case .chat: return "会话"
        case .market: return "市场"
        case .settings: return "设置"
        }
    }
    var symbol: String {
        switch self {
        case .chat: return "bubble.left.and.bubble.right.fill"
        case .market: return "books.vertical.fill"
        case .settings: return "gearshape.fill"
        }
    }
}

/// 按 key 冻结子树：父视图（RootView）因键盘/tab/抽屉开关等重算 body 时，
/// key 不变的重子树（消息列表/输入栏/抽屉/市场/设置/背景）不重算 body；
/// 子树内部 @Observable/@State 变化仍能自行刷新，key 变化时才重建输入。
/// 注意 content 闭包捕获的值须纳入 key，否则会用到旧捕获值。
private struct Frozen<Content: View>: View, Equatable {
    let key: String
    let content: Content
    init(key: String, @ViewBuilder content: () -> Content) {
        self.key = key
        self.content = content()
    }
    static func == (lhs: Self, rhs: Self) -> Bool { lhs.key == rhs.key }
    var body: some View { content }
}

/// 输入栏高度只供抽屉手势区域计算，存普通盒子：高度变化不失效 RootView。
@MainActor private final class ComposerHeightBox { var height: CGFloat = 144 }

/// 抽屉遮罩叶子：唯一读 progress 的小视图之一，拖动每帧只刷新它。
private struct DrawerScrim: View {
    let drawer: DrawerModel
    let width: CGFloat
    let size: CGSize
    var body: some View {
        Color.black.opacity(0.32 * drawer.progress(width: width))
            .frame(width: size.width, height: size.height)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// 抽屉面板叶子：offset/命中随 progress/isOpen 变化，内容本身被 Frozen 冻结。
private struct DrawerPanel<Content: View>: View {
    let drawer: DrawerModel
    let width: CGFloat
    let content: Content
    init(drawer: DrawerModel, width: CGFloat, @ViewBuilder content: () -> Content) {
        self.drawer = drawer
        self.width = width
        self.content = content()
    }
    var body: some View {
        content
            .offset(x: -width * (1 - drawer.progress(width: width)))
            .allowsHitTesting(drawer.isOpen && !drawer.isDragging)
            .accessibilityHidden(!drawer.isOpen || drawer.isDragging)
    }
}

/// tab 栏抽屉叶子：抽屉打开/拖动时整栏淡出，不再用 mask 把胶囊切成半截
/// （右侧露出切边即源于此）；内容本身被 Frozen 冻结，只动 opacity。
private struct TabBarDrawerChrome<Content: View>: View {
    let drawer: DrawerModel
    let drawerWidth: CGFloat
    let content: Content
    init(drawer: DrawerModel, drawerWidth: CGFloat,
         @ViewBuilder content: () -> Content) {
        self.drawer = drawer
        self.drawerWidth = drawerWidth
        self.content = content()
    }
    var body: some View {
        let progress = drawer.progress(width: drawerWidth)
        content
            .opacity(1 - progress)
            .allowsHitTesting(progress < 0.001)
            .accessibilityHidden(progress > 0.001)
    }
}

struct RootView: View {
    @Bindable var controller: ChatController
    @Bindable var speech: SpeechInput
    @Bindable var reader: SpeechReader
    @State private var selectedTab: RootTab = .chat
    @State private var visitedMarket = false
    @State private var visitedSettings = false
    @State private var keyboardVisible = false
    @State private var drawer = DrawerModel()
    @State private var composerHeightBox = ComposerHeightBox()
    @State private var settingsOpen = false
    @State private var modelSettingsOpen = false
    @State private var historySearchOpen = false
    @State private var personaOpen = false
    @State private var worldBookOpen = false
    @State private var historyJump: HistoryJump?
    @State private var keyboardDismissSignal = 0
    @State private var forceBottomSignal = 0
    @State private var preparedForeground = false
    @State private var speechStartTask: Task<Void, Never>?
    @State private var speechPermissionTask: Task<Void, Never>?
    @AppStorage(AppearanceMode.storageKey) private var appearance = AppearanceMode.system.rawValue
    @AppStorage("standalone.appLanguage") private var language = "system"
    @AppStorage("standalone.fontScale") private var fontScale = 1.0
    @AppStorage("standalone.reader.muted") private var readerMuted = true
    @AppStorage("standalone.speech.voiceID") private var readerVoiceID = ""
    @Environment(\.dynamicTypeSize) private var systemTextSize
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(BackendAuthStore.self) private var backend

    private var appearanceMode: AppearanceMode {
        // 贴纸主题按自身明暗强制浅/深色，避免二级页/sheet 被系统外观污染。
        if let palette = AmoreThemed.palette { return palette.isDark ? .dark : .light }
        return ThemeManager.shared.operitAppearance ?? AppearanceMode(storedValue: appearance)
    }
    private var displayTextSize: DynamicTypeSize {
        if fontScale < 0.95 { return .small }
        if fontScale > 1.35 { return .xxxLarge }
        if fontScale > 1.18 { return .xxLarge }
        if fontScale > 1.04 { return .xLarge }
        return systemTextSize
    }

    private var canvas: some View {
        GeometryReader { safeGeometry in
            GeometryReader { canvasGeometry in
                let topInset = max(0, safeGeometry.safeAreaInsets.top)
                let rawBottomInset = max(0, canvasGeometry.size.height - safeGeometry.size.height - topInset)
                // 三页同处一个 ZStack 保活：会话页永不重建（草稿/滚动/流式状态不丢），
                // 市场/设置首次进入后常驻，切 tab 只改 opacity 与命中。
                ZStack {
                    drawerCanvas(size: canvasGeometry.size,
                                 topInset: topInset,
                                 bottomInset: rawBottomInset + tabBarReserve,
                                 rawBottomInset: rawBottomInset)
                        .opacity(selectedTab == .chat ? 1 : 0)
                        .allowsHitTesting(selectedTab == .chat)
                        .accessibilityHidden(selectedTab != .chat)
                    if visitedMarket {
                        // 隐藏时冻结：流式/输入/抽屉引起的 Root 重算不连带市场页 body；
                        // 切回时 key 变化刷新一次，内部观察仍可自行更新。
                        Frozen(key: "market|\(ThemeManager.shared.activeCategory ?? "-")|\(selectedTab == .market)|\(selectedTab == .market ? topInset + tabBarReserve + rawBottomInset : 0)|\(ThemeManager.shared.configVersion)") {
                            MarketView(controller: controller, embedded: true,
                                       onOpenChat: { selectTab(.chat) })
                                .amoreThemedSheet()
                                .padding(.top, topInset)
                                .background { statusStripFill }
                                .safeAreaInset(edge: .bottom) {
                                    Color.clear.frame(height: tabBarReserve + rawBottomInset)
                                }
                        }
                        .equatable()
                            .opacity(selectedTab == .market ? 1 : 0)
                            .allowsHitTesting(selectedTab == .market)
                            .accessibilityHidden(selectedTab != .market)
                    }
                    if visitedSettings {
                        Frozen(key: "settings|\(ThemeManager.shared.activeCategory ?? "-")|\(selectedTab == .settings)|\(selectedTab == .settings ? topInset + tabBarReserve + rawBottomInset : 0)|\(ThemeManager.shared.configVersion)") {
                            NavigationStack {
                                SettingsView(controller: controller, embedded: true)
                            }
                            .amoreThemedSheet()
                            .padding(.top, topInset)
                            .background { statusStripFill }
                            .safeAreaInset(edge: .bottom) {
                                Color.clear.frame(height: tabBarReserve + rawBottomInset)
                            }
                        }
                        .equatable()
                            .opacity(selectedTab == .settings ? 1 : 0)
                        .allowsHitTesting(selectedTab == .settings)
                        .accessibilityHidden(selectedTab != .settings)
                    }
                }
                .overlay(alignment: .bottom) {
                    if !keyboardVisible {
                        // 抽屉打开时 tab 栏整栏淡出（见 TabBarDrawerChrome），不切边。
                        // 窄胶囊居中：宽约 60% 屏宽并封顶 360，横屏不拉成长条。
                        let tabWidth = min(360, max(220, canvasGeometry.size.width * 0.6))
                        TabBarDrawerChrome(drawer: drawer,
                                           drawerWidth: drawerWidth(for: canvasGeometry.size.width)) {
                            Frozen(key: "tabbar|\(selectedTab)|\(ThemeManager.shared.activeCategory ?? "-")") { tabBar }
                                .equatable()
                        }
                            .frame(width: tabWidth)
                            .padding(.bottom, rawBottomInset + 8)
                            .transition(.opacity.combined(with: .move(edge: .bottom)))
                    }
                }
            }
            // Both canvases start at the physical screen top. Only their content
            // consumes the status-bar inset; the keyboard still constrains the bottom.
            .ignoresSafeArea(.container, edges: [.top, .bottom])
        }
    }

    /// 市场/设置页整体下移了状态栏高度，这里补上那条没有背景的区域。
    private var statusStripFill: some View {
        (AmoreThemed.palette?.gradient.first ?? ChatTheme.canvas).ignoresSafeArea()
    }

    private var styledCanvas: some View {
        canvas
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { note in
            withAnimation(keyboardAnimation(note)) { keyboardVisible = true }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { note in
            withAnimation(keyboardAnimation(note)) { keyboardVisible = false }
        }
        .background { WindowAppearance(mode: appearanceMode).frame(width: 0, height: 0) }
        .environment(\.locale, language == "system" ? .current : Locale(identifier: language))
        .dynamicTypeSize(displayTextSize)
        .preferredColorScheme(appearanceMode.colorScheme)
        .amoreThemedTint()
        .statusBarHidden(ThemeManager.shared.statusBarHidden)
    }

    var body: some View {
        styledCanvas
        .overlay(alignment: .top) {
            Frozen(key: "sysbar|\(ThemeManager.shared.configVersion)") {
                OperitSystemBar(values: ThemeManager.shared.config.operit)
            }
            .equatable()
        }
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            // A locked background cold launch may have been unable to read BYOK
            // Keychain items; retry setup when the device/app becomes active.
            controller.refreshBackend()
            await backend.adoptBackgroundPublicConfig()
            guard !preparedForeground, !Task.isCancelled else { return }
            preparedForeground = true
            // Background-only launches do not prepare user folders or load accounts.
            await Task.detached(priority: .utility) { _ = try? ImportFolder.directory() }.value
            controller.setServerChatAuthorization(backend.chatAuthorization)
            await backend.loadServerModels()
            if backend.isSignedIn, backend.serverModelsError == nil, !backend.isTestMode {
                controller.updateServerModels(backend.serverModels)
            }
        }
        .onChange(of: backend.serverModels) { _, models in
            guard backend.isSignedIn, backend.serverModelsError == nil, !backend.isTestMode else { return }
            controller.updateServerModels(models)
        }
        .onChange(of: backend.user?.id) { _, _ in
            controller.setServerChatAuthorization(backend.chatAuthorization)
        }
        .onChange(of: backend.sessionRevision) { _, _ in
            controller.setServerChatAuthorization(backend.chatAuthorization)
        }
        .onChange(of: controller.isGenerating) { wasGenerating, isGenerating in
            if wasGenerating && !isGenerating && !backend.isTestMode && scenePhase == .active {
                Task { await backend.refreshUser() }
            }
        }
        .task(id: ThemeManager.shared.activeCategory) { AmoreSticker.prewarm() }
        .onAppear {
            speech.onCompletion = { [weak controller, weak speech] text in
                guard let controller, !text.isEmpty else { return }
                if !controller.draft.isEmpty { controller.draft += " " }
                controller.draft += text
                speech?.transcript = ""
            }
        }
        .onDisappear {
            cancelSpeech()
            speech.onCompletion = nil
            reader.stop()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .inactive {
                controller.prepareForBackground()
            } else if phase == .background {
                controller.prepareForBackground()
                cancelSpeech(); reader.stop()
                BackgroundRefreshCoordinator.shared.schedule()
                Task { await controller.flushLocalState() }
            } else if phase == .active && !controller.isGenerating && !backend.isTestMode {
                Task { await backend.refreshUser() }
            }
        }
        .onChange(of: readerMuted) { _, muted in if muted { reader.stop() } }
        .onChange(of: controller.completedReplyText) { _, reply in
            if let reply, scenePhase == .active, !readerMuted, !settingsOpen, !modelSettingsOpen,
               !speech.isStarting, !speech.isRecording, !speech.isFinishing {
                reader.read(reply, voiceID: readerVoiceID)
            }
        }
        .onChange(of: settingsOpen) { _, open in
            if open { keyboardDismissSignal &+= 1; cancelSpeech(); reader.stop() }
        }
        .onChange(of: modelSettingsOpen) { _, open in
            if open { keyboardDismissSignal &+= 1; cancelSpeech(); reader.stop() }
        }
        .onChange(of: controller.currentID) { _, id in
            if historyJump?.sessionID != id { historyJump = nil }
            cancelSpeech()
            reader.stop()
        }
        .sheet(isPresented: $personaOpen) { PersonaView().amoreThemedSheet() }
        .sheet(isPresented: $worldBookOpen) { WorldBookView().amoreThemedSheet() }
        .sheet(isPresented: $settingsOpen) {
            NavigationStack { SettingsView(controller: controller) }.amoreThemedSheet()
        }
        .sheet(isPresented: $modelSettingsOpen) {
            NavigationStack { ModelSettingsView(controller: controller) }.amoreThemedSheet()
        }
        .fullScreenCover(isPresented: $historySearchOpen) {
            HistorySearchView(sessions: controller.sessions, onClose: { historySearchOpen = false }) { sessionID, messageID in
                guard !controller.isGenerating && !controller.isImporting else { return }
                controller.open(sessionID)
                setSidebar(false)
                historySearchOpen = false
                if let messageID { historyJump = HistoryJump(sessionID: sessionID, messageID: messageID) }
                else { historyJump = nil }
            }
        }
        .alert("语音输入", isPresented: Binding(
            get: { speech.errorText != nil },
            set: { if !$0 { speech.errorText = nil } }
        )) {
            Button("好") { speech.errorText = nil }
        } message: {
            Text(speech.errorText ?? "")
        }
    }
}
