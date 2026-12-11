import Foundation
import XCTest
@testable import AmoreChatStandalone

private enum ServerAuthorizationFixtureError: Error, Equatable { case access, recovery, network }
private actor ServerAuthorizationFixture {
    struct Call: Sendable {
        let token: String
        let messages: [ChatMessage]
        let options: ChatOptions
    }
    struct Step: Sendable {
        var chunks: [BackendChunk] = []
        var failure: ChatHTTPFailure? = nil
        var hold = false
        var throwsBeforeStream = false
    }
    private var steps: [Step]
    private(set) var calls: [Call] = []
    private(set) var recoveries: [String] = []
    private(set) var terminations = 0
    private let accessFails: Bool
    private let recoveryFails: Bool
    private var held: AsyncThrowingStream<BackendChunk, Error>.Continuation?

    init(_ steps: [Step], accessFails: Bool = false, recoveryFails: Bool = false) {
        self.steps = steps; self.accessFails = accessFails; self.recoveryFails = recoveryFails
    }
    func access() throws -> String {
        if accessFails { throw ServerAuthorizationFixtureError.access }
        return "invented-access-a"
    }
    func recover(_ token: String) throws -> String {
        recoveries.append(token)
        if recoveryFails { throw ServerAuthorizationFixtureError.recovery }
        return "invented-access-b"
    }
    func open(_ token: String, _ messages: [ChatMessage], _ options: ChatOptions) throws -> AsyncThrowingStream<BackendChunk, Error> {
        calls.append(Call(token: token, messages: messages, options: options))
        guard !steps.isEmpty else { throw ServerAuthorizationFixtureError.network }
        let step = steps.removeFirst()
        if step.throwsBeforeStream, let failure = step.failure { throw failure }
        let pair = AsyncThrowingStream<BackendChunk, Error>.makeStream()
        pair.continuation.onTermination = { @Sendable _ in Task { await self.terminated() } }
        for chunk in step.chunks { pair.continuation.yield(chunk) }
        if step.hold { held = pair.continuation }
        else if let failure = step.failure { pair.continuation.finish(throwing: failure) }
        else { pair.continuation.finish() }
        return pair.stream
    }
    private func terminated() { terminations += 1 }
    func lateWriteIsRejected() -> Bool {
        defer { held?.finish(); held = nil }
        guard let held else { return false }
        if case .terminated = held.yield(.text("invented-late-output")) { return true }
        return false
    }
    func backend() -> AuthorizedServerChatBackend {
        AuthorizedServerChatBackend(authorization: ServerChatAuthorization(
            identity: ServerChatIdentity(userID: 42, generation: 1),
            accessToken: { try await self.access() }, recoverAfterRejection: { try await self.recover($0) }),
            supportsThinking: true, supportsWebSearch: false,
            makeBackend: { ServerAuthorizationFixtureBackend(fixture: self, token: $0) })
    }
}
private struct ServerAuthorizationFixtureBackend: ChatBackend {
    let isConfigured = true
    let fixture: ServerAuthorizationFixture
    let token: String
    func stream(messages: [ChatMessage], options: ChatOptions) async throws -> AsyncThrowingStream<BackendChunk, Error> {
        try await fixture.open(token, messages, options)
    }
}

final class ServerChatAuthorizationTests: XCTestCase {
    private let messages = [ChatMessage(role: .user, content: "invented-question"),
                            ChatMessage(role: .assistant, content: "invented-history", reasoning: "invented-reasoning")]
    private let options = ChatOptions(deepThinking: true, webSearch: false)
    private func receive(_ backend: any ChatBackend) async -> (count: Int, error: Error?) {
        var count = 0
        do {
            let stream = try await backend.stream(messages: messages, options: options)
            for try await _ in stream { count += 1 }
            return (count, nil)
        } catch { return (count, error) }
    }
    private func wait(_ predicate: @escaping () async -> Bool) async throws {
        for _ in 0..<300 {
            if await predicate() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTFail("Synthetic event did not arrive")
        throw ServerAuthorizationFixtureError.network
    }
    private func classify(_ status: Int, _ body: String, server: Bool = true,
                          mime: String? = "application/json") -> ChatHTTPFailure? {
        ChatHTTPFailurePolicy.classify(status: status, mediaType: mime, data: Data(body.utf8), isServer: server)
    }

    func testOnlyTypedServerJSON401AllowsAccountRecovery() {
        let unauthorized = #"{"error":{"code":"UNAUTHORIZED"}}"#
        XCTAssertEqual(classify(401, unauthorized), .serverUnauthorized)
        XCTAssertEqual(classify(401, unauthorized, mime: "application/json; charset=utf-8"), .serverUnauthorized)
        XCTAssertEqual(classify(401, unauthorized, mime: "text/plain"), .accessDenied)
        XCTAssertEqual(classify(401, #"{"code":"UNAUTHORIZED"}"#), .accessDenied)
        XCTAssertEqual(classify(401, #"{"error":{"code":"ACCOUNT_DISABLED"}}"#), .accessDenied)
        XCTAssertEqual(classify(401, "malformed"), .accessDenied)
        XCTAssertEqual(classify(401, "[]"), .accessDenied)
        XCTAssertEqual(classify(403, unauthorized), .accessDenied)
        XCTAssertEqual(classify(403, #"{"error":{"code":"FORBIDDEN"}}"#), .accessDenied)
        XCTAssertNil(classify(200, unauthorized))
        XCTAssertNil(classify(503, unauthorized))
        XCTAssertEqual(ChatHTTPFailure.serverUnauthorized.failureReason, .serverAuthentication)
        XCTAssertEqual(ChatHTTPFailure.providerUnauthorized.failureReason, .providerAuthentication)
        XCTAssertEqual(ChatHTTPFailure.gatewayVerification.failureReason, .gatewayVerification)
        XCTAssertEqual(ChatHTTPFailure.accessDenied.failureReason, .accessDenied)
    }

    func testHTMLAlwaysMeansManualGatewayVerificationAndDetectionIsBounded() {
        for status in [200, 401, 403, 502] {
            XCTAssertEqual(classify(status, "challenge", mime: "text/html; charset=utf-8"), .gatewayVerification)
            XCTAssertEqual(classify(status, " \u{feff}<!doctype html><html>challenge</html>"), .gatewayVerification)
        }
        XCTAssertNil(classify(200, String(repeating: " ", count: 512) + "<html>", mime: nil))
        XCTAssertEqual(classify(401, String(repeating: " ", count: 65_537) + #"{"error":{"code":"UNAUTHORIZED"}}"#), .accessDenied)
    }

    func testBYOKDoesNotConfusePermissionAndKeyRejection() {
        XCTAssertEqual(classify(401, "{}", server: false), .providerUnauthorized)
        XCTAssertEqual(classify(401, "broken", server: false), .accessDenied)
        XCTAssertEqual(classify(403, #"{"error":{"code":"insufficient_quota"}}"#, server: false), .accessDenied)
        for code in ["invalid_api_key", "invalid_key", "authentication_error"] {
            XCTAssertEqual(classify(403, "{\"error\":{\"code\":\"\(code)\"}}", server: false), .providerUnauthorized)
        }
    }

    func testFirstRejectionRefreshesOnceAndReplaysIdenticalPayloadWithNewToken() async {
        for immediate in [false, true] {
            let fixture = ServerAuthorizationFixture([
                .init(failure: .serverUnauthorized, throwsBeforeStream: immediate),
                .init(chunks: [.text("invented-answer")])])
            let backend = await fixture.backend()
            let result = await receive(backend)
            let calls = await fixture.calls, recoveries = await fixture.recoveries
            XCTAssertNil(result.error); XCTAssertEqual(result.count, 1)
            XCTAssertTrue(backend.isConfigured); XCTAssertTrue(backend.supportsThinking); XCTAssertFalse(backend.supportsWebSearch)
            XCTAssertEqual(calls.count, 2); XCTAssertEqual(recoveries.count, 1)
            XCTAssertEqual(calls.first?.token, recoveries.first)
            XCTAssertNotEqual(calls.first?.token, calls.last?.token)
            XCTAssertTrue(calls.allSatisfy { $0.messages == messages && $0.options.deepThinking && !$0.options.webSearch })
        }
    }

    func testSecond401StopsAndEveryOtherFailureDoesNotRecover() async {
        let twice = ServerAuthorizationFixture([.init(failure: .serverUnauthorized), .init(failure: .serverUnauthorized)])
        let twiceResult = await receive(await twice.backend())
        let twiceCalls = await twice.calls, twiceRecoveries = await twice.recoveries
        XCTAssertEqual(twiceResult.error as? ChatHTTPFailure, .serverUnauthorized)
        XCTAssertEqual(twiceCalls.count, 2); XCTAssertEqual(twiceRecoveries.count, 1)
        for failure: ChatHTTPFailure in [.accessDenied, .gatewayVerification, .providerUnauthorized] {
            let fixture = ServerAuthorizationFixture([.init(failure: failure)])
            let result = await receive(await fixture.backend())
            let calls = await fixture.calls, recoveries = await fixture.recoveries
            XCTAssertEqual(result.error as? ChatHTTPFailure, failure)
            XCTAssertEqual(calls.count, 1); XCTAssertTrue(recoveries.isEmpty)
        }
    }

    func testAnyPartialChunkIncludingMetadataForbidsReplay() async {
        for chunk: BackendChunk in [.text("invented-partial"), .reasoning("invented-partial"),
                                    .text(""), .sources([]), .skills([])] {
            let fixture = ServerAuthorizationFixture([.init(chunks: [chunk], failure: .serverUnauthorized)])
            let result = await receive(await fixture.backend())
            let calls = await fixture.calls, recoveries = await fixture.recoveries
            XCTAssertEqual(result.count, 1)
            XCTAssertEqual(result.error as? ChatHTTPFailure, .serverUnauthorized)
            XCTAssertEqual(calls.count, 1); XCTAssertTrue(recoveries.isEmpty)
        }
    }

    func testMetadataAloneIsNotACompletedAnswer() async {
        let fixture = ServerAuthorizationFixture([.init(chunks: [.sources([]), .skills([])])])
        let result = await receive(await fixture.backend())
        let calls = await fixture.calls, recoveries = await fixture.recoveries
        XCTAssertEqual(result.count, 2)
        XCTAssertEqual((result.error as? ChatFailureClassifying)?.failureReason, .invalidResponse)
        XCTAssertEqual(calls.count, 1); XCTAssertTrue(recoveries.isEmpty)
    }

    func testAuthorizationFailuresPropagateUnchangedWithoutAnotherRequest() async {
        let access = ServerAuthorizationFixture([], accessFails: true)
        let accessResult = await receive(await access.backend())
        let accessCalls = await access.calls, accessRecoveries = await access.recoveries
        XCTAssertEqual(accessResult.error as? ServerAuthorizationFixtureError, .access)
        XCTAssertTrue(accessCalls.isEmpty); XCTAssertTrue(accessRecoveries.isEmpty)
        let recovery = ServerAuthorizationFixture([.init(failure: .serverUnauthorized)], recoveryFails: true)
        let recoveryResult = await receive(await recovery.backend())
        let recoveryCalls = await recovery.calls, recoveries = await recovery.recoveries
        XCTAssertEqual(recoveryResult.error as? ServerAuthorizationFixtureError, .recovery)
        XCTAssertEqual(recoveryCalls.count, 1); XCTAssertEqual(recoveries.count, 1)
    }

    func testCancellationTerminatesChildAndOldCallbackCannotReachReplacement() async throws {
        let fixture = ServerAuthorizationFixture([.init(hold: true), .init(chunks: [.text("invented-new-answer")])])
        let backend = await fixture.backend()
        let consumer = Task { await self.receive(backend) }
        try await wait { await fixture.calls.count == 1 }
        consumer.cancel()
        let cancelled = await consumer.value
        try await wait { await fixture.terminations >= 1 }
        let replacement = await receive(backend)
        let rejected = await fixture.lateWriteIsRejected()
        let calls = await fixture.calls, recoveries = await fixture.recoveries
        XCTAssertEqual(cancelled.count, 0)
        XCTAssertTrue(cancelled.error == nil || cancelled.error is CancellationError)
        XCTAssertNil(replacement.error); XCTAssertEqual(replacement.count, 1)
        XCTAssertTrue(rejected); XCTAssertEqual(calls.count, 2); XCTAssertTrue(recoveries.isEmpty)
    }
}
