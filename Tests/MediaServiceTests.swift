import Foundation
import XCTest
@testable import AmoreChatStandalone

@MainActor private final class VolatileMediaSecrets: MediaCredentialStore {
    private var values: [UUID: String] = [:]
    var failWrites = false
    func read(for id: UUID) -> String? { values[id] }
    func save(_ value: String, for id: UUID) throws {
        if failWrites { throw MediaServiceError.keychain }
        values[id] = value
    }
    func remove(for id: UUID) { values.removeValue(forKey: id) }
}

/// Every request is intercepted in process. These .invalid addresses are test
/// fixtures only; there is no DNS, real account, real key or provider traffic.
private final class MediaFixtureProtocol: URLProtocol {
    struct Reply {
        var status = 200
        var headers: [String: String] = ["Content-Type": "application/json"]
        var data: Data
        var hold = false
    }
    private static let lock = NSLock()
    private static var reply = Reply(data: Data())
    private static var captured: [URLRequest] = []
    private static var started: XCTestExpectation?
    private static var pending: MediaFixtureProtocol?

    static func reset(_ value: Reply, started expectation: XCTestExpectation? = nil) {
        lock.lock(); defer { lock.unlock() }
        reply = value; captured = []; started = expectation; pending = nil
    }
    static func requests() -> [URLRequest] {
        lock.lock(); defer { lock.unlock() }; return captured
    }
    static func finishPending(_ data: Data) {
        lock.lock(); let instance = pending; pending = nil; lock.unlock()
        instance?.client?.urlProtocol(instance!, didLoad: data)
        if let instance { instance.client?.urlProtocolDidFinishLoading(instance) }
    }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.lock.lock()
        Self.captured.append(request)
        let reply = Self.reply
        let expectation = Self.started
        Self.started = nil
        if reply.hold { Self.pending = self }
        Self.lock.unlock()
        let response = HTTPURLResponse(url: request.url!, statusCode: reply.status,
                                       httpVersion: "HTTP/1.1", headerFields: reply.headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        expectation?.fulfill()
        if !reply.data.isEmpty { client?.urlProtocol(self, didLoad: reply.data) }
        if !reply.hold { client?.urlProtocolDidFinishLoading(self) }
    }
    override func stopLoading() {}
}

final class MediaServiceTests: XCTestCase {
    private func client() -> MediaServiceClient {
        let c = URLSessionConfiguration.ephemeral
        c.protocolClasses = [MediaFixtureProtocol.self]
        return MediaServiceClient(session: URLSession(configuration: c))
    }
    private func profile(_ kind: MediaKind, server: Bool = false) -> MediaServiceProfile {
        MediaServiceProfile(kind: kind, label: "Local fixture", connection: server ? .server : .custom,
            baseURL: server ? "https://ignored.invalid" : "https://media-fixture.invalid/api/v1",
            model: server ? "17" : "synthetic-model")
    }
    private func json(_ value: [String: Any]) throws -> Data { try JSONSerialization.data(withJSONObject: value) }
    private func capturedBody() throws -> [String: Any] {
        let request = try XCTUnwrap(MediaFixtureProtocol.requests().last)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(request.httpBody)) as? [String: Any])
    }
    private func catalog(_ id: Int64, label: String = "Synthetic catalog") throws -> Data {
        try json(["data": [["id": id, "kind": "image", "model": "synthetic-image", "label": label,
                             "voice": "alloy", "fixedTokens": 123, "routeCount": 2]]])
    }
    private var wav: Data {
        // Two PCM samples; complete RIFF/fmt/data structure, not just a signature.
        Data([82,73,70,70,40,0,0,0,87,65,86,69,102,109,116,32,16,0,0,0,
              1,0,1,0,64,31,0,0,128,62,0,0,2,0,16,0,100,97,116,97,4,0,0,0,0,0,0,0])
    }
    private func audioFile(_ data: Data) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension("wav")
        try data.write(to: url, options: [.atomic, .completeFileProtection])
        return url
    }
    private func expectError(_ expected: MediaServiceError, operation: () async throws -> Void) async {
        do { try await operation(); XCTFail("Expected a fixed local error") }
        catch { XCTAssertEqual(error as? MediaServiceError, expected) }
    }

    func testDefaultProfileAndEndpointNormalization() throws {
        let a = MediaServiceProfile(), b = MediaServiceProfile()
        XCTAssertNotEqual(a.id, b.id)
        XCTAssertEqual(a.voice, "alloy")
        XCTAssertEqual(a.model, "")
        XCTAssertEqual(try MediaEndpoint.root("https://fixture.invalid").absoluteString, "https://fixture.invalid/v1")
        XCTAssertEqual(try MediaEndpoint.root("https://fixture.invalid/api/v1/").absoluteString, "https://fixture.invalid/api/v1")
        for base in ["http://fixture.invalid", "https://u:p@fixture.invalid", "https://fixture.invalid?q=secret",
                     "https://fixture.invalid/#secret", "https://fixture.invalid/v1/v1",
                     "https://fixture.invalid/v1/images/generations", "https://fixture.invalid/%2e%2e"] {
            XCTAssertThrowsError(try MediaEndpoint.root(base))
        }
        XCTAssertEqual(try MediaEndpoint.url(profile: profile(.speech), kind: .speech).path, "/api/v1/audio/speech")
        XCTAssertEqual(try MediaEndpoint.url(profile: profile(.transcription), kind: .transcription).path, "/api/v1/audio/transcriptions")
    }

    @MainActor func testStoreStartsEmptyAndPersistsOnlyIndependentMetadata() throws {
        let suite = "media.fixture.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let secrets = VolatileMediaSecrets()
        let store = MediaServiceStore(defaults: defaults, secrets: secrets, client: client())
        XCTAssertTrue(store.profiles.isEmpty)
        XCTAssertNil(store.selected(for: .image))
        XCTAssertTrue(store.serverModels.isEmpty)
        var a = profile(.image)
        try store.save(a, apiKey: "synthetic-independent-media-key")
        let firstID = a.id
        a.id = UUID(); a.label = "Second fixture"
        try store.save(a, apiKey: "synthetic-second-key")
        store.select(a.id)
        XCTAssertEqual(store.selected(for: .image)?.id, a.id)
        let snapshot = try XCTUnwrap(defaults.data(forKey: "standalone.mediaServices.v1"))
        XCTAssertFalse(String(decoding: snapshot, as: UTF8.self).contains("synthetic-independent-media-key"))
        XCTAssertFalse(String(decoding: snapshot, as: UTF8.self).contains("synthetic-second-key"))
        let reloaded = MediaServiceStore(defaults: defaults, secrets: secrets, client: client())
        XCTAssertEqual(reloaded.selected(for: .image)?.id, a.id)
        store.remove(a.id)
        XCTAssertNil(store.credential(for: a.id))
        XCTAssertEqual(store.selected(for: .image)?.id, firstID)
        secrets.failWrites = true
        XCTAssertThrowsError(try store.save(profile(.speech), apiKey: "synthetic-key"))
        XCTAssertEqual(store.profiles.count, 1)
    }

    @MainActor func testCatalogStableIDsLogoutAndNoJWTInDefaults() async throws {
        let suite = "media.catalog.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = MediaServiceStore(defaults: defaults, secrets: VolatileMediaSecrets(), client: client())
        MediaFixtureProtocol.reset(.init(data: try catalog(17)))
        await store.refreshServerModels(token: "synthetic-token-A")
        XCTAssertEqual(store.serverModels.first?.fixedTokens, 123)
        store.activateServer(try XCTUnwrap(store.serverModels.first))
        let id = try XCTUnwrap(store.selected(for: .image)?.id)
        XCTAssertNil(store.credential(for: id))
        MediaFixtureProtocol.reset(.init(data: try catalog(17, label: "Changed display")))
        await store.refreshServerModels(token: "synthetic-token-A")
        store.activateServer(try XCTUnwrap(store.serverModels.first))
        XCTAssertEqual(store.selected(for: .image)?.id, id)
        let snapshot = try XCTUnwrap(defaults.data(forKey: "standalone.mediaServices.v1"))
        XCTAssertFalse(String(decoding: snapshot, as: UTF8.self).contains("synthetic-token"))
        let reloaded = MediaServiceStore(defaults: defaults, secrets: VolatileMediaSecrets(), client: client())
        XCTAssertNil(reloaded.selected(for: .image), "Server selection is deliberately session-scoped")
        await store.refreshServerModels(token: nil)
        XCTAssertTrue(store.serverModels.isEmpty)
        XCTAssertTrue(store.profiles.isEmpty)
        XCTAssertNil(store.selected(for: .image))
    }

    @MainActor func testLateAccountResponseCannotRestoreCatalogAfterLogout() async throws {
        let suite = "media.generation.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = MediaServiceStore(defaults: defaults, secrets: VolatileMediaSecrets(), client: client())
        let started = expectation(description: "Synthetic request started")
        MediaFixtureProtocol.reset(.init(data: Data(), hold: true), started: started)
        let old = Task { await store.refreshServerModels(token: "synthetic-token-A") }
        await fulfillment(of: [started], timeout: 2)
        await store.refreshServerModels(token: nil)
        MediaFixtureProtocol.finishPending(try catalog(99))
        await old.value
        XCTAssertTrue(store.serverModels.isEmpty)
        XCTAssertFalse(store.isLoading)
        XCTAssertNil(store.errorText)
    }

    func testCustomImageBase64SavesProtectedLocalFileAndSendsOneRequest() async throws {
        let png = try XCTUnwrap(Data(base64Encoded:
            "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+ip1sAAAAASUVORK5CYII="))
        MediaFixtureProtocol.reset(.init(data: try json(["data": [["b64_json": png.base64EncodedString(), "mime": "image/png"]]])))
        let result = try await client().generateImage(profile: profile(.image), credential: "synthetic-key",
                                                      prompt: "Synthetic color square", size: "1024x1024")
        defer { try? FileManager.default.removeItem(at: result.url) }
        XCTAssertTrue(result.url.isFileURL)
        XCTAssertEqual(result.url.deletingLastPathComponent().lastPathComponent, "GeneratedMedia")
        XCTAssertNotNil(UUID(uuidString: result.url.deletingPathExtension().lastPathComponent))
        XCTAssertEqual(result.mime, "image/png")
        XCTAssertEqual(try Data(contentsOf: result.url), png)
        XCTAssertEqual(try result.url.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
        let attributes = try FileManager.default.attributesOfItem(atPath: result.url.path)
        XCTAssertEqual(attributes[.protectionKey] as? FileProtectionType, .complete)
        let request = try XCTUnwrap(MediaFixtureProtocol.requests().first)
        XCTAssertEqual(MediaFixtureProtocol.requests().count, 1)
        XCTAssertEqual(request.url?.path, "/api/v1/images/generations")
        XCTAssertNotNil(UUID(uuidString: try XCTUnwrap(request.value(forHTTPHeaderField: "X-Request-Id"))))
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer synthetic-key")
        XCTAssertFalse(request.httpShouldHandleCookies)
        let body = try capturedBody()
        XCTAssertEqual(body["response_format"] as? String, "b64_json")
        XCTAssertEqual(body["n"] as? Int, 1)
    }

    func testImageURLOnlyNeverFetchesUpstreamResult() async throws {
        MediaFixtureProtocol.reset(.init(data: try json(["data": [["url": "https://result-fixture.invalid/private"]]])))
        await expectError(.base64Required) {
            _ = try await self.client().generateImage(profile: self.profile(.image), credential: "synthetic-key", prompt: "square")
        }
        XCTAssertEqual(MediaFixtureProtocol.requests().count, 1)
    }

    func testImageSignatureAloneIsRejected() async throws {
        MediaFixtureProtocol.reset(.init(data: try json(["data": [["b64_json": Data([137,80,78,71,13,10,26,10]).base64EncodedString()]]])))
        await expectError(.unsupportedMedia) {
            _ = try await self.client().generateImage(profile: self.profile(.image), credential: "synthetic-key", prompt: "square")
        }
    }

    func testServerSpeechJSONAndCustomBinaryAreValidated() async throws {
        MediaFixtureProtocol.reset(.init(data: try json(["audio": wav.base64EncodedString(), "mime": "audio/wav",
                                                        "chargedTokens": 123, "model": 17])))
        let result = try await client().synthesize(profile: profile(.speech, server: true),
            credential: "synthetic-jwt", text: "Synthetic speech", voice: "alloy", speed: 1, expectedTokens: 123)
        defer { try? FileManager.default.removeItem(at: result.url) }
        XCTAssertEqual(try Data(contentsOf: result.url), wav)
        XCTAssertEqual(result.mime, "audio/wav")
        let request = try XCTUnwrap(MediaFixtureProtocol.requests().first)
        XCTAssertEqual(request.url?.host, BackendConfig.baseURL.host)
        XCTAssertEqual(request.url?.path, "/api/v1/ai/media/speech")
        let body = try capturedBody()
        XCTAssertEqual(body["model"] as? Int, 17)
        XCTAssertNil(body["response_format"])
        XCTAssertEqual(body["expectedTokens"] as? Int, 123)
        MediaFixtureProtocol.reset(.init(headers: ["Content-Type": "audio/wav"], data: wav))
        let custom = try await client().synthesize(profile: profile(.speech), credential: "synthetic-key", text: "Synthetic speech")
        defer { try? FileManager.default.removeItem(at: custom.url) }
        XCTAssertEqual(custom.mime, "audio/wav")
        XCTAssertEqual(try capturedBody()["response_format"] as? String, "mp3")
    }

    func testSpeechRejectsFakeID3AndHTML() async throws {
        for bytes in [Data("ID3not-audio".utf8), Data("<html>provider detail</html>".utf8)] {
            MediaFixtureProtocol.reset(.init(headers: ["Content-Type": "audio/mpeg"], data: bytes))
            await expectError(.unsupportedMedia) {
                _ = try await self.client().synthesize(profile: self.profile(.speech), credential: "synthetic-key", text: "sample")
            }
        }
    }

    func testASRJSONAndMultipartOnlyUseSyntheticFilename() async throws {
        let file = try audioFile(wav)
        defer { try? FileManager.default.removeItem(at: file) }
        MediaFixtureProtocol.reset(.init(data: try json(["text": "Synthetic recognized text"])))
        let serverText = try await client().transcribe(profile: profile(.transcription, server: true),
            credential: "synthetic-jwt", audioURL: file, expectedTokens: 123)
        XCTAssertEqual(serverText, "Synthetic recognized text")
        let body = try capturedBody()
        XCTAssertEqual(body["model"] as? Int, 17)
        XCTAssertEqual(body["mime"] as? String, "audio/wav")
        XCTAssertEqual(body["filename"] as? String, "recording.wav")
        XCTAssertEqual(body["audio"] as? String, wav.base64EncodedString())
        MediaFixtureProtocol.reset(.init(data: try json(["text": "Synthetic recognized text"])))
        _ = try await client().transcribe(profile: profile(.transcription), credential: "synthetic-key", audioURL: file)
        let request = try XCTUnwrap(MediaFixtureProtocol.requests().first)
        let content = String(decoding: try XCTUnwrap(request.httpBody), as: UTF8.self)
        XCTAssertTrue(request.value(forHTTPHeaderField: "Content-Type")?.hasPrefix("multipart/form-data; boundary=") == true)
        XCTAssertTrue(content.contains("name=\"model\"\r\n\r\nsynthetic-model\r\n"))
        XCTAssertTrue(content.contains("filename=\"recording.wav\""))
        XCTAssertTrue(content.contains("name=\"response_format\"\r\n\r\njson\r\n"))
        XCTAssertFalse(content.contains(file.lastPathComponent))
        XCTAssertEqual(MediaFixtureProtocol.requests().count, 1)
    }

    func testASRRemoteFileRejectedWithoutRequestAndEmptyTextIsNotSuccess() async throws {
        MediaFixtureProtocol.reset(.init(data: try json(["text": " "])))
        await expectError(.fileAccess) {
            _ = try await self.client().transcribe(profile: self.profile(.transcription), credential: "synthetic-key",
                audioURL: URL(string: "https://remote-audio-fixture.invalid/recording.m4a")!)
        }
        XCTAssertTrue(MediaFixtureProtocol.requests().isEmpty)
        let file = try audioFile(wav)
        defer { try? FileManager.default.removeItem(at: file) }
        await expectError(.emptyTranscription) {
            _ = try await self.client().transcribe(profile: self.profile(.transcription), credential: "synthetic-key", audioURL: file)
        }
    }

    func testSafeErrorsNeverEchoProviderURLsKeysPromptsOrBody() async throws {
        let sensitive = "https://private-fixture.invalid synthetic-key Synthetic private prompt"
        MediaFixtureProtocol.reset(.init(status: 402, data: try json(["error": ["code": "INSUFFICIENT_BALANCE", "message": sensitive]])))
        do {
            _ = try await client().generateImage(profile: profile(.image), credential: "synthetic-key", prompt: "Synthetic private prompt")
            XCTFail("Expected a safe local error")
        } catch {
            XCTAssertEqual(error as? MediaServiceError, .paymentRequired)
            XCTAssertFalse(error.localizedDescription.contains("private-fixture"))
            XCTAssertFalse(error.localizedDescription.contains("synthetic-key"))
            XCTAssertFalse(error.localizedDescription.contains("Synthetic private prompt"))
        }
        XCTAssertEqual(MediaFixtureProtocol.requests().count, 1, "Paid operations are never automatically retried")
    }

    func testRedirectAndOversizedLengthRejectedWithoutSecondRequest() async throws {
        MediaFixtureProtocol.reset(.init(status: 302, headers: ["Location": "https://redirect-fixture.invalid"], data: Data()))
        await expectError(.redirect) {
            _ = try await self.client().generateImage(profile: self.profile(.image), credential: "synthetic-key", prompt: "square")
        }
        XCTAssertEqual(MediaFixtureProtocol.requests().count, 1)
        MediaFixtureProtocol.reset(.init(headers: ["Content-Type": "application/json", "Content-Length": "41943041"], data: Data("{}".utf8)))
        await expectError(.responseTooLarge) {
            _ = try await self.client().generateImage(profile: self.profile(.image), credential: "synthetic-key", prompt: "square")
        }
    }

    func testCancellationStopsBeforeNetwork() async throws {
        MediaFixtureProtocol.reset(.init(data: Data()))
        let operation = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await client().generateImage(profile: profile(.image), credential: "synthetic-key", prompt: "square")
        }
        do { _ = try await operation.value; XCTFail("Expected cancellation") }
        catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertTrue(MediaFixtureProtocol.requests().isEmpty)
    }
}
