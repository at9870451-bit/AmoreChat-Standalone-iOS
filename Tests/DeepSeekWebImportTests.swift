import XCTest
@testable import AmoreChatStandalone

/// Synthetic security/transfer fixtures only. No accounts, login calls, real chat data or API tokens.
final class DeepSeekWebImportTests: XCTestCase {
    func testOnlyExactHTTPSOfficialPageCanUseBridge() {
        let allowed = ["https://chat.deepseek.com", "https://chat.deepseek.com/a?b=1", "https://chat.deepseek.com:443/"]
        for value in allowed { XCTAssertTrue(DeepSeekWebImportPolicy.isOfficialPage(URL(string: value)), value) }
        let rejected = ["http://chat.deepseek.com/", "https://chat.deepseek.com.evil.test/",
            "https://deepseek.com/", "https://chat.deepseek.com./", "https://chat.deepseek.com:444/",
            "https://user@chat.deepseek.com/", "https://user:password@chat.deepseek.com/",
            "file:///tmp/test.html", "javascript:alert(1)", "data:text/html,hello", "about:blank",
            "https://chat-dev.deepseek.com/", "https://appleid.apple.com/", "https://CHAT.DEEPSEEK.COM.evil/"]
        for value in rejected { XCTAssertFalse(DeepSeekWebImportPolicy.isOfficialPage(URL(string: value)), value) }
        XCTAssertFalse(DeepSeekWebImportPolicy.isOfficialPage(nil))
        func accepts(page: URL? = DeepSeekWebImportPolicy.pageURL,
                     frame: URL? = DeepSeekWebImportPolicy.pageURL, main: Bool = true,
                     scheme: String = "https", host: String = "chat.deepseek.com", port: Int = 443) -> Bool {
            DeepSeekWebImportPolicy.acceptsBridge(pageURL: page, frameURL: frame, isMainFrame: main,
                originScheme: scheme, originHost: host, originPort: port)
        }
        XCTAssertTrue(accepts())
        XCTAssertTrue(accepts(port: 0))
        XCTAssertFalse(accepts(main: false))
        XCTAssertFalse(accepts(scheme: "http"))
        XCTAssertFalse(accepts(host: "chat.deepseek.com.evil.test"))
        XCTAssertFalse(accepts(port: 444))
        XCTAssertFalse(accepts(frame: URL(string: "https://challenges.cloudflare.com/")))
        XCTAssertFalse(accepts(page: URL(string: "https://appleid.apple.com/")))
        XCTAssertFalse(accepts(frame: nil))
    }

    func testCaptchaFrameAllowlistDoesNotAuthorizeMainPagesOrMessages() {
        let captcha = URL(string: "https://challenges.cloudflare.com/turnstile")!
        XCTAssertTrue(DeepSeekWebImportPolicy.allowsNavigation(captcha, isMainFrame: false))
        XCTAssertFalse(DeepSeekWebImportPolicy.allowsNavigation(captcha, isMainFrame: true))
        for value in ["https://challenges.cloudflare.com.evil.test/", "https://example.com/", "file:///tmp/a",
                      "https://appleid.apple.com/", "https://chat.deepseek.com:8443/"] {
            XCTAssertFalse(DeepSeekWebImportPolicy.allowsNavigation(URL(string: value), isMainFrame: false))
        }
    }

    func testBridgeRejectsStaleJobsUnknownFieldsBooleansAndUnboundedStrings() throws {
        let id = "synthetic-operation"
        let valid: [String: Any] = ["operation": id, "kind": "chunk", "sequence": 0, "data": "UEsDBA=="]
        guard case .chunk(let sequence, let content) = try DeepSeekWebBridgeMessage.decode(valid, operationID: id) else {
            return XCTFail("Expected chunk")
        }
        XCTAssertEqual(sequence, 0); XCTAssertEqual(content, "UEsDBA==")
        XCTAssertThrowsError(try DeepSeekWebBridgeMessage.decode(valid, operationID: "stale"))
        let mutations: [[String: Any]] = [["token": "not-a-real-token"], ["sequence": true], ["sequence": -1],
                ["sequence": 1.5], ["sequence": Double.infinity], ["data": ""],
                ["data": String(repeating: "A", count: DeepSeekWebImportPolicy.maxBase64Characters + 1)],
                ["kind": "cookie"], ["operation": 42]]
        for mutation in mutations {
            let body = valid.merging(mutation, uniquingKeysWith: { _, new in new })
            XCTAssertThrowsError(try DeepSeekWebBridgeMessage.decode(body, operationID: id))
        }
        let invalidSizes: [Any] = [true, -1, 3.5, "500", DeepSeekWebImportPolicy.maxArchiveBytes + 1]
        for size in invalidSizes {
            XCTAssertThrowsError(try DeepSeekWebBridgeMessage.decode(
                ["operation": id, "kind": "begin", "size": size], operationID: id))
        }
        XCTAssertThrowsError(try DeepSeekWebBridgeMessage.decode(
            ["operation": id, "kind": "error", "code": "raw server message"], operationID: id))
        guard case .failure(.rateLimited) = try DeepSeekWebBridgeMessage.decode(
            ["operation": id, "kind": "error", "code": "rateLimited"], operationID: id) else {
            return XCTFail("Expected enumerated failure")
        }
    }

    func testDiskBackedReceiverChecksSequenceSizeAndDeletesOnCancel() throws {
        let archive = try DeepSeekWebArchive(limit: 32)
        let url = archive.url
        defer { archive.discard() }
        let part = Data([0x50, 0x4b, 0x03, 0x04] + Array(repeating: UInt8(0), count: 18))
        XCTAssertThrowsError(try archive.append(sequence: 0, base64: part.base64EncodedString()))
        try archive.begin(expectedBytes: 22)
        XCTAssertThrowsError(try archive.begin(expectedBytes: nil))
        XCTAssertThrowsError(try archive.append(sequence: 1, base64: part.base64EncodedString()))
        try archive.append(sequence: 0, base64: part.base64EncodedString())
        XCTAssertThrowsError(try archive.append(sequence: 0, base64: part.base64EncodedString()))
        try archive.finish()
        XCTAssertTrue(archive.isFinished)
        XCTAssertEqual(try Data(contentsOf: url), part)
        XCTAssertThrowsError(try archive.finish())
        XCTAssertThrowsError(try archive.append(sequence: 1, base64: "AA=="))
        archive.discard()
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.deletingLastPathComponent().path))
    }

    func testReceiverRejectsHTMLTruncationOverflowAndUnknownLengths() throws {
        let archive = try DeepSeekWebArchive(limit: 32)
        defer { archive.discard() }
        try archive.begin(expectedBytes: nil)
        XCTAssertThrowsError(try archive.append(sequence: 0, base64: Data("<html>bad</html>".utf8).base64EncodedString()))
        XCTAssertThrowsError(try archive.append(sequence: 0, base64: "%%%"))
        let first = Data([0x50, 0x4b, 0x03, 0x04] + Array(repeating: UInt8(0), count: 18))
        try archive.append(sequence: 0, base64: first.base64EncodedString())
        XCTAssertThrowsError(try archive.append(sequence: 1, base64: Data(repeating: 0, count: 11).base64EncodedString()))
        try archive.append(sequence: 1, base64: Data(repeating: 0, count: 10).base64EncodedString())
        try archive.finish()
        // A ZIP signature alone never counts as a parsed import.
        XCTAssertThrowsError(try DeepSeekImport.parse(archive.url))
        let truncated = try DeepSeekWebArchive()
        defer { truncated.discard() }
        try truncated.begin(expectedBytes: 23)
        try truncated.append(sequence: 0, base64: first.base64EncodedString())
        XCTAssertThrowsError(try truncated.finish())
        let oversized = try DeepSeekWebArchive(limit: 32)
        defer { oversized.discard() }
        XCTAssertThrowsError(try oversized.begin(expectedBytes: 33))
    }

    func testAbandonedReceiverRemovesItsPrivateDirectory() throws {
        var archive: DeepSeekWebArchive? = try DeepSeekWebArchive()
        let directory = try XCTUnwrap(archive?.url.deletingLastPathComponent())
        XCTAssertTrue(FileManager.default.fileExists(atPath: directory.path))
        archive = nil
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
    }

    func testSyntheticZIPStillUsesStrictV3ParsingAndDeterministicDeduplication() throws {
        // Synthetic empty v3 conversation; no account info, password, credential, or real user's chat.
        let files = [
            ("manifest.json", #"{"export_format_version":3}"#),
            ("chat_sessions/web-synthetic.json", #"{"id":"web-synthetic","title":"网页归档测试","messages":[],"inserted_at":"2026-01-01T00:00:00Z","updated_at":"2026-01-01T00:00:00Z"}"#),
            ("chat_session_index.json", #"[{"id":"web-synthetic","message_count":0,"inserted_at":"2026-01-01T00:00:00Z","updated_at":"2026-01-01T00:00:00Z"}]"#)
        ]
        let data = zip(files)
        let archive = try DeepSeekWebArchive()
        defer { archive.discard() }
        try archive.begin(expectedBytes: data.count)
        var at = 0, sequence = 0
        while at < data.count {
            let end = min(at + 73, data.count)
            try archive.append(sequence: sequence, base64: data.subdata(in: at..<end).base64EncodedString())
            at = end; sequence += 1
        }
        try archive.finish()
        let first = try DeepSeekImport.parse(archive.url)
        let second = try DeepSeekImport.parse(archive.url)
        XCTAssertEqual(first.sourceSessionCount, 1)
        XCTAssertEqual(first.sessions.first?.title, "网页归档测试")
        XCTAssertEqual(first.messageCount, 0)
        XCTAssertEqual(second.merging(into: first.sessions).added, 0)
        XCTAssertEqual(second.merging(into: first.sessions).duplicates, 1)
    }

    func testExportScriptRestrictsCredentialsToSameOriginAndUsesBoundedTransfer() {
        let script = DeepSeekWebScript.start(operationID: "fixture", channel: "fixtureChannel")
        for required in ["/api/v0/download_export_history", "/api/v0/export_all", "history_download_url",
            "location.origin !== \"https://chat.deepseek.com\"", "window.top !== window", "credentials: \"same-origin\"",
            "credentials: \"omit\"", "redirect: \"error\"", "await pause(5000)", "reader.read()", "await post(\"chunk\"",
            "count > config.maxBytes", "delete headers.Authorization", "url.username", "host.endsWith(\".deepseek.com\")"] {
            XCTAssertTrue(script.contains(required), required)
        }
        for forbidden in ["console.", "document.cookie", "innerHTML", "innerText", "querySelector", "URLSession", "input[type"] {
            XCTAssertFalse(script.contains(forbidden), forbidden)
        }
        let escaped = DeepSeekWebScript.start(operationID: "fixture\"\n", channel: "quoted\"")
        XCTAssertTrue(escaped.contains("fixture\\\"\\n"))
    }

    private func zip(_ files: [(String, String)]) -> Data {
        var data = Data(), central = Data()
        for (name, body) in files {
            let path = Data(name.utf8), payload = Data(body.utf8)
            let crc = payload.reduce(UInt32(0xffffffff)) { previous, byte in
                var current = previous ^ UInt32(byte)
                for _ in 0..<8 { current = current >> 1 ^ (current & 1 == 1 ? 0xedb88320 : 0) }
                return current
            } ^ UInt32(0xffffffff)
            let start = UInt32(data.count)
            data.webU32(0x04034b50); data.webU16(20); data.webU16(0); data.webU16(0)
            data.webU16(0); data.webU16(0); data.webU32(crc)
            data.webU32(UInt32(payload.count)); data.webU32(UInt32(payload.count))
            data.webU16(UInt16(path.count)); data.webU16(0); data.append(path); data.append(payload)
            central.webU32(0x02014b50); central.webU16(20); central.webU16(20); central.webU16(0); central.webU16(0)
            central.webU16(0); central.webU16(0); central.webU32(crc)
            central.webU32(UInt32(payload.count)); central.webU32(UInt32(payload.count)); central.webU16(UInt16(path.count))
            central.webU16(0); central.webU16(0); central.webU16(0); central.webU16(0); central.webU32(0); central.webU32(start)
            central.append(path)
        }
        let start = UInt32(data.count)
        data.append(central); data.webU32(0x06054b50); data.webU16(0); data.webU16(0)
        data.webU16(UInt16(files.count)); data.webU16(UInt16(files.count)); data.webU32(UInt32(central.count))
        data.webU32(start); data.webU16(0)
        return data
    }
}

private extension Data {
    mutating func webU16(_ value: UInt16) {
        append(UInt8(truncatingIfNeeded: value)); append(UInt8(truncatingIfNeeded: value >> 8))
    }
    mutating func webU32(_ value: UInt32) {
        webU16(UInt16(truncatingIfNeeded: value)); webU16(UInt16(truncatingIfNeeded: value >> 16))
    }
}
