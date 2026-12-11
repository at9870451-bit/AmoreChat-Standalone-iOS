import Foundation
import CryptoKit

private actor SyntheticSummaryBackend: ChatBackend {
    nonisolated let isConfigured = true
    private(set) var calls = 0
    private(set) var counts: [Int] = []
    private(set) var modes: [ChatOptions] = []
    func stream(messages: [ChatMessage], options: ChatOptions) async throws -> AsyncThrowingStream<BackendChunk, Error> {
        calls += 1; counts.append(messages.count); modes.append(options)
        return AsyncThrowingStream { stream in
            stream.yield(.text("Invented earlier background; follow the recent original messages."))
            stream.finish()
        }
    }
}

@main private struct NativeContextSelfCheck {
    private struct Failure: Error { let check: Int }
    private struct Row: Encodable { let id: UUID; let role: ChatRole; let content: String; let status: MessageStatus }
    private static func require(_ condition: Bool, _ code: Int) throws { if !condition { throw Failure(check: code) } }
    private static func plan(_ history: [ChatMessage], cached: ContextCompactionState? = nil) throws -> ContextCompactor.Plan {
        guard let value = try ContextCompactor.plan(history: history,
            latestUserID: history.last(where: { $0.role == .user })?.id, cached: cached) else { throw Failure(check: 1) }
        return value
    }
    static func main() async throws {
        let started = ContinuousClock.now
        let base: [ChatMessage] = (0..<14).flatMap { index in
            let size = index < 8 ? 2200 : 1500
            return [ChatMessage(role: .user, content: "invented-u-\(index):" + String(repeating: "u", count: size)),
                    ChatMessage(role: .assistant, content: "invented-a-\(index):" + String(repeating: "a", count: size))]
        }
        let first = try plan(base)
        try require(first.source == Array(base.prefix(16)) && first.retained == Array(base.suffix(12)), 2)
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(first.source.map { Row(id: $0.id, role: $0.role, content: $0.content, status: $0.status) })
        let oldDigest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        try require(first.sourceDigest == oldDigest, 3)
        let backend = SyntheticSummaryBackend()
        let state = try await ContextCompactor.summarize(first, backend: backend)
        let calls = await backend.calls, modes = await backend.modes
        try require(calls == 1 && !modes[0].deepThinking && !modes[0].webSearch, 4)
        try require(try ContextCompactor.validateSource(state, in: base), 5)
        try require(first.request(using: state).first?.role == .assistant &&
            Array(first.request(using: state).dropFirst()) == Array(base.suffix(12)), 6)
        var object = try JSONSerialization.jsonObject(with: encoder.encode(state)) as! [String: Any]
        object.removeValue(forKey: "lastCompactedUserID")
        let legacy = try JSONDecoder().decode(ContextCompactionState.self,
            from: JSONSerialization.data(withJSONObject: object))
        try require(legacy.lastCompactedUserID == nil && (try ContextCompactor.validateSource(legacy, in: base)), 7)
        var edited = base; edited[0].content += "changed original"
        try require(!(try ContextCompactor.validateSource(state, in: edited)), 8)
        let cached = try plan(base, cached: state)
        try require(cached.cached == state, 9)

        let huge: [ChatMessage] = (0..<120).flatMap { index in
            [ChatMessage(role: .user, content: "u\(index)" + String(repeating: "中", count: 1000)),
             ChatMessage(role: .assistant, content: "a\(index)" + String(repeating: "文", count: 1000))]
        }
        let batch = try plan(huge)
        try require(batch.hasUncompactedOlderTurns && batch.source == Array(huge.prefix(batch.source.count)), 10)
        try require(ContextCompactor.estimatedTokens(in: batch.source) <= ContextCompactor.maximumSourceTokens &&
            batch.retained == Array(huge.dropFirst(batch.source.count)), 11)
        let batchState = try await ContextCompactor.summarize(batch, backend: backend)
        try require(try ContextCompactor.validateSource(batchState, in: huge), 12)
        try require(try plan(huge, cached: batchState).cached == batchState, 13)
        let extended = huge + [ChatMessage(role: .user, content: "a subsequent invented question"),
                               ChatMessage(role: .assistant, content: "a subsequent invented response")]
        let next = try plan(extended, cached: batchState)
        try require(next.cached == nil && next.previousSummary == batchState &&
            Set(next.source.map(\.id)).isDisjoint(with: Set(batchState.coveredMessageIDs)), 14)
        let nextState = try await ContextCompactor.summarize(next, backend: backend)
        try require(try ContextCompactor.validateSource(nextState, in: extended), 15)
        let covered = Set(nextState.coveredMessageIDs)
        try require(next.retained == extended.filter { !covered.contains($0.id) } &&
            Array(next.retained.suffix(12)) == Array(extended.suffix(12)), 16)
        var tooLarge = base; tooLarge[0].content = String(repeating: "中", count: 100_000)
        do { _ = try plan(tooLarge); throw Failure(check: 17) }
        catch CompactionError.sourceTooLarge {}
        let cancelled = Task.detached { try Task.checkCancellation(); return try plan(huge) }
        cancelled.cancel()
        do { _ = try await cancelled.value; throw Failure(check: 18) }
        catch is CancellationError {}

        let root = FileManager.default.temporaryDirectory.appendingPathComponent("context-snapshot-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        var streaming = ChatMessage(role: .assistant, content: "partial original", status: .streaming)
        let session = ChatSession(messages: base + [streaming])
        streaming.content += " complete"; streaming.status = .complete
        let descriptor = ChatArchiveSnapshot(sessions: [session], composer: .init(sessionID: session.id,
            draft: "invented unsent draft", attachments: []), reply: .init(sessionID: session.id, message: streaming))
        try require(session.messages.last?.status == .streaming && session.draft.isEmpty, 19)
        let archive = ChatArchive(root: root)
        try await archive.save(descriptor)
        let restored = try await archive.load()
        try require(restored[0].draft == "invented unsent draft" && restored[0].messages.last == streaming &&
            Array(restored[0].messages.dropLast()) == base, 20)
        try await archive.save([session])
        let recovery = try await archive.loadForDisplay()
        try require(recovery.recoveredInterruptedReply && recovery.sessions[0].messages.last?.status == .failed &&
            recovery.sessions[0].messages.last?.failureReason == .interrupted, 21)
        print("native_context_selfcheck checks=21 passed=21 oldestBatchRows=\(batch.source.count) originalRows=\(huge.count) retainedRows=\(batch.retained.count) elapsed=\(started.duration(to: .now)) network=synthetic-only simulator=false")
    }
}
