import Foundation

private final class AuthProbeProtocol: URLProtocol, @unchecked Sendable {
    enum Reply { case json(Int, String), html(Int), offline, hold }
    static let lock = NSLock()
    static var handler: (URLRequest) -> Reply = { _ in .offline }
    static var requests = [URLRequest]()
    static var held: AuthProbeProtocol?
    static func reset(_ handler: @escaping (URLRequest) -> Reply) {
        lock.lock(); defer { lock.unlock() }
        Self.handler = handler; requests = []; held = nil
    }
    static func count(_ suffix: String) -> Int {
        lock.lock(); defer { lock.unlock() }
        return requests.filter { $0.url?.path.hasSuffix(suffix) == true }.count
    }
    static func release(_ reply: Reply) {
        lock.lock(); let connection = held; held = nil; lock.unlock()
        connection?.deliver(reply)
    }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.lock.lock(); Self.requests.append(request); let reply = Self.handler(request)
        if case .hold = reply { Self.held = self }
        Self.lock.unlock()
        if case .hold = reply {} else { deliver(reply) }
    }
    override func stopLoading() {}
    func deliver(_ reply: Reply) {
        let status: Int, mime: String, bytes: Data
        switch reply {
        case .offline: client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet)); return
        case .hold: return
        case .html(let code): status = code; mime = "text/html"; bytes = Data("<html>synthetic challenge</html>".utf8)
        case .json(let code, let text): status = code; mime = "application/json"; bytes = Data(text.utf8)
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": mime])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: bytes); client?.urlProtocolDidFinishLoading(self)
    }
}

@MainActor private final class ProbePersistence: AuthSessionPersistence {
    var credentials: AuthSessionCredentials?
    var snapshot: AuthSessionSnapshot?
    var clears = 0
    func loadCredentials() throws -> AuthSessionCredentials? { credentials }
    func saveCredentials(_ value: AuthSessionCredentials) throws { credentials = value }
    func loadSnapshot() throws -> AuthSessionSnapshot? { snapshot }
    func saveSnapshot(_ value: AuthSessionSnapshot) throws { snapshot = value }
    func clear() { credentials = nil; snapshot = nil; clears += 1 }
}

@main private struct NativeAuthSelfCheck {
    private struct Failure: Error { let code: Int }
    private static let userJSON = #"{"id":42,"username":"invented","role":"USER","tokenBalance":1,"inviteCode":"SYNTHETIC","inviteCount":0,"enabled":true}"#
    private static var authJSON: String { "{\"token\":\"new-access\",\"expiresInSeconds\":900,\"refreshToken\":\"new-refresh\",\"user\":" + userJSON + "}" }
    private static func require(_ condition: Bool, _ code: Int) throws { if !condition { throw Failure(code: code) } }
    @MainActor private static func wait(_ code: Int, _ predicate: () -> Bool) async throws {
        for _ in 0..<300 {
            if predicate() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        throw Failure(code: code)
    }
    @MainActor private static func saved(expired: Bool = false) throws -> ProbePersistence {
        let value = ProbePersistence()
        value.credentials = AuthSessionCredentials(accessToken: "old-access", refreshToken: "old-refresh",
            expiresAt: Date().addingTimeInterval(expired ? -60 : 900), userID: 42, origin: DeviceAuthSessionPersistence.origin)
        let user = try JSONDecoder().decode(BackendUser.self, from: Data(userJSON.utf8))
        value.snapshot = AuthSessionSnapshot(user: user, publicConfig: nil, models: [], verifiedAt: Date(), origin: DeviceAuthSessionPersistence.origin)
        return value
    }
    private static func client() -> BackendClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [AuthProbeProtocol.self]
        config.httpCookieStorage = nil; config.urlCache = nil
        return BackendClient(session: URLSession(configuration: config))
    }
    @MainActor static func main() async throws {
        AuthProbeProtocol.reset { _ in .offline }
        let offlineSaved = try saved(), offline = BackendAuthStore(client: client(), persistence: offlineSaved)
        await offline.start()
        try require(offline.user?.id == 42 && offline.isSignedIn, 1)
        try await wait(2) { offline.authStatus == .offline }
        try require(offline.currentAccessToken == nil && offlineSaved.clears == 0, 3)
        offline.logout()
        try require(offline.user == nil && offlineSaved.clears == 1, 4)
        try await Task.sleep(for: .milliseconds(50))

        AuthProbeProtocol.reset { _ in .offline }
        let emptySaved = ProbePersistence(), empty = BackendAuthStore(client: client(), persistence: emptySaved)
        await empty.start()
        try require(!empty.isSignedIn && empty.user == nil && empty.currentAccessToken == nil, 5)
        empty.logout()
        try await Task.sleep(for: .milliseconds(50))

        AuthProbeProtocol.reset { request in
            request.url!.path.hasSuffix("/me") ? .html(401) : .offline
        }
        let challengeSaved = try saved(), challenge = BackendAuthStore(client: client(), persistence: challengeSaved)
        await challenge.start()
        try await wait(6) { challenge.authStatus == .offline }
        try require(challenge.user?.id == 42 && !challenge.requiresReauthentication && challengeSaved.clears == 0, 7)
        try require(AuthProbeProtocol.count("/refresh") == 0, 8)
        challenge.logout()
        try await Task.sleep(for: .milliseconds(50))

        AuthProbeProtocol.reset { request in
            switch request.url!.path {
            case "/api/v1/auth/refresh": return .hold
            case "/api/v1/auth/me": return .json(200, userJSON)
            case "/api/v1/ai/models": return .json(200, #"{"data":[]}"#)
            default: return .offline
            }
        }
        let rotatedSaved = try saved(expired: true), rotated = BackendAuthStore(client: client(), persistence: rotatedSaved)
        await rotated.start()
        guard let liveAuthorization = rotated.chatAuthorization else { throw Failure(code: 15) }
        let chatPreflight = Task { try await liveAuthorization.accessToken() }
        let simultaneous = Task { await rotated.loadServerModels() }
        try await wait(9) { AuthProbeProtocol.count("/refresh") == 1 }
        try require(rotatedSaved.credentials?.refreshPending == true, 10)
        AuthProbeProtocol.release(.json(200, authJSON))
        await simultaneous.value
        let chatToken = try await chatPreflight.value
        try require(chatToken == "new-access", 16)
        try await wait(11) { rotated.canUseServer }
        try require(AuthProbeProtocol.count("/refresh") == 1 && rotatedSaved.credentials?.refreshToken == "new-refresh"
            && rotatedSaved.credentials?.accessToken == "new-access" && rotatedSaved.credentials?.refreshPending == false, 12)
        rotated.logout()
        try await Task.sleep(for: .milliseconds(50))

        AuthProbeProtocol.reset { request in request.url!.path.hasSuffix("/refresh") ? .hold : .offline }
        let lateSaved = try saved(expired: true), late = BackendAuthStore(client: client(), persistence: lateSaved)
        await late.start()
        try await wait(13) { AuthProbeProtocol.count("/refresh") == 1 }
        late.logout()
        AuthProbeProtocol.release(.json(200, authJSON))
        try await Task.sleep(for: .milliseconds(80))
        try require(late.user == nil && late.currentAccessToken == nil && lateSaved.credentials == nil && !late.isSignedIn, 14)
        print("native_auth_selfcheck cases=5 passed=5 chatPreflightRotation=true network=intercepted credentials=synthetic-only simulator=false")
    }
}
