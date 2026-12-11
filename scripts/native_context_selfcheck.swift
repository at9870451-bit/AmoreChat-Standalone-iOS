import Foundation

private actor SyntheticSummaryBackend: ChatBackend {
    nonisolated let isConfigured = true
    private(set) var calls = 0
    private(set) var requests: [[ChatMessage]] = []
    private(set) var modes: [ChatOptions] = []
    let result: String
    let failure: MessageFailureReason?
    init(result: String = "Invented merged background; recent originals take precedence.", failure: MessageFailureReason? = nil) {
        self.result = result; self.failure = failure
    }
    func stream(messages: [ChatMessage], options: ChatOptions) async throws -> AsyncThrowingStream<BackendChunk, Error> {
        calls += 1; requests.append(messages); modes.append(options)
        return AsyncThrowingStream { stream in
            stream.yield(.text(result))
            if let failure { stream.finish(throwing: CompactionError.backendFailed(failure)) }
            else { stream.finish() }
        }
    }
}

@main private struct NativeContextSelfCheck {
    private struct Failure: Error { let check: Int }
    private static var checks = 0
    private static func require(_ condition: Bool, _ code: Int) throws {
        checks += 1
        if !condition { throw Failure(check: code) }
    }
    private static func plan(_ history: [ChatMessage], cached: ContextCompactionState? = nil,
                             manual: Bool = false) throws -> ContextCompactor.Plan {
        var config = OperitSummaryConfig(); config.dialogueReviewEnabled = false
        guard let value = try ContextCompactor.plan(history: history,
            latestUserID: history.last(where: { $0.role == .user })?.id, cached: cached, config: config, manual: manual)
        else { throw Failure(check: 1) }
        return value
    }
    static func main() async throws {
        let started = ContinuousClock.now
        var config = OperitSummaryConfig()
        try require(config.capacity == 65_536 && !config.shouldGenerate(tokens: 45_875, users: 15), 1)
        try require(config.shouldGenerate(tokens: 45_876, users: 15) && config.shouldGenerate(tokens: 0, users: 16), 2)
        config.enableMaxContextMode = true
        try require(config.capacity == 204_800 && !config.shouldGenerate(tokens: 143_359, users: 15) && config.shouldGenerate(tokens: 143_360, users: 15), 3)
        for (text, tokens) in [("abcd", 1), ("你好abcd", 4), ("😀😀", 1), ("e\u{301}", 0)] {
            try require(ContextCompactor.estimatedTokens(text) == tokens, 4)
        }
        let base: [ChatMessage] = (0..<16).flatMap { index in
            [ChatMessage(role: .user, content: "invented-u-\(index):" + String(repeating: "u", count: 2200)),
             ChatMessage(role: .assistant, content: "invented-a-\(index):" + String(repeating: "a", count: 2200))]
        }
        let latest = ChatMessage(role: .user, content: "latest unanswered original 😀")
        let history = base + [latest], first = try plan(history), backend = SyntheticSummaryBackend()
        try require(first.source == base && first.retained == [latest], 5)
        let state = try await ContextCompactor.summarize(first, backend: backend)
        let calls = await backend.calls, modes = await backend.modes
        try require(calls == 1 && !modes[0].deepThinking && !modes[0].webSearch && modes[0].summaryInstruction != nil, 6)
        try require(try ContextCompactor.validateSource(state, in: history), 7)
        try require(first.request(using: state).first?.role == .assistant && first.request(using: state).last == latest, 8)
        try require(try plan(history, cached: state).cached == state, 9)
        var edited = history; edited[0].content += "changed original"
        try require(!(try ContextCompactor.validateSource(state, in: edited)), 10)
        var inserted = history; inserted.insert(ChatMessage(role: .assistant, content: "inserted original"), at: 1)
        try require(!(try ContextCompactor.validateSource(state, in: inserted)), 11)
        let completedLatest = ChatMessage(role: .assistant, content: "completed previous unanswered user" + String(repeating: "a", count: 2200))
        let newTurns = (0..<14).flatMap { _ in [ChatMessage(role: .user, content: "new exact user" + String(repeating: "u", count: 2200)), ChatMessage(role: .assistant, content: String(repeating: "a", count: 2200))] }
        let nextUser = ChatMessage(role: .user, content: "new sixteenth user")
        let extended = history + [completedLatest] + newTurns + [nextUser], next = try plan(extended, cached: state)
        try require(Array(extended.prefix(history.count)) == history && Array(extended.prefix(state.sourcePrefixIDs!.count).map(\.id)) == state.sourcePrefixIDs!, 23)
        try require(next.previousSummary == state && next.source == [latest, completedLatest] + newTurns && next.retained == [nextUser], 12)
        let merged = try await ContextCompactor.summarize(next, backend: backend)
        let requests = await backend.requests
        try require(requests[1][0].content.contains(state.summary) && !requests[1][0].content.contains(ContextCompactor.untrustedHistoryHeader), 13)
        try require(try ContextCompactor.validateSource(merged, in: extended), 14)
        var failures = base
        failures[3].status = .failed
        failures[0].attachments = [ChatAttachment(name: "unextracted.pdf", localURL: URL(fileURLWithPath: "/synthetic/none.pdf"), type: "application/pdf")]
        let protected = try plan(failures)
        try require(protected.retained.contains(failures[0]) && protected.retained.contains(failures[3]) && protected.coveredMessageIDs.contains(failures.last!.id), 15)
        var tooLarge = base; tooLarge[0].content = String(repeating: "中", count: 150_000)
        do { _ = try plan(tooLarge); throw Failure(check: 16) } catch CompactionError.sourceTooLarge {}
        checks += 1
        let cancelled = Task.detached {
            withUnsafeCurrentTask { $0?.cancel() }
            return try plan(base)
        }
        do { _ = try await cancelled.value; throw Failure(check: 17) } catch is CancellationError {}
        checks += 1
        for invalid in [SyntheticSummaryBackend(result: ""), SyntheticSummaryBackend(result: "partial", failure: .outputLimit),
                        SyntheticSummaryBackend(result: String(repeating: "x", count: 100_000))] {
            do { _ = try await ContextCompactor.summarize(first, backend: invalid); throw Failure(check: 18) }
            catch is CompactionError {}
            let attempts = await invalid.calls
            try require(attempts == 1, 18)
        }

        let encoder = JSONEncoder(), decoder = JSONDecoder()
        var object = try JSONSerialization.jsonObject(with: encoder.encode(state)) as! [String: Any]
        object["version"] = 1
        for key in ["lastCompactedUserID", "boundaryMessageID", "sourcePrefixIDs", "modelID"] { object.removeValue(forKey: key) }
        let legacy = try decoder.decode(ContextCompactionState.self, from: JSONSerialization.data(withJSONObject: object))
        try require(legacy.version == 1 && !(try ContextCompactor.validateSource(legacy, in: history)), 19)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("context-snapshot-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        var streaming = ChatMessage(role: .assistant, content: "partial original", status: .streaming)
        var session = ChatSession(messages: history + [streaming]); session.contextCompaction = state
        streaming.content += " complete"; streaming.status = .complete
        let descriptor = ChatArchiveSnapshot(sessions: [session], composer: .init(sessionID: session.id,
            draft: "invented unsent draft", attachments: []), reply: .init(sessionID: session.id, message: streaming))
        try require(session.messages.last?.status == .streaming && session.draft.isEmpty, 20)
        let archive = ChatArchive(root: root)
        try await archive.save(descriptor)
        let restored = try await archive.load()
        try require(restored[0].draft == "invented unsent draft" && restored[0].messages.last == streaming &&
            Array(restored[0].messages.dropLast()) == history && restored[0].contextCompaction == state, 21)
        try await archive.save([session])
        let recovery = try await archive.loadForDisplay()
        try require(recovery.recoveredInterruptedReply && recovery.sessions[0].messages.last?.status == .failed &&
            recovery.sessions[0].messages.last?.failureReason == .interrupted, 22)
        print("native_context_selfcheck checks=\(checks) passed=\(checks) policy=operit-70pct-16user sourceRows=\(first.source.count) retainedRows=\(first.retained.count) elapsed=\(started.duration(to: .now)) network=synthetic-only simulator=false")
    }
}
