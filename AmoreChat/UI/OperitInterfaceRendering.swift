// Native Operit appearance consumers; LGPL-3.0-only.
// Adapted from AAswordman/Operit a3613c86176c555dce34e0274c997e3ffdc4ad3e, 2026-12-12.
import SwiftUI
import UIKit

extension OperitThemeValues {
    func messageShowsName(user: Bool) -> Bool {
        bool(user ? "show_user_name" : "show_role_name")
    }
    func messageShowsAvatar(user: Bool) -> Bool {
        bool("bubble_show_avatar") && (string("chat_style") == "bubble" ||
            !string(user ? "custom_user_avatar_uri" : "custom_ai_avatar_uri").isEmpty)
    }
}

struct OperitAvatar: View {
    let values: OperitThemeValues
    let user: Bool
    var body: some View {
        let ref = values.string(user ? "custom_user_avatar_uri" : "custom_ai_avatar_uri")
        let image = ThemeOwnedImageCache.image(reference: ref)
        let radius: CGFloat = values.string("avatar_shape") == "circle" ? 18 : CGFloat(values.bounded("avatar_corner_radius", 0...16))
        Group {
            if let image { Image(uiImage: image).resizable().scaledToFill() }
            else {
                RoundedRectangle(cornerRadius: radius).fill(Color.accentColor.opacity(0.12))
                    .overlay { Image(systemName: user ? "person.fill" : "sparkles").font(.system(size: 16)).foregroundStyle(Color.accentColor) }
            }
        }
        .frame(width: 36, height: 36).clipShape(RoundedRectangle(cornerRadius: radius))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(user ? "用户头像" : "AI 头像")
        .accessibilityIdentifier(user ? "message.avatar.user" : "message.avatar.assistant")
    }
}

struct OperitMessageHeading: View {
    let values: OperitThemeValues
    let user: Bool
    @AppStorage("standalone.profile.nickname") private var nickname = "用户"
    private var name: String {
        if user { return nickname.isEmpty ? "用户" : nickname }
        let library = ContextLibraryStore.shared.library
        return library.personas.first(where: { $0.id == library.selectedPersonaID })?.name ?? "AI"
    }
    var body: some View {
        if values.messageShowsName(user: user) {
            Text(name).font(.caption.weight(.medium)).foregroundStyle(.secondary)
        }
    }
}

struct OperitSystemBar: View {
    let values: OperitThemeValues?
    var body: some View {
        if let values, !values.bool("status_bar_hidden"), !values.bool("status_bar_transparent"),
           values.bool("use_custom_status_bar_color"), let color = values.hex("custom_status_bar_color") {
            GeometryReader { proxy in
                ThemeColor.parse(color, fallback: .clear)
                    .frame(height: proxy.safeAreaInsets.top)
                    .ignoresSafeArea(.container, edges: .top)
            }.allowsHitTesting(false).accessibilityHidden(true)
        }
    }
}

struct OperitLicenseView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    var body: some View {
        NavigationStack {
            ScrollView { Text(text).font(.system(.footnote, design: .monospaced)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding() }
                .navigationTitle("开源许可与来源").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
                .task {
                    let names = ["NOTICE", "COPYING.LESSER-3.0", "COPYING.GPL-3.0"]
                    text = names.compactMap { name in
                        let url = Bundle.main.url(forResource: name, withExtension: "txt", subdirectory: "OperitLicenses")
                            ?? Bundle.main.url(forResource: name, withExtension: "txt")
                        return url.flatMap { try? String(contentsOf: $0, encoding: .utf8) }
                    }.joined(separator: "\n\n")
                    if text.isEmpty { text = "Operit — AAswordman/Operit\nCommit: a3613c86176c555dce34e0274c997e3ffdc4ad3e\nLGPL-3.0-only\nhttps://github.com/AAswordman/Operit\n完整许可证与对应源码随安装包提供。" }
                }
        }
    }
}

struct OperitMessageStatistics: View {
    let message: ChatMessage
    let values: OperitThemeValues
    private var tokens: Int {
        var units = 0
        for u in message.content.utf16 { units += (0x4E00...0x9FFF).contains(u) ? 6 : 1 }
        return units / 4
    }
    @MainActor private var showsModelName: Bool {
        message.role == .assistant && values.bool("show_model_name") && ModelCatalog.shared.active != nil
    }
    @MainActor private var showsModelProvider: Bool {
        message.role == .assistant && values.bool("show_model_provider") && ModelCatalog.shared.active != nil
    }
    @MainActor private var showsTiming: Bool {
        values.bool("show_message_timing_stats") && message.reasoningDuration?.isFinite == true
    }
    @MainActor private var hasInlineStats: Bool {
        values.bool("show_message_token_stats") || values.bool("show_message_timestamp")
            || showsTiming || values.bool("show_status_tags")
    }
    /// 显示选项全关时为 false，调用方据此不把本视图放进 VStack，
    /// 避免零高子视图仍占 stack spacing 留空位。
    @MainActor var isVisible: Bool { showsModelName || showsModelProvider || hasInlineStats }
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if showsModelName, let active = ModelCatalog.shared.active {
                Text("当前配置：" + active.label).font(.caption2)
            }
            if showsModelProvider, let active = ModelCatalog.shared.active {
                Text("当前提供商：" + active.provider.displayName).font(.caption2)
            }
            if hasInlineStats {
                HStack(spacing: 8) {
                    if values.bool("show_message_token_stats") { Text("约 \(tokens) tokens") }
                    if values.bool("show_message_timestamp") { Text(message.createdAt, format: .dateTime.hour().minute()) }
                    if showsTiming, let duration = message.reasoningDuration {
                        Text("思考 \(Int(max(0, min(86400, duration))))s")
                    }
                    if values.bool("show_status_tags") {
                        Text(message.status == .complete ? "已完成" : (message.status == .streaming ? "生成中" : "未完成"))
                    }
                }.font(.caption2)
            }
        }.foregroundStyle(.secondary)
    }
}
