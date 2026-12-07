import SwiftUI

/// Plain user text stays native and intrinsic. The row proposes the available
/// width (with its leading gutter); Text wraps within it instead of claiming it.
struct UserMessageBubble: View, Equatable {
    static func == (lhs: Self, rhs: Self) -> Bool { lhs.source == rhs.source }

    let source: String
    let maximumWidth: CGFloat
    @State private var paging = UserMessageBubblePaging()
    @ScaledMetric(relativeTo: .body) private var bodySize: CGFloat = 16.5
    private var theme: ThemeConfig.Bubble? { ThemeManager.shared.config.userBubble }

    var body: some View {
        let page = VisibleTextWindow.page(source, startingAt: paging.offset)
        let theme = theme
        let radius = CGFloat(ThemeProtocol.clamped(theme?.radius, 0...64, fallback: 23))
        let shape = UnevenRoundedRectangle(
            topLeadingRadius: radius, bottomLeadingRadius: radius,
            bottomTrailingRadius: min(5, radius), topTrailingRadius: radius)
        let alpha = ThemeProtocol.clamped(theme?.alpha, 0...1, fallback: 1)
        VStack(alignment: .trailing, spacing: 9) {
            // No infinite/fixed-width frame, horizontal fixedSize, Markdown task,
            // or nested selection gesture. The row menu still owns the full source.
            Text(verbatim: page.text)
                .font(.system(size: CGFloat(ThemeProtocol.clamped(theme?.fontSize, 10...36, fallback: Double(bodySize))),
                              weight: ThemeComposerAppearance.weight(theme?.fontWeight)))
                .foregroundStyle(ThemeComposerAppearance.color(theme?.fg, ChatTheme.raised))
                .lineSpacing(CGFloat(ThemeProtocol.clamped(theme?.lineSpacing, 0...64, fallback: 0)))
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, CGFloat(ThemeProtocol.clamped(theme?.paddingX, 0...64, fallback: 15)))
                .padding(.vertical, CGFloat(ThemeProtocol.clamped(theme?.paddingY, 0...64, fallback: 11)))
                .modifier(IntrinsicMessageBubbleLayout(maximumWidth: maximumWidth, natural: true))
                .background {
                    ZStack {
                        ThemeComposerAppearance.color(theme?.bg, ChatTheme.raised).opacity(alpha)
                        if let url = theme?.imageUrl {
                            ThemeImageLayer(raw: url, bundledName: nil, fit: false, alpha: alpha, blur: 0)
                        }
                    }.clipShape(shape)
                }
                .frame(maxWidth: maximumWidth, alignment: .trailing)
                .overlay {
                    if ThemeProtocol.validColor(theme?.borderColor) {
                        shape.strokeBorder(ThemeComposerAppearance.color(theme?.borderColor, .clear),
                                           lineWidth: CGFloat(ThemeProtocol.clamped(theme?.borderWidth, 0...8, fallback: 0)))
                    }
                }
                .shadow(color: ThemeComposerAppearance.color(theme?.shadowColor, .clear),
                        radius: CGFloat(ThemeProtocol.clamped(theme?.shadow, 0...64, fallback: 0)))
                // Let the text's laid-out width determine the shape; a capped flexible
                // frame here expands every short message to the cap on wide devices.
                .accessibilityIdentifier("message.user.bubble")

            // Controls/help must not stretch the background around short last pages.
            if page.hasEarlier || page.hasLater {
                VStack(alignment: .trailing, spacing: 7) {
                    if page.hasEarlier {
                        Button("查看前一段") { paging.previous() }
                        .accessibilityIdentifier("message.text.previous")
                    }
                    if page.hasLater {
                        Button("展开下一段") { paging.next(page) }
                            .accessibilityIdentifier("message.text.next")
                    }
                    Text("长消息分段显示；复制、选择文本及分享仍使用完整原文")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.trailing)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .font(.footnote)
                .buttonStyle(.plain)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
