import Foundation

/// Only deliberate horizontal pans own the sidebar. Rejected vertical or
/// non-edge gestures stay rejected for the remainder of the same touch.
struct SidebarDragState: Equatable {
    private enum Phase: Equatable {
        case idle
        case rejected
        case dragging(open: Bool, translation: CGFloat)
    }
    private var phase = Phase.idle
    var isActive: Bool { if case .dragging = phase { return true }; return false }

    func progress(isOpen: Bool, width: CGFloat) -> CGFloat {
        guard width.isFinite, width > 0 else { return isOpen ? 1 : 0 }
        guard case let .dragging(open, translation) = phase else { return isOpen ? 1 : 0 }
        return min(1, max(0, (open ? 1 : 0) + translation / width))
    }

    /// Returns true exactly when a horizontal drag starts, for keyboard dismissal.
    mutating func update(start: CGPoint, translation: CGSize, isOpen: Bool,
                         enabled: Bool, openingRegionHeight: CGFloat) -> Bool {
        guard enabled, start.x.isFinite, start.y.isFinite,
              translation.width.isFinite, translation.height.isFinite else {
            phase = .rejected; return false
        }
        if case .rejected = phase { return false }
        if case let .dragging(open, _) = phase {
            phase = .dragging(open: open, translation: translation.width); return false
        }
        let x = abs(translation.width), y = abs(translation.height)
        guard max(x, y) >= 12 else { return false }
        guard x > y * 1.4 else { phase = .rejected; return false }
        if isOpen {
            guard translation.width < 0 else { phase = .rejected; return false }
        } else {
            guard start.x >= 0, start.x <= 32, start.y >= 0,
                  start.y < openingRegionHeight, translation.width > 0 else {
                phase = .rejected; return false
            }
        }
        phase = .dragging(open: isOpen, translation: translation.width)
        return true
    }

    func destination(isOpen: Bool, width: CGFloat, predictedTranslation: CGFloat) -> Bool {
        guard case let .dragging(open, travel) = phase, width.isFinite, width > 0 else { return isOpen }
        // Bound prediction so a nearly stationary tiny drag cannot fling a whole panel.
        let prediction = predictedTranslation.isFinite ? predictedTranslation : travel
        let projected = travel + min(width * 0.35, max(-width * 0.35, prediction - travel))
        return (open ? width : 0) + projected >= width * 0.5
    }
    mutating func reset() { phase = .idle }
}
