import Foundation
import XCTest
@testable import AmoreChatStandalone

private struct ThinkingModeTestFailure: Error, ChatFailureClassifying {
    let failureReason: MessageFailureReason
}

/// Synthetic streams only: each request remains suspended until the test emits or finishes it.
actor ThinkingModeTestBackend: ChatBackend {
    nonisolated let isConfigured = true
    nonisolated let supportsThinking = true
    private(set) var options: [ChatOptions] = []
    private var streams: [AsyncThrowingStream<BackendChunk, Error>.Continuation] = []
    var count: Int { streams.count }

    func stream(messages: [ChatMessage], options: ChatOptions) async throws -> AsyncThrowingStream<BackendChunk, Error> {
        self.options.append(options)
        return AsyncThrowingStream { streams.append($0) }
    }
    func emit(_ chunk: BackendChunk, at index: Int) { streams[index].yield(chunk) }
    func finish(_ index: Int, failure: MessageFailureReason? = nil) {
        if let failure { streams[index].finish(throwing: ThinkingModeTestFailure(failureReason: failure)) }
        else { streams[index].finish() }
    }
}

@MainActor func thinkingWaitForRequest(_ backend: ThinkingModeTestBackend, count: Int) async throws {
    for _ in 0..<200 {
        let observedCount = await backend.count
        if observedCount >= count { return }
        try await Task.sleep(for: .milliseconds(5))
    }
    XCTFail("Synthetic thinking request did not start")
    throw ThinkingModeTestFailure(failureReason: .timedOut)
}

@MainActor func thinkingWaitUntil(_ predicate: () -> Bool) async throws {
    for _ in 0..<200 {
        if predicate() { return }
        try await Task.sleep(for: .milliseconds(5))
    }
    XCTFail("Synthetic thinking stream did not settle")
    throw ThinkingModeTestFailure(failureReason: .timedOut)
}

@MainActor private final class ThinkingModeTestCredentials: ModelCredentialStore {
    func read(for id: UUID) -> String? { nil }
    func save(_ value: String, for id: UUID) throws {}
    func remove(for id: UUID) {}
}

final class ThinkingModeControllerTests: XCTestCase {
    @MainActor func testUnavailableThinkingModeCannotBeEnabled() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("thinking-disabled-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let controller = ChatController(archive: ChatArchive(root: root), backend: UnconfiguredBackend())
        await controller.load()
        XCTAssertFalse(controller.supportsThinking)
        XCTAssertFalse(controller.setThinking(true))
        XCTAssertFalse(controller.thinkingEnabled)
        XCTAssertTrue(controller.setThinking(false))
    }

    @MainActor func testSameServerModelAndAccountRefreshKeepExplicitModes() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("thinking-refresh-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let suite = "thinking-refresh.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let catalog = ModelCatalog(defaults: defaults, secrets: ThinkingModeTestCredentials())
        let remote = BackendServerModel(id: 63, label: "thinking fixture", model: "thinking-fixture",
            provider: "fixture", supportsThinking: true, supportsWebSearch: true,
            maxOutputTokens: 4096, routeCount: 1)
        let authorization = ServerChatAuthorization(identity: ServerChatIdentity(userID: 1, generation: 1),
            accessToken: { "synthetic-initial-token" }, recoverAfterRejection: { _ in "synthetic-refreshed-token" })
        let controller = ChatController(archive: ChatArchive(root: root), catalog: catalog, contextDefaults: defaults)
        await controller.load()
        controller.setServerChatAuthorization(authorization)
        controller.updateServerModels([remote])
        controller.activateServerModel(remote)
        XCTAssertTrue(controller.setThinking(true))
        XCTAssertTrue(controller.setWebSearch(true))
        let configurationID = controller.modeConfigurationID
        let refreshed = ServerChatAuthorization(identity: authorization.identity,
            accessToken: { "synthetic-refreshed-token" }, recoverAfterRejection: { _ in "synthetic-refreshed-token" })
        controller.setServerChatAuthorization(refreshed)
        controller.updateServerModels([remote])
        controller.refreshBackend()
        XCTAssertEqual(controller.modeConfigurationID, configurationID)
        XCTAssertTrue(controller.thinkingEnabled)
        XCTAssertTrue(controller.webSearchEnabled)
        XCTAssertTrue(controller.setThinking(false))
        controller.refreshBackend()
        XCTAssertFalse(controller.thinkingEnabled)
        XCTAssertEqual(controller.modeConfigurationID, configurationID)
        XCTAssertTrue(controller.messages.isEmpty)
    }

    @MainActor func testOffPartialThenOnContinuationPromotesLiveStoredAndReloadedReply() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("thinking-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let archive = ChatArchive(root: root), backend = ThinkingModeTestBackend()
        let controller = ChatController(archive: archive, backend: backend)
        await controller.load()
        controller.draft = "question"; controller.send()
        XCTAssertEqual(controller.messages.last?.thinkingRequested, true, "深度思考内置默认开")
        try await thinkingWaitForRequest(backend, count: 1)
        await backend.emit(.text("partial"), at: 0)
        await backend.finish(0, failure: .outputLimit)
        try await thinkingWaitUntil { !controller.isGenerating }
        let original = try XCTUnwrap(controller.messages.last)
        XCTAssertEqual(original.thinkingRequested, true)
        XCTAssertEqual(original.status, .failed)
        XCTAssertTrue(controller.setThinking(true))
        controller.continueResponse(original.id)
        // Startup provenance must agree before any reasoning arrives.
        XCTAssertEqual(controller.storedMessages.last?.thinkingRequested, true)
        XCTAssertEqual(controller.activeStreamedReply?.thinkingRequested, true)
        XCTAssertEqual(controller.messages.last?.thinkingRequested, true)
        await controller.flushLocalState()
        let startup = try await archive.load()
        XCTAssertEqual(startup.first?.messages.last?.thinkingRequested, true)
        try await thinkingWaitForRequest(backend, count: 2)
        let options = await backend.options
        XCTAssertTrue(options[0].deepThinking)
        XCTAssertTrue(options[1].deepThinking)
        await backend.emit(.reasoning("explicit thought"), at: 1)
        try await thinkingWaitUntil { controller.messages.last?.reasoning == "explicit thought" }
        XCTAssertEqual(controller.activeStreamedReply?.thinkingRequested, true)
        await backend.emit(.text(" continued"), at: 1)
        await backend.finish(1)
        try await thinkingWaitUntil { !controller.isGenerating }
        let reply = try XCTUnwrap(controller.messages.last)
        XCTAssertEqual(reply.id, original.id)
        XCTAssertEqual(reply.content, "partial continued")
        XCTAssertEqual(reply.reasoning, "explicit thought")
        XCTAssertEqual(reply.thinkingRequested, true)
        await controller.flushLocalState()
        let restored = ChatController(archive: archive, backend: ThinkingModeTestBackend())
        await restored.load()
        XCTAssertEqual(restored.messages.last, reply)
    }

    @MainActor func testOnPartialThenOffContinuationRetainsReasoningWithoutEnablingRequest() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("thinking-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let archive = ChatArchive(root: root), backend = ThinkingModeTestBackend()
        let controller = ChatController(archive: archive, backend: backend)
        await controller.load()
        XCTAssertTrue(controller.setThinking(true))
        controller.draft = "question"; controller.send()
        try await thinkingWaitForRequest(backend, count: 1)
        await backend.emit(.reasoning("earlier opted-in thought"), at: 0)
        await backend.emit(.text("partial"), at: 0)
        await backend.finish(0, failure: .outputLimit)
        try await thinkingWaitUntil { !controller.isGenerating }
        let original = try XCTUnwrap(controller.messages.last)
        XCTAssertTrue(controller.setThinking(false))
        controller.continueResponse(original.id)
        XCTAssertEqual(controller.storedMessages.last?.thinkingRequested, true)
        XCTAssertEqual(controller.activeStreamedReply?.reasoning, original.reasoning)
        XCTAssertEqual(controller.activeStreamedReply?.thinkingRequested, true)
        try await thinkingWaitForRequest(backend, count: 2)
        let options = await backend.options
        XCTAssertTrue(options[0].deepThinking)
        XCTAssertTrue(options[1].deepThinking, "继续生成时深度思考强制开")
        await backend.emit(.text(" continued"), at: 1)
        await backend.finish(1)
        try await thinkingWaitUntil { !controller.isGenerating }
        let reply = try XCTUnwrap(controller.messages.last)
        XCTAssertEqual(reply.reasoning, original.reasoning)
        XCTAssertEqual(reply.thinkingRequested, true)
        XCTAssertEqual(reply.content, "partial continued")
        XCTAssertFalse(controller.thinkingEnabled)
        await controller.flushLocalState()
        let restored = ChatController(archive: archive, backend: ThinkingModeTestBackend())
        await restored.load()
        XCTAssertEqual(restored.messages.last, reply)
    }

    @MainActor func testOffSendAndContinuationDoNotOptInFromUnsolicitedReasoning() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("thinking-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let archive = ChatArchive(root: root), backend = ThinkingModeTestBackend()
        let controller = ChatController(archive: archive, backend: backend)
        await controller.load()
        controller.draft = "off question"; controller.send()
        XCTAssertEqual(controller.activeStreamedReply?.thinkingRequested, true, "深度思考内置默认开")
        try await thinkingWaitForRequest(backend, count: 1)
        await backend.emit(.reasoning("unsolicited"), at: 0)
        await backend.emit(.text("partial"), at: 0)
        await backend.finish(0, failure: .outputLimit)
        try await thinkingWaitUntil { !controller.isGenerating }
        XCTAssertEqual(controller.messages.last?.reasoning, "unsolicited")
        XCTAssertEqual(controller.messages.last?.thinkingRequested, true)
        let id = try XCTUnwrap(controller.messages.last?.id)
        controller.continueResponse(id)
        XCTAssertEqual(controller.storedMessages.last?.thinkingRequested, true)
        XCTAssertEqual(controller.activeStreamedReply?.thinkingRequested, true)
        try await thinkingWaitForRequest(backend, count: 2)
        await backend.emit(.reasoning(" continued unsolicited"), at: 1)
        await backend.emit(.text(" done"), at: 1)
        await backend.finish(1)
        try await thinkingWaitUntil { !controller.isGenerating }
        let options = await backend.options
        XCTAssertEqual(options.map(\.deepThinking), [true, true])
        XCTAssertEqual(controller.messages.last?.thinkingRequested, true)
        XCTAssertEqual(controller.messages.last?.reasoning, "unsolicited continued unsolicited")
        XCTAssertTrue(controller.thinkingEnabled)
        await controller.flushLocalState()
        let stored = try await archive.load()
        XCTAssertEqual(stored.first?.messages.last?.thinkingRequested, true)
    }

    @MainActor func testOffTextOnlyReplyStaysExplicitlyOff() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("thinking-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let backend = ThinkingModeTestBackend()
        let controller = ChatController(archive: ChatArchive(root: root), backend: backend)
        await controller.load()
        controller.draft = "plain question"; controller.send()
        try await thinkingWaitForRequest(backend, count: 1)
        await backend.emit(.text("plain answer"), at: 0)
        await backend.finish(0)
        try await thinkingWaitUntil { !controller.isGenerating }
        XCTAssertEqual(controller.messages.last?.thinkingRequested, true, "深度思考内置默认开")
        XCTAssertNil(controller.messages.last?.reasoning)
        let options = await backend.options
        XCTAssertTrue(try XCTUnwrap(options.first).deepThinking)
    }
}
