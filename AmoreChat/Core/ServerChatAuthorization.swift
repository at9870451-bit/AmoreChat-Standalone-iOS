import Foundation

/// An account snapshot, not a credential. Its generation must change on account changes.
struct ServerChatIdentity: Equatable, Sendable {
    let userID: Int64
    let generation: UInt64
}

/// The owner of these closures validates identity/generation before and after awaits.
/// No credential, request, or output is persisted by the streaming wrapper.
struct ServerChatAuthorization: Sendable {
    let identity: ServerChatIdentity
    let accessToken: @Sendable () async throws -> String
    let recoverAfterRejection: @Sendable (String) async throws -> String
}

struct AuthorizedServerChatBackend: ChatBackend {
    let isConfigured = true
    let supportsThinking: Bool
    let supportsWebSearch: Bool
    private let authorization: ServerChatAuthorization
    private let makeBackend: @Sendable (String) -> any ChatBackend

    init(authorization: ServerChatAuthorization, supportsThinking: Bool, supportsWebSearch: Bool,
         makeBackend: @escaping @Sendable (String) -> any ChatBackend) {
        self.authorization = authorization
        self.supportsThinking = supportsThinking
        self.supportsWebSearch = supportsWebSearch
        self.makeBackend = makeBackend
    }

    func stream(messages: [ChatMessage], options: ChatOptions) async throws -> AsyncThrowingStream<BackendChunk, Error> {
        try Task.checkCancellation()
        let initialToken = try await authorization.accessToken()
        try Task.checkCancellation()
        let lifetime = ServerChatStreamLifetime()
        return try await withTaskCancellationHandler(operation: {
            try Task.checkCancellation()
            return AsyncThrowingStream { continuation in
                continuation.onTermination = { @Sendable _ in lifetime.cancel() }
                let child = Task<Void, Never> {
                    var token = initialToken
                    var retried = false
                    var exposedChunk = false
                    var receivedOutput = false
                    do {
                        while true {
                            try Task.checkCancellation()
                            do {
                                // Each attempt has its own iterator. Never forward callbacks from
                                // a superseded transport directly into the public continuation.
                                let upstream = try await makeBackend(token).stream(messages: messages, options: options)
                                try Task.checkCancellation()
                                for try await chunk in upstream {
                                    try Task.checkCancellation()
                                    // Even empty text or metadata forbids replay. Metadata is not
                                    // proof of a successful answer, but may indicate paid work.
                                    exposedChunk = true
                                    switch chunk {
                                    case .text(let value), .reasoning(let value):
                                        receivedOutput = receivedOutput || !value.isEmpty
                                    case .sources, .skills: break
                                    }
                                    if case .terminated = continuation.yield(chunk) {
                                        throw CancellationError()
                                    }
                                }
                                try Task.checkCancellation()
                                guard receivedOutput else { throw ServerChatMissingOutput() }
                                continuation.finish()
                                return
                            } catch {
                                try Task.checkCancellation()
                                guard !retried, !exposedChunk,
                                      (error as? ChatHTTPFailure) == .serverUnauthorized else { throw error }
                                retried = true
                                token = try await authorization.recoverAfterRejection(token)
                                try Task.checkCancellation()
                            }
                        }
                    } catch {
                        continuation.finish(throwing: Task.isCancelled ? CancellationError() : error)
                    }
                }
                lifetime.attach(child)
            }
        }, onCancel: { lifetime.cancel() })
    }
}

/// Also handles termination racing the producer's initial task registration.
private final class ServerChatStreamLifetime: @unchecked Sendable {
    private let lock = NSLock()
    private var task: Task<Void, Never>?
    private var terminated = false

    func attach(_ value: Task<Void, Never>) {
        lock.lock()
        let cancelNow = terminated
        if !cancelNow { task = value }
        lock.unlock()
        if cancelNow { value.cancel() }
    }

    func cancel() {
        lock.lock()
        terminated = true
        let value = task
        task = nil
        lock.unlock()
        value?.cancel()
    }
}

private struct ServerChatMissingOutput: LocalizedError, ChatFailureClassifying {
    var failureReason: MessageFailureReason { .invalidResponse }
    var errorDescription: String? { "服务器未返回有效的回复正文或推理内容，请稍后重试。" }
}
