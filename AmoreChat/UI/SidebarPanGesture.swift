import SwiftUI
import UIKit

/// A directional native pan fails vertical touches before claiming them and
/// remains attached throughout the drawer's hit-testing and layout changes.
struct SidebarPanGesture: UIViewRepresentable {
    let isOpen: Bool
    let enabled: Bool
    let openingRegionHeight: CGFloat
    let onChange: (CGPoint, CGSize) -> Void
    let onEnd: (CGSize, CGSize, Bool) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIView(context: Context) -> Anchor {
        let view = Anchor()
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = false
        view.coordinator = context.coordinator
        return view
    }
    func updateUIView(_ view: Anchor, context: Context) {
        context.coordinator.parent = self
        context.coordinator.anchor = view
        context.coordinator.install(on: view.window)
    }
    static func dismantleUIView(_ view: Anchor, coordinator: Coordinator) { coordinator.install(on: nil) }

    final class Anchor: UIView {
        weak var coordinator: Coordinator?
        override func didMoveToWindow() {
            super.didMoveToWindow()
            coordinator?.anchor = self
            coordinator?.install(on: window)
        }
    }
    @MainActor final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var parent: SidebarPanGesture
        weak var anchor: Anchor?
        private weak var attachedWindow: UIWindow?
        private var start = CGPoint.zero
        private lazy var pan: UIPanGestureRecognizer = {
            let value = UIPanGestureRecognizer(target: self, action: #selector(changed(_:)))
            value.maximumNumberOfTouches = 1
            value.cancelsTouchesInView = true
            value.delaysTouchesBegan = false
            value.delaysTouchesEnded = false
            value.delegate = self
            return value
        }()
        init(_ parent: SidebarPanGesture) { self.parent = parent }
        func install(on window: UIWindow?) {
            guard attachedWindow !== window else { return }
            attachedWindow?.removeGestureRecognizer(pan)
            attachedWindow = window
            window?.addGestureRecognizer(pan)
        }
        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard parent.enabled, let anchor, anchor.window != nil,
                  attachedWindow?.rootViewController?.presentedViewController == nil else { return false }
            let translation = pan.translation(in: anchor)
            let velocity = pan.velocity(in: anchor)
            guard abs(velocity.x) > abs(velocity.y) * 1.4 else { return false }
            let point = pan.location(in: anchor)
            start = CGPoint(x: point.x - translation.x, y: point.y - translation.y)
            guard anchor.bounds.contains(start) else { return false }
            if parent.isOpen { return velocity.x < 0 }
            return start.x <= 32 && start.y < parent.openingRegionHeight && velocity.x > 0
        }
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard parent.enabled, let anchor else { return false }
            let point = touch.location(in: anchor)
            guard anchor.bounds.contains(point) else { return false }
            if !parent.isOpen {
                guard point.x <= 32, point.y < parent.openingRegionHeight else { return false }
                var view = touch.view
                while let current = view {
                    if current is UITextField || current is UITextView || current is UIControl { return false }
                    view = current.superview
                }
            }
            return true
        }
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            // Vertical pans fail shouldBegin; an accepted edge pan can coexist
            // with the scroll view's recognizer without being cancelled by it.
            otherGestureRecognizer.view is UIScrollView
        }
        @objc private func changed(_ recognizer: UIPanGestureRecognizer) {
            guard let anchor else { return }
            let point = recognizer.translation(in: anchor)
            let translation = CGSize(width: point.x, height: point.y)
            switch recognizer.state {
            case .began, .changed:
                parent.onChange(start, translation)
            case .ended:
                let velocity = recognizer.velocity(in: anchor)
                let projected = CGSize(width: point.x + velocity.x * 0.18, height: point.y + velocity.y * 0.18)
                parent.onEnd(translation, projected, false)
            case .cancelled, .failed:
                parent.onEnd(translation, translation, true)
            default: break
            }
        }
    }
}
