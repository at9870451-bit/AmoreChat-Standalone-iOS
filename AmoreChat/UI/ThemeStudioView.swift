import SwiftUI
import PhotosUI
import UIKit
import ImageIO

/// 主题中心分两区：「主题」内置主题网格；「自定义主题」用户自己建的
/// （编辑器/JSON 导入/草稿/收藏与云主题入口都在这一区，新建按钮也在这区）。
/// 选中态跨区唯一：当前主题只有一个 applied，选自定义时内置区无选中，
/// 选内置时自定义区无选中（见 isCustomApplied / selectedBuiltinID）。
@MainActor
struct ThemeStudioView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(ChatController.self) private var controller
    @State private var editor = false
    @State private var legacyGallery = false
    @State private var aiThemeSheet = false
    @State private var aiThemes = AIThemeStore.shared
    @State private var notice: String?
    private var manager: ThemeManager { ThemeManager.shared }

    /// 内置主题（amore-* 预设，含默认蜜桃云朵排第一，新主题依次排后）。
    private var builtIn: [ThemeSummary] {
        manager.gallery.filter { $0.code.hasPrefix("amore-") }
            .sorted { ($0.id < 0 ? -$0.id : 1000 + $0.id) < ($1.id < 0 ? -$1.id : 1000 + $1.id) }
    }
    /// 自定义区收藏：非内置的收藏（云主题等）；内置收藏仍在「主题」区呈现。
    private var customFavorites: [ThemeSummary] {
        manager.favorites.filter { !$0.code.hasPrefix("amore-") }
    }
    /// 当前是否自定义主题（编辑器保存应用后 category == "diy"）。
    private var isCustomApplied: Bool { manager.activeCategory == "diy" }
    /// 内置区选中 id：自定义生效时为 nil，保证跨区只有一个选中。
    private var selectedBuiltinID: Int64? { isCustomApplied ? nil : manager.appliedThemeId }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    Label(manager.appliedThemeName ?? "默认主题", systemImage: "paintpalette")
                        .font(.headline)
                        .foregroundStyle(AmoreThemed.isActive ? AmoreThemed.text : ChatTheme.text)
                    if manager.syncing { ProgressView().controlSize(.small) }
                    if let error = manager.lastError {
                        Text(error).font(.footnote).foregroundStyle(.secondary)
                    }
                    builtInSection
                    customSection
                }.padding(16)
            }
            .background {
                if AmoreThemed.isActive { AmoreThemedBackground() }
                else { ThemeCanvas(page: "settings").ignoresSafeArea() }
            }
            .navigationTitle("主题中心")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }.accessibilityIdentifier("theme.center.close")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("恢复默认") { Task { await manager.resetToDefault() } }
                        .disabled(manager.syncing).accessibilityIdentifier("theme.reset")
                }
            }
            .sheet(isPresented: $editor) { OperitThemeEditor().amoreThemedSheet() }
            .sheet(isPresented: $legacyGallery) { LegacyThemeStudioView().amoreThemedSheet() }
            .sheet(isPresented: $aiThemeSheet) {
                AIThemeSheet(controller: controller) { name in
                    notice = "AI 主题「\(name)」已存入自定义区并应用。"
                }
                .amoreThemedSheet()
            }
            .alert("主题中心", isPresented: Binding(
                get: { notice != nil }, set: { if !$0 { notice = nil } })) {
                Button("好") { notice = nil }
            } message: {
                Text(notice ?? "")
            }
            .task {
                await manager.start()
                await manager.refreshFavorites()
            }
        }
    }

    private func sectionTitle(_ title: String, subtitle: String, trailing: String? = nil) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title).font(.title3.bold())
                .foregroundStyle(AmoreThemed.isActive ? AmoreThemed.text : ChatTheme.text)
            Text(subtitle).font(.caption)
                .foregroundStyle(AmoreThemed.isActive ? AmoreThemed.muted : ChatTheme.muted)
            Spacer()
            if let trailing {
                Text(trailing).font(.caption)
                    .foregroundStyle(AmoreThemed.isActive ? AmoreThemed.muted : ChatTheme.muted)
            }
        }
    }

    // MARK: - 「主题」区：内置网格

    private var builtInSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionTitle("主题", subtitle: "内置主题", trailing: "\(builtIn.count) 个")
                .accessibilityIdentifier("theme.section.builtin")
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 12),
                                GridItem(.flexible(), spacing: 12)], spacing: 12) {
                ForEach(builtIn) { item in builtInCard(item) }
            }
        }
    }

    private func builtInCard(_ item: ThemeSummary) -> some View {
        let palette = AmoreThemePalettes.palette(for: item.code)
        let selected = selectedBuiltinID == item.id
        return Button {
            Task { await manager.apply(themeId: item.id, name: item.name) }
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                ZStack {
                    if let palette {
                        LinearGradient(colors: palette.gradient,
                                       startPoint: .topLeading, endPoint: .bottomTrailing)
                    } else { ChatTheme.raised }
                    if palette?.category == "amore-deepseek" {
                        WhaleMark(size: 84)
                    } else if let hero = palette?.heroImage {
                        Image(hero).resizable().scaledToFit().frame(height: 96)
                    } else {
                        Image(systemName: "paintpalette").font(.title2)
                            .foregroundStyle(ChatTheme.accent)
                    }
                }
                .frame(height: 110)
                .clipShape(RoundedRectangle(cornerRadius: 14))
                HStack(spacing: 6) {
                    Text(item.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                    if item.code == ThemeManager.defaultThemeCode {
                        Text("默认").font(.caption2)
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(ChatTheme.raised, in: Capsule())
                    }
                    Spacer()
                    if selected {
                        Label("使用中", systemImage: "checkmark.circle.fill")
                            .font(.caption.weight(.semibold))
                    }
                }
                .foregroundStyle(palette?.text ?? ChatTheme.text)
            }
            .padding(10)
            .amoreGlass(radius: 20, tint: palette?.primary ?? ChatTheme.accent,
                        thin: true, shadowRadius: 5)
            .overlay {
                if selected {
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .strokeBorder(palette?.dash ?? ChatTheme.accent, lineWidth: 2.5)
                        .allowsHitTesting(false)
                }
            }
        }
        .buttonStyle(.plain)
        .disabled(manager.syncing || selected)
        .accessibilityIdentifier("theme.apply.\(item.code)")
        .accessibilityValue(selected ? "使用中" : "")
    }

    // MARK: - 「自定义主题」区：新建 / 编辑导入 / 草稿 / 收藏 / 云主题

    private var customSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionTitle("自定义主题", subtitle: "自己建的主题")
                .accessibilityIdentifier("theme.section.custom")
            Button {
                editor = true
            } label: {
                Label("新建自定义主题", systemImage: "plus.circle.fill")
                    .font(.headline).frame(maxWidth: .infinity).padding(.vertical, 6)
            }
            .buttonStyle(.borderedProminent)
            .accessibilityIdentifier("theme.custom.new")
            Button {
                aiThemeSheet = true
            } label: {
                Label("让AI改主题", systemImage: "wand.and.stars")
                    .font(.headline).frame(maxWidth: .infinity).padding(.vertical, 6)
            }
            .buttonStyle(.bordered)
            .accessibilityIdentifier("theme.custom.ai")
            ForEach(aiThemes.themes) { saved in
                aiThemeRow(saved)
            }
            HStack(spacing: 12) {
                Button {
                    editor = true
                } label: {
                    Label("编辑 / 导入", systemImage: "slider.horizontal.3")
                        .frame(maxWidth: .infinity).padding(.vertical, 4)
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("theme.custom.edit")
                Button {
                    legacyGallery = true
                } label: {
                    Label("云主题与收藏", systemImage: "cloud")
                        .frame(maxWidth: .infinity).padding(.vertical, 4)
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("theme.custom.gallery")
            }
            if isCustomApplied {
                customRow(name: manager.appliedThemeName ?? "自定义主题",
                          detail: "使用中", selected: true) { editor = true }
                    .accessibilityIdentifier("theme.custom.current")
            }
            if manager.draftDocument != nil {
                customRow(name: "本机草稿", detail: "继续编辑", selected: false) { editor = true }
                    .accessibilityIdentifier("theme.custom.draft")
            }
            if !customFavorites.isEmpty {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 12),
                                    GridItem(.flexible(), spacing: 12)], spacing: 12) {
                    ForEach(customFavorites) { item in favoriteCard(item) }
                }
            }
            if !isCustomApplied && manager.draftDocument == nil && customFavorites.isEmpty
                && aiThemes.themes.isEmpty {
                Text("还没有自定义主题，点「新建自定义主题」创建、点「让AI改主题」生成，或从「云主题与收藏」里挑。")
                    .font(.footnote)
                    .foregroundStyle(AmoreThemed.isActive ? AmoreThemed.muted : ChatTheme.muted)
            }
        }
    }

    /// AI 生成的自定义主题行：色卡预览，点选应用，长按删除。
    private func aiThemeRow(_ saved: SavedAITheme) -> some View {
        let selected = isCustomApplied && manager.appliedThemeName == saved.name
        let swatches = (saved.spec.background ?? [])
            + [saved.spec.primary, saved.spec.accent].compactMap { $0 }
        return Button {
            Task {
                let applied = await manager.applyDocument(
                    AICustomize.themeDocument(from: saved.spec))
                if !applied { notice = "主题「\(saved.name)」应用失败，请重试。" }
            }
        } label: {
            HStack(spacing: 10) {
                HStack(spacing: -6) {
                    ForEach(Array(swatches.prefix(4).enumerated()), id: \.offset) { _, hex in
                        Circle()
                            .fill(ThemeColor.parse(hex, fallback: ChatTheme.accent))
                            .frame(width: 22, height: 22)
                            .overlay { Circle().strokeBorder(.white.opacity(0.7), lineWidth: 1) }
                    }
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(saved.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                    Text(selected ? "使用中 · AI 生成" : "AI 生成 · 点选应用")
                        .font(.caption)
                        .foregroundStyle(AmoreThemed.isActive ? AmoreThemed.muted : ChatTheme.muted)
                }
                Spacer()
                if selected {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(AmoreThemed.isActive ? AmoreThemed.primary : ChatTheme.accent)
                        .accessibilityHidden(true)
                }
            }
            .foregroundStyle(AmoreThemed.isActive ? AmoreThemed.text : ChatTheme.text)
            .padding(12)
            .amoreGlass(radius: 16,
                        tint: ThemeColor.parse(saved.spec.primary, fallback: ChatTheme.accent),
                        thin: true, shadowRadius: 4)
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button(role: .destructive) { aiThemes.remove(saved.id) } label: {
                Label("删除这个 AI 主题", systemImage: "trash")
            }
        }
        .accessibilityIdentifier("theme.custom.aiTheme")
        .accessibilityValue(selected ? "使用中" : "")
    }

    private func customRow(name: String, detail: String, selected: Bool,
                           action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: selected ? "checkmark.circle.fill" : "paintbrush")
                VStack(alignment: .leading, spacing: 2) {
                    Text(name).font(.subheadline.weight(.semibold)).lineLimit(1)
                    Text(detail).font(.caption)
                        .foregroundStyle(AmoreThemed.isActive ? AmoreThemed.muted : ChatTheme.muted)
                }
                Spacer()
                Image(systemName: "chevron.right").font(.caption)
            }
            .foregroundStyle(AmoreThemed.isActive ? AmoreThemed.text : ChatTheme.text)
            .padding(12)
            .amoreGlass(radius: 16,
                        tint: AmoreThemed.isActive ? AmoreThemed.primary : ChatTheme.accent,
                        thin: true, shadowRadius: 4)
            .overlay {
                if selected {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(AmoreThemed.isActive ? AmoreThemed.dash : ChatTheme.accent,
                                      lineWidth: 2.5)
                        .allowsHitTesting(false)
                }
            }
        }
        .buttonStyle(.plain)
    }

    private func favoriteCard(_ item: ThemeSummary) -> some View {
        let selected = !isCustomApplied && manager.appliedThemeId == item.id
        return Button {
            Task { await manager.apply(themeId: item.id, name: item.name) }
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                RoundedRectangle(cornerRadius: 14).fill(ChatTheme.raised).frame(height: 110)
                    .overlay {
                        if let image = item.previewUrl {
                            ThemeImageLayer(raw: image, bundledName: nil, fit: false, alpha: 1, blur: 0)
                                .clipShape(RoundedRectangle(cornerRadius: 14))
                        } else {
                            Image(systemName: "paintpalette").font(.title2)
                                .foregroundStyle(ChatTheme.accent)
                        }
                    }
                HStack(spacing: 6) {
                    Text(item.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                    Spacer()
                    if selected {
                        Label("使用中", systemImage: "checkmark.circle.fill")
                            .font(.caption.weight(.semibold))
                    }
                }
                .foregroundStyle(AmoreThemed.isActive ? AmoreThemed.text : ChatTheme.text)
            }
            .padding(10)
            .amoreGlass(radius: 20,
                        tint: AmoreThemed.isActive ? AmoreThemed.primary : ChatTheme.accent,
                        thin: true, shadowRadius: 5)
            .overlay {
                if selected {
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .strokeBorder(AmoreThemed.isActive ? AmoreThemed.dash : ChatTheme.accent,
                                      lineWidth: 2.5)
                        .allowsHitTesting(false)
                }
            }
        }
        .buttonStyle(.plain)
        .disabled(manager.syncing || selected)
        .accessibilityIdentifier("theme.apply.\(item.code)")
        .accessibilityValue(selected ? "使用中" : "")
    }
}

@MainActor
struct LegacyThemeStudioView: View {
    enum Tab: String, CaseIterable, Identifiable {
        case gallery = "官方广场", festival = "节日限定", favorites = "我的主题", diy = "DIY"
        var id: String { rawValue }
    }
    @Environment(\.dismiss) private var dismiss
    @Environment(BackendAuthStore.self) private var auth
    @State private var tab: Tab = .gallery
    @State private var document: ThemeJSONValue = .object([:])
    @State private var changed = false
    @State private var message = ""
    private var manager: ThemeManager { ThemeManager.shared }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("主题分类", selection: $tab) {
                    ForEach(Tab.allCases) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented).padding(14)
                if manager.syncing { ProgressView().controlSize(.small).padding(.bottom, 8) }
                if let error = manager.lastError { Text(error).font(.footnote).foregroundStyle(.secondary).padding(.horizontal) }
                if !message.isEmpty { Text(message).font(.footnote).foregroundStyle(.secondary) }
                ScrollView {
                    if tab == .diy {
                        ThemeFieldEditor(document: $document, changed: $changed)
                    } else { gallery }
                }
                if tab == .diy { editorActions }
            }
            .background { ThemeCanvas(page: "settings").ignoresSafeArea() }
            .navigationTitle("云主题与收藏")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("恢复默认") { Task { await manager.resetToDefault() } }
                        .disabled(manager.syncing).accessibilityIdentifier("theme.reset")
                }
            }
            .task(id: auth.user?.id) {
                changed = false
                document = manager.draftDocument ?? manager.currentDocument ?? .object([:])
                await manager.start()
                await manager.refreshFavorites()
                if !changed { document = manager.draftDocument ?? manager.currentDocument ?? .object([:]) }
            }
        }
    }

    private var displayed: [ThemeSummary] {
        switch tab {
        case .festival: manager.gallery.filter { ["christmas", "spring", "festival"].contains($0.category) }
        case .favorites: manager.favorites
        default: manager.gallery
        }
    }

    private var gallery: some View {
        LazyVStack(alignment: .leading, spacing: 14) {
            Label(manager.appliedThemeName ?? "默认主题", systemImage: "paintpalette")
                .font(.headline).foregroundStyle(ChatTheme.text)
            if tab == .favorites {
                Button(manager.draftDocument == nil ? "新建 DIY 主题" : "继续本机草稿") { tab = .diy }
                    .buttonStyle(.bordered)
            }
            if displayed.isEmpty {
                Text(tab == .favorites ? "还没有收藏。" : "暂无可用的主题。").foregroundStyle(ChatTheme.muted)
            }
            ForEach(displayed) { item in card(item) }
        }.padding(16)
    }

    private func card(_ item: ThemeSummary) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            RoundedRectangle(cornerRadius: 12).fill(ChatTheme.raised).frame(height: 124)
                .overlay {
                    if let image = item.previewUrl {
                        ThemeImageLayer(raw: image, bundledName: nil, fit: false, alpha: 1, blur: 0)
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                    } else { Image(systemName: "paintpalette").font(.title2).foregroundStyle(ChatTheme.accent) }
                }
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(item.name).font(.headline)
                    Text("v\(item.version)\(item.id < 0 ? " · 本机预设" : "")").font(.caption).foregroundStyle(ChatTheme.muted)
                }
                Spacer()
                if item.id > 0 || item.id < 0 {
                    Button {
                        Task { await manager.toggleFavorite(item) }
                    } label: { Image(systemName: manager.favorites.contains { $0.id == item.id } ? "heart.fill" : "heart") }
                    .accessibilityLabel("切换本机收藏")
                }
                Button(manager.appliedThemeId == item.id ? "使用中" : "使用") {
                    Task {
                        await manager.apply(themeId: item.id, name: item.name)
                        if !changed && manager.draftDocument == nil { document = manager.currentDocument ?? .object([:]) }
                    }
                }.buttonStyle(.borderedProminent).controlSize(.small)
                    .disabled(manager.syncing || manager.appliedThemeId == item.id)
                    .accessibilityIdentifier("theme.apply.\(item.code)")
            }
        }.padding(12).background(ChatTheme.surface, in: RoundedRectangle(cornerRadius: 16))
    }

    private var editorActions: some View {
        HStack {
            Button("保存草稿") {
                manager.saveDraft(document)
                message = "草稿已保存在本机"
            }.buttonStyle(.bordered)
            Spacer()
            Button("本机应用") {
                Task {
                    if await manager.applyDocument(document) {
                        changed = false; message = "已应用主题"
                    } else { manager.saveDraft(document) }
                }
            }.buttonStyle(.borderedProminent).disabled(manager.syncing)
                .accessibilityIdentifier("theme.saveDraft")
        }.padding(14).background(.regularMaterial)
    }
}

extension Color {
    var hexString: String {
        let ui = UIColor(self)
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        guard ui.getRed(&r, green: &g, blue: &b, alpha: &a) else { return "#000000" }
        return String(format: "#%02X%02X%02X%02X", Int((r * 255).rounded()), Int((g * 255).rounded()),
                      Int((b * 255).rounded()), Int((a * 255).rounded()))
    }
}
