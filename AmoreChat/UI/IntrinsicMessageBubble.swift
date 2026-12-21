import SwiftUI

/// Measures the child at its natural width, then remeasures only if the text
/// exceeds the available bubble width. The surrounding fill/background therefore
/// uses the same bounds as the wrapped content rather than the full transcript row.
struct IntrinsicMessageBubbleLayout: ViewModifier {
    let maximumWidth: CGFloat?
    let natural: Bool

    func body(content: Content) -> some View {
        MeasuredBubbleLayout(maximumWidth: maximumWidth, natural: natural) {
            content
        }
    }
}

private struct MeasuredBubbleLayout: Layout {
    let maximumWidth: CGFloat?
    let natural: Bool

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let child = subviews.first else { return .zero }
        let parentWidth = proposal.width ?? 590
        let limit = min(parentWidth, maximumWidth ?? parentWidth).clamped(minimum: 1)
        let ideal = child.sizeThatFits(.unspecified)
        if natural && ideal.width <= limit {
            return ideal
        }
        let proposedWidth = min(limit, max(1, ideal.width))
        let measured = child.sizeThatFits(ProposedViewSize(width: proposedWidth, height: proposal.height))
        return CGSize(width: min(limit, measured.width), height: measured.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let child = subviews.first else { return }
        child.place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: bounds.height))
    }
}

/// A cap on the *padded* assistant bubble, not a requested width. The child
/// sees an AT-MOST proposal and reports its own width; no unbounded text pass.
struct AssistantBubbleLayout: Layout {
    let ratio: CGFloat

    private func contentProposal(_ proposal: ProposedViewSize) -> ProposedViewSize {
        let cap = proposal.width.flatMap { $0.isFinite ? max(0, $0 * ratio) : nil }
        return ProposedViewSize(width: cap, height: nil)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let child = subviews.first else { return .zero }
        let offered = contentProposal(proposal)
        let size = child.sizeThatFits(offered)
        return CGSize(width: min(size.width, offered.width ?? size.width), height: size.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        // Use the very same offer: applying the ratio to bounds.width again would
        // compress a short reply and could rewrap it at a different height.
        subviews.first?.place(at: bounds.origin, anchor: .topLeading, proposal: contentProposal(proposal))
    }
}

private extension CGFloat {
    func clamped(minimum: CGFloat) -> CGFloat { Swift.max(minimum, self) }
}
