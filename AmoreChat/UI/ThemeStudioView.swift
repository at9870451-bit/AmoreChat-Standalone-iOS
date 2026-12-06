import SwiftUI

/// Theme centre: official/festival gallery plus a live DIY editor.
/// Every control maps to a protocol v1 field and previews instantly through
/// ThemeManager, so the chat canvas behind this sheet changes in real time.
struct ThemeStudioView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var tab: Tab = .gallery
    @State private var draft = Draft()

    private var manager: ThemeManager { ThemeManager.shared }

    enum Tab: String, CaseIterable, Identifiable {
        case gallery, diy
        var id: String { rawValue }
        var title: String { self == .gallery ? "主题广场" : "DIY 编辑" }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("", selection: $tab) {
                    ForEach(Tab.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)

                ScrollView {
                    if tab == .gallery { gallery } else { editor }
                }
            }
            .background(ChatTheme.canvas.ignoresSafeArea())
            .navigationTitle("主题中心")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("恢复默认") { Task { await manager.resetToDefault(); draft = Draft() } }
                        .accessibilityIdentifier("theme.reset")
                }
            }
            .task {
                await manager.refreshGallery()
                await manager.refreshFavorites()
                draft = Draft(manager.config)
            }
        }
    }

    // MARK: - Gallery

    private var gallery: some View {
        VStack(alignment: .leading, spacing: 18) {
            if manager.gallery.isEmpty {
                Text("暂时没有在线主题。可在后台主题中心新建并发布。")
                    .font(.footnote).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            ForEach(groups, id: \.0) { category, items in
                VStack(alignment: .leading, spacing: 10) {
                    Text(categoryName(category)).font(.headline)
                    ForEach(items) { theme in card(theme) }
                }
            }
        }
        .padding(16)
    }

    private var groups: [(String, [ThemeSummary])] {
        Dictionary(grouping: manager.gallery, by: \.category)
            .sorted { $0.key < $1.key }
            .map { ($0.key, $0.value) }
    }

    private func categoryName(_ code: String) -> String {
        switch code {
        case "official": "官方主题"
        case "christmas": "圣诞节"
        case "spring": "春节"
        case "valentine": "情人节"
        case "summer": "夏日"
        case "festival": "节日限定"
        case "diy": "用户 DIY"
        default: code
        }
    }

    private func card(_ theme: ThemeSummary) -> some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(ChatTheme.surface)
                if let raw = theme.previewUrl, let url = URL(string: raw) {
                    AsyncImage(url: url) { image in
                        image.resizable().scaledToFill()
                    } placeholder: { ProgressView() }
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                } else {
                    Image(systemName: "paintpalette").foregroundStyle(ChatTheme.accent)
                }
            }
            .frame(width: 64, height: 64)
            .clipped()

            VStack(alignment: .leading, spacing: 3) {
                Text(theme.name).font(.subheadline.weight(.semibold))
                Text("v\(theme.version) · \(categoryName(theme.category))")
                    .font(.caption).foregroundStyle(.secondary)
                if manager.appliedThemeId == theme.id {
                    Text("使用中").font(.caption2).foregroundStyle(ChatTheme.accent)
                }
            }
            Spacer()
            Button("使用") {
                Task { await manager.apply(themeId: theme.id, name: theme.name); draft = Draft(manager.config) }
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .accessibilityIdentifier("theme.apply.\(theme.code)")

            Button {
                Task { await manager.toggleFavorite(theme) }
            } label: {
                Image(systemName: manager.favorites.contains(where: { $0.id == theme.id }) ? "heart.fill" : "heart")
            }
            .buttonStyle(.plain)
            .foregroundStyle(ChatTheme.accent)
        }
        .padding(12)
        .background(ChatTheme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    // MARK: - DIY editor

    private var editor: some View {
        VStack(alignment: .leading, spacing: 18) {
            previewBubble

            group("全局背景") {
                colorRow("背景色", \.canvas)
            }
            group("我的气泡") {
                colorRow("背景", \.userColor)
                colorRow("文字", \.userTextColor)
                sliderRow("圆角", value: $draft.userRadius, range: 0...32, suffix: "pt")
            }
            group("AI 气泡") {
                colorRow("背景", \.assistantColor)
                colorRow("文字", \.assistantTextColor)
                sliderRow("圆角", value: $draft.assistantRadius, range: 0...32, suffix: "pt")
            }
            group("输入框") {
                colorRow("背景", \.inputColor)
                colorRow("文字", \.inputTextColor)
                colorRow("占位文字", \.inputPlaceholder)
                colorRow("光标 / 强调", \.inputCaret)
                colorRow("边框", \.inputBorder)
                sliderRow("圆角", value: $draft.inputRadius, range: 0...36, suffix: "pt")
                sliderRow("边框粗细", value: $draft.inputBorderWidth, range: 0...4, suffix: "pt")
                sliderRow("透明度", value: $draft.inputAlpha, range: 0.2...1, suffix: "")
                sliderRow("模糊程度", value: $draft.inputBlur, range: 0...40, suffix: "pt")
                sliderRow("文字大小", value: $draft.inputFontSize, range: 12...22, suffix: "pt")
            }
            group("强调色") {
                colorRow("按钮 / 强调", \.accent)
            }

            Button {
                Task { await manager.applyCustom(draft.config); draft = Draft(manager.config) }
            } label: {
                Label("应用并保存到云端", systemImage: "checkmark.circle.fill")
                    .frame(maxWidth: .infinity, minHeight: 46)
            }
            .buttonStyle(.borderedProminent)
            .accessibilityIdentifier("theme.saveDraft")
        }
        .padding(16)
    }

    private var previewBubble: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("实时预览").font(.caption).foregroundStyle(.secondary)
            HStack { Spacer()
                Text("你好，今天想聊什么？")
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .background(draft.userColor, in: RoundedRectangle(cornerRadius: draft.userRadius, style: .continuous))
                    .foregroundStyle(draft.userTextColor)
            }
            HStack {
                Text("我可以帮你整理思路、写代码，或者只是陪你聊聊。")
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .background(draft.assistantColor, in: RoundedRectangle(cornerRadius: draft.assistantRadius, style: .continuous))
                    .foregroundStyle(draft.assistantTextColor)
                Spacer()
            }
            RoundedRectangle(cornerRadius: draft.inputRadius, style: .continuous)
                .fill(draft.inputColor)
                .frame(height: 40)
                .overlay(alignment: .leading) {
                    Text("输入消息…").font(.footnote)
                        .foregroundStyle(draft.inputTextColor.opacity(0.6))
                        .padding(.horizontal, 12)
                }
        }
        .padding(12)
        .background(draft.canvas, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func group<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.subheadline.weight(.semibold))
            content()
        }
        .padding(12)
        .background(ChatTheme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func colorRow(_ title: String, _ keyPath: WritableKeyPath<Draft, Color>) -> some View {
        HStack {
            Text(title).font(.footnote)
            Spacer()
            ColorPicker("", selection: Binding(
                get: { draft[keyPath: keyPath] },
                set: { draft[keyPath: keyPath] = $0; draft.push() }
            ), supportsOpacity: true)
            .labelsHidden()
        }
    }

    private func sliderRow(_ title: String, value: Binding<Double>, range: ClosedRange<Double>, suffix: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title).font(.footnote)
                Spacer()
                Text("\(Int(value.wrappedValue))\(suffix)").font(.caption).foregroundStyle(.secondary)
            }
            Slider(value: Binding(get: { value.wrappedValue },
                                  set: { value.wrappedValue = $0; draft.push() }), in: range)
        }
    }
}

/// Plain-value draft so the editor can preview without touching global state
/// until the user presses save.
struct Draft {
    var canvas = Color.white
    var userColor = Color(red: 0.15, green: 0.39, blue: 0.92)
    var userTextColor = Color.white
    var assistantColor = Color(white: 0.95)
    var assistantTextColor = Color.black
    var inputColor = Color.white
    var inputTextColor = Color.black
    var inputPlaceholder = Color(white: 0.45)
    var inputCaret = Color(red: 0.23, green: 0.39, blue: 0.84)
    var inputBorder = Color(white: 0.8)
    var inputBorderWidth: Double = 0.7
    var inputAlpha: Double = 1
    var inputBlur: Double = 0
    var inputFontSize: Double = 16.5
    var accent = Color.blue
    var userRadius: Double = 18
    var assistantRadius: Double = 18
    var inputRadius: Double = 20

    init() {}
    init(_ config: ThemeConfig) {
        canvas = ThemeColor.parse(config.background?.color, fallback: canvas)
        userColor = ThemeColor.parse(config.userBubble?.bg, fallback: userColor)
        userTextColor = ThemeColor.parse(config.userBubble?.fg, fallback: userTextColor)
        assistantColor = ThemeColor.parse(config.assistantBubble?.bg, fallback: assistantColor)
        assistantTextColor = ThemeColor.parse(config.assistantBubble?.fg, fallback: assistantTextColor)
        inputColor = ThemeColor.parse(config.inputBar?.bg, fallback: inputColor)
        inputTextColor = ThemeColor.parse(config.inputBar?.fg, fallback: inputTextColor)
        accent = ThemeColor.parse(config.buttons?.primaryBg, fallback: accent)
        userRadius = config.userBubble?.radius ?? userRadius
        assistantRadius = config.assistantBubble?.radius ?? assistantRadius
        inputRadius = config.inputBar?.radius ?? inputRadius
        inputPlaceholder = ThemeColor.parse(config.inputBar?.placeholder, fallback: inputPlaceholder)
        inputCaret = ThemeColor.parse(config.inputBar?.caret, fallback: inputCaret)
        inputBorder = ThemeColor.parse(config.inputBar?.borderColor, fallback: inputBorder)
        inputBorderWidth = config.inputBar?.borderWidth ?? inputBorderWidth
        inputAlpha = config.inputBar?.alpha ?? inputAlpha
        inputBlur = config.inputBar?.blur ?? inputBlur
        inputFontSize = config.inputBar?.fontSize ?? inputFontSize
    }

    /// Pushes the draft into ThemeManager so the whole app previews instantly.
    func push() {
        Task { @MainActor in ThemeManager.shared.previewLocal(config) }
    }

    var config: ThemeConfig {
        var cfg = ThemeConfig.default
        cfg.themeName = "我的 DIY 主题"
        cfg.background = .init(type: "color", color: canvas.hexString)
        cfg.userBubble = .init(bg: userColor.hexString, fg: userTextColor.hexString, radius: userRadius, alpha: 1)
        cfg.assistantBubble = .init(bg: assistantColor.hexString, fg: assistantTextColor.hexString, radius: assistantRadius, alpha: 1)
        cfg.inputBar = .init(bg: inputColor.hexString, fg: inputTextColor.hexString,
                             placeholder: inputPlaceholder.hexString,
                             borderColor: inputBorder.hexString, radius: inputRadius,
                             alpha: inputAlpha, blur: inputBlur,
                             borderWidth: inputBorderWidth, fontSize: inputFontSize,
                             caret: inputCaret.hexString)
        cfg.buttons = .init(primaryBg: accent.hexString, primaryFg: "#FFFFFF", radius: 14, iconSize: 20)
        return cfg
    }
}

extension Color {
    /// #RRGGBB for protocol round-trips.
    var hexString: String {
        let ui = UIColor(self)
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        guard ui.getRed(&r, green: &g, blue: &b, alpha: &a) else { return "#000000" }
        return String(format: "#%02X%02X%02X", Int(r * 255), Int(g * 255), Int(b * 255))
    }
}