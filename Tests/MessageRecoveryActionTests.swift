import Foundation
import XCTest
import UIKit
@testable import AmoreChatStandalone

private struct RecoveryFailure: Error, ChatFailureClassifying {
    let failureReason: MessageFailureReason
}

/// Only local continuations and temporary archives: no URLSession or credentials.
private actor RecoveryBackend: ChatBackend {
    nonisolated let isConfigured = true
    nonisolated let supportsThinking = true
    nonisolated let supportsWebSearch = true
    private(set) var histories: [[ChatMessage]] = []
    private(set) var options: [ChatOptions] = []
    private var continuations: [AsyncThrowingStream<BackendChunk, Error>.Continuation] = []
    var starts: Int { histories.count }
    func stream(messages: [ChatMessage], options: ChatOptions) async throws -> AsyncThrowingStream<BackendChunk, Error> {
        histories.append(messages)
        self.options.append(options)
        return AsyncThrowingStream { continuations.append($0) }
    }
    func emit(_ chunk: BackendChunk, at index: Int) { continuations[index].yield(chunk) }
    func finish(_ index: Int, failure: MessageFailureReason? = nil) {
        if let failure { continuations[index].finish(throwing: RecoveryFailure(failureReason: failure)) }
        else { continuations[index].finish() }
    }
}

@MainActor private final class RecoveryLease {
    var expiration: (@MainActor () -> Void)?
    private var count = 0
    func activity() -> ChatBackgroundActivity {
        ChatBackgroundActivity(beginTask: { [self] action in
            count += 1
            expiration = action
            return UIBackgroundTaskIdentifier(rawValue: count)
        }, endTask: { _ in })
    }
}

final class MessageRecoveryActionTests: XCTestCase {
    @MainActor private func wait(_ predicate: () -> Bool) async throws {
        for _ in 0..<200 {
            if predicate() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTFail("Synthetic recovery state did not settle")
    }
    @MainActor private func started(_ backend: RecoveryBackend, _ count: Int) async throws {
        for _ in 0..<200 {
            let starts = await backend.starts
            if starts >= count { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTFail("Synthetic request did not start")
    }
    private func root() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("recovery-\(UUID().uuidString)")
    }

    @MainActor func testPartialContinueRepeatedFailuresKeepPrefixSourcesReasoningAndCurrentOptions() async throws {
        let root = root()
        defer { try? FileManager.default.removeItem(at: root) }
        let archive = ChatArchive(root: root), backend = RecoveryBackend()
        let controller = ChatController(archive: archive, backend: backend)
        await controller.load()
        controller.draft = "first user"; controller.send()
        try await started(backend, 1)
        await backend.emit(.text("previous context"), at: 0); await backend.finish(0)
        try await wait { !controller.isGenerating }
        controller.draft = "second user"; controller.send()
        try await started(backend, 2)
        let oldSource = WebSource(url: "https://example.invalid/old", title: "old")
        let newSource = WebSource(url: "https://example.invalid/new", title: "new")
        await backend.emit(.reasoning("old thought"), at: 1)
        await backend.emit(.sources([oldSource]), at: 1)
        await backend.emit(.text("prefix"), at: 1)
        await backend.finish(1, failure: .outputLimit)
        try await wait { !controller.isGenerating }
        let old = try XCTUnwrap(controller.messages.last)
        controller.draft = "untouched draft"
        XCTAssertTrue(controller.setThinking(true)); XCTAssertTrue(controller.setWebSearch(true))
        XCTAssertTrue(controller.canContinueResponse(old.id))
        controller.continueResponse(old.id)
        controller.continueResponse(old.id) // Busy duplicate must not create a request.
        controller.reexecuteMessage(controller.messages[0].id)
        XCTAssertEqual(controller.messages.last?.content, "prefix")
        XCTAssertEqual(controller.messages.last?.status, .streaming)
        XCTAssertNil(controller.messages.last?.failureReason)
        try await started(backend, 3)
        let histories = await backend.histories, options = await backend.options
        XCTAssertEqual(histories[2].map(\.content), ["first user", "previous context", "second user", "prefix", "请接着上一条未完成的回复继续，只补充后续内容，不要重复已输出的部分。"])
        XCTAssertTrue(options[2].deepThinking); XCTAssertTrue(options[2].webSearch)
        XCTAssertEqual(controller.messages.last?.thinkingRequested, false)
        await backend.emit(.reasoning(" new thought"), at: 2)
        await backend.emit(.sources([oldSource, newSource]), at: 2)
        await backend.emit(.text(" middle"), at: 2)
        await backend.finish(2, failure: .busy)
        try await wait { !controller.isGenerating }
        XCTAssertEqual(controller.messages.last?.content, "prefix middle")
        XCTAssertEqual(controller.messages.last?.failureReason, .busy)
        XCTAssertNil(controller.completedReplyText)
        controller.continueResponse(old.id)
        try await started(backend, 4)
        let latestHistory = await backend.histories
        XCTAssertEqual(latestHistory[3].dropLast().last?.content, "prefix middle")
        await backend.emit(.text(" end"), at: 3); await backend.finish(3)
        try await wait { !controller.isGenerating }
        let reply = try XCTUnwrap(controller.messages.last)
        XCTAssertEqual(reply.id, old.id); XCTAssertEqual(reply.createdAt, old.createdAt)
        XCTAssertEqual(reply.content, "prefix middle end")
        XCTAssertEqual(reply.reasoning, "old thought new thought")
        XCTAssertEqual(reply.sources, [oldSource, newSource])
        XCTAssertEqual(reply.thinkingRequested, old.thinkingRequested)
        XCTAssertEqual(reply.status, .complete); XCTAssertNil(reply.failureReason)
        XCTAssertEqual(controller.completedReplyText, reply.content)
        XCTAssertEqual(controller.messages.count, 4)
        XCTAssertEqual(controller.draft, "untouched draft")
        await controller.flushLocalState()
        let stored = try await archive.load()
        XCTAssertEqual(stored.first?.messages.last, reply)
        XCTAssertEqual(stored.first?.draft, "untouched draft")
    }

    @MainActor func testEmptyFailureAndCompleteLoadingBusyGuards() async throws {
        let root = root()
        defer { try? FileManager.default.removeItem(at: root) }
        let backend = RecoveryBackend()
        let controller = ChatController(archive: ChatArchive(root: root), backend: backend)
        await controller.load()
        controller.draft = "question"; controller.send()
        try await started(backend, 1)
        let userID = try XCTUnwrap(controller.messages.first?.id)
        let replyID = try XCTUnwrap(controller.messages.last?.id)
        XCTAssertFalse(controller.canContinueResponse(replyID))
        XCTAssertFalse(controller.canReexecuteMessage(userID))
        await backend.finish(0, failure: .busy)
        try await wait { !controller.isGenerating }
        controller.isLoading = true
        XCTAssertFalse(controller.canContinueResponse(replyID)); XCTAssertFalse(controller.canReexecuteMessage(userID))
        controller.continueResponse(replyID); controller.reexecuteMessage(userID)
        XCTAssertEqual(controller.sessions.count, 1)
        controller.isLoading = false
        XCTAssertFalse(controller.canContinueResponse(userID)); XCTAssertFalse(controller.canReexecuteMessage(replyID))
        XCTAssertFalse(controller.canReexecuteMessage(UUID()))
        controller.continueResponse(replyID)
        try await started(backend, 2)
        let histories = await backend.histories
        XCTAssertEqual(histories[1].map(\.content), ["question"])
        await backend.emit(.text("answer"), at: 1); await backend.finish(1)
        try await wait { !controller.isGenerating }
        XCTAssertFalse(controller.canContinueResponse(replyID))
        controller.continueResponse(replyID)
        for _ in 0..<5 { await Task.yield() }
        let count = await backend.starts
        XCTAssertEqual(count, 2)
        XCTAssertEqual(controller.messages.last?.content, "answer")
        let unavailable = ChatController(archive: ChatArchive(root: root.appendingPathComponent("unavailable")), backend: UnconfiguredBackend())
        await unavailable.load()
        unavailable.sessions = controller.sessions
        unavailable.currentID = controller.currentID
        XCTAssertFalse(unavailable.canReexecuteMessage(userID))
        XCTAssertFalse(unavailable.canContinueResponse(replyID))
    }

    @MainActor func testStopContinueAndOldExpirationCannotTouchSameReplyID() async throws {
        let root = root()
        defer { try? FileManager.default.removeItem(at: root) }
        let backend = RecoveryBackend(), lease = RecoveryLease()
        let controller = ChatController(archive: ChatArchive(root: root), backend: backend, backgroundActivity: lease.activity())
        await controller.load()
        controller.draft = "question"; controller.send()
        try await started(backend, 1)
        await backend.emit(.text("prefix"), at: 0)
        try await wait { controller.messages.last?.content == "prefix" }
        let id = try XCTUnwrap(controller.messages.last?.id)
        controller.stop()
        try await wait { !controller.isGenerating }
        XCTAssertEqual(controller.messages.last?.failureReason, .cancelled)
        XCTAssertNil(controller.completedReplyText)
        controller.continueResponse(id)
        try await started(backend, 2)
        let oldExpiration = try XCTUnwrap(lease.expiration)
        await backend.emit(.text(" second"), at: 1)
        try await wait { controller.messages.last?.content == "prefix second" }
        oldExpiration()
        XCTAssertEqual(controller.messages.last?.failureReason, .backgroundExpired)
        controller.continueResponse(id)
        try await started(backend, 3)
        oldExpiration()
        await backend.emit(.text(" stale"), at: 1)
        await backend.finish(1, failure: .timedOut)
        XCTAssertTrue(controller.isGenerating)
        await backend.emit(.text(" final"), at: 2); await backend.finish(2)
        try await wait { !controller.isGenerating }
        XCTAssertEqual(controller.messages.last?.id, id)
        XCTAssertEqual(controller.messages.last?.content, "prefix second final")
        XCTAssertEqual(controller.completedReplyText, "prefix second final")
        XCTAssertEqual(controller.messages.last?.status, .complete)
        await backend.finish(0)
    }

    @MainActor func testRerunMiddleCreatesNewIDsPreservesOldHistoryDraftAndSharedFiles() async throws {
        let root = root()
        defer { try? FileManager.default.removeItem(at: root) }
        let archive = ChatArchive(root: root), backend = RecoveryBackend()
        let input = root.appendingPathComponent("synthetic.txt")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data("synthetic attachment".utf8).write(to: input)
        let file = try await archive.importFile(input)
        let alias = ChatAttachment(name: "same file, different ID", localURL: file.localURL, type: file.type)
        let first = ChatMessage(role: .user, content: "first", attachments: [file])
        var answer = ChatMessage(role: .assistant, content: "first answer", reasoning: "reason", thinkingRequested: true)
        answer.sources = [WebSource(url: "https://example.invalid/source")]
        answer.reasoningDuration = 4
        let selected = ChatMessage(role: .user, content: "rerun this", attachments: [alias])
        let later = ChatMessage(role: .assistant, content: "later answer must stay in original")
        let source = ChatSession(title: "original", isPinned: true, draft: "stored draft", draftAttachments: [alias], messages: [first, answer, selected, later])
        try await archive.save([source])
        let controller = ChatController(archive: archive, backend: backend)
        await controller.load()
        controller.draft = "live unsynced draft"
        XCTAssertTrue(controller.setThinking(true)); XCTAssertTrue(controller.setWebSearch(true))
        controller.reexecuteMessage(selected.id)
        let branchID = try XCTUnwrap(controller.currentID)
        XCTAssertNotEqual(branchID, source.id)
        XCTAssertEqual(controller.sessions.first(where: { $0.id == branchID })?.title, "original · 重新执行")
        controller.reexecuteMessage(selected.id)
        XCTAssertEqual(controller.sessions.count, 2)
        try await started(backend, 1)
        let old = try XCTUnwrap(controller.sessions.first { $0.id == source.id })
        XCTAssertEqual(old.messages, source.messages)
        XCTAssertEqual(old.isPinned, source.isPinned)
        XCTAssertEqual(old.draft, "live unsynced draft"); XCTAssertEqual(old.draftAttachments, [alias])
        let branch = controller.messages
        XCTAssertEqual(branch.count, 4)
        XCTAssertEqual(Array(branch.prefix(3)).map(\.content), ["first", "first answer", "rerun this"])
        XCTAssertTrue(Set(branch.map(\.id)).isDisjoint(with: Set(source.messages.map(\.id))))
        XCTAssertEqual(branch[0].attachments, [file]); XCTAssertEqual(branch[2].attachments, [alias])
        XCTAssertEqual(branch[1].sources, answer.sources); XCTAssertEqual(branch[1].reasoningDuration, 4)
        XCTAssertEqual(controller.draft, ""); XCTAssertTrue(controller.attachments.isEmpty)
        let histories = await backend.histories, options = await backend.options
        XCTAssertEqual(histories[0], Array(branch.prefix(3)))
        XCTAssertTrue(options[0].deepThinking); XCTAssertTrue(options[0].webSearch)
        await backend.emit(.text("new answer"), at: 0); await backend.finish(0)
        try await wait { !controller.isGenerating }
        controller.deleteFromMessage(controller.messages[0].id)
        await controller.flushLocalState()
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.localURL.path))
        controller.delete(branchID)
        await controller.flushLocalState()
        XCTAssertEqual(controller.currentID, source.id)
        XCTAssertEqual(controller.draft, "live unsynced draft")
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.localURL.path))
        controller.removeAttachment(alias.id)
        await controller.flushLocalState()
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.localURL.path))
        controller.deleteFromMessage(selected.id)
        await controller.flushLocalState()
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.localURL.path))
        controller.deleteAllSessions()
        try await wait { !FileManager.default.fileExists(atPath: file.localURL.path) }
        await controller.flushLocalState()
        let stored = try await archive.load()
        XCTAssertTrue(stored.isEmpty)
    }

    @MainActor func testLegacyArchiveStreamingRecoveryCanContinueAndSeededBufferDoesNotRepublishPrefix() async throws {
        let root = root()
        defer { try? FileManager.default.removeItem(at: root) }
        let archive = ChatArchive(root: root), backend = RecoveryBackend()
        let source = WebSource(url: "https://example.invalid/legacy")
        var reply = ChatMessage(role: .assistant, content: "legacy prefix", reasoning: "legacy thought", status: .streaming)
        reply.sources = [source]
        let session = ChatSession(messages: [ChatMessage(role: .user, content: "legacy user"), reply])
        var objects = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode([session])) as? [[String: Any]])
        var messages = try XCTUnwrap(objects[0]["messages"] as? [[String: Any]])
        for i in messages.indices {
            messages[i].removeValue(forKey: "failureReason")
            messages[i].removeValue(forKey: "thinkingRequested")
        }
        objects[0]["messages"] = messages
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: objects).write(to: root.appendingPathComponent("sessions.json"))
        let controller = ChatController(archive: archive, backend: backend)
        await controller.load()
        XCTAssertEqual(controller.messages.last?.failureReason, .interrupted)
        XCTAssertTrue(controller.canContinueResponse(reply.id))
        controller.continueResponse(reply.id)
        try await started(backend, 1)
        await backend.emit(.text(" continued"), at: 0); await backend.finish(0)
        try await wait { !controller.isGenerating }
        XCTAssertEqual(controller.messages.last?.content, "legacy prefix continued")
        XCTAssertEqual(controller.messages.last?.sources, [source])
        XCTAssertNil(controller.messages.last?.thinkingRequested)
        XCTAssertEqual(controller.messages.last?.reasoning, "legacy thought")
        await controller.flushLocalState()
        let decoded = try await archive.load()
        XCTAssertEqual(decoded.first?.messages, controller.messages)
        let buffer = ReplyStreamBuffer(sessionID: UUID(), replyID: UUID(), initialAnswer: "prefix", initialSources: [source], initialReasoningDuration: 4)
        XCTAssertFalse(buffer.hasPending)
        buffer.append(.reasoning("more"), now: 10)
        buffer.append(.text("suffix"), now: 12)
        buffer.append(.sources([source, WebSource(url: "https://example.invalid/next")]), now: 12)
        let delta = buffer.takePending(now: 12)
        XCTAssertEqual(delta.content, "suffix"); XCTAssertEqual(buffer.answer, "prefixsuffix")
        XCTAssertEqual(delta.sources?.count, 2); XCTAssertEqual(delta.reasoningDuration, 6)
    }
}
