import SwiftUI
import PhotosUI
import UIKit
import ImageIO

@MainActor
struct ThemeStudioView: View {
    var body: some View { OperitThemeEditor() }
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
            .navigationTitle("主题中心")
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
