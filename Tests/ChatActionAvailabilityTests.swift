import XCTest
@testable import AmoreChatStandalone

private struct ActionReadyBackend: ChatBackend {
    let isConfigured = true
    let supportsThinking = true
    let supportsWebSearch = true
    func stream(messages: [ChatMessage], options: ChatOptions) async throws -> AsyncThrowingStream<BackendChunk, Error> {
        AsyncThrowingStream { $0.yield(.text("Synthetic answer")); $0.finish() }
    }
}

final class ChatActionAvailabilityTests: XCTestCase {
    @MainActor func testBusyAvailabilityIsIndependentOfConversationSizeAndPreservesContext() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let controller = ChatController(archive: ChatArchive(root: root), backend: ActionReadyBackend())
        await controller.load()
        let history = (0..<120).map { ChatMessage(role: $0.isMultiple(of: 2) ? .user : .assistant, content: "fixture-\($0)") }
        var reply = ChatMessage(role: .assistant, content: "partial", status: .failed)
        reply.failureReason = .interrupted
        let session = ChatSession(messages: history + [ChatMessage(role: .user, content: "last question"), reply])
        controller.sessions = [session]; controller.currentID = session.id
        XCTAssertTrue(controller.messageActionsAvailable)
        XCTAssertTrue(controller.canRetry)
        XCTAssertTrue(controller.canContinueResponse(reply.id))
        controller.isGenerating = true
        XCTAssertFalse(controller.messageActionsAvailable)
        XCTAssertFalse(controller.canRetry)
        controller.isGenerating = false
        controller.isLoading = true
        XCTAssertFalse(controller.messageActionsAvailable)
        controller.isLoading = false
        XCTAssertEqual(controller.storedMessages, session.messages)
        XCTAssertTrue(controller.messageActionsAvailable)
    }
    @MainActor func testUnconfiguredTransportNeverEnablesNetworkActions() async {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let controller = ChatController(archive: ChatArchive(root: root), backend: UnconfiguredBackend())
        await controller.load()
        XCTAssertFalse(controller.messageActionsAvailable)
        XCTAssertFalse(controller.canRetry)
    }
}
