import SwiftUI

/// Gives short messages their ideal intrinsic width and wraps long messages only
/// at the current row's available width. The theme shape therefore hugs the text.
struct IntrinsicMessageBubbleLayout: Layout {
    let maximumWidth: CGFloat?
    let natural: Bool

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let view = subviews.first else { return .zero }
        let cap = min(maximumWidth ?? .greatestFiniteMagnitude, proposal.width ?? .greatestFiniteMagnitude)
        let ideal = natural ? view.sizeThatFits(.unspecified) : .zero
        let target = natural && ideal.width <= cap ? ProposedViewSize(width: ideal.width, height: nil)
            : ProposedViewSize(width: cap.isFinite ? cap : nil, height: nil)
        return view.sizeThatFits(target)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let view = subviews.first else { return }
        view.place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: bounds.height))
    }
}
