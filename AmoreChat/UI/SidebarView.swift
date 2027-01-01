import SwiftUI
import UIKit

/// Every row is backed by ChatController's persisted sessions, never a mock timeline.
@MainActor struct SidebarView: View {
    @Bindable var controller: ChatController
    var topSafeAreaInset: CGFloat = 0
    var bottomSafeAreaInset: CGFloat = 0
    /// 抽屉内容宽（约 82% 屏宽）；ThemeCanvas 背景铺满整屏，
    /// 聊天卡右移露出的圆角下也不露白。
    var contentWidth: CGFloat? = nil
    let onClose: () -> Void
    let onSettings: () -> Void
    let onSearch: () -> Void
    @AppStorage("standalone.profile.nickname") private var nickname = "访客"
    @Environment(BackendAuthStore.self) private var backend
    @Environment(\.colorScheme) private var colorScheme
    @ScaledMetric(relativeTo: .body) private var itemFontSize: CGFloat = 16
    @ScaledMetric(relativeTo: .caption) private var headerFontSize: CGFloat = 13
    @ScaledMetric(relativeTo: .body) private var searchHeight: CGFloat = 48
    @ScaledMetric(relativeTo: .body) private var rowHeight: CGFloat = 44
    @ScaledMetric(relativeTo: .body) private var profileSize: CGFloat = 32
    @State private var managing = false
    @State private var renameID: UUID?
    @State private var renameText = ""
    @State private var deletionID: UUID?
    @State private var showsAvatarEditor = false
    @State private var timelineClock = Date.now
    @State private var timelineCache = SidebarSnapshot.Cache()
    @Environment(\.scenePhase) private var scenePhase

    private var selectedBackground: Color {
        if let raw = ThemeManager.shared.config.operit?.hex("custom_navigation_drawer_accent_color"), ThemeManager.shared.config.operit?.bool("use_custom_navigation_drawer_accent_color") == true { return ThemeColor.parse(raw, fallback: ChatTheme.accent).opacity(0.18) }
        return colorScheme == .dark
            ? Color(red: 39.0 / 255, green: 46.0 / 255, blue: 63.0 / 255)
            : ChatTheme.accentWash
    }

    private var canDelete: Bool { !controller.isImporting && !controller.isGenerating }

    var body: some View {
        VStack(spacing: 0) {
            searchButton
            timeline
            profileFooter
                .padding(.bottom, max(0, bottomSafeAreaInset))
        }
        .padding(.top, max(0, topSafeAreaInset))
        .frame(width: contentWidth, alignment: .topLeading)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .foregroundStyle(ThemeComposerAppearance.color(ThemeManager.shared.config.operit?.bool("use_custom_navigation_drawer_accent_color") == true ? ThemeManager.shared.config.operit?.hex("custom_navigation_drawer_accent_color") : ThemeManager.shared.config.navigation?.drawer?.fg, ChatTheme.text))
        .background { ThemeCanvas(page: "sidebar").ignoresSafeArea() }
        .sheet(isPresented: $showsAvatarEditor) {
            AvatarSetupView()
        }
        .alert("重命名对话", isPresented: Binding(
            get: { renameID != nil }, set: { if !$0 { renameID = nil } }
        ), presenting: renameID) { id in
            TextField("对话名称", text: $renameText)
            Button("取消", role: .cancel) { renameID = nil }
            Button("保存") {
                controller.rename(id, renameText)
                renameID = nil
            }
            .disabled(controller.isImporting || renameText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        } message: { _ in Text("名称仅保存于本机。") }
        .confirmationDialog("删除这段对话？", isPresented: Binding(
            get: { deletionID != nil }, set: { if !$0 { deletionID = nil } }
        ), titleVisibility: .visible, presenting: deletionID) { id in
            Button("删除对话", role: .destructive) {
                controller.delete(id)
                deletionID = nil
            }
            .disabled(!canDelete)
            Button("取消", role: .cancel) { deletionID = nil }
        } message: { _ in Text("本机记录与对应附件将被移除，无法撤销。") }
    }

    private var searchButton: some View {
        Button(action: onSearch) {
            HStack(spacing: 12) {
                Image(systemName: "magnifyingglass")
                    .accessibilityHidden(true)
                Text("搜索对话内容…")
                    .lineLimit(1)
            }
            .font(.system(size: itemFontSize))
            .foregroundStyle(ChatTheme.muted)
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, minHeight: max(48, searchHeight), alignment: .leading)
            .background(ChatTheme.surface, in: Capsule())
            .overlay { Capsule().strokeBorder(ChatTheme.line.opacity(0.65), lineWidth: 0.55).allowsHitTesting(false) }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("sidebar.search")
        .padding(.leading, 16)
        .padding(.trailing, 26)
        .padding(.top, 12)
    }

    private var timeline: some View {
        // Cache only metadata; rows never capture full histories.
        let snapshot = timelineCache.snapshot(for: controller.sessions, now: .now, calendar: .current)
        let firstGroup = snapshot.sections.first?.id

        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if snapshot.sections.isEmpty {
                    Text("暂无历史对话")
                        .font(.system(size: itemFontSize))
                        .foregroundStyle(ChatTheme.muted)
                        .padding(.leading, 6)
                        .padding(.top, 20)
                }
                ForEach(snapshot.sections) { section in
                    dateHeader(SidebarSnapshot.titles[section.id], showsManage: section.id == firstGroup)
                        .padding(.top, section.id == firstGroup ? 0 : 16)
                    ForEach(section.items) { session in row(session) }
                }
            }
            .padding(.leading, 10)
            .padding(.trailing, 20)
            .padding(.vertical, 12)
        }
        .scrollIndicators(.hidden)
        .scrollDismissesKeyboard(.interactively)
        .task(id: [snapshot.generatedAt, timelineClock]) {
            let delay = snapshot.nextRefresh.timeIntervalSinceNow
            if delay > 0 {
                do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            }
            guard !Task.isCancelled else { return }
            timelineClock = .now
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { timelineClock = .now }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in
            timelineClock = .now
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange)) { _ in
            timelineClock = .now
        }
        .onReceive(NotificationCenter.default.publisher(for: NSLocale.currentLocaleDidChangeNotification)) { _ in
            timelineClock = .now
        }
    }

    private func dateHeader(_ title: String, showsManage: Bool) -> some View {
        HStack(spacing: 0) {
            Text(title)
                .font(.system(size: headerFontSize))
                .foregroundStyle(ChatTheme.muted)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, 6)
                .accessibilityAddTraits(.isHeader)
            if showsManage {
                Button { managing.toggle() } label: {
                    icon(managing ? "checkmark.circle" : "list.bullet.indent")
                }
                .buttonStyle(.plain)
                .accessibilityLabel(managing ? "完成管理" : "管理对话")
                .accessibilityIdentifier("sidebar.manage")
            }
        }
        .frame(minHeight: showsManage ? 44 : 28)
    }

    private var profileFooter: some View {
        let username = backend.displayUsername.trimmingCharacters(in: .whitespacesAndNewlines)
        let localName = nickname.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = username.isEmpty ? (localName.isEmpty ? "访客" : localName) : username

        return HStack(spacing: 10) {
            Button {
                showsAvatarEditor = true
            } label: {
                HStack(spacing: 10) {
                    LocalAvatarView(size: profileSize)
                        .accessibilityHidden(true)
                    Text(name)
                        .font(.system(size: itemFontSize))
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(name)，更换头像")
            .accessibilityIdentifier("sidebar.editAvatar")
            Button(action: onSettings) { icon("ellipsis") }
                .buttonStyle(.plain)
                .accessibilityLabel("打开设置")
                .accessibilityIdentifier("sidebar.settings")
        }
        .padding(.leading, 16)
        .padding(.trailing, 20)
        .frame(minHeight: max(68, profileSize + 24))
    }

    private func icon(_ name: String, minHeight: CGFloat = 44) -> some View {
        Image(systemName: name)
            .font(.system(size: 16))
            .foregroundStyle(ChatTheme.muted)
            .frame(width: 44)
            .frame(minHeight: minHeight)
            .contentShape(Rectangle())
    }

    private func row(_ session: SidebarSnapshot.Item) -> some View {
        SidebarRowView(session: session,
                       selected: controller.currentID == session.id,
                       managing: managing,
                       height: max(44, rowHeight),
                       itemFontSize: itemFontSize,
                       headerFontSize: headerFontSize,
                       selectedBackground: selectedBackground,
                       isImporting: controller.isImporting,
                       canDelete: canDelete,
                       onOpen: { item in
                           controller.open(item.id)
                           if !controller.isImporting, !controller.isGenerating,
                              controller.currentID == item.id { onClose() }
                       },
                       onRename: { item in renameText = item.title; renameID = item.id },
                       onPin: { item in controller.pin(item.id) },
                       onDelete: { item in deletionID = item.id })
            .equatable()
    }

}


/// 抽屉行 equatable：sessions 变化时未变行不重算 body，抽屉滑动/滚动只合成。
private struct SidebarRowView: View, Equatable {
    @Environment(\.colorScheme) private var colorScheme
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.session == rhs.session && lhs.selected == rhs.selected
            && lhs.managing == rhs.managing && lhs.height == rhs.height
            && lhs.itemFontSize == rhs.itemFontSize && lhs.headerFontSize == rhs.headerFontSize
            && lhs.selectedBackground == rhs.selectedBackground
            && lhs.isImporting == rhs.isImporting && lhs.canDelete == rhs.canDelete
    }
    let session: SidebarSnapshot.Item
    let selected: Bool
    let managing: Bool
    let height: CGFloat
    let itemFontSize: CGFloat
    let headerFontSize: CGFloat
    let selectedBackground: Color
    let isImporting: Bool
    let canDelete: Bool
    let onOpen: (SidebarSnapshot.Item) -> Void
    let onRename: (SidebarSnapshot.Item) -> Void
    let onPin: (SidebarSnapshot.Item) -> Void
    let onDelete: (SidebarSnapshot.Item) -> Void

    var body: some View {
        let title = session.title.isEmpty ? "新对话" : session.title
        HStack(spacing: 0) {
            Button { onOpen(session) } label: {
                HStack(spacing: 8) {
                    if session.isPinned {
                        Image(systemName: "pin.fill")
                            .font(.system(size: headerFontSize))
                            .foregroundStyle(ChatTheme.accent)
                            .accessibilityHidden(true)
                    }
                    Text(title)
                        .lineLimit(1)
                }
                .font(.system(size: itemFontSize))
                .foregroundStyle(selected ? (colorScheme == .dark ? Color.white : ChatTheme.accent) : ChatTheme.text)
                .padding(.leading, 6)
                .padding(.trailing, 6)
                .frame(maxWidth: .infinity, minHeight: height, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("sidebar.session.\(session.id)")
            .accessibilityAddTraits(selected ? .isSelected : [])
            .contextMenu { actions }

            if selected || managing {
                Menu { actions } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 16))
                        .foregroundStyle(ChatTheme.muted)
                        .frame(width: 44)
                        .frame(minHeight: height)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("管理 \(title)")
                .accessibilityIdentifier("sidebar.session.menu.\(session.id)")
            }
        }
        .background(selected ? selectedBackground : Color.clear, in: RoundedRectangle(cornerRadius: 16))
    }

    @ViewBuilder private var actions: some View {
        Button("重命名", systemImage: "pencil") { onRename(session) }
            .disabled(isImporting)
        Button(session.isPinned ? "取消置顶" : "置顶",
               systemImage: session.isPinned ? "pin.slash" : "pin") { onPin(session) }
            .disabled(isImporting)
        Button("删除", systemImage: "trash", role: .destructive) { onDelete(session) }
            .disabled(!canDelete)
    }
}
