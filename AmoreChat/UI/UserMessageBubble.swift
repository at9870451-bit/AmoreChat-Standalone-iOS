import SwiftUI

/// Plain user text stays native and intrinsic. The row proposes the available
/// width (with its leading gutter); Text wraps within it instead of claiming it.
struct UserMessageBubble: View, Equatable {
    static func == (lhs: Self, rhs: Self) -> Bool { lhs.source == rhs.source }

    let source: String
    @State private var paging = UserMessageBubblePaging()
    @ScaledMetric(relativeTo: .body) private var bodySize: CGFloat = 16.5

    var body: some View {
        let page = VisibleTextWindow.page(source, startingAt: paging.offset)
        VStack(alignment: .trailing, spacing: 9) {
            // No infinite/fixed-width frame, horizontal fixedSize, Markdown task,
            // or nested selection gesture. The row menu still owns the full source.
            Text(verbatim: page.text)
                .font(.system(size: bodySize, weight: .regular))
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 15)
                .padding(.vertical, 11)
                .background(ChatTheme.raised, in: UnevenRoundedRectangle(
                    topLeadingRadius: 23, bottomLeadingRadius: 23,
                    bottomTrailingRadius: 5, topTrailingRadius: 23))
                // Keeps the former 300pt reading measure without forcing short
                // text to fill it; the flexible frame adopts the Text's own width.
                .frame(maxWidth: 300, alignment: .trailing)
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
