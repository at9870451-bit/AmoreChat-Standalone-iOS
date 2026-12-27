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
                try? await Task.sleep(for: .seconds(90))
            }
        }
        .fullScreenCover(isPresented: avatarSetupPresented) {
            AvatarSetupView(isInitialSetup: true)
                .environment(localProfile)
        }
    }
}

/// 底部 3 tab：会话 / 人设世界市场 / 设置。
private enum RootTab: String, CaseIterable {
    case chat, market, settings
    var title: String {
        switch self {
        case .chat: return "会话"
        case .market: return "人设世界市场"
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

struct RootView: View {
    @Bindable var controller: ChatController
    @Bindable var speech: SpeechInput
    @Bindable var reader: SpeechReader
    @State private var selectedTab: RootTab = .chat
    @State private var visitedMarket = false
    @State private var visitedSettings = false
    @State private var keyboardVisible = false
    @State private var sidebarOpen = false
    @State private var sidebarDrag = SidebarDragState()
    @State private var composerHeight: CGFloat = 140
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
        // 粉色主题是浅色设计：激活时强制浅色，避免二级页/sheet 跟随系统深色变黑底白字。
        if AmorePink.isActive { return .light }
        // 御姐主题是深色设计：激活时强制深色。
        if AmoreYujie.isActive { return .dark }
        return ThemeManager.shared.config.operit?.appearance ?? AppearanceMode(storedValue: appearance)
    }
    private var displayTextSize: DynamicTypeSize {
        if fontScale < 0.95 { return .small }
        if fontScale > 1.35 { return .xxxLarge }
        if fontScale > 1.18 { return .xxLarge }
        if fontScale > 1.04 { return .xLarge }
        return systemTextSize
    }

    var body: some View {
        GeometryReader { safeGeometry in
            GeometryReader { canvasGeometry in
                let topInset = max(0, safeGeometry.safeAreaInsets.top)
                let rawBottomInset = max(0, canvasGeometry.size.height - safeGeometry.size.height - topInset)
                // 三页同处一个 ZStack 保活：会话页永不重建（草稿/滚动/流式状态不丢），
                // 市场/设置首次进入后常驻，切 tab 只改 opacity 与命中。
                ZStack {
                    drawerCanvas(size: canvasGeometry.size,
                                 topInset: topInset,
                                 bottomInset: rawBottomInset + tabBarReserve)
                        .opacity(selectedTab == .chat ? 1 : 0)
                        .allowsHitTesting(selectedTab == .chat)
                        .accessibilityHidden(selectedTab != .chat)
                    if visitedMarket {
                        MarketView(controller: controller, embedded: true,
                                   onOpenChat: { selectTab(.chat) })
                            .amoreThemedSheet()
                            .padding(.top, topInset)
                            .safeAreaInset(edge: .bottom) {
                                Color.clear.frame(height: tabBarReserve + rawBottomInset)
                            }
                            .opacity(selectedTab == .market ? 1 : 0)
                            .allowsHitTesting(selectedTab == .market)
                            .accessibilityHidden(selectedTab != .market)
                    }
                    if visitedSettings {
                        NavigationStack {
                            SettingsView(controller: controller, embedded: true)
                        }
                        .amoreThemedSheet()
                        .padding(.top, topInset)
                        .safeAreaInset(edge: .bottom) {
                            Color.clear.frame(height: tabBarReserve + rawBottomInset)
                        }
                        .opacity(selectedTab == .settings ? 1 : 0)
                        .allowsHitTesting(selectedTab == .settings)
                        .accessibilityHidden(selectedTab != .settings)
                    }
                }
                .overlay(alignment: .bottom) {
                    if !keyboardVisible {
                        tabBar
                            .padding(.horizontal, 16)
                            .padding(.bottom, rawBottomInset + 8)
                            .opacity(sidebarOpen ? 0 : 1)
                            .allowsHitTesting(!sidebarOpen)
                            .accessibilityHidden(sidebarOpen)
                    }
                }
            }
            // Both canvases start at the physical screen top. Only their content
            // consumes the status-bar inset; the keyboard still constrains the bottom.
            .ignoresSafeArea(.container, edges: [.top, .bottom])
        }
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
        .statusBarHidden(ThemeManager.shared.config.operit?.bool("status_bar_hidden") == true)
        .overlay(alignment: .top) { OperitSystemBar(values: ThemeManager.shared.config.operit) }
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

    /// Both panels share one edge-to-edge drawing canvas. Their controls are
    /// inset once, while wallpaper extends behind the status bar and card corners.
    private func drawerCanvas(size: CGSize, topInset: CGFloat, bottomInset: CGFloat) -> some View {
        let sidebarWidth = min(340, size.width * 0.783)
        let fullHeight = size.height
        let progress = sidebarDrag.progress(isOpen: sidebarOpen, width: sidebarWidth)
        let exposed = progress > 0.001 || sidebarOpen || sidebarDrag.isActive
        let previewBottomGap = max(20, bottomInset * 0.68) * progress
        let panelShape = RoundedRectangle(cornerRadius: 38 * progress, style: .continuous)
        let panEnabled = selectedTab == .chat && !settingsOpen && !modelSettingsOpen && !historySearchOpen
            && !marketOpen && !personaOpen && !worldBookOpen && scenePhase == .active
        return ZStack(alignment: .topLeading) {
            ThemeCanvas(page: "chat", preview: ThemeManager.shared.config)
                .ignoresSafeArea().frame(width: size.width, height: fullHeight)
            Group {
                SidebarView(controller: controller,
                            topSafeAreaInset: topInset,
                            bottomSafeAreaInset: bottomInset,
                            onClose: { setSidebar(false) },
                            onSettings: { setSidebar(false); settingsOpen = true },
                            onSearch: {
                                keyboardDismissSignal &+= 1
                                cancelSpeech()
                                reader.stop()
                                historySearchOpen = true
                            })
                    .frame(width: sidebarWidth, height: fullHeight, alignment: .topLeading)
                    .offset(x: -sidebarWidth * (1 - progress))
                    .allowsHitTesting(sidebarOpen && !sidebarDrag.isActive)
                    .accessibilityHidden(!sidebarOpen || sidebarDrag.isActive)
                    .zIndex(0)
            }
            VStack(spacing: 0) {
                if ThemeManager.shared.config.operit?.bool("chat_header_overlay_mode") != true { header }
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
                    TranscriptView(controller: controller,
                                   onReadAloud: { text in
                        guard !speech.isStarting && !speech.isRecording && !speech.isFinishing else { return }
                        if reader.isSpeaking { reader.stop() }
                        else { reader.read(text, voiceID: readerVoiceID) }
                    }, onBackgroundTap: { keyboardDismissSignal &+= 1 },
                                   forceBottomSignal: forceBottomSignal, jump: historyJump,
                                   isInteractionSuspended: exposed || settingsOpen || modelSettingsOpen || historySearchOpen)
                }
                ComposerView(controller: controller, onVoiceModeEntered: prepareSpeech,
                             onInputFocus: { forceBottomSignal &+= 1 },
                             onSpeechStart: beginSpeech, onSpeechStop: finishSpeech,
                             speechInputActive: speech.isStarting || speech.isRecording || speech.isFinishing,
                             speechPartial: speech.transcript, speechFinishing: speech.isFinishing,
                             speechPermissionPending: speech.requestingPermission,
                             dismissKeyboardSignal: keyboardDismissSignal,
                             bottomSafeAreaInset: bottomInset)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { composerHeight = $0 }
            }
            // Keep content below the status bar without clipping its wallpaper at
            // that inset. The same chat wallpaper stays inside the moving card.
            .padding(.top, topInset)
            .frame(width: size.width, height: fullHeight, alignment: .top)
            .background {
                ZStack {
                    ThemeCanvas()
                    ThemeAmbientOverlay()
                }
            }
            .overlay(alignment: .top) {
                if ThemeManager.shared.config.operit?.bool("chat_header_overlay_mode") == true {
                    header.padding(.top, topInset)
                }
            }
            .overlay { ThemeFestivalSplash() }
            // Render at the same size throughout the drag; animate the drawing
            // transform instead of relaying out the text and keyboard on release.
            .clipShape(panelShape)
            .overlay {
                panelShape
                    .strokeBorder(ChatTheme.line.opacity(0.42 * progress), lineWidth: 0.5)
                    .allowsHitTesting(false)
            }
            .allowsHitTesting(!exposed)
            .accessibilityHidden(exposed)
            .scaleEffect(x: 1, y: max(0.75, (fullHeight - previewBottomGap) / max(1, fullHeight)), anchor: .top)
            .offset(x: sidebarWidth * progress)
            .zIndex(1)
            if exposed {
                Button { setSidebar(false) } label: {
                    Color.clear
                        .frame(width: max(0, size.width - sidebarWidth * progress), height: fullHeight)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("关闭侧边栏")
                .accessibilityIdentifier("root.sidebar.close")
                .offset(x: sidebarWidth * progress)
                .allowsHitTesting(sidebarOpen && !sidebarDrag.isActive)
                .accessibilityHidden(!sidebarOpen || sidebarDrag.isActive)
                .zIndex(2)
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .clipped()
        .background {
            SidebarPanGesture(isOpen: sidebarOpen, enabled: panEnabled,
                              openingRegionHeight: max(0, fullHeight - composerHeight),
                onChange: { start, translation in
                    let began = sidebarDrag.update(start: start, translation: translation,
                        isOpen: sidebarOpen, enabled: panEnabled,
                        openingRegionHeight: max(0, fullHeight - composerHeight))
                    if began && !sidebarOpen {
                        keyboardDismissSignal &+= 1
                        cancelSpeech()
                    }
                }, onEnd: { _, projected, cancelled in
                    let destination = cancelled ? sidebarOpen : sidebarDrag.destination(
                        isOpen: sidebarOpen, width: sidebarWidth, predictedTranslation: projected.width)
                    setSidebar(destination)
                })
        }
        .onChange(of: size.width) { _, _ in setSidebar(sidebarOpen) }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { setSidebar(sidebarOpen) }
        }
    }

    /// 底栏占位高度：键盘弹起时底栏隐藏、占位归零，输入栏贴键盘。
    private var tabBarReserve: CGFloat { keyboardVisible ? 0 : 76 }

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
        HStack(spacing: 4) {
            ForEach(RootTab.allCases, id: \.self) { tab in
                let selected = selectedTab == tab
                Button { selectTab(tab) } label: {
                    VStack(spacing: 2) {
                        Image(systemName: tab.symbol)
                            .font(.system(size: 20, weight: .medium))
                        Text(tab.title)
                            .font(.system(size: 11, weight: selected ? .semibold : .regular))
                            .lineLimit(1)
                    }
                    .foregroundStyle(tabForeground(selected: selected))
                    .frame(maxWidth: .infinity, minHeight: 52)
                    .background(tabSelectionBackground(selected: selected), in: Capsule())
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(tab.title)
                .accessibilityIdentifier("tab.\(tab.rawValue)")
                .accessibilityAddTraits(selected ? [.isSelected] : [])
            }
        }
        .padding(5)
        .background(tabBarBackground, in: Capsule())
        .overlay {
            Capsule()
                .strokeBorder(tabBarBorder,
                              style: StrokeStyle(lineWidth: AmoreThemed.isActive ? 1.5 : 0.7,
                                                 dash: AmoreThemed.isActive ? [7, 5] : []))
                .allowsHitTesting(false)
        }
        .shadow(color: .black.opacity(AmoreYujie.isActive ? 0.45 : 0.14), radius: 14, y: 5)
    }

    private var tabBarBackground: Color {
        if AmoreYujie.isActive { return AmoreYujie.sheetBackground.opacity(0.96) }
        if AmorePink.isActive { return Color(red: 1, green: 0.975, blue: 0.985).opacity(0.97) }
        return ChatTheme.surface.opacity(0.97)
    }
    private var tabBarBorder: Color {
        AmoreThemed.isActive ? AmoreThemed.dash : ChatTheme.line
    }
    private func tabForeground(selected: Bool) -> Color {
        if selected { return .white }
        if AmoreYujie.isActive { return AmoreYujie.accentText }
        if AmorePink.isActive { return AmorePink.accentText }
        return ChatTheme.muted
    }
    private func tabSelectionBackground(selected: Bool) -> Color {
        guard selected else { return .clear }
        if AmoreYujie.isActive { return AmoreYujie.primary }
        if AmorePink.isActive { return AmorePink.primary }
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
        guard open != sidebarOpen || sidebarDrag.isActive else { sidebarDrag.reset(); return }
        if open && !sidebarOpen && !sidebarDrag.isActive {
            keyboardDismissSignal &+= 1
            cancelSpeech()
        }
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.24)) {
            sidebarOpen = open
            sidebarDrag.reset()
        }
    }

    private var header: some View {
        ChatHeaderView(controller: controller, reader: reader, readerMuted: $readerMuted,
                       onSidebar: { setSidebar(!sidebarOpen) },
                       onModels: { modelSettingsOpen = true },
                       onPersona: { personaOpen = true },
                       onWorldBook: { worldBookOpen = true },
                       onMarket: { marketOpen = true })
    }
}
