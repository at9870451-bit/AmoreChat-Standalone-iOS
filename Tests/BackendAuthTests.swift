import Foundation
import XCTest
@testable import AmoreChatStandalone

// Every test session is intercepted; these fixtures never use real API credentials.
final class AuthFixture: @unchecked Sendable {
    enum Reply { case json(Int, String), html(Int), offline, hold }
    private let lock = NSLock()
    private var log: [URLRequest] = []
    private var held: [String: AuthFixtureURLProtocol] = [:]
    var route: (URLRequest) -> Reply = { _ in .offline }
    var requests: [URLRequest] { lock.lock(); defer { lock.unlock() }; return log }
    func receive(_ request: URLRequest, via connection: AuthFixtureURLProtocol) {
        lock.lock(); log.append(request); lock.unlock()
        let reply = route(request)
        if case .hold = reply {
            lock.lock(); held[request.url!.path] = connection; lock.unlock()
        } else { connection.deliver(reply) }
    }
    func release(_ path: String, _ reply: Reply) {
        lock.lock(); let connection = held.removeValue(forKey: path); lock.unlock()
        connection?.deliver(reply)
    }
    func client() -> BackendClient {
        let id = UUID().uuidString
        AuthFixtureURLProtocol.register(self, id: id)
        let config = URLSessionConfiguration.ephemeral
        config.httpAdditionalHeaders = ["X-Synthetic-Auth-Test": id]
        config.protocolClasses = [AuthFixtureURLProtocol.self]
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        return BackendClient(session: URLSession(configuration: config))
    }
    static let profile = #"{"id":42,"username":"synthetic","role":"USER","tokenBalance":123,"inviteCode":"TEST","inviteCount":0,"enabled":true}"#
    static let auth = "{\"token\":\"new-access\",\"expiresInSeconds\":900,\"refreshToken\":\"new-refresh\",\"refreshExpiresInSeconds\":2592000,\"user\":" + profile + "}"
}

final class AuthFixtureURLProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    private static var fixtures: [String: AuthFixture] = [:]
    static func register(_ fixture: AuthFixture, id: String) {
        lock.lock(); fixtures[id] = fixture; lock.unlock()
    }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let id = request.value(forHTTPHeaderField: "X-Synthetic-Auth-Test") ?? ""
        Self.lock.lock(); let fixture = Self.fixtures[id]; Self.lock.unlock()
        guard let fixture else { client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet)); return }
        fixture.receive(request, via: self)
    }
    override func stopLoading() {}
    func deliver(_ reply: AuthFixture.Reply) {
        let status: Int, mime: String, data: Data
        switch reply {
        case .offline: client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet)); return
        case .hold: return
        case .html(let value): status = value; mime = "text/html"; data = Data("<html>private CDN challenge</html>".utf8)
        case .json(let value, let body): status = value; mime = "application/json"; data = Data(body.utf8)
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": mime])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
}

@MainActor
final class AuthMemoryPersistence: AuthSessionPersistence {
    var credentials: AuthSessionCredentials?
    var snapshot: AuthSessionSnapshot?
    var clears = 0
    func loadCredentials() throws -> AuthSessionCredentials? { credentials }
    func saveCredentials(_ value: AuthSessionCredentials) throws { credentials = value }
    func loadSnapshot() throws -> AuthSessionSnapshot? { snapshot }
    func saveSnapshot(_ value: AuthSessionSnapshot) throws { snapshot = value }
    func clear() { credentials = nil; snapshot = nil; clears += 1 }
}

@MainActor
final class BackendAuthTests: XCTestCase {
    private func persistence(expired: Bool = false) throws -> AuthMemoryPersistence {
        let value = AuthMemoryPersistence()
        value.credentials = AuthSessionCredentials(accessToken: "old-access", refreshToken: "old-refresh",
            expiresAt: Date().addingTimeInterval(expired ? -30 : 900), userID: 42, origin: DeviceAuthSessionPersistence.origin)
        let user = try JSONDecoder().decode(BackendUser.self, from: Data(AuthFixture.profile.utf8))
        value.snapshot = AuthSessionSnapshot(user: user, publicConfig: nil, models: [], verifiedAt: Date(), origin: DeviceAuthSessionPersistence.origin)
        return value
    }
    private func wait(_ predicate: () -> Bool) async throws {
        for _ in 0..<200 {
            if predicate() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTFail("Synthetic auth condition timed out")
    }
    func testOfflineStartupRestoresVerifiedProfileWithoutCloudTokenOrDeletion() async throws {
        let fixture = AuthFixture(), saved = try persistence()
        let store = BackendAuthStore(client: fixture.client(), persistence: saved)
        await store.start()
        XCTAssertEqual(store.user?.id, 42) // Local snapshot is available before network awaits.
        XCTAssertTrue(store.isSignedIn)
        try await wait { store.authStatus == .offline }
        XCTAssertNil(store.currentAccessToken)
        XCTAssertEqual(saved.credentials?.accessToken, "old-access")
        XCTAssertEqual(saved.clears, 0)
        store.logout()
    }
    func testLoginFailureDoesNotClearPreviousLocalIdentity() async throws {
        let fixture = AuthFixture(), saved = try persistence()
        fixture.route = { request in request.url!.path.hasSuffix("login") ? .json(401, #"{"error":{"code":"INVALID_CREDENTIALS","message":"private"}}"#) : .offline }
        let store = BackendAuthStore(client: fixture.client(), persistence: saved)
        await store.start()
        await store.login(username: "synthetic", password: "synthetic-only")
        XCTAssertEqual(store.user?.id, 42)
        XCTAssertEqual(store.errorText, "用户名或密码不正确。")
        XCTAssertEqual(saved.clears, 0)
        store.logout()
    }
    func testConcurrentExpiredReadsRotateOnceAndCommitBothTokens() async throws {
        let fixture = AuthFixture(), saved = try persistence(expired: true)
        fixture.route = { request in
            switch request.url!.path {
            case "/api/v1/auth/refresh": return .hold
            case "/api/v1/auth/me": return .json(200, AuthFixture.profile)
            case "/api/v1/ai/models": return .json(200, #"{"data":[]}"#)
            default: return .offline
            }
        }
        let store = BackendAuthStore(client: fixture.client(), persistence: saved)
        await store.start()
        let anotherRead = Task { await store.loadServerModels() }
        try await wait { fixture.requests.contains { $0.url?.path == "/api/v1/auth/refresh" } }
        XCTAssertTrue(saved.credentials?.refreshPending == true)
        fixture.release("/api/v1/auth/refresh", .json(200, AuthFixture.auth))
        await anotherRead.value
        try await wait { store.canUseServer }
        XCTAssertEqual(fixture.requests.filter { $0.url?.path == "/api/v1/auth/refresh" }.count, 1)
        XCTAssertEqual(saved.credentials?.accessToken, "new-access")
        XCTAssertEqual(saved.credentials?.refreshToken, "new-refresh")
        XCTAssertFalse(saved.credentials?.refreshPending ?? true)
        store.logout()
    }
}
