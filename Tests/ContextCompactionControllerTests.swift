import Foundation
import XCTest
import UIKit
@testable import AmoreChatStandalone

/// No transport. An optionally held stream() deliberately ignores cancellation to
/// prove that late paid-summary completion cannot mutate another generation/chat.
private actor ControlledCompactionBackend: ChatBackend {
    nonisolated let isConfigured = true
    nonisolated let supportsThinking = true
    nonisolated let supportsWebSearch = true
    private(set) var histories: [[ChatMessage]] = []
    private(set) var options: [ChatOptions] = []
    private var continuations: [Int: AsyncThrowingStream<BackendChunk, Error>.Continuation] = [:]
    private let holdFirstStart: Bool
    private var releaseFirstStart: CheckedContinuation<Void, Never>?
    init(holdFirstStart: Bool = false) { self.holdFirstStart = holdFirstStart }
    func stream(messages: [ChatMessage], options: ChatOptions) async throws -> AsyncThrowingStream<BackendChunk, Error> {
        let index = histories.count
        histories.append(messages); self.options.append(options)
        if holdFirstStart && index == 0 {
            await withCheckedContinuation { releaseFirstStart = $0 }
        }
        return AsyncThrowingStream { continuations[index] = $0 }
    }
    func releaseHeldStart() { releaseFirstStart?.resume(); releaseFirstStart = nil }
    func emit(_ chunk: BackendChunk, at index: Int) { continuations[index]?.yield(chunk) }
    func finish(_ index: Int, fail: Bool = false) {
        if fail { continuations[index]?.finish(throwing: CompactionError.backendFailed(.busy)) }
        else { continuations[index]?.finish() }
    }
}

@MainActor private final class CompactionLease {
    var expiration: (@MainActor () -> Void)?
    var begins = 0, ends = 0
    func activity() -> ChatBackgroundActivity {
        ChatBackgroundActivity(beginTask: { [self] action in
            begins += 1; expiration = action
            return UIBackgroundTaskIdentifier(rawValue: begins)
        }, endTask: { [self] _ in ends += 1 })
    }
}

@MainActor private struct CompactionHarness {
    let controller: ChatController
    let backend: ControlledCompactionBackend
    let archive: ChatArchive
    let lease: CompactionLease
    let original: ChatSession
    let root: URL
    let suite: String
    let defaults: UserDefaults
    func cleanup() async {
        controller.stop()
        await backend.releaseHeldStart()
        await controller.flushLocalState()
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: root)
    }
}

final class ContextCompactionControllerTests: XCTestCase {
    @MainActor private func harness(enabled: Bool? = nil, holdFirstStart: Bool = false) async throws -> CompactionHarness {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("compaction-\(UUID().uuidString)")
        let archive = ChatArchive(root: root)
        let original = ChatSession(messages: CompactionHistoryFixture.history())
        try await archive.save([original])
        let suite = "compaction-controller.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        if let enabled { defaults.set(enabled, forKey: ContextCompactor.autoCompactKey) }
        let backend = ControlledCompactionBackend(holdFirstStart: holdFirstStart), lease = CompactionLease()
        let controller = ChatController(archive: archive, backend: backend, backgroundActivity: lease.activity(), contextDefaults: defaults)
        await controller.load()
        return CompactionHarness(controller: controller, backend: backend, archive: archive, lease: lease,
                                 original: original, root: root, suite: suite, defaults: defaults)
    }
    @MainActor private func wait(_ predicate: () -> Bool) async throws {
        for _ in 0..<300 {
            if predicate() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTFail("Synthetic compaction state did not settle")
    }
    @MainActor private func started(_ backend: ControlledCompactionBackend, _ count: Int) async throws {
        for _ in 0..<300 {
            let starts = await backend.histories.count
            if starts >= count { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTFail("Synthetic request did not start")
    }

    @MainActor func testSendUsesOneSummaryThenAnswerCachesLocallyAndRegenerateReusesCache() async throws {
        let fixture = try await harness(), controller = fixture.controller, backend = fixture.backend
        controller.draft = "new original question"
        XCTAssertTrue(controller.setThinking(true)); XCTAssertTrue(controller.setWebSearch(true))
        controller.send()
        try await started(backend, 1)
        XCTAssertTrue(controller.isGenerating); XCTAssertTrue(controller.isCompactingContext)
        var options = await backend.options
        XCTAssertFalse(options[0].deepThinking); XCTAssertFalse(options[0].webSearch)
        await backend.emit(.text("历史模型摘要"), at: 0); await backend.finish(0)
        try await started(backend, 2)
        XCTAssertFalse(controller.isCompactingContext)
        let histories = await backend.histories
        XCTAssertTrue(try XCTUnwrap(histories[1].first?.content).contains(ContextCompactor.untrustedHistoryHeader))
        XCTAssertEqual(histories[1].first?.role, .assistant)
        XCTAssertEqual(histories[1].last?.content, "new original question")
        options = await backend.options
        XCTAssertTrue(options[1].deepThinking); XCTAssertTrue(options[1].webSearch)
        XCTAssertEqual(Array(controller.messages.prefix(fixture.original.messages.count)), fixture.original.messages)
        await backend.emit(.text("new answer"), at: 1); await backend.finish(1)
        try await wait { !controller.isGenerating }
        await controller.flushLocalState()
        let stored = try await fixture.archive.load()
        XCTAssertEqual(stored.first?.contextCompaction?.summary, "历史模型摘要")
        XCTAssertEqual(Array(try XCTUnwrap(stored.first?.messages).prefix(fixture.original.messages.count)), fixture.original.messages)
        let export = try controller.exportSessions()
        defer { try? FileManager.default.removeItem(at: export) }
        let exported = try JSONDecoder().decode([ChatSession].self, from: Data(contentsOf: export))
        XCTAssertEqual(exported.first?.messages, controller.messages)
        XCTAssertEqual(exported.first?.contextCompaction, stored.first?.contextCompaction)
        controller.regenerate()
        try await started(backend, 3)
        let afterRegenerate = await backend.histories
        XCTAssertTrue(try XCTUnwrap(afterRegenerate[2].first?.content).contains(ContextCompactor.untrustedHistoryHeader))
        XCTAssertFalse(controller.isCompactingContext, "No second paid summary on regeneration")
        await backend.emit(.text("regenerated answer"), at: 2); await backend.finish(2)
        try await wait { !controller.isGenerating }
        let finalCount = await backend.histories.count
        XCTAssertEqual(finalCount, 3)
        XCTAssertEqual(fixture.lease.begins, 2)
        await fixture.cleanup()
    }

    @MainActor func testDisabledSettingSendsEveryOriginalRowWithNoPaidSummary() async throws {
        let fixture = try await harness(enabled: false), controller = fixture.controller, backend = fixture.backend
        controller.draft = "full history question"; controller.send()
        try await started(backend, 1)
        let histories = await backend.histories
        XCTAssertEqual(Array(histories[0].dropLast()), fixture.original.messages)
        XCTAssertEqual(histories[0].last?.content, "full history question")
        XCTAssertFalse(controller.isCompactingContext)
        await backend.emit(.text("answer"), at: 0); await backend.finish(0)
        try await wait { !controller.isGenerating }
        XCTAssertNil(controller.sessions.first?.contextCompaction)
        let starts = await backend.histories.count
        XCTAssertEqual(starts, 1)
        await fixture.cleanup()
    }

    @MainActor func testSummaryFailureDoesNotStartAnswerOrCachePartialOrEraseOriginals() async throws {
        let fixture = try await harness(), controller = fixture.controller, backend = fixture.backend
        controller.draft = "question after history"; controller.send()
        try await started(backend, 1)
        await backend.emit(.text("partial summary must not be reused"), at: 0)
        await backend.finish(0, fail: true)
        try await wait { !controller.isGenerating }
        XCTAssertFalse(controller.isCompactingContext)
        XCTAssertNil(controller.sessions.first?.contextCompaction)
        XCTAssertEqual(controller.messages.last?.status, .failed)
        XCTAssertTrue(try XCTUnwrap(controller.errorText).contains("上下文自动压缩失败"))
        XCTAssertTrue(try XCTUnwrap(controller.errorText).contains("计费"))
        let starts = await backend.histories.count
        XCTAssertEqual(starts, 1, "Failure never silently sends a reduced answer request or retries")
        await controller.flushLocalState()
        let stored = try await fixture.archive.load()
        XCTAssertEqual(Array(try XCTUnwrap(stored.first?.messages).prefix(fixture.original.messages.count)), fixture.original.messages)
        XCTAssertNil(stored.first?.contextCompaction)
        await fixture.cleanup()
    }

    @MainActor func testStopImmediatelyInvalidatesHeldSummaryThenOpenCannotReceiveLateState() async throws {
        let fixture = try await harness(holdFirstStart: true), controller = fixture.controller, backend = fixture.backend
        controller.draft = "question"; controller.send()
        try await started(backend, 1)
        XCTAssertTrue(controller.isCompactingContext)
        controller.stop()
        XCTAssertFalse(controller.isGenerating); XCTAssertFalse(controller.isCompactingContext)
        XCTAssertEqual(controller.messages.last?.failureReason, .cancelled)
        XCTAssertTrue(try XCTUnwrap(controller.errorText).contains("摘要"))
        controller.newChat()
        let newID = try XCTUnwrap(controller.currentID)
        controller.draft = "new session draft"
        await backend.releaseHeldStart()
        // Allow the deliberately noncooperative old stream() to return and unwind.
        for _ in 0..<20 { await Task.yield() }
        await controller.flushLocalState()
        XCTAssertEqual(controller.currentID, newID)
        XCTAssertEqual(controller.draft, "new session draft")
        XCTAssertTrue(controller.messages.isEmpty)
        XCTAssertNil(controller.errorText)
        XCTAssertTrue(controller.sessions.allSatisfy { $0.contextCompaction == nil })
        let starts = await backend.histories.count
        XCTAssertEqual(starts, 1)
        let stored = try await fixture.archive.load()
        XCTAssertTrue(stored.allSatisfy { $0.contextCompaction == nil })
        XCTAssertEqual(Array(try XCTUnwrap(stored.first(where: { $0.id == fixture.original.id })?.messages)
            .prefix(fixture.original.messages.count)), fixture.original.messages)
        await fixture.cleanup()
    }

    @MainActor func testExpiredHeldSummaryCannotOverwriteRetryWithSameReplyIDOrEndItsLease() async throws {
        let fixture = try await harness(holdFirstStart: true), controller = fixture.controller, backend = fixture.backend
        controller.draft = "question"; controller.send()
        try await started(backend, 1)
        let replyID = try XCTUnwrap(controller.messages.last?.id), oldExpiration = try XCTUnwrap(fixture.lease.expiration)
        oldExpiration()
        XCTAssertFalse(controller.isGenerating); XCTAssertFalse(controller.isCompactingContext)
        XCTAssertEqual(controller.messages.last?.failureReason, .backgroundExpired)
        XCTAssertEqual(fixture.lease.ends, 1)
        controller.retry()
        try await started(backend, 2)
        XCTAssertEqual(controller.messages.last?.id, replyID)
        oldExpiration()
        XCTAssertTrue(controller.isGenerating)
        await backend.releaseHeldStart()
        for _ in 0..<20 { await Task.yield() }
        XCTAssertTrue(controller.isCompactingContext)
        XCTAssertNil(controller.sessions.first?.contextCompaction)
        XCTAssertEqual(fixture.lease.ends, 1)
        await backend.emit(.text("new summary only"), at: 1); await backend.finish(1)
        try await started(backend, 3)
        await backend.emit(.text("new answer only"), at: 2); await backend.finish(2)
        try await wait { !controller.isGenerating }
        await controller.flushLocalState()
        XCTAssertEqual(controller.messages.last?.id, replyID)
        XCTAssertEqual(controller.messages.last?.content, "new answer only")
        XCTAssertEqual(controller.sessions.first?.contextCompaction?.summary, "new summary only")
        let stored = try await fixture.archive.load()
        XCTAssertEqual(stored.first?.contextCompaction?.summary, "new summary only")
        XCTAssertEqual(stored.first?.messages.last?.status, .complete)
        await fixture.cleanup()
    }

    @MainActor func testAccountTokenTransitionInvalidatesSummaryBeforeLateCompletion() async throws {
        let fixture = try await harness(holdFirstStart: true), controller = fixture.controller, backend = fixture.backend
        controller.draft = "question"; controller.send()
        try await started(backend, 1)
        controller.setServerAccessToken(nil) // Same nil is a no-op, not an account transition.
        XCTAssertTrue(controller.isGenerating)
        controller.setServerAccessToken("nonsecret-test-transition")
        XCTAssertFalse(controller.isGenerating); XCTAssertFalse(controller.isCompactingContext)
        XCTAssertEqual(controller.messages.last?.failureReason, .cancelled)
        let before = controller.messages, error = controller.errorText
        await backend.releaseHeldStart()
        for _ in 0..<20 { await Task.yield() }
        XCTAssertEqual(controller.messages, before)
        XCTAssertEqual(controller.errorText, error)
        XCTAssertNil(controller.sessions.first?.contextCompaction)
        let starts = await backend.histories.count
        XCTAssertEqual(starts, 1)
        await fixture.cleanup()
    }

    @MainActor func testContinuePreservesRealQuestionPartialAndRequestOnlyInstructionAfterSummary() async throws {
        let fixture = try await harness(), controller = fixture.controller, backend = fixture.backend
        let last = try XCTUnwrap(controller.sessions.first?.messages.last)
        let index = try XCTUnwrap(controller.sessions.firstIndex(where: { $0.id == fixture.original.id }))
        controller.sessions[index].messages[fixture.original.messages.count - 1].status = .failed
        let user = try XCTUnwrap(controller.messages.dropLast().last)
        controller.draft = "composer untouched"
        controller.continueResponse(last.id)
        try await started(backend, 1)
        await backend.emit(.text("older summary"), at: 0); await backend.finish(0)
        try await started(backend, 2)
        let histories = await backend.histories, history = histories[1]
        XCTAssertEqual(history.dropLast().last?.id, last.id)
        XCTAssertEqual(history.dropLast().last?.content, last.content)
        XCTAssertEqual(history[history.count - 3], user)
        XCTAssertEqual(history.last?.content, "请接着上一条未完成的回复继续，只补充后续内容，不要重复已输出的部分。")
        XCTAssertEqual(controller.draft, "composer untouched")
        await backend.emit(.text(" continuation"), at: 1); await backend.finish(1)
        try await wait { !controller.isGenerating }
        XCTAssertEqual(controller.messages.last?.content, last.content + " continuation")
        XCTAssertEqual(controller.messages.count, fixture.original.messages.count)
        await fixture.cleanup()
    }

    @MainActor func testReexecuteBranchCompactsOnlyBranchRequestAndKeepsOriginalSession() async throws {
        let fixture = try await harness(), controller = fixture.controller, backend = fixture.backend
        let user = try XCTUnwrap(fixture.original.messages.last(where: { $0.role == .user }))
        controller.reexecuteMessage(user.id)
        let branchID = try XCTUnwrap(controller.currentID)
        XCTAssertNotEqual(branchID, fixture.original.id)
        try await started(backend, 1)
        await backend.emit(.text("branch-only historical summary"), at: 0); await backend.finish(0)
        try await started(backend, 2)
        let histories = await backend.histories
        XCTAssertEqual(histories[1].last?.content, user.content)
        XCTAssertNotEqual(histories[1].last?.id, user.id, "Branch retains its own original IDs, not source cache IDs")
        await backend.emit(.text("branch answer"), at: 1); await backend.finish(1)
        try await wait { !controller.isGenerating }
        await controller.flushLocalState()
        let stored = try await fixture.archive.load()
        XCTAssertEqual(stored.first(where: { $0.id == fixture.original.id }), fixture.original)
        XCTAssertEqual(stored.first(where: { $0.id == branchID })?.contextCompaction?.summary, "branch-only historical summary")
        XCTAssertEqual(stored.first(where: { $0.id == branchID })?.messages.last?.content, "branch answer")
        await fixture.cleanup()
    }

    @MainActor func testDisablingDuringSummarySendsFullHistoryInsteadOfPartialAndDoesNotCache() async throws {
        let fixture = try await harness(), controller = fixture.controller, backend = fixture.backend
        controller.draft = "last original user"; controller.send()
        try await started(backend, 1)
        fixture.defaults.set(false, forKey: ContextCompactor.autoCompactKey)
        await backend.emit(.text("no longer enabled summary"), at: 0); await backend.finish(0)
        try await started(backend, 2)
        let histories = await backend.histories
        XCTAssertEqual(Array(histories[1].dropLast()), fixture.original.messages)
        XCTAssertEqual(histories[1].last?.content, "last original user")
        XCTAssertNil(controller.sessions.first?.contextCompaction)
        await backend.emit(.text("full answer"), at: 1); await backend.finish(1)
        try await wait { !controller.isGenerating }
        await fixture.cleanup()
    }
}
