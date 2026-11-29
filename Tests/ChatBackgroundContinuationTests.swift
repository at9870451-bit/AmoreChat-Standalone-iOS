import XCTest
import UIKit
@testable import AmoreChatStandalone

private actor BackgroundStreamFixture: ChatBackend {
    nonisolated let isConfigured = true
    private var continuation: AsyncThrowingStream<BackendChunk, Error>.Continuation?
    private(set) var starts = 0
    func stream(messages: [ChatMessage], options: ChatOptions) async throws -> AsyncThrowingStream<BackendChunk, Error> {
        starts += 1
        return AsyncThrowingStream { continuation = $0 }
    }
    func emit(_ text: String) { continuation?.yield(.text(text)) }
    func finish() { continuation?.finish() }
}

@MainActor
private final class BackgroundLeaseFixture {
    var expires: (@MainActor () -> Void)?
    var begins = 0
    var ends = 0
    func activity() -> ChatBackgroundActivity {
        ChatBackgroundActivity(beginTask: { [self] action in
            begins += 1; expires = action
            return UIBackgroundTaskIdentifier(rawValue: begins)
        }, endTask: { [self] _ in ends += 1 })
    }
}

/// Synthetic execution leases only. Actual iOS background time remains system controlled.
final class ChatBackgroundContinuationTests: XCTestCase {
    @MainActor private func wait(_ predicate: () -> Bool) async throws {
        for _ in 0..<150 {
            if predicate() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTFail("Expected local state did not settle")
    }
    @MainActor private func started(_ backend: BackgroundStreamFixture, count: Int) async throws {
        for _ in 0..<150 {
            let starts = await backend.starts
            if starts >= count { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTFail("Synthetic stream was not started")
    }

    @MainActor func testBackgroundTransitionKeepsConsumingWithoutReissuingRequest() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let backend = BackgroundStreamFixture(), lease = BackgroundLeaseFixture()
        let archive = ChatArchive(root: root)
        let controller = ChatController(archive: archive, backend: backend, backgroundActivity: lease.activity())
        await controller.load()
        controller.draft = "synthetic question"
        controller.send()
        let id = try XCTUnwrap(controller.messages.last?.id)
        try await started(backend, count: 1)
        controller.prepareForBackground()
        await controller.flushLocalState()
        XCTAssertTrue(controller.isGenerating)
        XCTAssertEqual(lease.begins, 1)
        await backend.emit("arrived while inactive")
        try await wait { controller.messages.last?.content == "arrived while inactive" }
        await backend.finish()
        try await wait { !controller.isGenerating }
        await controller.flushLocalState()
        try await wait { lease.ends == 1 }
        let stored = try await archive.load()
        XCTAssertEqual(stored.first?.messages.last?.id, id)
        XCTAssertEqual(stored.first?.messages.last?.content, "arrived while inactive")
        XCTAssertEqual(stored.first?.messages.last?.status, .complete)
        let starts = await backend.starts
        XCTAssertEqual(starts, 1)
    }

    @MainActor func testExpirationPreservesPartialAndCannotOverwriteRetryWithSameReplyID() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let backend = BackgroundStreamFixture(), lease = BackgroundLeaseFixture()
        let archive = ChatArchive(root: root)
        let controller = ChatController(archive: archive, backend: backend, backgroundActivity: lease.activity())
        await controller.load()
        controller.draft = "synthetic question"
        controller.send()
        try await started(backend, count: 1)
        let id = try XCTUnwrap(controller.messages.last?.id)
        await backend.emit("partial before expiry")
        try await wait { controller.messages.last?.content == "partial before expiry" }
        let oldExpiration = try XCTUnwrap(lease.expires)
        oldExpiration()
        XCTAssertFalse(controller.isGenerating)
        XCTAssertEqual(controller.messages.last?.content, "partial before expiry")
        XCTAssertEqual(controller.messages.last?.failureReason, .backgroundExpired)
        await controller.flushLocalState()
        var stored = try await archive.load()
        XCTAssertEqual(stored.first?.messages.last?.status, .failed)
        XCTAssertEqual(stored.first?.messages.last?.failureReason, .backgroundExpired)
        XCTAssertEqual(lease.ends, 1)

        controller.retry()
        try await started(backend, count: 2)
        oldExpiration()
        XCTAssertTrue(controller.isGenerating)
        XCTAssertEqual(controller.messages.last?.id, id)
        await backend.emit("new reply")
        await backend.finish()
        try await wait { !controller.isGenerating }
        await controller.flushLocalState()
        stored = try await archive.load()
        XCTAssertEqual(stored.first?.messages.last?.id, id)
        XCTAssertEqual(stored.first?.messages.last?.content, "new reply")
        XCTAssertEqual(stored.first?.messages.last?.status, .complete)
        XCTAssertNil(stored.first?.messages.last?.failureReason)
    }
}
