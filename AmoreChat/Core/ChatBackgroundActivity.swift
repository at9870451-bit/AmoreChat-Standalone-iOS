import UIKit

/// A finite, best-effort UIKit execution lease, not an always-on connection.
/// Begin at send start (before backgrounding); end on completion/cancellation.
@MainActor
final class ChatBackgroundActivity {
    typealias BeginTask = @MainActor (@escaping @MainActor () -> Void) -> UIBackgroundTaskIdentifier
    typealias EndTask = @MainActor (UIBackgroundTaskIdentifier) -> Void

    private final class Lease {
        var identifier: UIBackgroundTaskIdentifier?
        var expirationPending = false
        var didExpire = false
        var didEnd = false
    }

    private let beginTask: BeginTask
    private let endTask: EndTask
    private var lease: Lease?
    private(set) var isActive = false

    convenience init() {
        self.init(beginTask: { expiration in
            UIApplication.shared.beginBackgroundTask(withName: "ChatStream") {
                // UIKit delivers expiration on the main thread; do not defer it.
                MainActor.assumeIsolated { expiration() }
            }
        }, endTask: { UIApplication.shared.endBackgroundTask($0) })
    }

    /// Internal seams let tests use synthetic identifiers without UIApplication.
    init(beginTask: @escaping BeginTask, endTask: @escaping EndTask) {
        self.beginTask = beginTask
        self.endTask = endTask
    }

    /// Duplicate begin is a no-op; it never replaces an existing callback/lease.
    func begin(onExpiration: @escaping @MainActor () -> Void) {
        guard lease == nil else { return }
        let candidate = Lease()
        lease = candidate
        candidate.identifier = beginTask { [weak self, weak candidate] in
            guard let self, let candidate else { return }
            self.expire(candidate, onExpiration: onExpiration)
        }
        guard lease === candidate, candidate.identifier != .invalid else {
            finish(candidate)
            return
        }
        isActive = true
        if candidate.expirationPending { expire(candidate, onExpiration: onExpiration) }
    }

    func end() {
        guard let lease else { return }
        finish(lease)
    }

    private func expire(_ candidate: Lease, onExpiration: @MainActor () -> Void) {
        guard lease === candidate, !candidate.didExpire else { return }
        // A synchronous test seam may expire before begin returns its identifier.
        guard let identifier = candidate.identifier else {
            candidate.expirationPending = true
            return
        }
        guard identifier != .invalid else { return }
        candidate.didExpire = true
        // Cleanup is immediate even if the owner also ends/restarts inside here.
        defer { finish(candidate) }
        // Must synchronously flush buffered deltas, mark interrupted and cancel.
        // Start bounded local saving, but never await upstream cancellation here.
        onExpiration()
    }

    private func finish(_ candidate: Lease) {
        if lease === candidate {
            lease = nil
            isActive = false
        }
        guard let identifier = candidate.identifier,
              identifier != .invalid, !candidate.didEnd else { return }
        candidate.didEnd = true
        endTask(identifier)
    }
}
