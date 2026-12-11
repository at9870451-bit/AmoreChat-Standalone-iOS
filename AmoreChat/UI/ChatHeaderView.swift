import SwiftUI

/// This view observes title/selection only, not the 30 Hz live assistant value.
@MainActor
struct ChatHeaderView: View {
    @Bindable var controller: ChatController
    @Bindable var reader: SpeechReader
    @Binding var readerMuted: Bool
    let onSidebar: () -> Void
    let onModels: () -> Void
    let onPersona: () -> Void
    let onWorldBook: () -> Void
    let onMarket: () -> Void
    var themeConfig: ThemeConfig? = nil
    @ScaledMetric(relativeTo: .headline) private var headerTitleSize: CGFloat = 16

    var body: some View {
        let config = themeConfig ?? ThemeManager.shared.config
        let nav = config.navigation
        let o = config.operit
        let customBar = o?.booleans["use_custom_app_bar_color"] == true && o?.bool("toolbar_transparent") != true && o?.bool("chat_header_transparent") != true && o?.hex("custom_app_bar_color") != nil
        let bg: Color = customBar ? ThemeComposerAppearance.color(nav?.bg, .clear) : .clear
        let fg = ThemeComposerAppearance.color(nav?.fg, ChatTheme.text)
        let tint = ThemeComposerAppearance.color(config.icons?.tint, fg)
        let title = o?.string("custom_chat_title").trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let titleSize = CGFloat(ThemeProtocol.clamped(nav?.titleSize, 10...36, fallback: Double(headerTitleSize)))
        HStack(spacing: 12) {
            Button { onSidebar() } label: {
                VStack(alignment: .leading, spacing: 6) {
                    Capsule().frame(width: 17, height: 1.65)
                    Capsule().frame(width: 9, height: 1.65)
                }
                .frame(width: 44, height: 44)
                .contentShape(Circle())
            }
            .buttonStyle(ChatHeaderBareButtonStyle())
            .foregroundStyle(ThemeComposerAppearance.color(o?.hex("chat_header_history_icon_color"), tint))
            .background { if o?.bool("navigation_drawer_button_liquid_glass") == true { OperitGlass(water: false, radius: 22) } }
            .accessibilityLabel("打开历史对话")
            .accessibilityIdentifier("root.sidebar.open")
            if !controller.storedMessages.isEmpty || !title.isEmpty {
                Button { onModels() } label: {
                    Text(title.isEmpty ? (controller.sessions.first(where: { $0.id == controller.currentID })?.title ?? "新对话") : title)
                        .font(.system(size: titleSize, weight: .regular)).foregroundStyle(fg).lineLimit(1)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(ChatHeaderBareButtonStyle())
                .accessibilityHint("点按选择模型")
                .accessibilityIdentifier("root.model.select")
            } else {
                Spacer(minLength: 0)
            }
            HStack(spacing: 1) {
                Button {
                    readerMuted.toggle()
                    if readerMuted { reader.stop() }
                } label: {
                    Image(systemName: readerMuted ? "speaker.slash" : "speaker.wave.2")
                        .font(.system(size: 19))
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(ChatHeaderBareButtonStyle())
                .accessibilityLabel(readerMuted ? "开启朗读" : "静音朗读")
                .accessibilityIdentifier("root.reader.mute")
                Menu {
                    Button { controller.newChat() } label: { Label("新建对话", systemImage: "square.and.pencil") }
                        .buttonStyle(ChatHeaderBareButtonStyle())
                    Button { onPersona() } label: { Label("人设", systemImage: "person.crop.circle") }
                        .buttonStyle(ChatHeaderBareButtonStyle())
                    Button { onWorldBook() } label: { Label("世界书", systemImage: "book.closed") }
                        .buttonStyle(ChatHeaderBareButtonStyle())
                    Button { onMarket() } label: { Label("人设与世界书市场", systemImage: "books.vertical") }
                        .buttonStyle(ChatHeaderBareButtonStyle())
                } label: {
                    Image(systemName: "plus.message")
                        .font(.system(size: 20))
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .menuStyle(.borderlessButton)
                .buttonStyle(ChatHeaderBareButtonStyle())
                .accessibilityLabel("新建对话、人设、世界书或市场")
                .accessibilityIdentifier("root.chat.new")
            }
            .buttonStyle(ChatHeaderBareButtonStyle())
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 16)
        .padding(.top, 4)
        .padding(.bottom, 8)
        .background { if customBar { bg } }
    }
}

/// Returning only the label prevents iOS 26 automatic control chrome from
/// inserting a glass capsule, shadow or lower highlight behind header glyphs.
private struct ChatHeaderBareButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.65 : 1)
    }
}
