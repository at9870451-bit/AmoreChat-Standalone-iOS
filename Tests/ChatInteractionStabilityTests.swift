import XCTest
@testable import AmoreChatStandalone

private actor InteractionBackend: ChatBackend {
    nonisolated let isConfigured = true
    nonisolated let supportsThinking = true
    nonisolated let supportsWebSearch = true
    private(set) var requests: [[ChatMessage]] = []
    private(set) var options: [ChatOptions] = []
    private var continuation: AsyncThrowingStream<BackendChunk, Error>.Continuation?

    func stream(messages: [ChatMessage], options: ChatOptions) async throws -> AsyncThrowingStream<BackendChunk, Error> {
        requests.append(messages)
        self.options.append(options)
        return AsyncThrowingStream { continuation = $0 }
    }
    func emit(_ value: BackendChunk) { continuation?.yield(value) }
    func finish() { continuation?.finish(); continuation = nil }
    var count: Int { requests.count }
}

final class ChatInteractionStabilityTests: XCTestCase {
    @MainActor private func waitForRequest(_ backend: InteractionBackend, count: Int = 1) async throws {
        for _ in 0..<100 {
            let observedCount = await backend.count
            if observedCount >= count { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTFail("Local backend was not called")
    }

    @MainActor private func waitForCompletion(_ controller: ChatController) async throws {
        for _ in 0..<100 {
            if !controller.isGenerating { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTFail("Local stream did not finish")
    }

    @MainActor func testAtomicSendKeepsAllIDsHistoryAndAttachmentsBeforeTransport() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let archive = ChatArchive(root: root)
        let backend = InteractionBackend()
        let file = ChatAttachment(name: "fixture.txt", localURL: root.appendingPathComponent("fixture.txt"), type: "text/plain")
        let history = (0..<120).map { ChatMessage(role: $0.isMultiple(of: 2) ? .user : .assistant, content: "turn-\($0)") }
        let original = ChatSession(draft: "next turn", draftAttachments: [file], messages: history)
        try await archive.save([original])
        let controller = ChatController(archive: archive, backend: backend)
        await controller.load()
        controller.send()
        XCTAssertEqual(controller.currentID, original.id)
        XCTAssertEqual(Array(controller.messages.prefix(history.count)), history)
        XCTAssertEqual(controller.messages.count, history.count + 2)
        XCTAssertEqual(controller.messages.suffix(2).first?.attachments, [file])
        XCTAssertEqual(controller.messages.last?.content, "")
        XCTAssertEqual(controller.messages.last?.status, .streaming)
        XCTAssertEqual(controller.draft, "")
        XCTAssertTrue(controller.attachments.isEmpty)
        XCTAssertEqual(controller.sentTurnRevision, 1)
        let replyID = try XCTUnwrap(controller.messages.last?.id)
        try await waitForRequest(backend)
        let sent = await backend.requests
        XCTAssertEqual(sent.first?.count, history.count + 1)
        XCTAssertEqual(Array(try XCTUnwrap(sent.first).prefix(history.count)), history)
        await backend.emit(.text("answer"))
        await backend.finish()
        try await waitForCompletion(controller)
        XCTAssertEqual(controller.messages.last?.id, replyID)
        XCTAssertEqual(controller.messages.last?.content, "answer")
        await controller.flushLocalState()
        let stored = try await archive.load()
        XCTAssertEqual(stored.first?.messages, controller.messages)
    }

    @MainActor func testGeneratingModesAreNextRequestOnlyAndReplyDoesNotReorderSidebar() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let backend = InteractionBackend()
        let controller = ChatController(archive: ChatArchive(root: root), backend: backend)
        await controller.load()
        controller.draft = "first"
        XCTAssertTrue(controller.setThinking(true))
        controller.send()
        let ids = controller.sessions.map(\.id)
        let timestamp = controller.sessions.first?.updatedAt
        let revision = controller.transcriptRevision
        XCTAssertTrue(controller.setThinking(false))
        XCTAssertTrue(controller.setWebSearch(true))
        controller.draft = "next draft"
        try await waitForRequest(backend)
        var options = await backend.options
        XCTAssertTrue(try XCTUnwrap(options.first).deepThinking)
        XCTAssertTrue(try XCTUnwrap(options.first).webSearch, "智能搜索内置默认开")
        await backend.emit(.text("chunk"))
        for _ in 0..<30 {
            if controller.transcriptRevision > revision { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(controller.sessions.map(\.id), ids)
        XCTAssertEqual(controller.sessions.first?.updatedAt, timestamp)
        await backend.finish()
        try await waitForCompletion(controller)
        XCTAssertEqual(controller.draft, "next draft")
        controller.send()
        try await waitForRequest(backend, count: 2)
        options = await backend.options
        XCTAssertTrue(options[1].deepThinking, "发送时深度思考强制开")
        XCTAssertTrue(options[1].webSearch)
        await backend.finish()
        try await waitForCompletion(controller)
    }

    @MainActor func testInitialLoadMergesEarlyInputAndRepeatedLoadCannotRestoreDeletedChats() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let archive = ChatArchive(root: root)
        let older = ChatSession(messages: [ChatMessage(role: .user, content: "old history")])
        try await archive.save([older])
        let controller = ChatController(archive: archive, backend: InteractionBackend())
        controller.draft = "typed before load"
        let liveID = try XCTUnwrap(controller.currentID)
        async let first: Void = controller.load()
        async let duplicate: Void = controller.load()
        _ = await (first, duplicate)
        XCTAssertFalse(controller.isLoading)
        XCTAssertEqual(controller.currentID, liveID)
        XCTAssertEqual(controller.draft, "typed before load")
        XCTAssertEqual(Set(controller.sessions.map(\.id)), [liveID, older.id])
        controller.open(older.id)
        XCTAssertEqual(controller.messages, older.messages)
        controller.open(liveID)
        XCTAssertEqual(controller.draft, "typed before load")
        await controller.flushLocalState()
        controller.deleteAllSessions()
        await controller.load()
        XCTAssertTrue(controller.sessions.isEmpty)
        await controller.flushLocalState()
        let stored = try await archive.load()
        XCTAssertTrue(stored.isEmpty, "An older queued snapshot must never overwrite deletion")
    }

    @MainActor func testBackgroundFlushKeepsLatestDraftPartialStatusAndSources() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let archive = ChatArchive(root: root)
        let backend = InteractionBackend()
        let controller = ChatController(archive: archive, backend: backend)
        await controller.load()
        controller.draft = "question"
        controller.send()
        let replyID = try XCTUnwrap(controller.messages.last?.id)
        try await waitForRequest(backend)
        let source = WebSource(url: "https://example.test/source", title: "Fixture")
        await backend.emit(.text("partial"))
        await backend.emit(.sources([source, source]))
        for _ in 0..<40 {
            if controller.messages.last?.sources?.count == 1 { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        controller.draft = "newer draft"
        await controller.flushLocalState()
        let stored = try await archive.load()
        XCTAssertEqual(stored.first?.draft, "newer draft")
        XCTAssertEqual(stored.first?.messages.last?.id, replyID)
        XCTAssertEqual(stored.first?.messages.last?.content, "partial")
        XCTAssertEqual(stored.first?.messages.last?.sources, [source])
        XCTAssertEqual(stored.first?.messages.last?.status, .streaming)
        await backend.finish()
        try await waitForCompletion(controller)
    }

    @MainActor func testSourceBufferDeduplicatesAcrossPublicationsAndOldArchiveDecodes() throws {
        let buffer = ReplyStreamBuffer(sessionID: UUID(), replyID: UUID())
        let first = WebSource(url: "https://example.test/a", title: "First")
        let second = WebSource(url: "https://example.test/b")
        buffer.append(.sources([first, first]), now: 1)
        XCTAssertTrue(buffer.hasPending)
        XCTAssertEqual(buffer.takePending(now: 1).sources, [first])
        buffer.append(.sources([first]), now: 2)
        XCTAssertFalse(buffer.hasPending)
        buffer.append(.sources([second, WebSource(url: "javascript:alert(1)")]), now: 3)
        XCTAssertEqual(buffer.takePending(now: 3).sources, [first, second])
        let many = (0..<100).map { WebSource(url: "https://example.test/\($0)") }
        buffer.append(.sources(many), now: 4)
        XCTAssertEqual(buffer.takePending(now: 4).sources?.count, 64)
        let message = ChatMessage(role: .assistant, content: "legacy")
        let encoded = try JSONEncoder().encode(message)
        var oldJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        oldJSON.removeValue(forKey: "sources")
        let decoded = try JSONDecoder().decode(ChatMessage.self, from: JSONSerialization.data(withJSONObject: oldJSON))
        XCTAssertNil(decoded.sources)
        XCTAssertEqual(decoded.id, message.id)
    }
}
