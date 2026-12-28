import Foundation
import Observation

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

/// 抽屉状态隔离模型：拖动 translation 只写这里，只有读 progress 的小叶子视图
/// （遮罩/抽屉 offset/tab 栏裁剪）随每帧刷新；RootView 只读 isOpen/isDragging
/// 两个布尔（开关/拖动起止各一次），不再每帧整页 body 重算。
/// isDragging 独立存储而非由 drag 派生，避免读它时牵连 drag 观察。
@MainActor @Observable
final class DrawerModel {
    var isOpen = false
    private(set) var isDragging = false
    private(set) var drag = SidebarDragState()

    func progress(width: CGFloat) -> CGFloat { drag.progress(isOpen: isOpen, width: width) }

    @discardableResult
    func update(start: CGPoint, translation: CGSize, enabled: Bool,
                openingRegionHeight: CGFloat) -> Bool {
        let began = drag.update(start: start, translation: translation, isOpen: isOpen,
                                enabled: enabled, openingRegionHeight: openingRegionHeight)
        if drag.isActive != isDragging { isDragging = drag.isActive }
        return began
    }

    func destination(width: CGFloat, predictedTranslation: CGFloat) -> Bool {
        drag.destination(isOpen: isOpen, width: width, predictedTranslation: predictedTranslation)
    }

    func resetDrag() {
        drag.reset()
        if isDragging { isDragging = false }
    }
}
