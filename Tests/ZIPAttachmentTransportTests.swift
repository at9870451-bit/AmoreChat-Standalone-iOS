import Foundation
import XCTest
@testable import AmoreChatStandalone

private final class ZIPCaptureProtocol: URLProtocol {
    static var body: Data?
    static var attempts = 0
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.attempts += 1
        if let stream = request.httpBodyStream {
            stream.open(); defer { stream.close() }
            var bytes = Data(); var buffer = [UInt8](repeating: 0, count: 8192)
            while true {
                let n = stream.read(&buffer, maxLength: buffer.count)
                if n < 0 { client?.urlProtocol(self, didFailWithError: URLError(.cannotDecodeRawData)); return }
                if n == 0 { break }; bytes.append(buffer, count: n)
            }
            Self.body = bytes
        } else { Self.body = request.httpBody }
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(#"{"choices":[{"message":{"content":"synthetic answer"},"finish_reason":"stop"}]}"#.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() { }
}

final class ZIPAttachmentTransportTests: XCTestCase {
    private func storedZip(name: String, text: String) -> Data {
        let name = Data(name.utf8), text = Data(text.utf8)
        var crc: UInt32 = 0xffff_ffff
        for b in text {
            crc ^= UInt32(b)
            for _ in 0..<8 { crc = crc & 1 == 0 ? crc >> 1 : (crc >> 1) ^ 0xedb8_8320 }
        }
        crc ^= 0xffff_ffff
        var zip = Data()
        func u16(_ n: UInt16) { zip.append(contentsOf: [UInt8(n & 255), UInt8(n >> 8)]) }
        func u32(_ n: UInt32) { u16(UInt16(n & 65535)); u16(UInt16(n >> 16)) }
        u32(0x04034b50); u16(20); u16(0x800); u16(0); u16(0); u16(0)
        u32(crc); u32(UInt32(text.count)); u32(UInt32(text.count)); u16(UInt16(name.count)); u16(0)
        zip.append(name); zip.append(text)
        let offset = zip.count
        u32(0x02014b50); u16(20); u16(20); u16(0x800); u16(0); u16(0); u16(0)
        u32(crc); u32(UInt32(text.count)); u32(UInt32(text.count)); u16(UInt16(name.count))
        u16(0); u16(0); u16(0); u16(0); u32(0); u32(0); zip.append(name)
        let central = zip.count - offset
        u32(0x06054b50); u16(0); u16(0); u16(1); u16(1); u32(UInt32(central)); u32(UInt32(offset)); u16(0)
        return zip
    }
    func testComposerZipReachesRealURLSessionAsTextNotOriginalArchive() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("amore-zip-transport-\(UUID().uuidString)")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let original = "line\n\"quoted\" \\ \t𠮷中文".repeating(300)
        let zip = root.appendingPathComponent("materials.zip")
        try storedZip(name: "nested/notes.md", text: original).write(to: zip)
        let archive = ChatArchive(root: root)
        let attachment = try await archive.importFile(zip)
        XCTAssertNotEqual(attachment.localOnly, true)
        let cfg = URLSessionConfiguration.ephemeral; cfg.protocolClasses = [ZIPCaptureProtocol.self]
        let session = URLSession(configuration: cfg)
        defer { session.invalidateAndCancel() }
        let model = ModelProfile(label: "Synthetic", provider: .custom, baseURL: "https://example.invalid/v1", modelID: "synthetic", appendV1: true)
        let backend = OpenAICompatibleBackend(profile: model, apiKey: "synthetic-only", session: session,
                                             attachmentsDirectory: root.appendingPathComponent("Attachments"))
        for prompt in ["Read the attachment", "@zip 2/7\nRead selected segment"] {
            ZIPCaptureProtocol.body = nil; ZIPCaptureProtocol.attempts = 0
            let stream = try await backend.stream(messages: [ChatMessage(role: .user, content: prompt, attachments: [attachment])],
                                                  options: ChatOptions(deepThinking: false, webSearch: false))
            var answer = ""
            for try await chunk in stream { if case .text(let text) = chunk { answer += text } }
            XCTAssertEqual(answer, "synthetic answer"); XCTAssertEqual(ZIPCaptureProtocol.attempts, 1)
            let data = try XCTUnwrap(ZIPCaptureProtocol.body)
            let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            let messages = try XCTUnwrap(json["messages"] as? [[String: Any]])
            let text = try XCTUnwrap(messages.last?["content"] as? String)
            XCTAssertFalse(text.contains(attachment.localURL.path))
            XCTAssertFalse(text.contains("UEsDB"))
            if prompt.hasPrefix("@zip") { XCTAssertTrue(text.contains("第 2/7 段")); XCTAssertFalse(text.contains(original)) }
            else { XCTAssertTrue(text.contains("nested/notes.md")); XCTAssertTrue(text.contains(original)) }
        }
    }
}

private extension String {
    func repeating(_ count: Int) -> String { String(repeating: self, count: count) }
}
