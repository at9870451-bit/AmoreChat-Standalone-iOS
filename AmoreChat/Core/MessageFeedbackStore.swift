import Foundation
import Observation

/// Shared only by one transcript view. Stores votes keyed by message UUID, never text.
/// The legacy defaults key/JSON format is unchanged; unrelated defaults notifications
/// are ignored before decoding, rather than decoding the entire JSON in every row.
@MainActor @Observable final class MessageFeedbackStore {
    static let storageKey = "standalone.chat.feedback.v1"
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var serialized = ""
    @ObservationIgnored private var observer: NSObjectProtocol?
    private var values: [String: Int] = [:]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        reload()
        observer = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: defaults, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in self?.reload() }
        }
    }

    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }

    func value(for messageID: UUID) -> Int { values[messageID.uuidString] ?? 0 }

    func toggle(_ value: Int, for messageID: UUID) {
        // Read a possibly newer legacy value before editing to preserve other votes.
        reload()
        var updated = values
        let key = messageID.uuidString
        if updated[key] == value { updated.removeValue(forKey: key) }
        else { updated[key] = value }
        guard let data = try? JSONEncoder().encode(updated),
              let text = String(data: data, encoding: .utf8) else { return }
        serialized = text
        values = updated
        defaults.set(text, forKey: Self.storageKey)
    }

    func reload() {
        let text = defaults.string(forKey: Self.storageKey) ?? "{}"
        guard text != serialized else { return }
        serialized = text
        let decoded = text.data(using: .utf8).flatMap { try? JSONDecoder().decode([String: Int].self, from: $0) } ?? [:]
        if values != decoded { values = decoded }
    }
}
