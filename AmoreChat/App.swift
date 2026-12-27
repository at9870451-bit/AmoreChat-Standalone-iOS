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

/// tab 栏抽屉裁剪叶子：mask/遮罩随 progress 动，tab 栏内容不重算。
private struct TabBarDrawerChrome<Content: View>: View {
    let drawer: DrawerModel
    let drawerWidth: CGFloat
    let canvasWidth: CGFloat
    /// tab 胶囊左缘距屏左的距离（居中窄胶囊后不再是固定 16）。
    var leadingInset: CGFloat = 16
    let content: Content
    init(drawer: DrawerModel, drawerWidth: CGFloat, canvasWidth: CGFloat,
         leadingInset: CGFloat = 16,
         @ViewBuilder content: () -> Content) {
        self.drawer = drawer
        self.drawerWidth = drawerWidth
        self.canvasWidth = canvasWidth
        self.leadingInset = leadingInset
        self.content = content()
    }
    var body: some View {
        let progress = drawer.progress(width: drawerWidth)
        let covered = max(0, drawerWidth * progress - leadingInset)
        content
            .overlay {
                Capsule().fill(Color.black.opacity(0.32 * progress))
                    .allowsHitTesting(false)
            }
            .mask(alignment: .leading) {
                Rectangle()
                    .frame(width: max(0, canvasWidth - leadingInset * 2 + 24), height: 76)
                    .offset(x: covered - 12)
            }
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
    @State private var marketOpen = false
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
                        Frozen(key: "market|\(selectedTab == .market)|\(selectedTab == .market ? topInset + tabBarReserve + rawBottomInset : 0)|\(ThemeManager.shared.configVersion)") {
                            MarketView(controller: controller, embedded: true,
                                       onOpenChat: { selectTab(.chat) })
                                .amoreThemedSheet()
                                .padding(.top, topInset)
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
                        Frozen(key: "settings|\(selectedTab == .settings)|\(selectedTab == .settings ? topInset + tabBarReserve + rawBottomInset : 0)|\(ThemeManager.shared.configVersion)") {
                            NavigationStack {
                                SettingsView(controller: controller, embedded: true)
                            }
                            .amoreThemedSheet()
                            .padding(.top, topInset)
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
                        // 覆盖式抽屉盖住 tab 栏左段：用 mask 按抽屉右缘裁掉被盖部分、
                        // 露出段叠同浓度遮罩，tab 栏本身不移位、不消失、不被切出屏。
                        // mask 只动 offset（transform），不触发 tab 栏重排。
                        // 窄胶囊居中：宽约 60% 屏宽，左右留白更宽、视觉不挤。
                        let tabWidth = canvasGeometry.size.width * 0.6
                        TabBarDrawerChrome(drawer: drawer,
                                           drawerWidth: drawerWidth(for: canvasGeometry.size.width),
                                           canvasWidth: canvasGeometry.size.width,
                                           leadingInset: (canvasGeometry.size.width - tabWidth) / 2) {
                            Frozen(key: "tabbar|\(selectedTab)|\(ThemeManager.shared.activeCategory ?? "-")") { tabBar }
                                .equatable()
                        }
                            .frame(width: tabWidth)
                            .padding(.bottom, rawBottomInset + 8)
                    }
                }
            }
            // Both canvases start at the physical screen top. Only their content
            // consumes the status-bar inset; the keyboard still constrains the bottom.
            .ignoresSafeArea(.container, edges: [.top, .bottom])
        }
    }

    var body: some View {
        canvas
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
            keyboardVisible = true
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            keyboardVisible = false
        }
        .background { WindowAppearance(mode: appearanceMode).frame(width: 0, height: 0) }
        .environment(\.locale, language == "system" ? .current : Locale(identifier: language))
        .dynamicTypeSize(displayTextSize)
        .preferredColorScheme(appearanceMode.colorScheme)
        .amoreThemedTint()
        .statusBarHidden(ThemeManager.shared.statusBarHidden)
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
        .onChange(of: marketOpen) { _, open in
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
        .sheet(isPresented: $marketOpen) {
            MarketView(controller: controller).amoreThemedSheet()
        }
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

    private func drawerWidth(for width: CGFloat) -> CGFloat { min(340, width * 0.783) }

    /// 覆盖式抽屉：聊天页原地不动、完整可见（输入栏/tab 不移位不被切），
    /// 抽屉从左侧滑入盖在上层，右侧露出段叠遮罩、点遮罩关闭。
    /// 旧实现把聊天卡右移整个抽屉宽（约 78% 屏宽）却只纵向缩放，右侧必然出屏；
    /// 等比缩放塞进剩余约 22% 宽度又小到不可读，故选覆盖式。
    /// 动画只动抽屉 offset 与遮罩 opacity（transform/合成层），不改聊天页布局。
    private func drawerCanvas(size: CGSize, topInset: CGFloat, bottomInset: CGFloat,
                              rawBottomInset: CGFloat) -> some View {
        let sidebarWidth = drawerWidth(for: size.width)
        let fullHeight = size.height
        // 只读布尔：拖动 translation 在 DrawerModel 内，Root 不随每帧重算。
        let exposed = drawer.isOpen || drawer.isDragging
        let panEnabled = selectedTab == .chat && !settingsOpen && !modelSettingsOpen && !historySearchOpen
            && !marketOpen && !personaOpen && !worldBookOpen && scenePhase == .active
        return ZStack(alignment: .topLeading) {
            VStack(spacing: 0) {
                if !ThemeManager.shared.chatHeaderOverlayMode { header }
                if let title = controller.currentMarketTitle {
                    HStack(spacing: 7) {
                        Image(systemName: "books.vertical.fill").font(.system(size: 13))
                        Text("已注入：").font(.system(size: 13))
                        Text(title).font(.system(size: 13, weight: .medium)).lineLimit(1)
                        Spacer(minLength: 0)
                        Button { controller.clearMarketContext() } label: {
                            Image(systemName: "xmark.circle.fill").font(.system(size: 16))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("移除市场上下文")
                    }
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 20).padding(.vertical, 6)
                    .background(ChatTheme.surface.opacity(0.9))
                }
                if controller.isLoading {
                    ProgressView("正在读取会话…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    Frozen(key: "transcript|\(ThemeManager.shared.configVersion)|\(forceBottomSignal)|\(historyJump?.requestID.uuidString ?? "-")|\(exposed || settingsOpen || modelSettingsOpen || historySearchOpen)|\(readerVoiceID)") {
                        TranscriptView(controller: controller,
                                       onReadAloud: { text in
                            guard !speech.isStarting && !speech.isRecording && !speech.isFinishing else { return }
                            if reader.isSpeaking { reader.stop() }
                            else { reader.read(text, voiceID: readerVoiceID) }
                        }, onBackgroundTap: { keyboardDismissSignal &+= 1 },
                                       forceBottomSignal: forceBottomSignal, jump: historyJump,
                                       isInteractionSuspended: exposed || settingsOpen || modelSettingsOpen || historySearchOpen)
                    }
                    .equatable()
                }
                Frozen(key: "composer|\(ThemeManager.shared.configVersion)|\(speech.isStarting || speech.isRecording || speech.isFinishing)|\(speech.transcript)|\(speech.isFinishing)|\(speech.requestingPermission)|\(keyboardDismissSignal)|\(bottomInset)|\(language)") {
                    ComposerView(controller: controller, onVoiceModeEntered: prepareSpeech,
                                 onInputFocus: { forceBottomSignal &+= 1 },
                                 onSpeechStart: beginSpeech, onSpeechStop: finishSpeech,
                                 speechInputActive: speech.isStarting || speech.isRecording || speech.isFinishing,
                                 speechPartial: speech.transcript, speechFinishing: speech.isFinishing,
                                 speechPermissionPending: speech.requestingPermission,
                                 dismissKeyboardSignal: keyboardDismissSignal,
                                 bottomSafeAreaInset: bottomInset)
                }
                .equatable()
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { composerHeightBox.height = $0 }
            }
            // 内容避开状态栏，壁纸仍铺满整屏（聊天页不移动，见下）。
            .padding(.top, topInset)
            .frame(width: size.width, height: fullHeight, alignment: .top)
            .background {
                Frozen(key: "chatbg|\(ThemeManager.shared.configVersion)") {
                    ZStack {
                        ThemeCanvas()
                        ThemeAmbientOverlay()
                    }
                }
                .equatable()
            }
            .overlay(alignment: .top) {
                if ThemeManager.shared.chatHeaderOverlayMode {
                    header.padding(.top, topInset)
                }
            }
            .overlay { ThemeFestivalSplash() }
            // 聊天页不缩放、不移位、不裁剪：抽屉开关全程布局不变，无中间态跳变。
            .allowsHitTesting(!exposed)
            .accessibilityHidden(exposed)
            .zIndex(0)
            if exposed {
                // 遮罩叶子只动画 opacity；关闭按钮只占抽屉右侧露出段，点露出段关闭。
                DrawerScrim(drawer: drawer, width: sidebarWidth,
                            size: CGSize(width: size.width, height: fullHeight))
                    .zIndex(1)
                DrawerPanel(drawer: drawer, width: sidebarWidth) {
                    Button { setSidebar(false) } label: {
                        Color.clear
                            .frame(width: max(0, size.width - sidebarWidth), height: fullHeight)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("关闭侧边栏")
                    .accessibilityIdentifier("root.sidebar.close")
                }
                .offset(x: sidebarWidth)
                .zIndex(1)
            }
            // 抽屉常驻（关时移出屏外），首次打开不重建列表；只动画 offset。
            // 底 inset 只留 home indicator：tab 栏在抽屉下方被盖住，页脚不再悬空。
            DrawerPanel(drawer: drawer, width: sidebarWidth) {
                Frozen(key: "sidebar|\(ThemeManager.shared.configVersion)|\(topInset)|\(rawBottomInset)|\(sidebarWidth)|\(fullHeight)") {
                    SidebarView(controller: controller,
                                topSafeAreaInset: topInset,
                                bottomSafeAreaInset: rawBottomInset,
                                onClose: { setSidebar(false) },
                                onSettings: { setSidebar(false); settingsOpen = true },
                                onSearch: {
                                    keyboardDismissSignal &+= 1
                                    cancelSpeech()
                                    reader.stop()
                                    historySearchOpen = true
                                })
                        .frame(width: sidebarWidth, height: fullHeight, alignment: .topLeading)
                        .overlay(alignment: .trailing) {
                            // 右缘细线代替大阴影：移动层不做逐帧模糊。
                            Rectangle()
                                .fill(AmoreThemed.isActive ? AmoreThemed.dash.opacity(0.55) : ChatTheme.line)
                                .frame(width: 0.5)
                                .allowsHitTesting(false)
                                .accessibilityHidden(true)
                        }
                }
                .equatable()
            }
            .zIndex(2)
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .clipped()
        .background {
            SidebarPanGesture(isOpen: drawer.isOpen, enabled: panEnabled,
                              openingRegionHeight: max(0, fullHeight - composerHeightBox.height),
                onChange: { start, translation in
                    let began = drawer.update(start: start, translation: translation,
                        enabled: panEnabled,
                        openingRegionHeight: max(0, fullHeight - composerHeightBox.height))
                    if began && !drawer.isOpen {
                        keyboardDismissSignal &+= 1
                        cancelSpeech()
                    }
                }, onEnd: { _, projected, cancelled in
                    let destination = cancelled ? drawer.isOpen : drawer.destination(
                        width: sidebarWidth, predictedTranslation: projected.width)
                    setSidebar(destination)
                })
        }
        .onChange(of: size.width) { _, _ in setSidebar(drawer.isOpen) }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { setSidebar(drawer.isOpen) }
        }
    }

    /// 底栏占位高度：键盘弹起时底栏隐藏、占位归零，输入栏贴键盘。
    /// tab 栏高 46 + 底边距 8 + 与输入栏间距 8。
    private var tabBarReserve: CGFloat { keyboardVisible ? 0 : 62 }

    private func selectTab(_ tab: RootTab) {
        if tab == .market { visitedMarket = true }
        if tab == .settings { visitedSettings = true }
        if tab != .chat {
            keyboardDismissSignal &+= 1
            cancelSpeech()
            reader.stop()
            setSidebar(false)
        }
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) {
            selectedTab = tab
        }
    }

    /// 胶囊底栏：粉主题白粉底粉虚线边、选中主粉底白图标；御姐深色底金虚线边、选中酒红；
    /// 非主题保持系统表面色、选中 accent。浮在输入栏下方（会话页两条胶囊上下排）。
    private var tabBar: some View {
        // 只留 3 图标（22pt），无文字；选中胶囊高 40，整栏高 46。
        // 标题仍走 accessibilityLabel，VoiceOver 可读。
        HStack(spacing: 2) {
            ForEach(RootTab.allCases, id: \.self) { tab in
                let selected = selectedTab == tab
                Button { selectTab(tab) } label: {
                    Image(systemName: tab.symbol)
                        .font(.system(size: 22, weight: .medium))
                        .foregroundStyle(tabForeground(selected: selected))
                        .frame(maxWidth: .infinity, minHeight: 40)
                        .background(tabSelectionBackground(selected: selected), in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(tab.title)
                .accessibilityIdentifier("tab.\(tab.rawValue)")
                .accessibilityAddTraits(selected ? [.isSelected] : [])
            }
        }
        .padding(3)
        .background(tabBarBackground, in: Capsule())
        .overlay {
            Capsule()
                .strokeBorder(tabBarBorder,
                              style: StrokeStyle(lineWidth: AmoreThemed.isActive ? 1.5 : 0.7,
                                                 dash: AmoreThemed.isActive ? [7, 5] : []))
                .allowsHitTesting(false)
        }
        .shadow(color: .black.opacity(AmoreThemed.isDark ? 0.30 : 0.10), radius: 6, y: 2)
    }

    private var tabBarBackground: Color {
        if AmorePink.isActive { return Color(red: 1, green: 0.975, blue: 0.985).opacity(0.97) }
        if AmoreThemed.isActive { return AmoreThemed.sheetBackground.opacity(0.96) }
        return ChatTheme.surface.opacity(0.97)
    }
    private var tabBarBorder: Color {
        AmoreThemed.isActive ? AmoreThemed.dash : ChatTheme.line
    }
    private func tabForeground(selected: Bool) -> Color {
        if selected { return AmoreThemed.isActive ? AmoreThemed.onPrimary : .white }
        if AmoreThemed.isActive { return AmoreThemed.accentText }
        return ChatTheme.muted
    }
    private func tabSelectionBackground(selected: Bool) -> Color {
        guard selected else { return .clear }
        if AmoreThemed.isActive { return AmoreThemed.primary }
        return ChatTheme.accent
    }

    private func prepareSpeech() {
        guard !speech.hasPermissions, !speech.requestingPermission else { return }
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--isolated-ui-test") { return }
        #endif
        speechPermissionTask?.cancel()
        speechPermissionTask = Task { guard !Task.isCancelled else { return }; await speech.preparePermissions() }
    }

    private func beginSpeech() {
        guard !controller.isGenerating && !controller.isImporting else { return }
        guard speech.hasPermissions else { prepareSpeech(); return }
        reader.stop()
        keyboardDismissSignal &+= 1
        speechStartTask?.cancel()
        let locale = language == "system" ? Locale.current : Locale(identifier: language)
        speechStartTask = Task {
            guard !Task.isCancelled else { return }
            await speech.start(locale: locale)
        }
    }

    private func finishSpeech() {
        speechStartTask?.cancel()
        speechStartTask = nil
        speech.stop()
    }

    private func cancelSpeech() {
        speechStartTask?.cancel()
        speechStartTask = nil
        speechPermissionTask?.cancel()
        speechPermissionTask = nil
        speech.cancel()
    }

    private func setSidebar(_ open: Bool) {
        guard open != drawer.isOpen || drawer.isDragging else { drawer.resetDrag(); return }
        if open && !drawer.isOpen && !drawer.isDragging {
            keyboardDismissSignal &+= 1
            cancelSpeech()
        }
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.24)) {
            drawer.isOpen = open
            drawer.resetDrag()
        }
    }

    private var header: some View {
        Frozen(key: "header|\(readerMuted)|\(ThemeManager.shared.configVersion)") {
        ChatHeaderView(controller: controller, reader: reader, readerMuted: $readerMuted,
                       onSidebar: { setSidebar(!drawer.isOpen) },
                       onModels: { modelSettingsOpen = true },
                       onPersona: { personaOpen = true },
                       onWorldBook: { worldBookOpen = true },
                       onMarket: { marketOpen = true })
        }
        .equatable()
    }
}
