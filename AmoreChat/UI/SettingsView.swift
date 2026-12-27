import SwiftUI

private enum SettingsPage: String, Identifiable {
    case account, models, summary, data, language, font, themes, personalization, backgroundRefresh, updates, agreement, help
    var id: String { rawValue }
}

struct SettingsView: View {
    @Bindable var controller: ChatController
    /// 底部 tab 内嵌时隐藏关闭按钮；sheet 入口保持原样。
    var embedded = false
    @Environment(\.dismiss) private var dismiss
    @Environment(BackendAuthStore.self) private var backend
    @State private var page: SettingsPage?
    @State private var showVoice = false
    @AppStorage("standalone.reasoning.autoFold") private var autoFoldReasoning = true
    @AppStorage(AppearanceMode.storageKey) private var appearance = AppearanceMode.system.rawValue
    @AppStorage("standalone.appLanguage") private var language = "system"
    @AppStorage("standalone.fontScale") private var fontScale = 1.0
    private var appearanceMode: AppearanceMode { AppearanceMode(storedValue: appearance) }

    var body: some View {
        ScrollView {
            VStack(spacing: 23) {
                header
                section("账户") {
                    row("账号管理", symbol: "person.crop.circle", value: backend.user?.username, page: .account)
                    separator
                    Button { page = .account } label: {
                        rowLabel("Token 额度", symbol: "bolt.circle", value: backend.user.map { BackendAuthStore.tokenText($0.tokenBalance) } ?? "—")
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("settings.row.tokens")
                    separator
                    row("数据管理", symbol: "externaldrive", page: .data)
                }
                section("AI 模型") {
                    row("添加模型 / 服务商", symbol: "plus.circle",
                        value: controller.selectedModelName ?? "未配置", page: .models)
                    separator
                    row("会话压缩 / 摘要", symbol: "doc.text.magnifyingglass", page: .summary)
                }
                section("应用") {
                    row("语言", symbol: "globe", value: languageName, page: .language)
                    separator
                    appearanceRow
                    separator
                    row("字体大小", symbol: "textformat", page: .font)
                    separator
                    row("主题中心", symbol: "paintpalette", value: ThemeManager.shared.appliedThemeName, page: .themes)
                    separator
                    row("个性化", symbol: "wand.and.stars", page: .personalization)
                    separator
                    row("后台 App 刷新", symbol: "arrow.clockwise", value: "系统控制", page: .backgroundRefresh)
                }
                section("语音") {
                    Button { showVoice = true } label: {
                        rowLabel("朗读音色", symbol: "speaker.wave.2")
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("settings.row.voice")
                }
                section("关于") {
                    row("检查更新", symbol: "info.circle", value: version, page: .updates)
                    separator
                    row("服务协议", symbol: "doc.text", page: .agreement)
                }
                card { row("帮助与反馈", symbol: "questionmark.circle", page: .help) }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 24)
            .overlay(alignment: .topLeading) {
                if AmorePink.isActive {
                    AmoreSticker(name: "amore_cat_left", width: 52)
                        .offset(x: -10, y: 330)
                } else if AmoreYujie.isActive {
                    AmoreSticker(name: "yujie_cat", width: 44)
                        .offset(x: -6, y: 330)
                }
            }
        }
        .background {
                if AmorePink.isActive { AmorePinkBackground() }
                else if AmoreYujie.isActive { AmoreYujieBackground() }
                else if ThemeManager.shared.config.background?.perPage?["settings"] != nil {
                    ThemeCanvas(page: "settings").ignoresSafeArea()
                } else { ChatTheme.settingsBackground.ignoresSafeArea() }
            }
        .toolbar(.hidden, for: .navigationBar)
        .sheet(item: $page) { page in
            if page == .themes {
                ThemeStudioView().amoreThemedSheet()
            } else {
                NavigationStack {
                    destination(page)
                        .amorePinkSecondaryPage()
                        .navigationTitle(title(for: page))
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) {
                                Button("完成") { self.page = nil }
                                    .accessibilityIdentifier("settings.page.done")
                            }
                        }
                }
                .tint(AmoreThemed.isActive ? AmoreThemed.tint : Color.accentColor)
            }
        }
        .sheet(isPresented: $showVoice) { ReferenceVoiceSheet().amoreThemedSheet() }
    }

    private var header: some View {
        HStack {
            Spacer()
            if AmorePink.isActive { AmoreSticker(name: "amore_bow_pink", width: 54) }
            else if AmoreYujie.isActive { AmoreSticker(name: "yujie_crown", width: 48) }
            Text("设置").font(AmoreThemed.isActive ? .system(size: 28, weight: .bold)
                                                  : .headline.weight(.semibold))
                .foregroundStyle(AmoreThemed.isActive ? AmoreThemed.text : ChatTheme.text)
            if AmorePink.isActive { AmoreSticker(name: "amore_bow_blue", width: 38) }
            else if AmoreYujie.isActive { AmoreSticker(name: "yujie_rose", width: 34) }
            Spacer()
            if !embedded {
            Button { dismiss() } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 17, weight: .medium))
                    .frame(width: 42, height: 42)
                    .foregroundStyle(AmoreThemed.isActive ? AmoreThemed.text : ChatTheme.text)
                    .background(AmoreYujie.isActive ? AmoreYujie.fieldBackground
                                : (AmorePink.isActive ? Color.white : ChatTheme.surface), in: Circle())
                    .overlay(Circle().strokeBorder(
                        AmoreThemed.isActive ? AmoreThemed.dash : ChatTheme.line,
                        style: StrokeStyle(lineWidth: AmoreThemed.isActive ? 1.5 : 0.7,
                                           dash: AmoreThemed.isActive ? [7, 5] : [])))
            }
            .accessibilityLabel("关闭设置")
            .accessibilityIdentifier("settings.close")
            } else {
                Color.clear.frame(width: 42, height: 42)
            }
        }
        .overlay(alignment: .leading) { Color.clear.frame(width: 42, height: 42) }
        .overlay(alignment: .bottomTrailing) {
            if AmorePink.isActive {
                AmoreSticker(name: "amore_girl_settings", width: 130)
                    .offset(x: 6, y: 34)
            } else if AmoreYujie.isActive {
                // 设置横幅：御姐主图 + 珍珠小贴纸。
                ZStack(alignment: .bottomLeading) {
                    AmoreSticker(name: "yujie_woman", width: 104)
                    AmoreSticker(name: "yujie_pearl", width: 34).offset(x: -16, y: 6)
                }
                .offset(x: 6, y: 34)
            }
        }
        .padding(.top, 10)
    }

    @ViewBuilder private var separator: some View {
        if AmoreThemed.isActive {
            AmorePinkDashedLine().padding(.leading, 76).padding(.trailing, 16)
        } else {
            ChatTheme.line.frame(height: 0.5).padding(.leading, 54).padding(.trailing, 16)
        }
    }

    @ViewBuilder
    private func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        if AmoreThemed.isActive {
            VStack(spacing: 0, content: content).amoreThemedCard()
        } else {
            VStack(spacing: 0, content: content)
                .background(ChatTheme.surface, in: RoundedRectangle(cornerRadius: 24))
        }
    }

    private func section<Content: View>(_ heading: LocalizedStringKey,
                                        @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                if AmoreThemed.isActive {
                    Image(systemName: "heart").font(.system(size: 13))
                        .foregroundStyle(AmoreThemed.primary).accessibilityHidden(true)
                }
                Text(heading)
                    .font(AmoreThemed.isActive ? .system(size: 16, weight: .semibold) : .footnote)
                    .foregroundStyle(AmoreThemed.isActive ? AmoreThemed.muted : ChatTheme.muted)
            }
            .padding(.leading, 16)
            card(content)
        }
    }

    private func row(_ title: LocalizedStringKey, symbol: String, value: String? = nil,
                     page target: SettingsPage) -> some View {
        Button { page = target } label: { rowLabel(title, symbol: symbol, value: value) }
            .buttonStyle(.plain)
            .accessibilityIdentifier("settings.row.\(target.rawValue)")
    }

    private func rowLabel(_ title: LocalizedStringKey, symbol: String,
                          value: String? = nil, disclosure: String = "chevron.right") -> some View {
        HStack(spacing: 16) {
            if AmoreYujie.isActive {
                AmoreYujieIconCircle(symbol: symbol, index: Self.iconIndex(symbol))
            } else if AmorePink.isActive {
                AmorePinkIconCircle(symbol: symbol, index: Self.iconIndex(symbol))
            } else {
                Image(systemName: symbol).font(.system(size: 20)).frame(width: 22)
            }
            Text(title).font(AmoreThemed.isActive ? .system(size: 17) : .body)
            Spacer(minLength: 4)
            if let value {
                Text(value)
                    .foregroundStyle(AmoreThemed.isActive ? AmoreThemed.muted : ChatTheme.muted)
                    .lineLimit(1)
            }
            Image(systemName: disclosure).font(.subheadline.weight(.semibold))
                .foregroundStyle(AmoreThemed.isActive ? AmoreThemed.primary : ChatTheme.muted)
                .accessibilityHidden(true)
        }
        .foregroundStyle(AmoreThemed.isActive ? AmoreThemed.text : ChatTheme.text)
        .padding(.horizontal, 16)
        .frame(minHeight: AmoreThemed.isActive ? 72 : 54)
        .contentShape(Rectangle())
    }

    private var appearanceRow: some View {
        Menu {
            ForEach([AppearanceMode.system, .dark, .light]) { mode in
                Button {
                    appearance = mode.rawValue
                } label: {
                    if appearanceMode == mode { Label(mode.displayName, systemImage: "checkmark") }
                    else { Text(mode.displayName) }
                }
                .accessibilityIdentifier("settings.appearance.\(mode.rawValue)")
            }
        } label: {
            rowLabel("外观", symbol: "moon.stars", value: appearanceMode.displayName, disclosure: "chevron.up.chevron.down")
        }
        .buttonStyle(.plain)
        .accessibilityLabel("外观")
        .accessibilityValue(appearanceMode.displayName)
        .accessibilityIdentifier("settings.row.appearance")
    }

    private static func iconIndex(_ symbol: String) -> Int {
        ["person.crop.circle": 0, "bolt.circle": 1, "externaldrive": 2,
         "plus.circle": 0, "doc.text.magnifyingglass": 1,
         "globe": 2, "moon.stars": 1, "textformat": 0, "paintpalette": 0,
         "wand.and.stars": 2, "arrow.clockwise": 1, "speaker.wave.2": 0,
         "info.circle": 2, "doc.text": 1, "questionmark.circle": 0][symbol] ?? 0
    }

    private var version: String { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1.0" }
    private var languageName: String {
        switch language { case "zh-Hans": return "简体中文"; case "zh-Hant": return "繁體中文"
        case "en": return "English"; default: return "系统" }
    }
    private func title(for page: SettingsPage) -> String {
        switch page { case .account: "账户管理"; case .models: "添加模型 / 服务商"; case .data: "数据管理"; case .language: "语言"
        case .font: "字体大小"; case .themes: "主题中心"; case .personalization: "个性化"
        case .summary: "会话压缩 / 摘要"
        case .backgroundRefresh: "后台 App 刷新"
        case .updates: "检查更新"; case .agreement: "服务协议"
        case .help: "帮助与反馈" }
    }

    @ViewBuilder private func destination(_ page: SettingsPage) -> some View {
        switch page {
        case .account: accountPage
        case .models: ModelSettingsView(controller: controller)
        case .summary: OperitSummarySettingsView(controller: controller)
        case .data: DataManagementPage(controller: controller)
        case .language:
            List {
                Picker("语言", selection: $language) {
                    Text("跟随系统").tag("system")
                    Text("简体中文").tag("zh-Hans")
                    Text("繁體中文").tag("zh-Hant")
                    Text("English").tag("en")
                }.pickerStyle(.inline)
                .amorePinkSecondaryRow()
                Text("切换后立即应用；翻译尚在完善中。").font(.footnote)
                    .foregroundStyle(AmoreThemed.isActive ? AmoreThemed.muted : ChatTheme.muted)
                    .amorePinkSecondaryRow()
            }
            .amorePinkSecondaryList()
        case .themes:
            ThemeStudioView()
        case .font:
            Form {
                Slider(value: $fontScale, in: 0.85...1.5, step: 0.05)
                    .amorePinkSecondaryRow()
                Text("字号偏好：\(Int(fontScale * 100))%（按系统动态字体档位显示）")
                    .foregroundStyle(AmoreThemed.isActive ? AmoreThemed.text : ChatTheme.text)
                    .amorePinkSecondaryRow()
                Button("恢复系统大小") { fontScale = 1.0 }
                    .foregroundStyle(AmoreThemed.isActive ? AmoreThemed.accentText : ChatTheme.accent)
                    .amorePinkSecondaryRow()
            }
            .amorePinkSecondaryList()
        case .personalization:
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Toggle("思考内容自动折叠", isOn: $autoFoldReasoning)
                        .tint(AmoreYujie.isActive ? AmoreYujie.gold : (AmorePink.isActive ? AmorePink.primary : .green))
                        .foregroundStyle(AmoreThemed.isActive ? AmoreThemed.text : ChatTheme.text)
                        .padding(.horizontal, 16)
                        .frame(minHeight: 53)
                        .background(AmoreThemed.isActive ? AmoreThemed.card : ChatTheme.surface, in: Capsule())
                        .overlay {
                            if AmoreThemed.isActive {
                                Capsule().strokeBorder(AmoreThemed.dash,
                                    style: StrokeStyle(lineWidth: 1.2, dash: [7, 5]))
                            }
                        }
                        .accessibilityIdentifier("settings.reasoning.autoFold")
                    Text("开启后，思考结束会自动折叠思考内容。")
                        .font(.footnote)
                        .foregroundStyle(AmoreThemed.isActive ? AmoreThemed.muted : ChatTheme.muted)
                        .padding(.horizontal, 16)
                }
                .padding(16)
            }
            .background {
                if AmorePink.isActive { AmorePinkBackground() }
                else if AmoreYujie.isActive { AmoreYujieBackground() }
                else if ThemeManager.shared.config.background?.perPage?["settings"] != nil {
                    ThemeCanvas(page: "settings").ignoresSafeArea()
                } else { ChatTheme.settingsBackground.ignoresSafeArea() }
            }
        case .backgroundRefresh: BackgroundRefreshSettingsView()
        case .updates: UpdateCheckPage(version: version)
        case .agreement: ServiceDisclosuresView()
        case .help: HelpFeedbackView()
        }
    }

    private var accountPage: some View {
        BackendAccountView(controller: controller)
    }
}


/// 粉色虚线分隔线。
private struct AmorePinkDashedLine: View {
    var body: some View {
        Canvas { context, size in
            var path = Path()
            path.move(to: CGPoint(x: 0, y: size.height / 2))
            path.addLine(to: CGPoint(x: size.width, y: size.height / 2))
            context.stroke(path, with: .color(AmoreThemed.dash),
                           style: StrokeStyle(lineWidth: 1, dash: [7, 5]))
        }
        .frame(height: 1)
        .accessibilityHidden(true)
    }
}

/// 二级页主题适配：蜜桃浅色粉 tint / 御姐深色金 tint（开关/滑杆随 tint），
/// 切走主题恢复原样；避免系统外观下黑底白字、开关绿/滑杆蓝/链接蓝。
extension View {
    @ViewBuilder
    func amorePinkSecondaryPage() -> some View {
        if AmoreYujie.isActive {
            amoreThemedSheet()
                .foregroundStyle(AmoreYujie.text)
                .tint(AmoreYujie.tint)
                .preferredColorScheme(.dark)
                .toolbarBackground(AmoreYujie.card.opacity(0.96), for: .navigationBar)
        } else if AmorePink.isActive {
            amoreThemedSheet()
                .foregroundStyle(AmorePink.text)
                .tint(AmorePink.tint)
                .preferredColorScheme(.light)
                .toolbarBackground(AmorePink.card.opacity(0.96), for: .navigationBar)
        } else { self }
    }

    @ViewBuilder
    func amorePinkSecondaryList() -> some View {
        if AmoreYujie.isActive {
            amoreThemedListStyle()
                .scrollContentBackground(.hidden)
                .background { AmoreYujieBackground() }
                .foregroundStyle(AmoreYujie.text)
                .tint(AmoreYujie.tint)
                .preferredColorScheme(.dark)
                .toolbarBackground(AmoreYujie.card.opacity(0.96), for: .navigationBar)
        } else if AmorePink.isActive {
            amoreThemedListStyle()
                .scrollContentBackground(.hidden)
                .background { AmorePinkBackground() }
                .foregroundStyle(AmorePink.text)
                .tint(AmorePink.tint)
                .preferredColorScheme(.light)
                .toolbarBackground(AmorePink.card.opacity(0.96), for: .navigationBar)
        } else { self }
    }

    /// 行卡：主题卡底 + 虚线边（粉/金）；隐藏系统分隔线避免双线。
    @ViewBuilder
    func amorePinkSecondaryRow() -> some View {
        if AmoreThemed.isActive {
            listRowBackground(
                ZStack {
                    AmoreThemed.card
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(AmoreThemed.dash,
                                      style: StrokeStyle(lineWidth: 1.2, dash: [7, 5]))
                        .padding(2)
                }
            )
            .listRowSeparator(.hidden)
        } else { self }
    }
}
