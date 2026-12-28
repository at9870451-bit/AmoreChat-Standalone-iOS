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
    var themeConfig: ThemeConfig? = nil
    @ScaledMetric(relativeTo: .headline) private var headerTitleSize: CGFloat = 16

    var body: some View {
        let config = themeConfig ?? ThemeManager.shared.config
        let nav = config.navigation
        let o = config.operit
        // A theme may tint the two glass controls, never paint a full-width bar.
        let glassTint = o?.booleans["use_custom_app_bar_color"] == true
            && o?.bool("toolbar_transparent") != true && o?.bool("chat_header_transparent") != true
            ? o?.hex("custom_app_bar_color") : nil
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
            .fixedSize()
            .background {
                if let visual = AmoreThemed.style {
                    let shape = AmoreInsetShape(kind: visual.iconShape, radius: 14)
                    shape.fill(AmorePink.isActive ? Color.white.opacity(0.96)
                               : AmoreThemed.sheetBackground.opacity(0.96))
                        .overlay(shape.strokeBorder(AmoreThemed.dash,
                                                    style: visual.strokeStyle(lineWidth: 1.5)))
                        .shadow(color: visual.glow ? AmoreThemed.dash.opacity(0.5)
                                : AmoreThemed.dash.opacity(0.20),
                                radius: visual.glow ? 8 : 5, y: 2)
                } else { ChatHeaderGlassSurface(tint: glassTint) }
            }
            .accessibilityLabel("打开历史对话")
            .accessibilityIdentifier("root.sidebar.open")
            if controller.hasStoredMessages || !title.isEmpty {
                Button { onModels() } label: {
                    Text(title.isEmpty ? (controller.currentSessionTitle ?? "新对话") : title)
                        .font(AmoreThemed.titleFont(size: titleSize, weight: .regular))
                        .tracking(AmoreThemed.titleTracking)
                        .foregroundStyle(fg).lineLimit(1)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(ChatHeaderBareButtonStyle())
                .accessibilityHint("点按选择模型")
                .accessibilityIdentifier("root.model.select")
            } else {
                Spacer(minLength: 0)
            }
            HStack(spacing: 0) {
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
                if AmoreThemed.isActive {
                    AmoreThemed.dash.opacity(0.6).frame(width: 1, height: 22)
                        .accessibilityHidden(true)
                }
                Menu {
                    Button { controller.newChat() } label: { Label("新建对话", systemImage: "square.and.pencil") }
                        .buttonStyle(ChatHeaderBareButtonStyle())
                    Button { onPersona() } label: { Label("人设", systemImage: "person.crop.circle") }
                        .buttonStyle(ChatHeaderBareButtonStyle())
                    Button { onWorldBook() } label: { Label("世界书", systemImage: "book.closed") }
                        .buttonStyle(ChatHeaderBareButtonStyle())
                } label: {
                    Image(systemName: "plus.message")
                        .font(.system(size: 20))
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .menuStyle(.borderlessButton)
                .buttonStyle(ChatHeaderBareButtonStyle())
                .accessibilityLabel("新建对话、人设或世界书")
                .accessibilityIdentifier("root.chat.new")
            }
            .buttonStyle(ChatHeaderBareButtonStyle())
            .fixedSize()
            .background {
                if let visual = AmoreThemed.style {
                    let shape = AmoreInsetShape(kind: visual.tabShape, radius: 22)
                    shape.fill(AmorePink.isActive ? Color.white.opacity(0.96)
                               : AmoreThemed.sheetBackground.opacity(0.96))
                        .overlay(shape.strokeBorder(AmoreThemed.dash,
                                                    style: visual.strokeStyle(lineWidth: 1.5)))
                        .shadow(color: visual.glow ? AmoreThemed.dash.opacity(0.5)
                                : AmoreThemed.dash.opacity(0.20),
                                radius: visual.glow ? 8 : 5, y: 2)
                } else { ChatHeaderGlassSurface(tint: glassTint) }
            }
        }
        .foregroundStyle(AmorePink.isActive ? AmorePink.primary : (AmoreThemed.isActive ? AmoreThemed.accentText : tint))
        .padding(.horizontal, 16)
        .padding(.top, 4)
        .padding(.bottom, 8)
        // Intentionally no full-width background. Wallpaper/content stays visible
        // around and between the two independently clipped glass controls.
    }
}

/// One clipped glass surface per control group. There is no additional backing
/// rectangle, opaque theme fill, or shadow extending across the header.
private struct ChatHeaderGlassSurface: View {
    var tint: String?
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var reducedTransparency

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)
        ZStack {
            if reducedTransparency {
                // Respect the system preference without introducing a solid bar.
                shape.fill(scheme == .dark ? Color(white: 0.16) : Color(white: 0.96))
            } else {
                shape.fill(.ultraThinMaterial).opacity(0.84)
                shape.fill(LinearGradient(colors: [.white.opacity(scheme == .dark ? 0.055 : 0.15), .clear],
                                          startPoint: .top, endPoint: .bottom))
            }
            if let tint, ThemeProtocol.validColor(tint) {
                shape.fill(ThemeColor.parse(tint, fallback: .clear).opacity(0.08))
            }
        }
        .clipShape(shape)
        .overlay {
            shape.strokeBorder(.white.opacity(scheme == .dark ? 0.14 : 0.42), lineWidth: 0.65)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Suppress automatic iOS button/menu chrome; the group supplies its single
/// glass surface explicitly, so individual controls cannot add a second layer.
private struct ChatHeaderBareButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.65 : 1)
    }
}
