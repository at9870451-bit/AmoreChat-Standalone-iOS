import Foundation
import XCTest
@testable import AmoreChatStandalone

/// All text and attachments are synthetic. These tests never call a real model.
enum CompactionHistoryFixture {
    static func history(turns: Int = 16) -> [ChatMessage] {
        (0..<turns).flatMap { turn in
            [ChatMessage(role: .user, content: "user-\(turn):" + String(repeating: "u", count: 2_200)),
             ChatMessage(role: .assistant, content: "answer-\(turn):" + String(repeating: "a", count: 2_200), reasoning: "private-reasoning-\(turn)")]
        }
    }
    static func latestUserID(_ history: [ChatMessage]) -> UUID? { history.last(where: { $0.role == .user })?.id }
    static func plan(_ history: [ChatMessage], cached: ContextCompactionState? = nil,
                     config: OperitSummaryConfig = .init(), manual: Bool = false) throws -> ContextCompactor.Plan? {
        try ContextCompactor.plan(history: history, latestUserID: latestUserID(history), cached: cached, config: config, manual: manual)
    }
    static func state(_ plan: ContextCompactor.Plan) -> ContextCompactionState {
        ContextCompactionState(summary: "Earlier user requests and completed work; recent originals take precedence.",
            coveredMessageIDs: plan.coveredMessageIDs, sourceDigest: plan.sourceDigest,
            lastCompactedUserID: plan.latestUserID, boundaryMessageID: plan.boundaryMessageID, sourcePrefixIDs: plan.sourcePrefixIDs)
    }
    static var noReview: OperitSummaryConfig { var value = OperitSummaryConfig(); value.dialogueReviewEnabled = false; return value }
}

private actor ImmediateCompactionBackend: ChatBackend {
    nonisolated let isConfigured = true
    nonisolated let supportsThinking = true
    nonisolated let supportsWebSearch = true
    let chunks: [BackendChunk]
    let failure: MessageFailureReason?
    private(set) var requests: [[ChatMessage]] = []
    private(set) var options: [ChatOptions] = []
    init(chunks: [BackendChunk], failure: MessageFailureReason? = nil) { self.chunks = chunks; self.failure = failure }
    func stream(messages: [ChatMessage], options: ChatOptions) async throws -> AsyncThrowingStream<BackendChunk, Error> {
        requests.append(messages); self.options.append(options)
        return AsyncThrowingStream { continuation in
            for chunk in chunks { continuation.yield(chunk) }
            if let failure { continuation.finish(throwing: CompactionError.backendFailed(failure)) }
            else { continuation.finish() }
        }
    }
}

final class ContextCompactorTests: XCTestCase {
    func testDefaultsAndStablePerModelConfigurationPreserveLegacyOptOut() throws {
        let suite = "summary-config.\(UUID())", defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let a = UUID(), b = UUID()
        XCTAssertTrue(OperitSummaryConfig.load(modelID: a, defaults: defaults).enableSummary)
        defaults.set(false, forKey: ContextCompactor.autoCompactKey)
        XCTAssertFalse(OperitSummaryConfig.load(modelID: a, defaults: defaults).enableSummary)
        var config = OperitSummaryConfig(); config.summaryModelID = b; config.contextLength = 96
        config.save(modelID: a, defaults: defaults)
        XCTAssertEqual(OperitSummaryConfig.load(modelID: a, defaults: defaults), config)
        XCTAssertFalse(OperitSummaryConfig.load(modelID: b, defaults: defaults).enableSummary)
    }

    func testTokenAndCountThresholdBoundariesIncludingExactSeventyPercent() {
        var config = OperitSummaryConfig()
        XCTAssertEqual(config.capacity, 65_536)
        XCTAssertFalse(config.shouldGenerate(tokens: 45_875, users: 15))
        XCTAssertTrue(config.shouldGenerate(tokens: 45_876, users: 15))
        XCTAssertTrue(config.shouldGenerate(tokens: 0, users: 16))
        config.enableMaxContextMode = true
        XCTAssertEqual(config.capacity, 204_800)
        XCTAssertFalse(config.shouldGenerate(tokens: 143_359, users: 15))
        XCTAssertTrue(config.shouldGenerate(tokens: 143_360, users: 15))
        config.enableSummaryByMessageCount = false
        XCTAssertFalse(config.shouldGenerate(tokens: 100, users: 16))
        config.enableSummary = false
        XCTAssertFalse(config.shouldGenerate(tokens: 204_800, users: 16))
    }

    func testEstimatorUsesUTF16IncludingEmojiAndCombiningMarks() {
        for (text, expected) in [("", 0), ("abcd", 1), ("a", 0), ("你好", 3), ("你好abcd", 4), ("😀😀", 1), ("e\u{301}", 0)] {
            XCTAssertEqual(ContextCompactor.estimatedTokens(text), expected, text)
        }
    }

    func testSixteenUsersTriggerButAssistantRowsNeverCountAsTurns() throws {
        let short = (0..<15).flatMap { _ in [ChatMessage(role: .user, content: "u"), ChatMessage(role: .assistant, content: "a")] }
        XCTAssertNil(try CompactionHistoryFixture.plan(short + (0..<50).map { _ in ChatMessage(role: .assistant, content: "a") }))
        XCTAssertNotNil(try CompactionHistoryFixture.plan(short + [ChatMessage(role: .user, content: "sixteenth")]))
    }

    func testLatestUnansweredUserRemainsVerbatimAndOriginalHistoryUnchanged() throws {
        let latest = ChatMessage(role: .user, content: "latest exact question 😀", attachments: [ChatAttachment(name: "latest.png", localURL: URL(fileURLWithPath: "/synthetic/latest.png"), type: "image/png")])
        let history = CompactionHistoryFixture.history() + [latest], original = history
        let plan = try XCTUnwrap(CompactionHistoryFixture.plan(history)), state = CompactionHistoryFixture.state(plan)
        XCTAssertEqual(plan.source, Array(history.dropLast()))
        XCTAssertEqual(plan.retained, [latest])
        XCTAssertEqual(plan.request(using: state).last, latest)
        XCTAssertEqual(plan.request(using: state).first?.role, .assistant)
        XCTAssertTrue(plan.request(using: state)[0].content.contains(ContextCompactor.untrustedHistoryHeader))
        XCTAssertTrue(ContextCompactor.sourceStillMatches(state, in: history))
        XCTAssertEqual(history, original)
    }

    func testManualCompactionBypassesDisabledAndThresholdButNeedsCompletedAssistant() throws {
        var config = OperitSummaryConfig(); config.enableSummary = false
        let history = CompactionHistoryFixture.history(turns: 1)
        XCTAssertNil(try CompactionHistoryFixture.plan(history, config: config))
        XCTAssertNotNil(try CompactionHistoryFixture.plan(history, config: config, manual: true))
        XCTAssertNil(try CompactionHistoryFixture.plan([history[0]], config: config, manual: true))
    }

    func testRawAndUnextractedAttachmentsAndFailedRepliesStayVerbatimWithoutBlockingLaterSource() throws {
        var history = CompactionHistoryFixture.history()
        history[0].attachments = [ChatAttachment(name: "raw.png", localURL: URL(fileURLWithPath: "/synthetic/raw.png"), type: "image/png", text: "caption")]
        history[2].attachments = [ChatAttachment(name: "missing.pdf", localURL: URL(fileURLWithPath: "/synthetic/missing.pdf"), type: "application/pdf")]
        history[4].attachments = [ChatAttachment(name: "local.bin", localURL: URL(fileURLWithPath: "/synthetic/local.bin"), type: "application/octet-stream", localOnly: true)]
        history[3].status = .failed
        let original = history, plan = try XCTUnwrap(CompactionHistoryFixture.plan(history))
        for index in [0, 2, 3, 4] {
            XCTAssertTrue(plan.retained.contains(history[index]))
            XCTAssertFalse(plan.coveredMessageIDs.contains(history[index].id))
        }
        XCTAssertTrue(plan.coveredMessageIDs.contains(history.last!.id), "An old failed reply must not permanently block later completed turns")
        XCTAssertTrue(plan.hasUncompactedOlderTurns)
        XCTAssertEqual(history, original)
    }

    func testExtractedTextMayBeCoveredButFileBytesAndAttachmentEditsInvalidateCache() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("source.txt")
        try Data("extracted original document".utf8).write(to: url)
        var history = CompactionHistoryFixture.history()
        history[0].attachments = [ChatAttachment(name: "source.txt", localURL: url, type: "text/plain")]
        let plan = try XCTUnwrap(CompactionHistoryFixture.plan(history)), state = CompactionHistoryFixture.state(plan)
        XCTAssertTrue(plan.coveredMessageIDs.contains(history[0].id))
        XCTAssertTrue(try XCTUnwrap(plan.sourceTexts[history[0].id]).contains("extracted original document"))
        XCTAssertTrue(ContextCompactor.sourceStillMatches(state, in: history))
        try Data("edited bytes".utf8).write(to: url)
        XCTAssertFalse(ContextCompactor.sourceStillMatches(state, in: history))
        try Data("extracted original document".utf8).write(to: url)
        history[0].attachments[0].text = "different extracted text"
        XCTAssertFalse(ContextCompactor.sourceStillMatches(state, in: history))
    }

    func testPrefixDigestRejectsEditDeletionReorderInsertionAndBranchButAllowsAppendAndPrivateReasoning() throws {
        let history = CompactionHistoryFixture.history()
        let state = CompactionHistoryFixture.state(try XCTUnwrap(CompactionHistoryFixture.plan(history)))
        let appended = history + [ChatMessage(role: .user, content: "new original")]
        XCTAssertEqual(try CompactionHistoryFixture.plan(appended, cached: state)?.cached, state)
        var metadata = history; metadata[0].reasoning = "private local metadata"
        XCTAssertTrue(ContextCompactor.sourceStillMatches(state, in: metadata))
        var edited = history; edited[0].content += "changed"
        var reordered = history; reordered.swapAt(0, 2)
        var inserted = history; inserted.insert(ChatMessage(role: .assistant, content: "new row"), at: 1)
        let branch = history.map { ChatMessage(role: $0.role, content: $0.content) }
        for changed in [edited, reordered, inserted, Array(history.dropFirst()), branch] {
            XCTAssertFalse(ContextCompactor.sourceStillMatches(state, in: changed))
            XCTAssertNil(try CompactionHistoryFixture.plan(changed, cached: state)?.cached)
        }
    }

    func testRefreshMergesPreviousSummaryWithOnlyNewSourceAndCountsUsersSinceBoundary() async throws {
        let firstHistory = CompactionHistoryFixture.history()
        let first = try XCTUnwrap(CompactionHistoryFixture.plan(firstHistory)), previous = CompactionHistoryFixture.state(first)
        let later = CompactionHistoryFixture.history(turns: 15)
        XCTAssertEqual(try CompactionHistoryFixture.plan(firstHistory + later, cached: previous)?.cached, previous)
        let latest = ChatMessage(role: .user, content: "sixteenth unanswered user stays exact")
        let history = firstHistory + later + [latest]
        let plan = try XCTUnwrap(CompactionHistoryFixture.plan(history, cached: previous, config: CompactionHistoryFixture.noReview))
        XCTAssertNil(plan.cached); XCTAssertEqual(plan.previousSummary, previous)
        XCTAssertEqual(plan.source, later)
        XCTAssertEqual(plan.retained, [latest])
        XCTAssertTrue(Set(previous.coveredMessageIDs).isDisjoint(with: Set(plan.source.map(\.id))))
        let backend = ImmediateCompactionBackend(chunks: [.text("One merged updated summary")])
        let state = try await ContextCompactor.summarize(plan, backend: backend)
        let requests = await backend.requests
        XCTAssertTrue(requests[0][0].content.contains(previous.summary))
        XCTAssertFalse(requests[0][0].content.contains(ContextCompactor.untrustedHistoryHeader))
        XCTAssertFalse(requests[0][0].content.contains(latest.content))
        XCTAssertEqual(state.summary, "One merged updated summary")
        XCTAssertTrue(ContextCompactor.sourceStillMatches(state, in: history))
    }

    func testIncrementalRefreshPreservesPreviousUnansweredUserAndEverySourcePrefixRow() throws {
        let base = CompactionHistoryFixture.history()
        let pending = ChatMessage(role: .user, content: "previous unanswered original")
        let firstHistory = base + [pending]
        let previous = CompactionHistoryFixture.state(try XCTUnwrap(CompactionHistoryFixture.plan(firstHistory)))
        let completed = ChatMessage(role: .assistant, content: String(repeating: "a", count: 2_200))
        let later = CompactionHistoryFixture.history(turns: 14)
        let latest = ChatMessage(role: .user, content: "sixteenth new user")
        let history = firstHistory + [completed] + later + [latest]
        let plan = try XCTUnwrap(CompactionHistoryFixture.plan(history, cached: previous))
        XCTAssertEqual(Array(history.prefix(firstHistory.count)), firstHistory)
        XCTAssertEqual(Array(plan.sourcePrefixIDs.prefix(base.count)), previous.sourcePrefixIDs)
        XCTAssertEqual(plan.previousSummary, previous)
        XCTAssertEqual(plan.source, [pending, completed] + later)
        XCTAssertEqual(plan.retained, [latest])
        XCTAssertTrue(plan.coveredMessageIDs.contains(pending.id))
        XCTAssertFalse(plan.coveredMessageIDs.contains(latest.id))
    }

    func testOversizedWholeSourceFailsWithoutTruncationOrOldestBatchFallback() throws {
        var history = CompactionHistoryFixture.history()
        history[0].content = String(repeating: "中", count: 150_000)
        XCTAssertThrowsError(try CompactionHistoryFixture.plan(history)) { XCTAssertEqual(($0 as? CompactionError)?.failureReason, .contextLimit) }
        XCTAssertEqual(history[0].content.count, 150_000)
        let huge = (0..<100).flatMap { _ in [ChatMessage(role: .user, content: String(repeating: "中", count: 1000)), ChatMessage(role: .assistant, content: String(repeating: "文", count: 1000))] }
        XCTAssertThrowsError(try CompactionHistoryFixture.plan(huge))
    }

    func testSummaryUsesDedicatedInstructionWithThinkingSearchOffAndNoPrivateReasoning() async throws {
        let history = CompactionHistoryFixture.history() + [ChatMessage(role: .user, content: "unanswered original")]
        let plan = try XCTUnwrap(CompactionHistoryFixture.plan(history, config: CompactionHistoryFixture.noReview))
        let backend = ImmediateCompactionBackend(chunks: [.reasoning("private"), .text("<think>hidden</think>真实模型摘要")])
        let state = try await ContextCompactor.summarize(plan, backend: backend)
        let requests = await backend.requests, options = await backend.options
        XCTAssertEqual(requests.count, 1)
        XCTAssertFalse(options[0].deepThinking); XCTAssertFalse(options[0].webSearch)
        XCTAssertTrue(try XCTUnwrap(options[0].summaryInstruction).contains("【核心任务状态】"))
        XCTAssertTrue(requests[0][0].content.contains(plan.source[0].content))
        XCTAssertFalse(requests[0][0].content.contains("private-reasoning"))
        XCTAssertFalse(requests[0][0].content.contains("unanswered original"))
        XCTAssertEqual(state.summary, "真实模型摘要")
    }

    func testEmptyReasoningOnlyUnclosedThinkingNonstopOversizedAndNotSmallerNeverCommitOrRetry() async throws {
        let plan = try XCTUnwrap(CompactionHistoryFixture.plan(CompactionHistoryFixture.history(), config: CompactionHistoryFixture.noReview))
        let fixtures: [([BackendChunk], MessageFailureReason?)] = [
            ([], nil), ([.reasoning("thought only")], nil), ([.text("<think>unfinished")], nil),
            ([.text("partial")], .outputLimit), ([.text("partial")], .interrupted),
            ([.text("partial")], .requestFailed), ([.text(String(repeating: "x", count: 100_000))], nil),
            ([.text(String(repeating: "x", count: ContextCompactor.maximumSummaryBytes + 1))], nil),
            ([.reasoning(String(repeating: "x", count: ContextCompactor.maximumResponseBytes + 1))], nil)
        ]
        for (chunks, failure) in fixtures {
            let backend = ImmediateCompactionBackend(chunks: chunks, failure: failure)
            do { _ = try await ContextCompactor.summarize(plan, backend: backend); XCTFail("Invalid summary must be rejected") }
            catch { XCTAssertTrue(error is CompactionError) }
            let calls = await backend.requests.count
            XCTAssertEqual(calls, 1, "Never automatically buy another attempt")
        }
    }

    func testFourSectionOverridesAndReviewToggleTitle() {
        var config = OperitSummaryConfig()
        config.sections[0].title = "自定义任务"; config.sections[0].instruction = "保留约束与下一步"
        config.sections[1].enabled = false; config.globalRules = "EXTRA RULE"
        let prompt = OperitSummaryPrompt.system(config: config, english: false)
        XCTAssertTrue(prompt.contains("【自定义任务】\n保留约束与下一步"))
        XCTAssertFalse(prompt.contains("【互动情节与设定】"))
        XCTAssertTrue(prompt.contains("【对话历程与概要】")); XCTAssertTrue(prompt.contains("EXTRA RULE"))
        XCTAssertTrue(OperitSummaryPrompt.system(config: .init(), english: true).contains("[Core Task Status]"))
        config.dialogueReviewTitle = "近期回顾"
        let rows = [ChatMessage(role: .user, content: String(repeating: "文", count: 400))]
        let review = OperitSummaryPrompt.review(rows, config: config, english: false)
        XCTAssertTrue(review.contains("【近期回顾】")); XCTAssertTrue(review.contains(" … "))
        config.dialogueReviewEnabled = false
        XCTAssertEqual(OperitSummaryPrompt.review(rows, config: config, english: false), "")
    }

    func testCancelledPlanningValidationAndSummarizeThrowWithoutBackendCall() async throws {
        let history = CompactionHistoryFixture.history(), plan = try XCTUnwrap(CompactionHistoryFixture.plan(history))
        let state = CompactionHistoryFixture.state(plan), backend = ImmediateCompactionBackend(chunks: [.text("unused")])
        let task = Task.detached { () -> Int in
            withUnsafeCurrentTask { $0?.cancel() }
            var cancelled = 0
            do { _ = try CompactionHistoryFixture.plan(history) } catch is CancellationError { cancelled += 1 } catch {}
            do { _ = try ContextCompactor.validateSource(state, in: history) } catch is CancellationError { cancelled += 1 } catch {}
            do { _ = try await ContextCompactor.summarize(plan, backend: backend) } catch is CancellationError { cancelled += 1 } catch {}
            return cancelled
        }
        let checks = await task.value, calls = await backend.requests.count
        XCTAssertEqual(checks, 3); XCTAssertEqual(calls, 0)
    }

    func testLegacySessionAndAttachmentDecodeWithoutSummaryAttemptOrExtractedText() throws {
        let attachment = ChatAttachment(name: "legacy.txt", localURL: URL(fileURLWithPath: "/synthetic/legacy.txt"), type: "text/plain")
        let session = ChatSession(messages: [ChatMessage(role: .user, content: "legacy original", attachments: [attachment])])
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(session)) as? [String: Any])
        object.removeValue(forKey: "contextCompaction")
        object.removeValue(forKey: "summaryAttemptedUserID")
        var rows = try XCTUnwrap(object["messages"] as? [[String: Any]])
        var files = try XCTUnwrap(rows[0]["attachments"] as? [[String: Any]])
        files[0].removeValue(forKey: "text")
        files[0].removeValue(forKey: "localOnly")
        rows[0]["attachments"] = files
        object["messages"] = rows
        let restored = try JSONDecoder().decode(ChatSession.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertEqual(restored.messages, session.messages)
        XCTAssertNil(restored.contextCompaction)
        XCTAssertNil(restored.summaryAttemptedUserID)
        XCTAssertNil(restored.messages[0].attachments[0].text)
    }

    func testV1OptionalOrCorruptCacheNeverLosesOriginalMessagesAndV2RoundTrips() throws {
        let history = CompactionHistoryFixture.history()
        var session = ChatSession(messages: history)
        session.contextCompaction = CompactionHistoryFixture.state(try XCTUnwrap(CompactionHistoryFixture.plan(history)))
        let encoder = JSONEncoder(), decoder = JSONDecoder()
        XCTAssertEqual(try decoder.decode(ChatSession.self, from: encoder.encode(session)), session)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: encoder.encode(session)) as? [String: Any])
        var old = try XCTUnwrap(object["contextCompaction"] as? [String: Any])
        old["version"] = 1
        for key in ["lastCompactedUserID", "boundaryMessageID", "sourcePrefixIDs", "modelID"] { old.removeValue(forKey: key) }
        object["contextCompaction"] = old
        let legacy = try decoder.decode(ChatSession.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertEqual(legacy.contextCompaction?.version, 1)
        XCTAssertEqual(legacy.messages, history)
        XCTAssertFalse(ContextCompactor.sourceStillMatches(try XCTUnwrap(legacy.contextCompaction), in: history))
        object["contextCompaction"] = ["futureOrCorruptDerivedData": true]
        let corrupt = try decoder.decode(ChatSession.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertNil(corrupt.contextCompaction); XCTAssertEqual(corrupt.messages, history)
        object.removeValue(forKey: "contextCompaction")
        let absent = try decoder.decode(ChatSession.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertNil(absent.contextCompaction); XCTAssertEqual(absent.messages, history)
    }
}
