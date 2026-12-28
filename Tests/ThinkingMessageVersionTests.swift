import Foundation
import XCTest
@testable import AmoreChatStandalone

final class ThinkingMessageVersionTests: XCTestCase {
    func testSyncPushAndSelectionRoundTripThinkingAndExistingVersionFields() throws {
        let date = Date(timeIntervalSinceReferenceDate: 100)
        let source = WebSource(url: "https://example.invalid/off", title: "off source")
        var message = ChatMessage(role: .assistant, content: "off answer", reasoning: "unsolicited",
                                  thinkingRequested: false, createdAt: date, status: .failed)
        message.reasoningDuration = 2
        message.sources = [source]
        message.failureReason = .outputLimit
        message.pushCurrentVersion()
        XCTAssertEqual(message.versionCount, 2)
        XCTAssertEqual(message.versions?.map(\.thinkingRequested), [false, false])
        message.content = "on answer"
        message.reasoning = "requested thought"
        message.thinkingRequested = true
        message.reasoningDuration = 7
        message.sources = nil
        message.status = .complete
        message.failureReason = nil
        message.syncCurrentVersion()
        var decoded = try JSONDecoder().decode(ChatMessage.self, from: JSONEncoder().encode(message))
        XCTAssertEqual(decoded.versions?.map(\.thinkingRequested), [false, true])
        XCTAssertTrue(decoded.selectVersion(0))
        XCTAssertEqual(decoded.currentVersionIndex, 0)
        XCTAssertEqual(decoded.thinkingRequested, false)
        XCTAssertEqual(decoded.content, "off answer")
        XCTAssertEqual(decoded.reasoning, "unsolicited")
        XCTAssertEqual(decoded.reasoningDuration, 2)
        XCTAssertEqual(decoded.sources, [source])
        XCTAssertEqual(decoded.status, .failed)
        XCTAssertEqual(decoded.failureReason, .outputLimit)
        XCTAssertTrue(decoded.selectVersion(1))
        XCTAssertEqual(decoded.thinkingRequested, true)
        XCTAssertEqual(decoded.content, "on answer")
        XCTAssertEqual(decoded.reasoning, "requested thought")
        XCTAssertEqual(decoded.reasoningDuration, 7)
        XCTAssertNil(decoded.sources)
        XCTAssertEqual(decoded.status, .complete)
        XCTAssertNil(decoded.failureReason)
        let selected = decoded
        XCTAssertFalse(decoded.selectVersion(2))
        XCTAssertEqual(decoded, selected)
    }

    func testLegacyVersionJSONWithoutFlagSelectsNilInsteadOfCurrentOffFlag() throws {
        let json = Data("""
        [
          {"content":"legacy with thought","reasoning":"its own thought","status":"complete","createdAt":0},
          {"content":"legacy plain","status":"complete","createdAt":1}
        ]
        """.utf8)
        let legacy = try JSONDecoder().decode([ChatMessageVersion].self, from: json)
        XCTAssertEqual(legacy.count, 2)
        XCTAssertNil(legacy[0].thinkingRequested)
        XCTAssertNil(legacy[1].thinkingRequested)
        // Existing source callers may also omit the newly added optional argument.
        let sourceCompatible = ChatMessageVersion(content: "source legacy", reasoning: nil,
                                                 status: .complete, createdAt: .now)
        XCTAssertNil(sourceCompatible.thinkingRequested)
        let explicitOff = ChatMessageVersion(content: "off", reasoning: "unsolicited",
                                             thinkingRequested: false, status: .complete, createdAt: .now)
        var message = ChatMessage(role: .assistant, content: "off", reasoning: "unsolicited", thinkingRequested: false)
        message.versions = legacy + [explicitOff]
        message.versionIndex = 2
        XCTAssertTrue(message.selectVersion(0))
        XCTAssertNil(message.thinkingRequested)
        XCTAssertEqual(message.reasoning, "its own thought")
        message.syncCurrentVersion()
        XCTAssertNil(message.versions?[0].thinkingRequested)
        XCTAssertTrue(message.selectVersion(2))
        XCTAssertEqual(message.thinkingRequested, false)
        XCTAssertTrue(message.selectVersion(1))
        XCTAssertNil(message.thinkingRequested)
        XCTAssertNil(message.reasoning)
        let restored = try JSONDecoder().decode(ChatMessage.self, from: JSONEncoder().encode(message))
        XCTAssertNil(restored.thinkingRequested)
        XCTAssertEqual(restored.versionCount, 3)
        XCTAssertEqual(restored.versions?.map(\.thinkingRequested), [nil, nil, false])
    }

    @MainActor func testRegenerateOffOnOffRestoresEachVersionAfterArchiveReload() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("thinking-version-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let archive = ChatArchive(root: root), backend = ThinkingModeTestBackend()
        let controller = ChatController(archive: archive, backend: backend)
        await controller.load()
        controller.draft = "question"; controller.send()
        try await thinkingWaitForRequest(backend, count: 1)
        let source = WebSource(url: "https://example.invalid/original")
        await backend.emit(.reasoning("unsolicited off thought"), at: 0)
        await backend.emit(.sources([source]), at: 0)
        await backend.emit(.text("off answer"), at: 0)
        await backend.finish(0)
        try await thinkingWaitUntil { !controller.isGenerating }
        let original = try XCTUnwrap(controller.messages.last)
        XCTAssertTrue(controller.setThinking(true))
        controller.regenerate()
        XCTAssertEqual(controller.messages.last?.id, original.id)
        XCTAssertEqual(controller.messages.last?.versionCount, 2)
        XCTAssertEqual(controller.activeStreamedReply?.thinkingRequested, true)
        XCTAssertEqual(controller.activeStreamedReply?.versions?.map(\.thinkingRequested), [true, true])
        await controller.flushLocalState()
        let startup = try await archive.load()
        XCTAssertEqual(startup.first?.messages.last?.versions?.map(\.thinkingRequested), [true, true])
        try await thinkingWaitForRequest(backend, count: 2)
        await backend.emit(.reasoning("on thought"), at: 1)
        await backend.emit(.text("on answer"), at: 1)
        await backend.finish(1)
        try await thinkingWaitUntil { !controller.isGenerating }
        XCTAssertTrue(controller.setThinking(false))
        controller.regenerate()
        // 发送时强制开：偏好关也不产生 thinkingRequested=false 的新版本。
        XCTAssertEqual(controller.activeStreamedReply?.versions?.map(\.thinkingRequested), [true, true, true])
        try await thinkingWaitForRequest(backend, count: 3)
        await backend.emit(.text("off again"), at: 2)
        await backend.finish(2)
        try await thinkingWaitUntil { !controller.isGenerating }
        let options = await backend.options
        XCTAssertEqual(options.map(\.deepThinking), [true, true, true])
        XCTAssertEqual(controller.messages.count, 2)
        controller.selectMessageVersion(original.id, index: 0)
        XCTAssertEqual(controller.messages.last?.thinkingRequested, true)
        XCTAssertEqual(controller.messages.last?.reasoning, original.reasoning)
        XCTAssertEqual(controller.messages.last?.reasoningDuration, original.reasoningDuration)
        XCTAssertEqual(controller.messages.last?.sources, [source])
        controller.selectMessageVersion(original.id, index: 1)
        XCTAssertEqual(controller.messages.last?.thinkingRequested, true)
        XCTAssertEqual(controller.messages.last?.reasoning, "on thought")
        XCTAssertEqual(controller.messages.last?.content, "on answer")
        await controller.flushLocalState()
        let restored = ChatController(archive: archive, backend: ThinkingModeTestBackend())
        await restored.load()
        XCTAssertEqual(restored.messages.last, controller.messages.last)
        restored.selectMessageVersion(original.id, index: 2)
        XCTAssertEqual(restored.messages.last?.thinkingRequested, true)
        XCTAssertNil(restored.messages.last?.reasoning)
        XCTAssertEqual(restored.messages.last?.content, "off again")
        restored.selectMessageVersion(original.id, index: 0)
        XCTAssertEqual(restored.messages.last?.thinkingRequested, true)
        XCTAssertEqual(restored.messages.last?.sources, [source])
        XCTAssertEqual(restored.messages.last?.versionCount, 3)
    }

    @MainActor func testEditAndRegenerateSavesOldAndNewFlagsBeforeStreamingAndAfterReload() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("thinking-edit-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let archive = ChatArchive(root: root), backend = ThinkingModeTestBackend()
        let user = ChatMessage(role: .user, content: "original question")
        var oldReply = ChatMessage(role: .assistant, content: "original answer", reasoning: "original thought",
                                   thinkingRequested: true)
        oldReply.reasoningDuration = 3
        let source = WebSource(url: "https://example.invalid/edit")
        oldReply.sources = [source]
        let original = ChatSession(messages: [user, oldReply])
        try await archive.save([original])
        let controller = ChatController(archive: archive, backend: backend)
        await controller.load()
        XCTAssertTrue(controller.thinkingEnabled, "深度思考内置默认开")
        controller.editAndRegenerate(user.id, content: "edited off question")
        XCTAssertEqual(controller.activeStreamedReply?.thinkingRequested, true)
        XCTAssertEqual(controller.storedMessages.last?.versions?.map(\.thinkingRequested), [true, true])
        XCTAssertEqual(controller.activeStreamedReply?.versions, controller.storedMessages.last?.versions)
        await controller.flushLocalState()
        let startup = try await archive.load()
        XCTAssertEqual(startup.first(where: { $0.id == original.id })?.messages.last?.versions?.map(\.thinkingRequested), [true, true])
        try await thinkingWaitForRequest(backend, count: 1)
        await backend.emit(.text("edited off answer"), at: 0)
        await backend.finish(0)
        try await thinkingWaitUntil { !controller.isGenerating }
        XCTAssertTrue(controller.setThinking(true))
        controller.editAndRegenerate(user.id, content: "edited on question")
        XCTAssertEqual(controller.activeStreamedReply?.versions?.map(\.thinkingRequested), [true, true, true])
        try await thinkingWaitForRequest(backend, count: 2)
        await backend.emit(.reasoning("edited on thought"), at: 1)
        await backend.emit(.text("edited on answer"), at: 1)
        await backend.finish(1)
        try await thinkingWaitUntil { !controller.isGenerating }
        let options = await backend.options
        XCTAssertEqual(options.map(\.deepThinking), [true, true])
        XCTAssertEqual(controller.messages.count, 2)
        XCTAssertEqual(controller.messages.last?.versionCount, 3)
        controller.selectMessageVersion(oldReply.id, index: 0)
        XCTAssertEqual(controller.messages.last?.thinkingRequested, true)
        XCTAssertEqual(controller.messages.last?.content, oldReply.content)
        XCTAssertEqual(controller.messages.last?.reasoning, oldReply.reasoning)
        XCTAssertEqual(controller.messages.last?.sources, [source])
        XCTAssertEqual(controller.messages.last?.reasoningDuration, 3)
        controller.selectMessageVersion(oldReply.id, index: 1)
        XCTAssertEqual(controller.messages.last?.thinkingRequested, true)
        XCTAssertNil(controller.messages.last?.reasoning)
        XCTAssertEqual(controller.messages.last?.content, "edited off answer")
        await controller.flushLocalState()
        let restored = ChatController(archive: archive, backend: ThinkingModeTestBackend())
        await restored.load()
        restored.open(original.id)
        XCTAssertEqual(restored.messages.last?.thinkingRequested, true)
        restored.selectMessageVersion(oldReply.id, index: 2)
        XCTAssertEqual(restored.messages.last?.thinkingRequested, true)
        XCTAssertEqual(restored.messages.last?.reasoning, "edited on thought")
        XCTAssertEqual(restored.messages.last?.content, "edited on answer")
        XCTAssertEqual(restored.messages.last?.versionCount, 3)
    }
}
