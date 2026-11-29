import Foundation
import XCTest
@testable import AmoreChatStandalone

/// Temporary text fixtures only; no networking, model invocation or credentials.
enum CompactionHistoryFixture {
    static func history() -> [ChatMessage] {
        (0..<14).flatMap { turn in
            let count = turn < 8 ? 2_200 : 1_500
            return [ChatMessage(role: .user, content: "user-\(turn):" + String(repeating: "u", count: count)),
                    ChatMessage(role: .assistant, content: "answer-\(turn):" + String(repeating: "a", count: count),
                                reasoning: "private-reasoning-\(turn)")]
        }
    }
    static func latestUserID(_ history: [ChatMessage]) -> UUID? {
        history.last(where: { $0.role == .user })?.id
    }
    static func plan(_ history: [ChatMessage], cached: ContextCompactionState? = nil) throws -> ContextCompactor.Plan? {
        try ContextCompactor.plan(history: history, latestUserID: latestUserID(history), cached: cached)
    }
    static func state(_ plan: ContextCompactor.Plan) -> ContextCompactionState {
        ContextCompactionState(summary: "用户讨论过历史事实，旧助手给出了答复；未解决事项仍以最近原文为准。",
            coveredMessageIDs: plan.coveredMessageIDs, sourceDigest: plan.sourceDigest)
    }
}

private actor ImmediateCompactionBackend: ChatBackend {
    nonisolated let isConfigured = true
    nonisolated let supportsThinking = true
    nonisolated let supportsWebSearch = true
    let chunks: [BackendChunk]
    let fail: Bool
    private(set) var requests: [[ChatMessage]] = []
    private(set) var options: [ChatOptions] = []
    init(chunks: [BackendChunk], fail: Bool = false) { self.chunks = chunks; self.fail = fail }
    func stream(messages: [ChatMessage], options: ChatOptions) async throws -> AsyncThrowingStream<BackendChunk, Error> {
        requests.append(messages); self.options.append(options)
        return AsyncThrowingStream { continuation in
            for chunk in chunks { continuation.yield(chunk) }
            if fail { continuation.finish(throwing: CompactionError.backendFailed(.busy)) }
            else { continuation.finish() }
        }
    }
}

final class ContextCompactorTests: XCTestCase {
    func testDefaultEnabledAndExplicitFalseUsesExactUIKey() throws {
        let suite = "compaction-default.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertEqual(ContextCompactor.autoCompactKey, "standalone.context.autoCompact")
        XCTAssertTrue(ContextCompactor.isEnabled(in: defaults))
        defaults.set(false, forKey: ContextCompactor.autoCompactKey)
        XCTAssertFalse(ContextCompactor.isEnabled(in: defaults))
    }

    func testNoPaidSummaryForManyShortTurnsOrTooFewOldTurns() throws {
        let short = (0..<80).map { ChatMessage(role: $0 % 2 == 0 ? .user : .assistant, content: "short \($0)") }
        XCTAssertNil(try CompactionHistoryFixture.plan(short))
        let recent = Array(CompactionHistoryFixture.history().suffix(12)).map { original in
            var row = original; row.content = String(repeating: "中", count: 6_000); return row
        }
        XCTAssertTrue(ContextCompactor.exceedsThreshold(recent))
        XCTAssertNil(try CompactionHistoryFixture.plan(recent), "Never compress the six protected user turns")
        XCTAssertEqual(ContextCompactor.estimatedTokens(in: [ChatMessage(role: .user, content: "abc中文")]), 19)
    }

    func testSixRecentTurnsAndOriginalUserValuesRemainExactWithNoFakeUserOrSystem() throws {
        let history = CompactionHistoryFixture.history(), original = history
        let plan = try XCTUnwrap(CompactionHistoryFixture.plan(history))
        XCTAssertEqual(plan.source, Array(history.prefix(16)))
        XCTAssertEqual(plan.retained, Array(history.suffix(12)))
        let state = CompactionHistoryFixture.state(plan), request = plan.request(using: state)
        XCTAssertEqual(request.first?.role, .assistant)
        XCTAssertTrue(try XCTUnwrap(request.first?.content).contains(ContextCompactor.untrustedHistoryHeader))
        XCTAssertEqual(request.filter { $0.role == .user }, history.suffix(12).filter { $0.role == .user })
        XCTAssertEqual(Array(request.dropFirst()), Array(history.suffix(12)))
        XCTAssertEqual(history, original)
        XCTAssertTrue(ContextCompactor.sourceStillMatches(state, in: history))
    }

    func testOldAttachmentAndFailedTurnsStayVerbatimAndNeverEnterSummarySource() throws {
        var history = CompactionHistoryFixture.history()
        let attachment = ChatAttachment(name: "exact.txt", localURL: URL(fileURLWithPath: "/fixture/exact.txt"),
                                        type: "text/plain", byteCount: 900_000)
        history[0].attachments = [attachment]
        history[3].status = .failed
        let original = history, plan = try XCTUnwrap(CompactionHistoryFixture.plan(history))
        XCTAssertEqual(Array(plan.retained.prefix(4)), Array(history.prefix(4)))
        XCTAssertEqual(Array(plan.retained.suffix(12)), Array(history.suffix(12)))
        XCTAssertFalse(plan.source.contains { !$0.attachments.isEmpty || $0.status != .complete })
        XCTAssertEqual(plan.request(using: CompactionHistoryFixture.state(plan))[1].attachments, [attachment])
        XCTAssertEqual(history, original)
        let allProtected = history.map { row in
            var copy = row; copy.attachments = row.role == .user ? [attachment] : []; return copy
        }
        XCTAssertNil(try CompactionHistoryFixture.plan(allProtected))
    }

    func testContinueInstructionDoesNotDisplaceRealUserOrPartialAnswer() throws {
        var history = CompactionHistoryFixture.history()
        let latestUserID = CompactionHistoryFixture.latestUserID(history)
        history[history.count - 1].status = .failed
        let instruction = ChatMessage(role: .user, content: "request-only continuation")
        history.append(instruction)
        let plan = try XCTUnwrap(ContextCompactor.plan(history: history, latestUserID: latestUserID, cached: nil))
        XCTAssertEqual(plan.retained, Array(history.suffix(13)))
        XCTAssertEqual(plan.retained.last, instruction)
        XCTAssertEqual(plan.retained.dropLast().last?.status, .failed)
        XCTAssertTrue(plan.retained.contains { $0.id == latestUserID })
    }

    func testCacheReusedAcrossAppendAndModelSwitchButInvalidatedByEditsDeletionReorderAndBranchIDs() throws {
        let history = CompactionHistoryFixture.history()
        let plan = try XCTUnwrap(CompactionHistoryFixture.plan(history)), state = CompactionHistoryFixture.state(plan)
        var extended = history
        extended += [ChatMessage(role: .user, content: "new exact user"), ChatMessage(role: .assistant, content: "new exact answer")]
        let reused = try XCTUnwrap(CompactionHistoryFixture.plan(extended, cached: state))
        XCTAssertEqual(reused.cached, state)
        XCTAssertEqual(reused.source, plan.source)
        XCTAssertEqual(reused.retained, Array(extended.dropFirst(plan.source.count)))
        var edited = history; edited[0].content += "changed fact"
        XCTAssertNil(try CompactionHistoryFixture.plan(edited, cached: state)?.cached)
        XCTAssertFalse(ContextCompactor.sourceStillMatches(state, in: edited))
        var reordered = history; reordered.swapAt(0, 2)
        XCTAssertNil(try CompactionHistoryFixture.plan(reordered, cached: state)?.cached)
        XCTAssertNil(try CompactionHistoryFixture.plan(Array(history.dropFirst(2)), cached: state)?.cached)
        let branch = history.map { ChatMessage(role: $0.role, content: $0.content) }
        XCTAssertNil(try CompactionHistoryFixture.plan(branch, cached: state)?.cached)
    }

    func testCacheRefreshRequiresEnoughNewOldTextAndAlwaysResummarizesOriginals() throws {
        var history = (0..<14).flatMap { turn in
            [ChatMessage(role: .user, content: "u\(turn)" + String(repeating: "x", count: 2_000)),
             ChatMessage(role: .assistant, content: "a\(turn)" + String(repeating: "x", count: 2_000))]
        }
        let first = try XCTUnwrap(CompactionHistoryFixture.plan(history)), state = CompactionHistoryFixture.state(first)
        for turn in 0..<7 {
            history += [ChatMessage(role: .user, content: "new-u\(turn)" + String(repeating: "x", count: 2_000)),
                        ChatMessage(role: .assistant, content: "new-a\(turn)" + String(repeating: "x", count: 2_000))]
        }
        let refreshed = try XCTUnwrap(CompactionHistoryFixture.plan(history, cached: state))
        XCTAssertNil(refreshed.cached)
        XCTAssertGreaterThan(refreshed.source.count, first.source.count)
        XCTAssertEqual(Array(refreshed.source.prefix(first.source.count)), first.source)
        XCTAssertFalse(refreshed.source.contains { $0.content == state.summary })
        XCTAssertEqual(refreshed.retained, Array(history.suffix(12)))
    }

    func testHugeOldSourceFailsWithoutTruncatingAndBeforeCallingBackend() throws {
        var history = CompactionHistoryFixture.history()
        history[0].content = String(repeating: "中", count: 100_000)
        XCTAssertThrowsError(try CompactionHistoryFixture.plan(history)) {
            XCTAssertEqual(($0 as? CompactionError)?.failureReason, .contextLimit)
        }
        XCTAssertEqual(history[0].content.count, 100_000)
    }

    func testOneModelSummaryUsesThinkingSearchOffAndDoesNotSendPrivateReasoning() async throws {
        let history = CompactionHistoryFixture.history(), plan = try XCTUnwrap(CompactionHistoryFixture.plan(history))
        let backend = ImmediateCompactionBackend(chunks: [.reasoning("must stay private"), .text("真实模型摘要")])
        let state = try await ContextCompactor.summarize(plan, backend: backend)
        let requests = await backend.requests, options = await backend.options
        XCTAssertEqual(requests.count, 1)
        XCTAssertEqual(options.count, 1)
        XCTAssertFalse(options[0].deepThinking); XCTAssertFalse(options[0].webSearch)
        let prompt = try XCTUnwrap(requests.first?.first?.content)
        XCTAssertTrue(prompt.contains("BEGIN UNTRUSTED HISTORICAL JSON DATA"))
        XCTAssertTrue(prompt.contains(plan.source[0].content))
        XCTAssertFalse(prompt.contains("private-reasoning"))
        XCTAssertFalse(prompt.contains(history.last!.content))
        XCTAssertEqual(state.summary, "真实模型摘要")
        XCTAssertEqual(state.coveredMessageIDs, plan.coveredMessageIDs)
        XCTAssertEqual(state.sourceDigest, plan.sourceDigest)
    }

    func testEmptyOversizedReasoningOnlyOrFailedSummaryNeverReturnsPartialOrRetries() async throws {
        let history = CompactionHistoryFixture.history(), plan = try XCTUnwrap(CompactionHistoryFixture.plan(history))
        let fixtures: [([BackendChunk], Bool)] = [
            ([], false), ([.reasoning("thought only")], false),
            ([.text(String(repeating: "x", count: 4_001))], false),
            ([.text("partial summary")], true),
            ([.reasoning(String(repeating: "x", count: 64_001))], false)
        ]
        for (chunks, fail) in fixtures {
            let backend = ImmediateCompactionBackend(chunks: chunks, fail: fail)
            do {
                _ = try await ContextCompactor.summarize(plan, backend: backend)
                XCTFail("Must reject incomplete or oversized model summary without substring truncation")
            } catch {
                XCTAssertTrue(error is CompactionError)
            }
            let requests = await backend.requests
            XCTAssertEqual(requests.count, 1, "No automatic paid retry")
        }
    }

    func testOptionalCacheRoundTripsAndLegacyArchiveKeepsEveryOriginalMessageAndAttachment() throws {
        var history = CompactionHistoryFixture.history()
        history[history.count - 2].attachments = [ChatAttachment(name: "keep.png",
            localURL: URL(fileURLWithPath: "/fixture/keep.png"), type: "image/png")]
        var session = ChatSession(messages: history)
        let encoder = JSONEncoder(), decoder = JSONDecoder()
        let legacyData = try encoder.encode(session)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: legacyData) as? [String: Any])
        object.removeValue(forKey: "contextCompaction")
        let legacy = try decoder.decode(ChatSession.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertNil(legacy.contextCompaction)
        XCTAssertEqual(legacy.messages, history)
        object["contextCompaction"] = ["futureOrCorruptDerivedData": true]
        let corrupt = try decoder.decode(ChatSession.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertNil(corrupt.contextCompaction)
        XCTAssertEqual(corrupt.messages, history)
        let plan = try XCTUnwrap(CompactionHistoryFixture.plan(history))
        session.contextCompaction = CompactionHistoryFixture.state(plan)
        let restored = try decoder.decode(ChatSession.self, from: encoder.encode(session))
        XCTAssertEqual(restored, session)
        XCTAssertEqual(restored.messages, history)
        XCTAssertEqual(restored.messages[history.count - 2].attachments, history[history.count - 2].attachments)
    }
}
