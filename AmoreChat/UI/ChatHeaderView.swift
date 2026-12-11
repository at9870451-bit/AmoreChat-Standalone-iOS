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
    @ScaledMetric(relativeTo: .headline) private var headerTitleSize: CGFloat = 16

    var body: some View {
        let config = ThemeManager.shared.config
        let nav = config.navigation
        let bg = ThemeComposerAppearance.color(nav?.bg, .clear)
        let fg = ThemeComposerAppearance.color(nav?.fg, ChatTheme.text)
        let tint = ThemeComposerAppearance.color(config.icons?.tint, fg)
        let o = config.operit
        let title = o?.string("custom_chat_title").trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let titleSize = CGFloat(ThemeProtocol.clamped(nav?.titleSize, 10...36, fallback: Double(headerTitleSize)))
        HStack(spacing: 12) {
            Button { onSidebar() } label: {
                VStack(alignment: .leading, spacing: 6) {
                    Capsule().frame(width: 17, height: 1.65)
                    Capsule().frame(width: 9, height: 1.65)
                }
                .frame(width: 44, height: 44)
                .background(ChatTheme.surface, in: Circle())
                .overlay { Circle().strokeBorder(ChatTheme.line.opacity(0.68), lineWidth: 0.5) }
                .contentShape(Circle())
            }
            .buttonStyle(.plain)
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
                .buttonStyle(.plain)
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
                .accessibilityLabel(readerMuted ? "开启朗读" : "静音朗读")
                .accessibilityIdentifier("root.reader.mute")
                Menu {
                    Button { controller.newChat() } label: { Label("新建对话", systemImage: "square.and.pencil") }
                    Button { onPersona() } label: { Label("人设", systemImage: "person.crop.circle") }
                    Button { onWorldBook() } label: { Label("世界书", systemImage: "book.closed") }
                    Button { onMarket() } label: { Label("人设与世界书市场", systemImage: "books.vertical") }
                } label: {
                    Image(systemName: "plus.message")
                        .font(.system(size: 20))
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("新建对话、人设、世界书或市场")
                .accessibilityIdentifier("root.chat.new")
            }
            .buttonStyle(.plain)
            .background(ChatTheme.surface, in: Capsule())
            .overlay { Capsule().strokeBorder(ChatTheme.line.opacity(0.68), lineWidth: 0.5).allowsHitTesting(false) }
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 16)
        .padding(.top, 4)
        .padding(.bottom, 8)
        .background(bg)
    }
}
