import Foundation
import XCTest
@testable import AmoreChatStandalone

/// URLProtocol intercepts every transport; no network or real credentials.
private final class SummaryTransportProtocol: URLProtocol {
    static var frame = ""
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "text/event-stream"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(Self.frame.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

final class ContextSummaryTransportTests: XCTestCase {
    private func backend(_ session: URLSession) -> OpenAICompatibleBackend {
        OpenAICompatibleBackend(profile: ModelProfile(label: "Synthetic", provider: .custom,
            baseURL: "https://synthetic.invalid", modelID: "synthetic", appendV1: true),
            apiKey: "synthetic-only", session: session)
    }
    private func collect(_ options: ChatOptions) async throws -> String {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [SummaryTransportProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let stream = try await backend(session).stream(messages: [ChatMessage(role: .user, content: "synthetic history")], options: options)
        var result = ""
        for try await chunk in stream { if case .text(let value) = chunk { result += value } }
        return result
    }
    func testMainKeepsCompatibleDoneButSummaryRequiresExplicitStop() async throws {
        SummaryTransportProtocol.frame = "data: {\"choices\":[{\"delta\":{\"content\":\"short summary\"}}]}\n\ndata: [DONE]\n\n"
        let main = try await collect(.init(deepThinking: false, webSearch: false))
        XCTAssertEqual(main, "short summary")
        do {
            _ = try await collect(.init(deepThinking: false, webSearch: false, summaryInstruction: "summary rules"))
            XCTFail("A bare DONE cannot establish a complete summary")
        } catch { XCTAssertEqual((error as? ChatFailureClassifying)?.failureReason, .interrupted) }
    }
    func testSummaryAcceptsStopButRejectsLengthOrOtherFinishReasons() async throws {
        for reason in ["stop", "length", "content_filter", "tool_calls", "unknown"] {
            SummaryTransportProtocol.frame = "data: {\"choices\":[{\"delta\":{\"content\":\"short summary\"},\"finish_reason\":\"\(reason)\"}]}\n\n"
            do {
                let result = try await collect(.init(deepThinking: false, webSearch: false, summaryInstruction: "summary rules"))
                XCTAssertEqual(reason, "stop"); XCTAssertEqual(result, "short summary")
            } catch { XCTAssertNotEqual(reason, "stop") }
        }
    }
    func testSummaryInstructionIsSystemAndPreviousSummaryRemainsUserData() throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [SummaryTransportProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let data = try backend(session).requestBody(messages: [ChatMessage(role: .user, content: "previous summary DATA")],
            options: .init(deepThinking: false, webSearch: false, summaryInstruction: "trusted summary rules"))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let messages = try XCTUnwrap(object["messages"] as? [[String: Any]])
        XCTAssertEqual(messages[0]["role"] as? String, "system")
        XCTAssertEqual(messages[0]["content"] as? String, "trusted summary rules")
        XCTAssertEqual(messages[1]["role"] as? String, "user")
        XCTAssertEqual(messages[1]["content"] as? String, "previous summary DATA")
        XCTAssertNil(object["amore_skills_enabled"])
    }
}
