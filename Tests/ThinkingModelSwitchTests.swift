import Foundation
import XCTest
@testable import AmoreChatStandalone

@MainActor private final class ThinkingSwitchCredentials: ModelCredentialStore {
    private var values: [UUID: String] = [:]
    func read(for id: UUID) -> String? { values[id] }
    func save(_ value: String, for id: UUID) throws { values[id] = value }
    func remove(for id: UUID) { values.removeValue(forKey: id) }
}

/// Every HTTP request, including server routes, terminates here without a real connection.
private final class ThinkingSwitchURLProtocol: URLProtocol {
    private static let lock = NSLock()
    private static var captured: [URLRequest] = []
    static var requests: [URLRequest] {
        lock.lock(); defer { lock.unlock() }
        return captured
    }
    static func reset() {
        lock.lock(); defer { lock.unlock() }
        captured = []
    }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        var snapshot = request
        if snapshot.httpBody == nil, let stream = request.httpBodyStream {
            stream.open(); defer { stream.close() }
            var data = Data(), buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count <= 0 { break }
                data.append(contentsOf: buffer.prefix(count))
            }
            snapshot.httpBody = data
        }
        Self.lock.lock(); Self.captured.append(snapshot); Self.lock.unlock()
        let response = HTTPURLResponse(url: request.url!, statusCode: 200,
            httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "text/event-stream"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        let body = "data: {\"choices\":[{\"delta\":{\"content\":\"synthetic reply\"}}]}\n\ndata: [DONE]\n\n"
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@MainActor private struct ThinkingSwitchFixture {
    let root: URL
    let suite: String
    let defaults: UserDefaults
    let credentials: ThinkingSwitchCredentials
    let catalog: ModelCatalog
    let session: URLSession
    let controller: ChatController
    let a: ModelProfile
    let b: ModelProfile
    let unsupported: ModelProfile

    func cleanup() {
        session.invalidateAndCancel()
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: root)
    }
}

final class ThinkingModelSwitchTests: XCTestCase {
    @MainActor private func fixture() throws -> ThinkingSwitchFixture {
        ThinkingSwitchURLProtocol.reset()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("thinking-switch-\(UUID())")
        let suite = "thinking-switch.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.set(false, forKey: ContextCompactor.autoCompactKey)
        let credentials = ThinkingSwitchCredentials()
        let catalog = ModelCatalog(defaults: defaults, secrets: credentials)
        var a = ModelProfile(label: "A", provider: .custom,
            baseURL: "https://thinking-switch.invalid", modelID: "thinking-a")
        a.compatibleThinking = .deepSeekSwitch
        a.compatibleWebSearch = true
        var b = ModelProfile(label: "B", provider: .custom,
            baseURL: "https://thinking-switch.invalid", modelID: "thinking-b")
        b.compatibleThinking = .openRouterReasoning
        b.compatibleWebSearch = true
        let unsupported = ModelProfile(label: "Unsupported", provider: .custom,
            baseURL: "https://thinking-switch.invalid", modelID: "no-thinking")
        for profile in [a, b, unsupported] { try catalog.save(profile, apiKey: "synthetic-key") }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ThinkingSwitchURLProtocol.self]
        let session = URLSession(configuration: configuration)
        let controller = ChatController(archive: ChatArchive(root: root), catalog: catalog,
            modelSession: session, contextDefaults: defaults)
        return ThinkingSwitchFixture(root: root, suite: suite, defaults: defaults,
            credentials: credentials, catalog: catalog, session: session, controller: controller,
            a: a, b: b, unsupported: unsupported)
    }

    @MainActor private func send(_ f: ThinkingSwitchFixture, thinking: Bool) async throws -> [String: Any] {
        let controller = f.controller, count = ThinkingSwitchURLProtocol.requests.count
        controller.draft = "synthetic question \(count + 1)"
        controller.send()
        XCTAssertTrue(controller.isGenerating)
        XCTAssertEqual(controller.activeStreamedReply?.thinkingRequested, thinking)
        for _ in 0..<250 {
            if !controller.isGenerating { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertFalse(controller.isGenerating, "Synthetic HTTP reply must finish")
        XCTAssertNil(controller.errorText)
        XCTAssertEqual(controller.messages.last?.status, .complete)
        XCTAssertEqual(controller.messages.last?.thinkingRequested, thinking)
        XCTAssertEqual(ThinkingSwitchURLProtocol.requests.count, count + 1)
        let request = try XCTUnwrap(ThinkingSwitchURLProtocol.requests.last)
        let body = try XCTUnwrap(request.httpBody)
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
        XCTAssertEqual(payload["model"] as? String, f.catalog.active?.modelID)
        return payload
    }

    @MainActor private func assertSendBlocked(_ controller: ChatController) {
        let count = ThinkingSwitchURLProtocol.requests.count
        let messages = controller.messages
        controller.draft = "keep this unsent question"
        controller.send()
        XCTAssertFalse(controller.isGenerating)
        XCTAssertEqual(ThinkingSwitchURLProtocol.requests.count, count)
        XCTAssertEqual(controller.messages, messages)
        XCTAssertEqual(controller.draft, "keep this unsent question")
    }

    @MainActor func testExplicitThinkingSurvivesAToBUnsupportedAndBackWithEffectivePayloads() async throws {
        let f = try fixture(), controller = f.controller
        defer { f.cleanup() }
        await controller.load()
        XCTAssertTrue(controller.supportsThinking)
        XCTAssertTrue(controller.thinkingEnabled, "深度思考内置默认开")
        XCTAssertTrue(controller.setThinking(true))
        XCTAssertTrue(controller.setWebSearch(true))
        let aConfigurationID = controller.modeConfigurationID
        let aPayload = try await send(f, thinking: true)
        XCTAssertEqual((aPayload["thinking"] as? [String: String])?["type"], "enabled")
        XCTAssertNotNil(aPayload["plugins"])

        controller.selectModel(f.b.id)
        XCTAssertNotEqual(controller.modeConfigurationID, aConfigurationID)
        XCTAssertTrue(controller.thinkingEnabled)
        XCTAssertTrue(controller.webSearchEnabled, "智能搜索内置默认开，切模型不清零（不支持时 payload 降级）")
        let bConfigurationID = controller.modeConfigurationID
        let bPayload = try await send(f, thinking: true)
        XCTAssertEqual((bPayload["reasoning"] as? [String: Bool])?["enabled"], true)
        XCTAssertNil(bPayload["thinking"])
        XCTAssertNil(bPayload["plugins"])

        controller.selectModel(f.unsupported.id)
        XCTAssertNotEqual(controller.modeConfigurationID, bConfigurationID)
        XCTAssertTrue(controller.backendReady)
        XCTAssertFalse(controller.supportsThinking)
        XCTAssertFalse(controller.thinkingEnabled)
        XCTAssertFalse(controller.setThinking(true), "Unsupported capability must reject opt-in")
        let unsupportedPayload = try await send(f, thinking: false)
        for field in ["thinking", "reasoning", "reasoning_effort", "amore_thinking", "plugins"] {
            XCTAssertNil(unsupportedPayload[field], "Unsupported model must not receive \(field)")
        }

        controller.selectModel(f.a.id)
        XCTAssertTrue(controller.thinkingEnabled, "Unsupported model must not erase explicit intent")
        XCTAssertTrue(controller.webSearchEnabled)
        let restoredPayload = try await send(f, thinking: true)
        XCTAssertEqual((restoredPayload["thinking"] as? [String: String])?["type"], "enabled")
        XCTAssertNotNil(restoredPayload["plugins"], "切回支持搜索的模型自动恢复搜索")
        await controller.flushLocalState()
    }

    @MainActor func testManualOffSurvivesSwitchesAndSameModelRefreshWithoutResurrection() async throws {
        let f = try fixture(), controller = f.controller
        defer { f.cleanup() }
        await controller.load()
        XCTAssertTrue(controller.setThinking(true))
        controller.selectModel(f.b.id)
        XCTAssertTrue(controller.thinkingEnabled)
        XCTAssertTrue(controller.setThinking(false))
        for profile in [f.a, f.unsupported, f.b] {
            controller.selectModel(profile.id)
            controller.refreshBackend()
            XCTAssertFalse(controller.thinkingEnabled)
        }
        let configurationID = controller.modeConfigurationID
        controller.refreshBackend()
        XCTAssertEqual(controller.modeConfigurationID, configurationID)
        XCTAssertFalse(controller.thinkingEnabled)
        // 偏好可关，但发送时深度思考强制开（模型支持时）。
        let payload = try await send(f, thinking: true)
        XCTAssertEqual((payload["reasoning"] as? [String: Bool])?["enabled"], true)
        XCTAssertNil(payload["plugins"])
        await controller.flushLocalState()
    }

    @MainActor func testExplicitOffWhileUnsupportedClearsLatentPreference() async throws {
        let f = try fixture(), controller = f.controller
        defer { f.cleanup() }
        await controller.load()
        XCTAssertTrue(controller.setThinking(true))
        controller.selectModel(f.unsupported.id)
        XCTAssertFalse(controller.thinkingEnabled)
        XCTAssertTrue(controller.setThinking(false))
        controller.selectModel(f.a.id)
        XCTAssertFalse(controller.thinkingEnabled, "Explicit off also clears a suspended preference")
    }

    @MainActor func testNeverEnabledThinkingStaysOffAcrossSupportedModelsAndRefreshes() async throws {
        let f = try fixture(), controller = f.controller
        defer { f.cleanup() }
        await controller.load()
        for profile in [f.b, f.unsupported, f.a] {
            controller.selectModel(profile.id)
            controller.refreshBackend()
            // 内置默认开：支持思考的模型直接开，不支持的自动降级为关。
            XCTAssertEqual(controller.thinkingEnabled, controller.supportsThinking)
        }
    }

    @MainActor func testSameBYOKModelRefreshKeepsModesButCredentialOutageOnlySuspendsThinking() async throws {
        let f = try fixture(), controller = f.controller
        defer { f.cleanup() }
        await controller.load()
        XCTAssertTrue(controller.setThinking(true))
        XCTAssertTrue(controller.setWebSearch(true))
        let configurationID = controller.modeConfigurationID
        controller.selectModel(f.a.id)
        controller.refreshBackend()
        XCTAssertEqual(controller.modeConfigurationID, configurationID)
        XCTAssertTrue(controller.thinkingEnabled)
        XCTAssertTrue(controller.webSearchEnabled)

        f.credentials.remove(for: f.a.id)
        controller.refreshBackend()
        XCTAssertFalse(controller.backendReady)
        XCTAssertFalse(controller.supportsThinking)
        XCTAssertFalse(controller.thinkingEnabled)
        XCTAssertTrue(controller.webSearchEnabled, "搜索偏好保留，发送时按能力降级")
        XCTAssertNotEqual(controller.modeConfigurationID, configurationID)
        XCTAssertFalse(controller.setThinking(true))
        assertSendBlocked(controller)
        controller.refreshBackend()
        try f.credentials.save("synthetic-key", for: f.a.id)
        controller.refreshBackend()
        XCTAssertTrue(controller.thinkingEnabled)
        XCTAssertTrue(controller.webSearchEnabled)

        XCTAssertTrue(controller.setThinking(false))
        f.credentials.remove(for: f.a.id)
        controller.refreshBackend()
        try f.credentials.save("synthetic-key", for: f.a.id)
        controller.refreshBackend()
        XCTAssertFalse(controller.thinkingEnabled)
        let payload = try await send(f, thinking: true)
        XCTAssertEqual((payload["thinking"] as? [String: String])?["type"], "enabled", "发送时强制开")
        await controller.flushLocalState()
    }

    @MainActor func testServerRouteLossSuspendsThinkingAndRestoresOnlyExplicitPreference() async throws {
        let f = try fixture(), controller = f.controller
        defer { f.cleanup() }
        await controller.load()
        let remote = BackendServerModel(id: 73, label: "Thinking server", model: "thinking-server",
            provider: "fixture", supportsThinking: true, supportsWebSearch: true,
            maxOutputTokens: 4096, routeCount: 1)
        controller.setServerAccessToken("synthetic-server-token")
        controller.updateServerModels([remote])
        controller.activateServerModel(remote)
        XCTAssertTrue(controller.thinkingEnabled, "深度思考内置默认开")
        XCTAssertTrue(controller.setThinking(true))
        XCTAssertTrue(controller.setWebSearch(true))
        let profileID = f.catalog.activeID
        let configurationID = controller.modeConfigurationID
        let firstPayload = try await send(f, thinking: true)
        XCTAssertEqual(firstPayload["amore_thinking"] as? Bool, true)
        XCTAssertEqual(firstPayload["amore_web_search"] as? Bool, true)

        controller.updateServerModels([])
        XCTAssertEqual(f.catalog.activeID, profileID)
        XCTAssertFalse(controller.backendReady)
        XCTAssertFalse(controller.supportsThinking)
        XCTAssertFalse(controller.thinkingEnabled)
        XCTAssertTrue(controller.webSearchEnabled, "搜索偏好保留，发送时按能力降级")
        XCTAssertNotEqual(controller.modeConfigurationID, configurationID)
        XCTAssertFalse(controller.setThinking(true))
        assertSendBlocked(controller)
        controller.refreshBackend()
        XCTAssertFalse(controller.thinkingEnabled)
        controller.updateServerModels([remote])
        XCTAssertEqual(f.catalog.activeID, profileID)
        XCTAssertTrue(controller.supportsThinking)
        XCTAssertTrue(controller.thinkingEnabled)
        XCTAssertTrue(controller.webSearchEnabled)
        let restoredPayload = try await send(f, thinking: true)
        XCTAssertEqual(restoredPayload["amore_thinking"] as? Bool, true)
        XCTAssertEqual(restoredPayload["amore_web_search"] as? Bool, true)

        XCTAssertTrue(controller.setThinking(false))
        controller.updateServerModels([])
        controller.refreshBackend()
        controller.updateServerModels([remote])
        controller.refreshBackend()
        XCTAssertFalse(controller.thinkingEnabled, "Route recovery must honor a subsequent explicit off")
        // 偏好关不影响发送：思考+搜索发送时强制开（模型支持时）。
        let offPayload = try await send(f, thinking: true)
        XCTAssertEqual(offPayload["amore_thinking"] as? Bool, true)
        XCTAssertEqual(offPayload["amore_web_search"] as? Bool, true)
        await controller.flushLocalState()
    }

    @MainActor func testLoadingGuardRejectsPreferenceChangesWithoutLosingAcceptedOptIn() async throws {
        let f = try fixture(), controller = f.controller
        defer { f.cleanup() }
        // Initialization schedules load, but cannot run it before this actor yields.
        XCTAssertTrue(controller.isLoading)
        XCTAssertFalse(controller.setThinking(true))
        await controller.load()
        XCTAssertTrue(controller.thinkingEnabled, "深度思考内置默认开")
        XCTAssertTrue(controller.setThinking(true))
        controller.isLoading = true
        XCTAssertFalse(controller.setThinking(false))
        controller.isLoading = false
        controller.refreshBackend()
        XCTAssertTrue(controller.thinkingEnabled)
    }
}
