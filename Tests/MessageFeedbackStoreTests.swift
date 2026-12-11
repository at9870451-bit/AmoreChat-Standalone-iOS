import Foundation
import XCTest
@testable import AmoreChatStandalone

@MainActor final class MessageFeedbackStoreTests: XCTestCase {
    private func isolatedDefaults() -> (UserDefaults, String) {
        let suite = "MessageFeedbackStoreTests.\(UUID().uuidString)"
        return (UserDefaults(suiteName: suite)!, suite)
    }

    func testReadsLegacyVotesWithoutRewritingDefaults() {
        let (defaults, suite) = isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let id = UUID()
        let legacy = "{\"\(id.uuidString)\":1}"
        defaults.set(legacy, forKey: MessageFeedbackStore.storageKey)
        let store = MessageFeedbackStore(defaults: defaults)
        XCTAssertEqual(store.value(for: id), 1)
        XCTAssertEqual(defaults.string(forKey: MessageFeedbackStore.storageKey), legacy)
    }

    func testToggleChangesOneVoteAndPreservesOtherEntries() throws {
        let (defaults, suite) = isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = UUID(), second = UUID()
        let store = MessageFeedbackStore(defaults: defaults)
        store.toggle(1, for: first)
        store.toggle(-1, for: second)
        store.toggle(-1, for: first)
        XCTAssertEqual(store.value(for: first), -1)
        XCTAssertEqual(store.value(for: second), -1)
        store.toggle(-1, for: first)
        XCTAssertEqual(store.value(for: first), 0)
        XCTAssertEqual(store.value(for: second), -1)
        let text = try XCTUnwrap(defaults.string(forKey: MessageFeedbackStore.storageKey))
        let values = try JSONDecoder().decode([String: Int].self, from: Data(text.utf8))
        XCTAssertNil(values[first.uuidString])
        XCTAssertEqual(values[second.uuidString], -1)
    }

    func testReloadAndTogglePreserveAnExternalChange() {
        let (defaults, suite) = isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = UUID(), second = UUID()
        let store = MessageFeedbackStore(defaults: defaults)
        defaults.set("{\"\(first.uuidString)\":-1}", forKey: MessageFeedbackStore.storageKey)
        store.toggle(1, for: second)
        XCTAssertEqual(store.value(for: first), -1)
        XCTAssertEqual(store.value(for: second), 1)
        defaults.removeObject(forKey: MessageFeedbackStore.storageKey)
        store.reload()
        XCTAssertEqual(store.value(for: first), 0)
        XCTAssertEqual(store.value(for: second), 0)
    }

    func testInvalidLegacyJSONIsSafeAndNextExplicitVoteRepairsIt() {
        let (defaults, suite) = isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let id = UUID()
        defaults.set("not JSON", forKey: MessageFeedbackStore.storageKey)
        let store = MessageFeedbackStore(defaults: defaults)
        XCTAssertEqual(store.value(for: id), 0)
        XCTAssertEqual(defaults.string(forKey: MessageFeedbackStore.storageKey), "not JSON")
        store.toggle(1, for: id)
        XCTAssertEqual(store.value(for: id), 1)
        XCTAssertNotEqual(defaults.string(forKey: MessageFeedbackStore.storageKey), "not JSON")
    }
}
