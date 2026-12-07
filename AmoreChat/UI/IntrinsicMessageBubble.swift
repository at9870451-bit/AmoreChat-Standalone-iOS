import SwiftUI

/// First uses the natural text width; long messages fall back to the message-row
/// width and wrap. The enclosing themed shape is sized to the chosen result.
struct IntrinsicMessageBubbleLayout: ViewModifier {
    let maximumWidth: CGFloat?
    let natural: Bool

    func body(content: Content) -> some View {
        if natural, let maximumWidth {
            ViewThatFits(in: .horizontal) {
                content.fixedSize(horizontal: true, vertical: true)
                content.frame(maxWidth: maximumWidth, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } else {
            content.frame(maxWidth: maximumWidth ?? .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
