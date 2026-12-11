import Foundation

// Native Foundation executable. All history/credentials exist only in memory and
// are invented; never accesses URLSession, keychain, archives, UIKit or XCTest.
private enum ChatAuthProbeError: Error, Sendable, Equatable { case access, recovery, offline, exhausted }
private struct ChatAuthProbeStep: Sendable {
    var chunks: [BackendChunk] = []
    var failure: ChatHTTPFailure? = nil
    var offline = false
    var hold = false
    var synchronousFailure = false
}
private actor ChatAuthProbe {
    struct Request: Sendable {
        let token: String
        let messages: [ChatMessage]
        let options: ChatOptions
    }
    private var steps: [ChatAuthProbeStep]
    private(set) var requests: [Request] = []
    private(set) var accessCalls = 0
    private(set) var recoveries: [String] = []
    private(set) var terminations = 0
    private(set) var lateTerminatedYields = 0
    private var held: AsyncThrowingStream<BackendChunk, Error>.Continuation?
    private let accessFailure: Bool
    private let recoveryFailure: Bool

    init(_ steps: [ChatAuthProbeStep], accessFailure: Bool = false, recoveryFailure: Bool = false) {
        self.steps = steps; self.accessFailure = accessFailure; self.recoveryFailure = recoveryFailure
    }
    func access() throws -> String {
        accessCalls += 1
        if accessFailure { throw ChatAuthProbeError.access }
        return "synthetic-access-a"
    }
    func recover(_ rejected: String) throws -> String {
        recoveries.append(rejected)
        if recoveryFailure { throw ChatAuthProbeError.recovery }
        return "synthetic-access-b"
    }
    func stream(_ token: String, _ messages: [ChatMessage], _ options: ChatOptions) throws -> AsyncThrowingStream<BackendChunk, Error> {
        requests.append(Request(token: token, messages: messages, options: options))
        guard !steps.isEmpty else { throw ChatAuthProbeError.exhausted }
        let step = steps.removeFirst()
        if step.synchronousFailure, let failure = step.failure { throw failure }
        let pair = AsyncThrowingStream<BackendChunk, Error>.makeStream()
        pair.continuation.onTermination = { @Sendable _ in Task { await self.terminated() } }
        for chunk in step.chunks { pair.continuation.yield(chunk) }
        if step.hold { held = pair.continuation }
        else if let failure = step.failure { pair.continuation.finish(throwing: failure) }
        else if step.offline { pair.continuation.finish(throwing: ChatAuthProbeError.offline) }
        else { pair.continuation.finish() }
        return pair.stream
    }
    private func terminated() { terminations += 1 }
    func lateWrite() {
        // Deliberately misbehaving old callback, after the consumer was cancelled.
        if let held, case .terminated = held.yield(.text("synthetic-late-output")) { lateTerminatedYields += 1 }
        held?.finish(throwing: ChatHTTPFailure.serverUnauthorized)
        held = nil
    }
    func backend() -> AuthorizedServerChatBackend {
        AuthorizedServerChatBackend(authorization: ServerChatAuthorization(
            identity: ServerChatIdentity(userID: 42, generation: 7),
            accessToken: { try await self.access() },
            recoverAfterRejection: { try await self.recover($0) }),
            supportsThinking: true, supportsWebSearch: true,
            makeBackend: { ChatAuthProbeBackend(probe: self, token: $0) })
    }
}
private struct ChatAuthProbeBackend: ChatBackend {
    let isConfigured = true
    let probe: ChatAuthProbe
    let token: String
    func stream(messages: [ChatMessage], options: ChatOptions) async throws -> AsyncThrowingStream<BackendChunk, Error> {
        try await probe.stream(token, messages, options)
    }
}

@main private struct NativeChatAuthSelfCheck {
    private struct CheckFailure: Error, CustomStringConvertible {
        let check: Int
        var description: String { "native_chat_auth_selfcheck failed check=\(check)" }
    }
    private static let history = [ChatMessage(role: .user, content: "synthetic-question"),
        ChatMessage(role: .assistant, content: "synthetic-answer", reasoning: "synthetic-reasoning"),
        ChatMessage(role: .user, content: "synthetic-follow-up")]
    private static let options = ChatOptions(deepThinking: true, webSearch: true)
    private static func require(_ condition: Bool, _ check: Int) throws {
        if !condition { throw CheckFailure(check: check) }
    }
    private static func collect(_ backend: any ChatBackend) async -> (chunks: Int, error: Error?) {
        var count = 0
        do {
            let stream = try await backend.stream(messages: history, options: options)
            for try await _ in stream { count += 1 }
            return (count, nil)
        } catch { return (count, error) }
    }
    private static func wait(_ check: Int, _ condition: @escaping () async -> Bool) async throws {
        for _ in 0..<400 {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        throw CheckFailure(check: check)
    }
    private static func policy(_ status: Int, _ mime: String?, _ body: String, _ server: Bool) -> ChatHTTPFailure? {
        ChatHTTPFailurePolicy.classify(status: status, mediaType: mime, data: Data(body.utf8), isServer: server)
    }

    static func main() async throws {
        var checks = 0, scenarios = 0
        func check(_ condition: Bool) throws { checks += 1; try require(condition, checks) }
        let unauthorized = #"{"error":{"code":"UNAUTHORIZED"}}"#
        try check(policy(401, "application/json; charset=utf-8", unauthorized, true) == .serverUnauthorized)
        try check(policy(401, "application/problem+json", unauthorized, true) == .serverUnauthorized)
        try check(policy(401, "text/plain", unauthorized, true) == .accessDenied)
        for status in [200, 401, 403, 502] {
            try check(policy(status, "text/html", "synthetic challenge", true) == .gatewayVerification)
            try check(policy(status, "application/json", " \u{feff}<!DOCTYPE html><html>challenge</html>", false) == .gatewayVerification)
        }
        for body in [#"{"error":{"code":"ACCOUNT_DISABLED"}}"#, #"{"code":"UNAUTHORIZED"}"#,
                     #"{"error":{"code":"authentication_error"}}"#, "not-json", "[]"] {
            try check(policy(401, "application/json", body, true) == .accessDenied)
        }
        for body in [unauthorized, #"{"error":{"code":"ACCOUNT_DISABLED"}}"#, #"{"error":{"code":"FORBIDDEN"}}"#] {
            try check(policy(403, "application/json", body, true) == .accessDenied)
        }
        try check(policy(200, "application/json", unauthorized, true) == nil)
        try check(policy(503, "application/json", unauthorized, true) == nil)
        try check(policy(401, "application/json", #"{"error":"bad key"}"#, false) == .providerUnauthorized)
        try check(policy(401, "application/json", "malformed", false) == .accessDenied)
        try check(policy(403, "application/json", #"{"error":{"code":"insufficient_quota"}}"#, false) == .accessDenied)
        for code in ["invalid_api_key", "invalid_key", "authentication_error"] {
            try check(policy(403, "application/json", "{\"error\":{\"code\":\"\(code)\"}}", false) == .providerUnauthorized)
        }
        try check(policy(401, "application/json", String(repeating: " ", count: 65_537) + unauthorized, true) == .accessDenied)
        try check(policy(200, nil, String(repeating: " ", count: 512) + "<html>", true) == nil)
        try check(ChatHTTPFailure.serverUnauthorized.failureReason == .serverAuthentication)
        try check(ChatHTTPFailure.providerUnauthorized.failureReason == .providerAuthentication)
        try check(ChatHTTPFailure.gatewayVerification.failureReason == .gatewayVerification)
        try check(ChatHTTPFailure.accessDenied.failureReason == .accessDenied)
        scenarios += 1

        for synchronous in [false, true] {
            let probe = ChatAuthProbe([ChatAuthProbeStep(failure: .serverUnauthorized, synchronousFailure: synchronous),
                                      ChatAuthProbeStep(chunks: [.text("synthetic-final")])])
            let backend = await probe.backend()
            let result = await collect(backend)
            let requests = await probe.requests, recovered = await probe.recoveries
            try check(result.error == nil && result.chunks == 1)
            try check(backend.isConfigured && backend.supportsThinking && backend.supportsWebSearch)
            try check(requests.count == 2 && recovered.count == 1)
            try check(requests.first?.token == recovered.first && requests.first?.token != requests.last?.token)
            try check(requests.allSatisfy { $0.messages == history && $0.options.deepThinking && $0.options.webSearch })
            scenarios += 1
        }
        let twice = ChatAuthProbe([ChatAuthProbeStep(failure: .serverUnauthorized), ChatAuthProbeStep(failure: .serverUnauthorized)])
        let twiceResult = await collect(await twice.backend())
        try check(twiceResult.error as? ChatHTTPFailure == .serverUnauthorized && twiceResult.chunks == 0)
        let twiceRequests = await twice.requests, twiceRecoveries = await twice.recoveries
        try check(twiceRequests.count == 2 && twiceRecoveries.count == 1)
        scenarios += 1

        // A policy result, never status alone, decides whether a server refresh is allowed.
        let noReplay: [ChatHTTPFailure] = [
            policy(403, "text/html", "<html>challenge</html>", true)!,
            policy(401, "application/json", "{}", false)!,
            policy(403, "application/json", #"{"error":{"code":"invalid_api_key"}}"#, false)!,
            policy(403, "application/json", #"{"error":{"code":"FORBIDDEN"}}"#, true)!,
            policy(403, "application/json", "{}", false)!
        ]
        for failure in noReplay {
            let probe = ChatAuthProbe([ChatAuthProbeStep(failure: failure)])
            let result = await collect(await probe.backend())
            let requests = await probe.requests, recovered = await probe.recoveries
            try check(result.error as? ChatHTTPFailure == failure && result.chunks == 0)
            try check(requests.count == 1 && recovered.isEmpty)
            scenarios += 1
        }
        let network = ChatAuthProbe([ChatAuthProbeStep(offline: true)])
        let networkResult = await collect(await network.backend())
        let networkRequests = await network.requests, networkRecoveries = await network.recoveries
        try check(networkResult.error as? ChatAuthProbeError == .offline)
        try check(networkRequests.count == 1 && networkRecoveries.isEmpty)
        scenarios += 1

        for chunk: BackendChunk in [.text("synthetic-partial"), .reasoning("synthetic-partial"),
                                    .text(""), .sources([]), .skills([])] {
            let probe = ChatAuthProbe([ChatAuthProbeStep(chunks: [chunk], failure: .serverUnauthorized)])
            let result = await collect(await probe.backend())
            let requests = await probe.requests, recovered = await probe.recoveries
            try check(result.error as? ChatHTTPFailure == .serverUnauthorized && result.chunks == 1)
            try check(requests.count == 1 && recovered.isEmpty)
            scenarios += 1
        }
        let metadata = ChatAuthProbe([ChatAuthProbeStep(chunks: [.sources([]), .skills([])])])
        let metadataResult = await collect(await metadata.backend())
        let metadataRequests = await metadata.requests, metadataRecoveries = await metadata.recoveries
        try check((metadataResult.error as? ChatFailureClassifying)?.failureReason == .invalidResponse)
        try check(metadataResult.chunks == 2 && metadataRequests.count == 1 && metadataRecoveries.isEmpty)
        scenarios += 1
        let access = ChatAuthProbe([], accessFailure: true)
        let accessResult = await collect(await access.backend())
        let accessRequests = await access.requests, accessRecoveries = await access.recoveries
        try check(accessResult.error as? ChatAuthProbeError == .access)
        try check(accessRequests.isEmpty && accessRecoveries.isEmpty)
        scenarios += 1
        let recovery = ChatAuthProbe([ChatAuthProbeStep(failure: .serverUnauthorized)], recoveryFailure: true)
        let recoveryResult = await collect(await recovery.backend())
        let recoveryRequests = await recovery.requests, recoveryCalls = await recovery.recoveries
        try check(recoveryResult.error as? ChatAuthProbeError == .recovery)
        try check(recoveryRequests.count == 1 && recoveryCalls.count == 1)
        scenarios += 1

        let cancelled = ChatAuthProbe([ChatAuthProbeStep(hold: true),
                                       ChatAuthProbeStep(chunks: [.text("synthetic-new-stream")])])
        let cancelBackend = await cancelled.backend()
        let consumer = Task { await collect(cancelBackend) }
        try await wait(900) { await cancelled.requests.count == 1 }
        consumer.cancel()
        let cancelResult = await consumer.value
        try await wait(901) { await cancelled.terminations >= 1 }
        let replacement = await collect(cancelBackend)
        await cancelled.lateWrite()
        let cancelRequests = await cancelled.requests, cancelRecoveries = await cancelled.recoveries
        let rejectedLateWrites = await cancelled.lateTerminatedYields
        // AsyncThrowingStream permits cancellation to end iteration normally or throw.
        try check(cancelResult.chunks == 0 && (cancelResult.error == nil || cancelResult.error is CancellationError))
        try check(replacement.chunks == 1 && replacement.error == nil)
        try check(cancelRequests.count == 2 && cancelRecoveries.isEmpty && rejectedLateWrites == 1)
        scenarios += 1
        print("native_chat_auth_selfcheck checks=\(checks) scenarios=\(scenarios)")
    }
}
