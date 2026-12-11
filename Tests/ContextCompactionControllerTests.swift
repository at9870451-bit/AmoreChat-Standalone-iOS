import Foundation
import XCTest
import UIKit
@testable import AmoreChatStandalone

/// Held starts deliberately ignore cancellation, exercising generation/epoch guards.
private actor ControlledCompactionBackend: ChatBackend {
    nonisolated let isConfigured = true
    nonisolated let supportsThinking = true
    nonisolated let supportsWebSearch = true
    private(set) var histories: [[ChatMessage]] = []
    private(set) var options: [ChatOptions] = []
    private var continuations: [Int: AsyncThrowingStream<BackendChunk, Error>.Continuation] = [:]
    private let holdFirstStart: Bool
    private var held: CheckedContinuation<Void, Never>?
    init(holdFirstStart: Bool = false) { self.holdFirstStart = holdFirstStart }
    func stream(messages: [ChatMessage], options: ChatOptions) async throws -> AsyncThrowingStream<BackendChunk, Error> {
        let index = histories.count
        histories.append(messages); self.options.append(options)
        if holdFirstStart && index == 0 { await withCheckedContinuation { held = $0 } }
        return AsyncThrowingStream { continuations[index] = $0 }
    }
    func releaseHeldStart() { held?.resume(); held = nil }
    func emit(_ text: String, at index: Int = 0) { continuations[index]?.yield(.text(text)) }
    func finish(_ index: Int = 0, failure: MessageFailureReason? = nil) {
        if let failure { continuations[index]?.finish(throwing: CompactionError.backendFailed(failure)) }
        else { continuations[index]?.finish() }
    }
    func closeAll() {
        releaseHeldStart()
        for value in continuations.values { value.finish() }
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
    let main: ControlledCompactionBackend
    let summary: ControlledCompactionBackend
    let archive: ChatArchive
    let lease: CompactionLease
    let original: ChatSession
    let root: URL
    let suite: String
    let defaults: UserDefaults
    func cleanup() async {
        controller.stop(); controller.cancelContextSummary()
        await main.closeAll(); await summary.closeAll()
        await controller.flushLocalState()
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: root)
    }
}

final class ContextCompactionControllerTests: XCTestCase {
    private struct Timeout: Error {}
    @MainActor private func harness(enabled: Bool = true, holdSummary: Bool = false) async throws -> CompactionHarness {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("summary-\(UUID())")
        let archive = ChatArchive(root: root), original = ChatSession(messages: CompactionHistoryFixture.history())
        try await archive.save([original])
        let suite = "summary-controller.\(UUID())", defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        var config = CompactionHistoryFixture.noReview; config.enableSummary = enabled
        config.save(modelID: OperitSummaryConfig.injectedModelID, defaults: defaults)
        let main = ControlledCompactionBackend(), summary = ControlledCompactionBackend(holdFirstStart: holdSummary)
        let lease = CompactionLease(), catalog = ModelCatalog(defaults: defaults)
        let controller = ChatController(archive: archive, backend: main, catalog: catalog,
            backgroundActivity: lease.activity(), contextDefaults: defaults, summaryBackend: summary)
        await controller.load()
        return CompactionHarness(controller: controller, main: main, summary: summary, archive: archive, lease: lease,
            original: original, root: root, suite: suite, defaults: defaults)
    }
    @MainActor private func wait(_ predicate: () -> Bool) async throws {
        for _ in 0..<500 {
            if predicate() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTFail("Synthetic state failed to settle"); throw Timeout()
    }
    @MainActor private func started(_ backend: ControlledCompactionBackend, _ count: Int = 1) async throws {
        for _ in 0..<500 {
            let calls = await backend.histories.count
            if calls >= count { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTFail("Synthetic request failed to start"); throw Timeout()
    }
    @MainActor private func send(_ f: CompactionHarness) async throws {
        f.controller.draft = "latest exact unanswered user 😀"
        f.controller.send()
        try await started(f.main)
        try await started(f.summary)
    }
    @MainActor private func finishMain(_ f: CompactionHarness, at index: Int = 0, text: String = "main answer") async throws {
        await f.main.emit(text, at: index); await f.main.finish(index)
        try await wait { !f.controller.isGenerating }
    }

    @MainActor func testSendStartsMainWithoutWaitingThenCachesForNextRequestAndRegenerateOnlyReuses() async throws {
        let f = try await harness(), c = f.controller
        XCTAssertTrue(c.setThinking(true)); XCTAssertTrue(c.setWebSearch(true))
        try await send(f)
        let mainRequests = await f.main.histories, mainOptions = await f.main.options, summaryOptions = await f.summary.options
        XCTAssertEqual(Array(mainRequests[0].dropLast()), f.original.messages)
        XCTAssertEqual(mainRequests[0].last?.content, "latest exact unanswered user 😀")
        XCTAssertTrue(mainOptions[0].deepThinking); XCTAssertTrue(mainOptions[0].webSearch)
        XCTAssertFalse(summaryOptions[0].deepThinking); XCTAssertFalse(summaryOptions[0].webSearch)
        try await finishMain(f)
        XCTAssertTrue(c.isCompactingContext, "Main completion cannot clear independent summary state")
        await f.summary.emit("historical summary"); await f.summary.finish()
        try await wait { !c.isCompactingContext }
        XCTAssertEqual(c.currentContextSummary?.summary, "historical summary")
        XCTAssertEqual(Array(c.messages.prefix(f.original.messages.count)), f.original.messages)
        await c.flushLocalState()
        let stored = try await f.archive.load()
        XCTAssertEqual(stored.first?.contextCompaction, c.currentContextSummary)
        let export = try c.exportSessions()
        defer { try? FileManager.default.removeItem(at: export) }
        XCTAssertEqual(try JSONDecoder().decode([ChatSession].self, from: Data(contentsOf: export)).first?.messages, c.messages)
        c.regenerate(); try await started(f.main, 2)
        let requests = await f.main.histories
        XCTAssertTrue(requests[1][0].content.contains(ContextCompactor.untrustedHistoryHeader))
        XCTAssertEqual(requests[1].last, mainRequests[0].last)
        let calls = await f.summary.histories.count
        XCTAssertEqual(calls, 1)
        try await finishMain(f, at: 1)
        await f.cleanup()
    }

    @MainActor func testDisabledSendsEveryOriginalAndManualActionCanStillSummarize() async throws {
        let f = try await harness(enabled: false), c = f.controller
        c.draft = "full question"; c.send(); try await started(f.main)
        let histories = await f.main.histories
        XCTAssertEqual(Array(histories[0].dropLast()), f.original.messages)
        try await finishMain(f)
        let automatic = await f.summary.histories.count
        XCTAssertEqual(automatic, 0)
        c.compactContextNow(); try await started(f.summary)
        await f.summary.emit("manual summary"); await f.summary.finish()
        try await wait { !c.isCompactingContext }
        XCTAssertEqual(c.currentContextSummary?.summary, "manual summary")
        await f.cleanup()
    }

    @MainActor func testSummaryFailureLeavesOldCacheAndMainReplyContinuesWithoutRetryButNewSendMayTry() async throws {
        let f = try await harness(), c = f.controller
        let old = CompactionHistoryFixture.state(try XCTUnwrap(CompactionHistoryFixture.plan(f.original.messages)))
        c.sessions[0].contextCompaction = old
        // Enough new users after the existing boundary to refresh it.
        c.sessions[0].messages += CompactionHistoryFixture.history(turns: 15)
        try await send(f)
        await f.summary.emit("partial must not replace old summary"); await f.summary.finish(failure: .busy)
        try await wait { !c.isCompactingContext }
        XCTAssertTrue(c.isGenerating)
        XCTAssertEqual(c.currentContextSummary, old)
        XCTAssertTrue(c.contextSummaryStatus.contains("不自动重试"))
        try await finishMain(f)
        XCTAssertEqual(c.messages.last?.status, .complete)
        c.regenerate(); try await started(f.main, 2)
        try await finishMain(f, at: 1)
        let afterRetry = await f.summary.histories.count
        XCTAssertEqual(afterRetry, 1)
        c.draft = "a new normal send"; c.send()
        try await started(f.main, 3); try await started(f.summary, 2)
        await f.summary.emit("updated merged summary", at: 1); await f.summary.finish(1)
        try await wait { !c.isCompactingContext }
        XCTAssertEqual(c.currentContextSummary?.summary, "updated merged summary")
        try await finishMain(f, at: 2)
        await f.cleanup()
    }

    @MainActor func testCancelSummaryDoesNotStopMainAndLateHeldStartCannotCommit() async throws {
        let f = try await harness(holdSummary: true), c = f.controller
        try await send(f)
        c.cancelContextSummary()
        XCTAssertTrue(c.isGenerating); XCTAssertFalse(c.isCompactingContext)
        await f.summary.releaseHeldStart()
        await f.summary.emit("late cancelled summary"); await f.summary.finish()
        try await finishMain(f)
        for _ in 0..<20 { await Task.yield() }
        XCTAssertNil(c.currentContextSummary)
        XCTAssertEqual(c.messages.last?.content, "main answer")
        XCTAssertEqual(c.messages.last?.status, .complete)
        await f.cleanup()
    }

    @MainActor func testClearWhileSummaryRunsDiscardsLateResultAndPreservesMainSnapshot() async throws {
        let f = try await harness(holdSummary: true), c = f.controller
        let old = CompactionHistoryFixture.state(try XCTUnwrap(CompactionHistoryFixture.plan(f.original.messages)))
        c.sessions[0].contextCompaction = old
        c.sessions[0].messages += CompactionHistoryFixture.history(turns: 15)
        try await send(f)
        let before = await f.main.histories
        c.clearContextSummary()
        XCTAssertNil(c.currentContextSummary); XCTAssertTrue(c.isGenerating)
        await f.summary.releaseHeldStart(); await f.summary.emit("late after clear"); await f.summary.finish()
        try await finishMain(f)
        for _ in 0..<20 { await Task.yield() }
        XCTAssertNil(c.currentContextSummary)
        let after = await f.main.histories
        XCTAssertEqual(before, after)
        XCTAssertTrue(before[0][0].content.contains(old.summary))
        await f.cleanup()
    }

    @MainActor func testNewGenerationCancelsOlderSummaryAndRetryCannotBuyAnother() async throws {
        let f = try await harness(holdSummary: true), c = f.controller
        try await send(f)
        await f.main.emit("partial reply"); await f.main.finish(failure: .interrupted)
        try await wait { !c.isGenerating }
        c.retry(); try await started(f.main, 2)
        XCTAssertFalse(c.isCompactingContext)
        await f.summary.releaseHeldStart(); await f.summary.emit("obsolete summary"); await f.summary.finish()
        try await finishMain(f, at: 1, text: "retry answer")
        for _ in 0..<20 { await Task.yield() }
        XCTAssertNil(c.currentContextSummary)
        let calls = await f.summary.histories.count
        XCTAssertEqual(calls, 1)
        XCTAssertEqual(c.messages.last?.content, "retry answer")
        await f.cleanup()
    }

    @MainActor func testStopAfterMainCompletesCancelsIndependentSummaryAndRejectsLateResult() async throws {
        let f = try await harness(holdSummary: true), c = f.controller
        try await send(f); try await finishMain(f)
        XCTAssertTrue(c.isCompactingContext)
        let originalMessages = c.messages
        c.stop()
        XCTAssertFalse(c.isGenerating); XCTAssertFalse(c.isCompactingContext)
        await f.summary.releaseHeldStart(); await f.summary.emit("late stopped summary"); await f.summary.finish()
        for _ in 0..<30 { await Task.yield() }
        XCTAssertNil(c.currentContextSummary)
        XCTAssertEqual(c.messages, originalMessages)
        await f.cleanup()
    }

    @MainActor func testStopAndOldBackgroundExpirationCannotCancelNewRetryLease() async throws {
        let f = try await harness(holdSummary: true), c = f.controller
        try await send(f)
        let oldExpiration = try XCTUnwrap(f.lease.expiration), replyID = try XCTUnwrap(c.messages.last?.id)
        oldExpiration()
        XCTAssertFalse(c.isGenerating); XCTAssertFalse(c.isCompactingContext)
        XCTAssertEqual(c.messages.last?.failureReason, .backgroundExpired)
        c.retry(); try await started(f.main, 2)
        oldExpiration()
        XCTAssertTrue(c.isGenerating)
        await f.summary.releaseHeldStart(); await f.summary.finish()
        try await finishMain(f, at: 1)
        XCTAssertEqual(c.messages.last?.id, replyID)
        XCTAssertEqual(f.lease.begins, 2); XCTAssertEqual(f.lease.ends, 2)
        let calls = await f.summary.histories.count
        XCTAssertEqual(calls, 1)
        await f.cleanup()
    }

    @MainActor func testNewChatOpenAndDeleteAllRejectLateSummaryAfterMainCompleted() async throws {
        for action in 0..<3 {
            let f = try await harness(holdSummary: true), c = f.controller
            try await send(f); try await finishMain(f)
            switch action {
            case 0: c.newChat()
            case 1:
                c.newChat(); c.open(f.original.id)
            default: c.deleteAllSessions()
            }
            await f.summary.releaseHeldStart(); await f.summary.emit("late other session"); await f.summary.finish()
            for _ in 0..<30 { await Task.yield() }
            XCTAssertTrue(c.sessions.allSatisfy { $0.contextCompaction == nil })
            if action == 2 { XCTAssertTrue(c.sessions.isEmpty) }
            else { XCTAssertEqual(Array(try XCTUnwrap(c.sessions.first(where: { $0.id == f.original.id })).messages.prefix(f.original.messages.count)), f.original.messages) }
            await f.cleanup()
        }
    }

    @MainActor func testEditingSourceInvalidatesInflightAndCachedSummary() async throws {
        let f = try await harness(holdSummary: true), c = f.controller
        try await send(f); try await finishMain(f)
        c.editUserMessage(f.original.messages[0].id, content: "edited source")
        XCTAssertFalse(c.isCompactingContext)
        await f.summary.releaseHeldStart(); await f.summary.emit("summary of old source"); await f.summary.finish()
        for _ in 0..<30 { await Task.yield() }
        XCTAssertNil(c.currentContextSummary)
        XCTAssertEqual(c.messages.first?.content, "edited source")
        XCTAssertEqual(c.messages.count, 1)
        await f.cleanup()
    }

    @MainActor func testAccountEpochTransitionCancelsSummaryEvenAfterMainCompleted() async throws {
        let f = try await harness(holdSummary: true), c = f.controller
        let first = authorization(userID: 1, generation: 1), next = authorization(userID: 1, generation: 2)
        c.setServerChatAuthorization(first)
        try await send(f); try await finishMain(f)
        c.setServerChatAuthorization(next)
        XCTAssertFalse(c.isCompactingContext)
        await f.summary.releaseHeldStart(); await f.summary.emit("old epoch summary"); await f.summary.finish()
        for _ in 0..<30 { await Task.yield() }
        XCTAssertNil(c.currentContextSummary)
        XCTAssertEqual(c.messages.last?.content, "main answer")
        await f.cleanup()
    }

    @MainActor func testSameAccountTokenRenewalWithStableEpochDoesNotCancelSummaryOrMain() async throws {
        let f = try await harness(), c = f.controller
        c.setServerChatAuthorization(authorization(userID: 1, generation: 7, token: "synthetic-before"))
        try await send(f)
        c.setServerChatAuthorization(authorization(userID: 1, generation: 7, token: "synthetic-renewed"))
        XCTAssertTrue(c.isGenerating); XCTAssertTrue(c.isCompactingContext)
        await f.summary.emit("stable account summary"); await f.summary.finish()
        try await wait { !c.isCompactingContext }
        XCTAssertEqual(c.currentContextSummary?.summary, "stable account summary")
        try await finishMain(f)
        await f.cleanup()
    }

    @MainActor func testLegacyTokenTransitionCancelsBothStreamsButSameTokenIsNoop() async throws {
        let f = try await harness(holdSummary: true), c = f.controller
        try await send(f)
        c.setServerAccessToken(nil)
        XCTAssertTrue(c.isGenerating); XCTAssertTrue(c.isCompactingContext)
        c.setServerAccessToken("synthetic-transition")
        XCTAssertFalse(c.isGenerating); XCTAssertFalse(c.isCompactingContext)
        XCTAssertEqual(c.messages.last?.failureReason, .cancelled)
        let before = c.messages
        await f.summary.releaseHeldStart(); await f.summary.emit("obsolete"); await f.summary.finish()
        for _ in 0..<30 { await Task.yield() }
        XCTAssertEqual(c.messages, before); XCTAssertNil(c.currentContextSummary)
        await f.cleanup()
    }

    @MainActor func testContinueAndReexecuteNeverTriggerSummaryAndPreserveOriginals() async throws {
        let f = try await harness(), c = f.controller
        let last = try XCTUnwrap(c.messages.last), user = f.original.messages[f.original.messages.count - 2]
        c.sessions[0].messages[c.messages.count - 1].status = .failed
        c.draft = "unsent composer"
        c.continueResponse(last.id); try await started(f.main)
        let histories = await f.main.histories, history = histories[0]
        XCTAssertEqual(history.dropLast().last?.content, last.content)
        XCTAssertEqual(history[history.count - 3], user)
        XCTAssertEqual(history.last?.content, "请接着上一条未完成的回复继续，只补充后续内容，不要重复已输出的部分。")
        XCTAssertEqual(c.draft, "unsent composer")
        try await finishMain(f, text: " continuation")
        XCTAssertEqual(c.messages.last?.content, last.content + " continuation")
        c.reexecuteMessage(user.id); try await started(f.main, 2)
        XCTAssertNotEqual(c.currentID, f.original.id)
        let branched = await f.main.histories
        XCTAssertEqual(branched[1].last?.content, user.content)
        XCTAssertNotEqual(branched[1].last?.id, user.id)
        try await finishMain(f, at: 1)
        let calls = await f.summary.histories.count
        XCTAssertEqual(calls, 0)
        XCTAssertEqual(Array(try XCTUnwrap(c.sessions.first(where: { $0.id == f.original.id })).messages.dropLast()), Array(f.original.messages.dropLast()))
        await f.cleanup()
    }

    @MainActor func testDisablingSettingCancelsSummaryWhileMainRunsWithCapturedOriginalHistory() async throws {
        let f = try await harness(holdSummary: true), c = f.controller
        try await send(f)
        var config = c.summaryConfiguration(for: c.summarySettingsModelID); config.enableSummary = false
        c.updateSummaryConfiguration(config, for: c.summarySettingsModelID)
        XCTAssertTrue(c.isGenerating); XCTAssertFalse(c.isCompactingContext)
        await f.summary.releaseHeldStart(); await f.summary.emit("disabled summary"); await f.summary.finish()
        try await finishMain(f)
        let requests = await f.main.histories
        XCTAssertEqual(Array(requests[0].dropLast()), f.original.messages)
        XCTAssertNil(c.currentContextSummary)
        await f.cleanup()
    }

    private func authorization(userID: Int64, generation: UInt64, token: String = "synthetic-only") -> ServerChatAuthorization {
        ServerChatAuthorization(identity: .init(userID: userID, generation: generation),
            accessToken: { token }, recoverAfterRejection: { _ in token })
    }
}
