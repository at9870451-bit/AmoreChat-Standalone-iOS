import UIKit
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
            // 离开记录：只能知道离开了多久，不知道去了哪个 App（iOS 限制）。
            if phase == .background {
                AppOpenReportStore.shared.markAway()
                AppInferenceStore.shared.captureAway()
            } else if phase == .active {
                AppOpenReportStore.shared.settleAway()
                AppInferenceStore.shared.settleReturn()
            }
        }
        .onOpenURL { url in
            // 快捷指令备选回传：amorechat://app-opened?name=微信（会拉起本 App）。
            AppOpenReportStore.shared.handle(url: url)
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

/// 底部 4 tab：会话 / 市场 / 小手机 / 设置。
private enum RootTab: String, CaseIterable {
    case chat, market, phone, settings
    var title: String {
        switch self {
        case .chat: return "会话"
        case .market: return "市场"
        case .phone: return "小手机"
        case .settings: return "设置"
        }
    }
    var symbol: String {
        switch self {
        case .chat: return "bubble.left.and.bubble.right.fill"
        case .market: return "books.vertical.fill"
        case .phone: return "iphone"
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

/// 抽屉在下（fix1 原抽屉，ThemeCanvas 背景铺满整屏），聊天页整卡右移 + 微缩放 + 圆角，
/// 右侧露出约 18% 聊天卡。唯一读 progress 的叶子，拖动每帧只动
/// offset/scale/clip（合成层），聊天内容本身被 Frozen 冻结不重算。
private struct ChatCardChrome<Content: View>: View {
    let drawer: DrawerModel
    let drawerWidth: CGFloat
    let size: CGSize
    let content: Content
    init(drawer: DrawerModel, drawerWidth: CGFloat, size: CGSize,
         @ViewBuilder content: () -> Content) {
        self.drawer = drawer
        self.drawerWidth = drawerWidth
        self.size = size
        self.content = content()
    }
    var body: some View {
        let progress = drawer.progress(width: drawerWidth)
        let scale = 1 - 0.035 * progress
        // 左缘落在 drawerWidth（约 82% 屏宽）：offset 补偿缩放的居中内缩。
        let offset = progress * (drawerWidth - size.width * 0.0175)
        content
            // fix59：抽屉打开时右侧聊天卡自带不透明主题背景（粉波点/纯黑），
            // 不靠下层透出；圆角描边+阴影让 18% 露出段完整成卡。
            .background { ThemeCanvas() }
            .clipShape(RoundedRectangle(cornerRadius: 30 * progress, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 30 * progress, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.22 * progress), lineWidth: 1)
            }
            .shadow(color: .black.opacity(0.45 * progress), radius: 24, x: -8, y: 0)
            .scaleEffect(scale)
            .offset(x: offset)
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
    @State private var visitedPhone = false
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
    @State private var announcements: [RemoteAnnouncement] = []
    @State private var extrasNotice: String?
    @State private var speechStartTask: Task<Void, Never>?
    @State private var speechPermissionTask: Task<Void, Never>?
    @AppStorage(AppearanceMode.storageKey) private var appearance = AppearanceMode.system.rawValue
    @AppStorage("standalone.appLanguage") private var language = "system"
    @AppStorage("standalone.fontScale") private var fontScale = 1.0
    @AppStorage("standalone.reader.muted") private var readerMuted = true
    /// AI 每条回复自动回语音条（默认开，设置可关），不依赖用户发语音。
    @AppStorage("amore.voiceReply.enabled") private var voiceReplyEnabled = true
    @AppStorage("standalone.speech.voiceID") private var readerVoiceID = ""
    @Environment(\.dynamicTypeSize) private var systemTextSize
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(BackendAuthStore.self) private var backend
    @State private var autonomy = PersonaAutonomyEngine.shared
    @State private var phoneGate = PhoneAccessGate.shared
    @ObservedObject private var lockCard = AppLockCardState.shared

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
                // 四页同处一个 ZStack 保活：会话页永不重建（草稿/滚动/流式状态不丢），
                // 市场/小手机/设置首次进入后常驻，切 tab 只改 opacity 与命中。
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
                        Frozen(key: "market|\(ThemeManager.shared.activeCategory ?? "-")|\(selectedTab == .market)|\(selectedTab == .market ? topInset + tabBarReserve + rawBottomInset : 0)|\(ThemeManager.shared.configVersion)|\(ContextLibraryStore.shared.library.selectedPersonaID?.uuidString ?? "-")") {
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
                    if visitedPhone {
                        // 小手机页同市场/设置：隐藏时冻结，锁屏时钟靠 TimelineView 自行走字，
                        // 人设/本地数据变化靠 @Observable 自行刷新。
                        Frozen(key: "phone|\(ThemeManager.shared.activeCategory ?? "-")|\(selectedTab == .phone)|\(selectedTab == .phone ? topInset + tabBarReserve + rawBottomInset : 0)|\(ThemeManager.shared.configVersion)|\(ContextLibraryStore.shared.library.selectedPersonaID?.uuidString ?? "-")") {
                            PhoneSpaceView(onOpenPersona: { personaOpen = true })
                                .amoreThemedSheet()
                                .padding(.top, topInset)
                                .background { statusStripFill }
                                .safeAreaInset(edge: .bottom) {
                                    Color.clear.frame(height: tabBarReserve + rawBottomInset)
                                }
                        }
                        .equatable()
                            .opacity(selectedTab == .phone ? 1 : 0)
                            .allowsHitTesting(selectedTab == .phone)
                            .accessibilityHidden(selectedTab != .phone)
                    }
                    if visitedSettings {
                        Frozen(key: "settings|\(ThemeManager.shared.activeCategory ?? "-")|\(selectedTab == .settings)|\(selectedTab == .settings ? topInset + tabBarReserve + rawBottomInset : 0)|\(ThemeManager.shared.configVersion)|\(ContextLibraryStore.shared.library.selectedPersonaID?.uuidString ?? "-")") {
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
                        // 窄胶囊居中：4 tab 宽约 72% 屏宽并封顶 360，横屏不拉成长条。
                        let tabWidth = min(360, max(264, canvasGeometry.size.width * 0.72))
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

    private var styledBase: some View {
        styledCanvas
        .overlay(alignment: .top) {
            Frozen(key: "sysbar|\(ThemeManager.shared.configVersion)|\(ContextLibraryStore.shared.library.selectedPersonaID?.uuidString ?? "-")") {
                OperitSystemBar(values: ThemeManager.shared.config.operit)
            }
            .equatable()
        }
        .overlay(alignment: .top) {
            // 自主模式本地通知式小条：生成完成/失败提示，点按重试或关闭。
            if let notice = autonomy.notice {
                Button {
                    if autonomy.noticeIsError {
                        autonomy.retryNow(controller: controller)
                    } else {
                        autonomy.dismissNotice()
                        selectTab(.phone)
                    }
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: autonomy.noticeIsError
                              ? "exclamationmark.triangle.fill" : "sparkles")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(autonomy.noticeIsError ? ChatTheme.danger
                                             : (AmoreThemed.isActive ? AmoreThemed.primary : ChatTheme.accent))
                            .accessibilityHidden(true)
                        Text(notice)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(AmoreThemed.isActive ? AmoreThemed.text : ChatTheme.text)
                            .multilineTextAlignment(.leading)
                        Spacer(minLength: 0)
                        Image(systemName: "xmark")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(AmoreThemed.isActive ? AmoreThemed.muted : ChatTheme.muted)
                            .accessibilityHidden(true)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .amoreGlass(radius: 18, thin: true)
                    .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 16)
                .padding(.top, 54)
                .transition(.move(edge: .top).combined(with: .opacity))
                .accessibilityIdentifier("autonomy.notice")
            }
        }
    }

    private var autonomySignature: String {
        guard let persona = ContextLibraryStore.shared.library.selectedPersona else { return "none" }
        return "\(persona.id.uuidString)|\(persona.autonomousEnabled)|\(persona.autonomousInterval)"
            + "|\(persona.chatAutonomousEnabled)|\(persona.chatAutonomousInterval)"
    }

    private var styledOverlays: some View {
        styledBase
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            // A locked background cold launch may have been unable to read BYOK
            // Keychain items; retry setup when the device/app becomes active.
            controller.refreshBackend()
            // 自主模式前台循环：打开 App 立即检查并补跑错过轮次（最多 3 轮）。
            if !backend.isTestMode {
                autonomy.startForegroundLoop(controller: controller)
            }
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
        .onChange(of: autonomySignature) { _, _ in
            // 人设保存/启用/改频率后立即检查，不等下一分钟循环（此前开了要等、像不能主动发）。
            guard scenePhase == .active, !backend.isTestMode else { return }
            Task { await autonomy.checkAndGenerate(controller: controller) }
        }
        .onChange(of: controller.isGenerating) { wasGenerating, isGenerating in
            if wasGenerating && !isGenerating && !backend.isTestMode && scenePhase == .active {
                Task { await backend.refreshUser() }
            }
        }
        .task(id: ThemeManager.shared.activeCategory) { AmoreSticker.prewarm() }
        .task {
            // 灵动岛默认开启：首次启动请求通知授权并启动 Live Activity。
            if !backend.isTestMode {
                let name = ContextLibraryStore.shared.library.selectedPersona?.name ?? "TA"
                await AmoreNotifications.shared.enableByDefaultIfNeeded(personaName: name)
            }
        }
        .task {
            let fetched = await BackendExtrasClient.fetchAnnouncements()
            let read = AnnouncementReadStore.readIDs
            announcements = fetched.filter { !read.contains($0.id) }
        }
        .onAppear {
            lockCard.register(controller: controller)
            lockCard.reconcileAuthorization()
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
                autonomy.stopForegroundLoop()
                BackgroundRefreshCoordinator.shared.schedule()
                Task { await controller.flushLocalState() }
            } else if phase == .active {
                // 回前台先查锁到期：到期收卡并清屏幕时间盾；刷新授权状态
                // （用户可能刚在系统设置里开关「屏幕时间访问限制」）。
                lockCard.expireIfNeeded()
                ScreenTimeLockService.shared.refreshStatus()
                lockCard.reconcileAuthorization()
                if !controller.isGenerating && !backend.isTestMode {
                    Task { await backend.refreshUser() }
                }
            }
        }
        .onChange(of: readerMuted) { _, muted in if muted { reader.stop() } }
        .onChange(of: controller.completedReplyText) { _, reply in
            if let reply { handleCompletedReply(reply, voicePlanned: controller.completedReplyVoicePlanned,
                                                messageID: controller.completedReplyMessageID,
                                                lockDecided: controller.completedReplyLockDecided,
                                                persona: controller.completedReplyPersona,
                                                sessionID: controller.completedReplySessionID,
                                                autonomous: controller.completedReplyIsAutonomous) }
        }
        .onChange(of: personaOpen) { _, open in
            if !open { lockCard.reconcileAuthorization() }
        }
        .onChange(of: lockCard.presented) { _, presented in
            // 锁卡盖不住 sheet：出卡时关掉所有 sheet/搜索，锁才真锁住 AmoreChat 内。
            if presented {
                personaOpen = false; worldBookOpen = false; settingsOpen = false
                modelSettingsOpen = false; historySearchOpen = false
                if phoneGate.pendingPersonaName != nil { phoneGate.resolve(approved: false) }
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
            VoicePlayer.shared.stop()
        }
    }

    private var styledSheets: some View {
        styledOverlays
        .sheet(isPresented: $personaOpen) { PersonaView(sessions: controller.sessions).amoreThemedSheet() }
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
        .overlay {
            if let name = phoneGate.pendingPersonaName {
                PhoneTakeoverView(personaName: name, controller: controller) {
                    phoneGate.resolve(approved: true)
                }
            }
        }
        .overlay {
            // AI 决定锁手机：惩罚卡片（AI 真写文案+10 分钟倒计时；已授权屏幕时间时其他 App 同时被盾）。
            if lockCard.presented {
                AppLockCardView(state: lockCard)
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
        .alert(announcements.first?.title.isEmpty == false ? announcements.first!.title : "公告",
               isPresented: Binding(get: { !announcements.isEmpty }, set: { _ in })) {
            if let raw = announcements.first?.url, let url = URL(string: raw),
               url.scheme == "https" {
                Link("查看详情", destination: url)
            }
            Button("知道了") { dismissAnnouncement() }
        } message: {
            Text(announcements.first?.body ?? "")
        }
        .alert("提示", isPresented: Binding(
            get: { extrasNotice != nil },
            set: { if !$0 { extrasNotice = nil } }
        )) {
            Button("好") { extrasNotice = nil }
        } message: {
            Text(extrasNotice ?? "")
        }
    }

    var body: some View {
        styledSheets
    }

    private func dismissAnnouncement() {
        guard let first = announcements.first else { return }
        AnnouncementReadStore.markRead(first.id)
        announcements.removeFirst()
    }

    /// 回复完成：人设主动语音/图片按频率触发；否则维持原有本地朗读开关行为。
    private func handleCompletedReply(_ reply: String, voicePlanned: Bool?, messageID: UUID? = nil, lockDecided: Bool = false,
                                      persona snapshot: PersonaProfile? = nil, sessionID: UUID? = nil,
                                      autonomous: Bool = false) {
        // 生成开始时的人设快照：中途换人设，语音/音色/锁/图片仍按原人设。
        let persona = snapshot ?? ContextLibraryStore.shared.library.selectedPersona
        let personaName = persona?.name ?? "TA"
        if !autonomous {
            lockCard.presentIfAIDecided(reply: reply, decided: lockDecided, persona: persona)
        }
        // 回复只有锁标记时正文已剥空：只出锁卡，不发空通知/语音。
        guard !reply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        // 通知模式：回复完成发本地通知 + 灵动岛（后台也发）。
        AmoreNotifications.shared.notify(title: "\(personaName) 回复了你",
                                         body: reply, personaName: personaName)
        if !autonomous && !lockCard.presented && PhoneAccessGate.wantsPhoneAccess(reply) {
            Task { @MainActor in _ = await phoneGate.request(personaName: personaName) }
        }
        // 人设关了主动语音就不输出语音：生成中途关掉也拦下本条（改回文本形态），
        // 不合成语音条、也不走本地自动朗读；手动点朗读不受影响。
        let personaVoiceAllowed = persona.flatMap { snap in
            ContextLibraryStore.shared.library.personas.first { $0.id == snap.id }?.proactiveVoiceEnabled
        } ?? (persona == nil)
        // 代码/小手机/图片内容必须以文本呈现，不转语音。
        let richContent = reply.contains("```") || reply.contains("~~~") || reply.contains("![")
        let useVoice = voicePlanned == true && personaVoiceAllowed && !richContent
        if voicePlanned == true && (richContent || !personaVoiceAllowed) {
            if let messageID { controller.markVoiceAsText(messageID: messageID) }
            else { controller.markLatestReplyAsText() }
        }
        var spokeProactively = false
        if useVoice {
            spokeProactively = true
            speakWithPersonaVoice(reply, persona: persona ?? PersonaProfile(name: personaName),
                                  fallbackToLocal: false, messageID: messageID, sessionID: sessionID)
        }
        if let persona, !autonomous, persona.proactiveImageEnabled, !reply.contains("![") {
            let imageCount = nextProactiveCount(personaID: persona.id, kind: "image")
            if persona.imageFrequency.shouldTrigger(replyCount: imageCount) {
                let token = backend.currentAccessToken
                let targetSession = sessionID ?? controller.currentID
                Task { @MainActor in
                    do {
                        let url = try await BackendExtrasClient.generateImage(
                            prompt: String(reply.prefix(500)), token: token)
                        guard backend.currentAccessToken == token else { return }
                        controller.appendProactiveImage(url: url, sessionID: targetSession)
                    } catch {
                        extrasNotice = error.localizedDescription
                    }
                }
            }
        }
        // 文本形态只朗读（若未静音且人设未关主动语音），绝不挂语音条；语音形态不走本地朗读。
        if !spokeProactively, personaVoiceAllowed, !readerMuted, !settingsOpen, !modelSettingsOpen,
           !speech.isStarting, !speech.isRecording, !speech.isFinishing {
            reader.read(reply, voiceID: readerVoiceID)
        }
    }

    private func nextProactiveCount(personaID: UUID, kind: String) -> Int {
        let key = "amore.proactive.count.\(personaID.uuidString).\(kind)"
        let next = UserDefaults.standard.integer(forKey: key) + 1
        UserDefaults.standard.set(next, forKey: key)
        return next
    }

    /// 按人设音色 TTS 播放；失败中文提示并可降级本地朗读，不崩溃。
    private func speakWithPersonaVoice(_ text: String, persona: PersonaProfile,
                                       fallbackToLocal: Bool, attachToReply: Bool = true,
                                       messageID: UUID? = nil, sessionID: UUID? = nil) {
        let token = backend.currentAccessToken
        Task { @MainActor in
            do {
                // AI 回语音条：TTS 合成落文件挂到回复消息，点气泡播放；
                // 合成成功直接播放一次，失败降级本地朗读。
                // 等 TTS 真正生成好再一次性挂语音条；期间界面只显示思考/输入中。
                // 合成失败自动重试，不把语音回复翻成文本。
                // 不自动重试：响应丢失时重试可能重复计费，失败给重新生成入口。
                let data = try await BackendExtrasClient.synthesizeSpeech(
                    text: text, voice: persona.selectedVoice, token: token)
                guard backend.currentAccessToken == token else { return }
                let fileName = try VoiceMessageStore.save(data: data)
                let duration = VoiceMessageStore.duration(
                    of: VoiceMessageStore.directory.appendingPathComponent(fileName))
                if !attachToReply {
                    // 手动朗读文本消息：只播放，不把文本消息改成语音条。
                    try VoicePlayer.shared.play(data: data)
                } else if let messageID = messageID.map({ controller.attachVoice(
                    clip: VoiceClip(fileName: fileName, duration: max(1, duration),
                                    transcript: text), messageID: $0) })
                    ?? controller.attachVoiceToLatestReply(
                    clip: VoiceClip(fileName: fileName, duration: max(1, duration),
                                    transcript: text)) {
                    // 只在原会话且未锁卡时自动播放；换会话只挂条不串播。
                    if sessionID == nil || controller.currentID == sessionID, !lockCard.presented {
                    try VoiceClipPlayer.shared.toggle(
                        messageID: messageID,
                        clip: VoiceClip(fileName: fileName, duration: max(1, duration),
                                        transcript: text))
                    }
                }
            } catch {
                if attachToReply {
                    if let messageID { controller.markVoiceFailed(messageID: messageID) }
                    else { controller.markLatestReplyVoiceFailed() }
                }
                extrasNotice = error.localizedDescription
                if fallbackToLocal { reader.read(text, voiceID: readerVoiceID) }
            }
        }
    }

    private func drawerWidth(for width: CGFloat) -> CGFloat { min(420, width * 0.82) }

    /// 用系统键盘动画时长/曲线过渡 tab 占位与输入栏位置，背景不跳。
    private func keyboardAnimation(_ note: Notification) -> Animation? {
        guard !reduceMotion,
              let duration = note.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double,
              duration > 0 else { return nil }
        return .easeOut(duration: duration)
    }

    /// fix1 原抽屉在下（内容宽约 82% 屏宽，ThemeCanvas 背景铺满整屏），聊天页整卡
    /// 右移 + 微缩放 + 圆角，右侧露出约 18% 聊天卡，点露出段关闭。
    /// 动画只动聊天卡 offset/scale/clip（合成层），不改聊天页内部布局。
    private func drawerCanvas(size: CGSize, topInset: CGFloat, bottomInset: CGFloat,
                              rawBottomInset: CGFloat) -> some View {
        let sidebarWidth = drawerWidth(for: size.width)
        let fullHeight = size.height
        // 只读布尔：拖动 translation 在 DrawerModel 内，Root 不随每帧重算。
        let exposed = drawer.isOpen || drawer.isDragging
        let panEnabled = selectedTab == .chat && !settingsOpen && !modelSettingsOpen && !historySearchOpen
            && !personaOpen && !worldBookOpen && scenePhase == .active
        return ZStack(alignment: .topLeading) {
            // 抽屉常驻聊天卡下方（关时被整卡盖住），首次打开不重建列表。
            // 底 inset 只留 home indicator：tab 栏随聊天卡移走/淡出。
            Frozen(key: "sidebar|\(ThemeManager.shared.activeCategory ?? "-")|\(ThemeManager.shared.configVersion)|\(ContextLibraryStore.shared.library.selectedPersonaID?.uuidString ?? "-")|\(topInset)|\(rawBottomInset)|\(sidebarWidth)|\(fullHeight)") {
                SidebarView(controller: controller,
                            topSafeAreaInset: topInset,
                            bottomSafeAreaInset: rawBottomInset,
                            contentWidth: sidebarWidth,
                            onClose: { setSidebar(false) },
                            onSettings: { setSidebar(false); settingsOpen = true },
                            onSearch: {
                                keyboardDismissSignal &+= 1
                                cancelSpeech()
                                reader.stop()
                                historySearchOpen = true
                            })
                    .frame(width: size.width, height: fullHeight, alignment: .topLeading)
            }
            .equatable()
            .allowsHitTesting(exposed && !drawer.isDragging)
            .accessibilityHidden(!exposed)
            .zIndex(0)
            ChatCardChrome(drawer: drawer, drawerWidth: sidebarWidth, size: size) {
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
                    Frozen(key: "transcript|\(ThemeManager.shared.activeCategory ?? "-")|\(ThemeManager.shared.configVersion)|\(ContextLibraryStore.shared.library.selectedPersonaID?.uuidString ?? "-")|\(forceBottomSignal)|\(historyJump?.requestID.uuidString ?? "-")|\(exposed || settingsOpen || modelSettingsOpen || historySearchOpen)|\(readerVoiceID)") {
                        TranscriptView(controller: controller,
                                       onReadAloud: { text in
                            guard !speech.isStarting && !speech.isRecording && !speech.isFinishing else { return }
                            if VoicePlayer.shared.isPlaying { VoicePlayer.shared.stop() }
                            else if reader.isSpeaking { reader.stop() }
                            else if let persona = ContextLibraryStore.shared.library.selectedPersona,
                                    persona.voiceId?.isEmpty == false {
                                speakWithPersonaVoice(text, persona: persona, fallbackToLocal: true, attachToReply: false)
                            } else { reader.read(text, voiceID: readerVoiceID) }
                        }, onRetryVoice: { messageID, text in
                            guard controller.beginVoiceRetry(messageID: messageID) else { return }
                            let personaName = ContextLibraryStore.shared.library.selectedPersona?.name ?? "TA"
                            speakWithPersonaVoice(text,
                                persona: ContextLibraryStore.shared.library.selectedPersona
                                    ?? PersonaProfile(name: personaName),
                                fallbackToLocal: false, messageID: messageID)
                        }, onBackgroundTap: { keyboardDismissSignal &+= 1 },
                                       forceBottomSignal: forceBottomSignal, jump: historyJump,
                                       isInteractionSuspended: exposed || settingsOpen || modelSettingsOpen || historySearchOpen)
                    }
                    .equatable()
                }
                Frozen(key: "composer|\(ThemeManager.shared.activeCategory ?? "-")|\(ThemeManager.shared.configVersion)|\(ContextLibraryStore.shared.library.selectedPersonaID?.uuidString ?? "-")|\(speech.isStarting || speech.isRecording || speech.isFinishing)|\(speech.transcript)|\(speech.isFinishing)|\(speech.requestingPermission)|\(keyboardDismissSignal)|\(bottomInset)|\(language)") {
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
                Frozen(key: "chatbg|\(selectedTab == .chat)|\(ThemeManager.shared.activeCategory ?? "-")|\(ThemeManager.shared.configVersion)|\(ContextLibraryStore.shared.library.selectedPersonaID?.uuidString ?? "-")") {
                    ZStack {
                        ThemeCanvas()
                        ThemeAmbientOverlay(active: selectedTab == .chat)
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
            .accessibilityHidden(exposed)
            .overlay {
                // 点露出的聊天卡关闭：按钮随卡一起移位，只在打开且未拖动时命中。
                if exposed {
                    Button { setSidebar(false) } label: {
                        Color.clear.contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .allowsHitTesting(drawer.isOpen && !drawer.isDragging)
                    .accessibilityLabel("关闭侧边栏")
                    .accessibilityIdentifier("root.sidebar.close")
                }
            }
            .allowsHitTesting(!exposed || drawer.isOpen)
            }
            .zIndex(1)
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
    /// tab 栏高 52（图标+小字） + 底边距 8 + 与输入栏间距 8。
    private var tabBarReserve: CGFloat { keyboardVisible ? 0 : 68 }

    private func selectTab(_ tab: RootTab) {
        // 切 tab 先关其他窗口（sheet/fullScreenCover/导航 push），再跳到目标 tab，
        // 不让市场/人设等窗口盖在新 tab 上（视频同款问题）。
        personaOpen = false; worldBookOpen = false; settingsOpen = false
        modelSettingsOpen = false; historySearchOpen = false
        Self.dismissPresentedWindows()
        if tab == .market { visitedMarket = true }
        if tab == .phone { visitedPhone = true }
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
        // 切到聊天/小手机时立即检查自主模式是否到期。
        if tab == .chat || tab == .phone {
            Task { await autonomy.checkAndGenerate(controller: controller) }
        }
    }

    private static func dismissPresentedWindows() {
        guard let scene = UIApplication.shared.connectedScenes
                .compactMap({ $0 as? UIWindowScene })
                .first(where: { $0.activationState == .foregroundActive })
                ?? UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first,
              let root = scene.windows.first(where: { $0.isKeyWindow })?.rootViewController
                ?? scene.windows.first?.rootViewController else { return }
        if root.presentedViewController != nil {
            root.dismiss(animated: true)
        }
        func popNav(_ vc: UIViewController) {
            if let nav = vc as? UINavigationController, nav.viewControllers.count > 1 {
                nav.popToRootViewController(animated: false)
            }
            vc.children.forEach(popNav)
        }
        popNav(root)
    }

    /// 底栏形状与主题解耦：任何主题都是完整胶囊不溢出，主题只决定颜色/虚线/发光。
    private var tabBar: some View {
        // 4 tab 图标（19pt）+ 小字（10pt）；选中胶囊高 46，整栏高 52，窄胶囊适配。
        HStack(spacing: 2) {
            ForEach(RootTab.allCases, id: \.self) { tab in
                let selected = selectedTab == tab
                Button { selectTab(tab) } label: {
                    VStack(spacing: 1) {
                        Image(systemName: tab.symbol)
                            .font(.system(size: 19, weight: .medium))
                            .accessibilityHidden(true)
                        Text(tab.title)
                            .font(.system(size: 10, weight: .medium))
                            .lineLimit(1)
                    }
                    .foregroundStyle(tabForeground(selected: selected))
                    .frame(maxWidth: .infinity, minHeight: 46)
                    .background(tabSelectionBackground(selected: selected),
                                in: Capsule(style: .continuous))
                    .overlay {
                        if selected {
                            Capsule(style: .continuous)
                                .strokeBorder(.white.opacity(0.55), lineWidth: 0.8)
                                .allowsHitTesting(false)
                        }
                    }
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(tab.title)
                .accessibilityIdentifier("tab.\(tab.rawValue)")
                .accessibilityAddTraits(selected ? [.isSelected] : [])
            }
        }
        .padding(3)
        // 玻璃底栏：毛玻璃半透明 + 主题 tint + 高光描边，壁纸透出。
        .amoreGlass(radius: 999,
                    tint: AmoreThemed.isActive ? AmoreThemed.primary : ChatTheme.accent,
                    shadowRadius: AmoreThemed.style?.glow == true ? 10 : 8)
    }
    private func tabForeground(selected: Bool) -> Color {
        if selected { return AmoreThemed.isActive ? AmoreThemed.onPrimary : .white }
        if ThemeManager.shared.activeCategory == "amore-deepseek" {
            return Color(red: 0xC7 / 255, green: 0xD4 / 255, blue: 0xFF / 255)
        }
        if AmoreThemed.isActive { return AmoreThemed.accentText }
        return ChatTheme.muted
    }
    private func tabSelectionBackground(selected: Bool) -> Color {
        guard selected else { return .clear }
        // 选中胶囊半透明，玻璃感不丢、字仍清楚。
        if AmoreThemed.isActive { return AmoreThemed.primary.opacity(0.88) }
        return ChatTheme.accent.opacity(0.88)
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
        Frozen(key: "header|\(ThemeManager.shared.activeCategory ?? "-")|\(readerMuted)|\(ThemeManager.shared.configVersion)|\(ContextLibraryStore.shared.library.selectedPersonaID?.uuidString ?? "-")") {
        ChatHeaderView(controller: controller, reader: reader, readerMuted: $readerMuted,
                       onSidebar: { setSidebar(!drawer.isOpen) },
                       onModels: { modelSettingsOpen = true },
                       onPersona: { personaOpen = true },
                       onWorldBook: { worldBookOpen = true })
        }
        .equatable()
    }
}
