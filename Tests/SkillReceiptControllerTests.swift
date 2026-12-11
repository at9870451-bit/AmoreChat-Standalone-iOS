import Foundation
import XCTest
@testable import AmoreChatStandalone

private struct ReceiptFixtureFailure: Error {}

private actor ReceiptFixtureBackend: ChatBackend {
    nonisolated let isConfigured = true
    private var continuations: [AsyncThrowingStream<BackendChunk, Error>.Continuation] = []
    var starts: Int { continuations.count }
    func stream(messages: [ChatMessage], options: ChatOptions) async throws -> AsyncThrowingStream<BackendChunk, Error> {
        AsyncThrowingStream { continuations.append($0) }
    }
    func emit(_ chunk: BackendChunk, at index: Int) { continuations[index].yield(chunk) }
    func finish(_ index: Int, fail: Bool = false) {
        if fail { continuations[index].finish(throwing: ReceiptFixtureFailure()) }
        else { continuations[index].finish() }
    }
}

final class SkillReceiptControllerTests: XCTestCase {
    @MainActor private func wait(_ predicate: () -> Bool) async throws {
        for _ in 0..<200 {
            if predicate() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTFail("Synthetic receipt state did not settle")
    }
    private func started(_ backend: ReceiptFixtureBackend, _ count: Int) async throws {
        for _ in 0..<200 {
            let starts = await backend.starts
            if starts >= count { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTFail("Synthetic request did not start")
    }

    @MainActor func testReceiptLocalRoundTripFailureAndContinueNeverReuseOldState() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("receipt-\(UUID())")
        let suite = "receipt-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.set(false, forKey: ContextCompactor.autoCompactKey)
        defer {
            try? FileManager.default.removeItem(at: root)
            defaults.removePersistentDomain(forName: suite)
        }
        let archive = ChatArchive(root: root), backend = ReceiptFixtureBackend()
        let controller = ChatController(archive: archive, backend: backend, contextDefaults: defaults)
        await controller.load()
        controller.draft = "hello"; controller.send()
        try await started(backend, 1)
        let receipt = SkillInjectionReceipt(id: 1, name: "fixture", version: 1)
        await backend.emit(.text("answer"), at: 0)
        await backend.emit(.skills([receipt]), at: 0)
        await backend.finish(0)
        try await wait { !controller.isGenerating }
        XCTAssertEqual(controller.messages.last?.injectedSkills, [receipt])
        XCTAssertEqual(controller.messages.last?.content, "answer")
        await controller.flushLocalState()
        let saved = try await archive.load()
        XCTAssertEqual(saved.first?.messages.last?.injectedSkills, [receipt])

        controller.draft = "next"; controller.send()
        try await started(backend, 2)
        XCTAssertNil(controller.messages.last?.injectedSkills)
        await backend.emit(.text("prefix"), at: 1)
        await backend.emit(.skills([receipt]), at: 1)
        await backend.finish(1, fail: true)
        try await wait { !controller.isGenerating }
        XCTAssertNil(controller.messages.last?.injectedSkills)
        XCTAssertEqual(controller.messages.last?.status, .failed)
        XCTAssertNil(controller.completedReplyText)

        let replyID = try XCTUnwrap(controller.messages.last?.id)
        controller.continueResponse(replyID)
        try await started(backend, 3)
        XCTAssertNil(controller.messages.last?.injectedSkills)
        await backend.emit(.skills([receipt]), at: 2)
        try await wait { controller.messages.last?.injectedSkills == [receipt] }
        controller.stop()
        XCTAssertNil(controller.messages.last?.injectedSkills)
        controller.continueResponse(replyID)
        try await started(backend, 4)
        // A late event from the stopped same-ID request cannot label its replacement.
        await backend.emit(.skills([receipt]), at: 2)
        await backend.finish(2)
        await backend.emit(.text(" end"), at: 3)
        await backend.emit(.skills([]), at: 3)
        await backend.finish(3)
        try await wait { !controller.isGenerating }
        XCTAssertEqual(controller.messages.last?.content, "prefix end")
        XCTAssertEqual(controller.messages.last?.injectedSkills, [])
        XCTAssertEqual(controller.messages.last?.status, .complete)
        XCTAssertEqual(controller.messages.first(where: { $0.role == .assistant })?.injectedSkills, [receipt])
        await controller.flushLocalState()
    }
}
