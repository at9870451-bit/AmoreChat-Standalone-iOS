import Foundation
import XCTest
@testable import AmoreChatStandalone

/// Pure metadata/request fixtures; no URLSession, web requests, credentials or simulator.
final class WebSourceTests: XCTestCase {
    private func parse(_ text: String) throws -> [WebSource] {
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        return WebSourceParser.sources(in: json)
    }

    func testValueIdentityHostAndCodableRoundTrip() throws {
        let source = WebSource(url: "https://example.com/article", title: "A real title")
        XCTAssertEqual(source.id, source.url)
        XCTAssertEqual(source.host, "example.com")
        XCTAssertEqual(try JSONDecoder().decode(WebSource.self, from: JSONEncoder().encode(source)), source)
        XCTAssertNil(WebSource(url: "https://example.com").title)
        XCTAssertEqual(WebSource(url: "javascript:alert(1)").host, "")
    }

    func testSanitizationAcceptsOnlyValidWebHostsWithoutUserInfo() {
        let invalid = ["javascript:alert(1)", "data:text/html,hello", "file:///tmp/a", "ftp://example.com/a",
                       "/relative", "//example.com/a", "https:///", "https://user:pass@example.com",
                       "https://@example.com", "https://example.com:70000/a", "https://bad_host.test/a",
                       "https://bad..test/a", "https://-bad.test/a", "https://example.com\\@evil.test/a",
                       "https://example.com/\nforged", "https://999.999.999.999/a"]
        XCTAssertTrue(WebSource.sanitized(invalid.map { WebSource(url: $0) }).isEmpty)
        let safe = WebSource.sanitized([WebSource(url: "  https://EXAMPLE.com:443/a  ", title: "  Title  "),
                                        WebSource(url: "http://example.org:80/b"),
                                        WebSource(url: "https://[::1]/c")])
        XCTAssertEqual(safe.map(\.url), ["https://example.com/a", "http://example.org/b", "https://[::1]/c"])
        XCTAssertEqual(safe.first?.title, "Title")
    }

    func testIPv6NormalizationKeepsValidSourcesAndRejectsMalformedHosts() {
        let urls = ["https://[::1]/a", "https://[2001:db8::1]:443/b", "https://[::ffff:192.0.2.1]/c"]
        XCTAssertEqual(WebSource.sanitized(urls.map { WebSource(url: $0) }).map(\.url),
                       ["https://[::1]/a", "https://[2001:db8::1]/b", "https://[::ffff:192.0.2.1]/c"])
        for url in ["https://[2001:::1]/", "https://[2001:xyz::1]/", "https://[1:2:3:4:5:6:7:8:9]/"] {
            XCTAssertTrue(WebSource.sanitized([WebSource(url: url)]).isEmpty, url)
        }
    }

    func testDeduplicatesCanonicalURLAndCapsAt64WithoutNetwork() {
        var sources = [WebSource(url: "https://EXAMPLE.com:443/0"), WebSource(url: "https://example.com/0")]
        sources += (1...100).map { WebSource(url: "https://example.com/\($0)") }
        let result = WebSource.sanitized(sources)
        XCTAssertEqual(result.count, 64)
        XCTAssertEqual(Set(result.map(\.id)).count, 64)
        XCTAssertEqual(result.first?.url, "https://example.com/0")
        XCTAssertEqual(result.last?.url, "https://example.com/63")
    }

    func testJSONCompletionCitationsStringsAndObjects() throws {
        let sources = try parse(#"{"citations":["https://one.example/a",{"url":"https://two.example/b","title":"Two"},{"url_citation":{"url":"https://three.example/c","title":"Three"}}],"choices":[{"message":{"content":"Answer"},"finish_reason":"stop"}]}"#)
        XCTAssertEqual(sources.map(\.host), ["one.example", "two.example", "three.example"])
        XCTAssertEqual(sources.map(\.title), [nil, "Two", "Three"])
    }

    func testMessageAndDeltaURLCitationAnnotations() throws {
        for key in ["message", "delta"] {
            let json: [String: Any] = ["choices": [["index": 0, key: ["annotations": [
                ["type": "url_citation", "url_citation": ["url": "https://nested.example/a", "title": "Nested"]],
                ["type": "url_citation", "url": "https://direct.example/b", "title": "Direct"],
                ["type": "file_citation", "url": "https://not-a-web-citation.example/c"]
            ]]]]]
            let sources = WebSourceParser.sources(in: json)
            XCTAssertEqual(sources.map(\.host), ["nested.example", "direct.example"])
            XCTAssertEqual(sources.map(\.title), ["Nested", "Direct"])
        }
    }

    func testCommonSourcesAndSearchResultWrappers() throws {
        let sources = try parse(#"{"sources":[{"source":{"url":"https://source.example/a","title":"Source"}}],"search_results":{"results":[{"link":"https://result.example/b","name":"Result"},{"web":{"uri":"https://web.example/c","title":"Web"}}]},"choices":[{"delta":{"sources":[{"url":"https://delta.example/d"}]}}]}"#)
        XCTAssertEqual(sources.map(\.host), ["source.example", "result.example", "web.example", "delta.example"])
        XCTAssertEqual(sources[1].title, "Result")
    }

    func testNeverInfersSourcesFromAnswerReasoningOrUnrelatedFields() throws {
        let result = try parse(#"{"url":"https://root.example","metadata":{"url":"https://metadata.example"},"choices":[{"delta":{"content":"See https://answer.example or [link](https://markdown.example)","reasoning_content":"https://reasoning.example","tool_calls":[{"function":{"arguments":"https://tool.example"}}],"annotations":[{"type":"file_citation","url":"https://file.example"}]},"finish_reason":"stop"}]}"#)
        XCTAssertTrue(result.isEmpty)
    }

    func testEmptyMalformedAndUnsafeMetadataYieldsNoSources() throws {
        for fixture in [#"{"citations":[],"sources":null,"search_results":[]}"#,
                        #"{"citations":[null,42,{},"javascript:alert(1)","https://u:p@example.com"]}"#,
                        #"{"choices":[{"message":{"content":"","annotations":[{"type":"url_citation","url_citation":{"url":"file:///tmp/a"}}]},"finish_reason":"stop"}]}"#] {
            XCTAssertTrue(try parse(fixture).isEmpty)
        }
    }

    func testOnlyPrimaryChoiceAndFramesAreNotGloballyAccumulated() throws {
        let first = try parse(#"{"choices":[{"index":0,"delta":{"citations":["https://first.example/a"]}},{"index":1,"delta":{"citations":["https://ignored.example/a"]}}]}"#)
        let second = try parse(#"{"choices":[{"delta":{"sources":[{"url":"https://second.example/b"}]},"finish_reason":"stop"}]}"#)
        XCTAssertEqual(first.map(\.host), ["first.example"])
        XCTAssertEqual(second.map(\.host), ["second.example"])
    }

    func testSourceMetadataIsNotSentInCompleteHistory() throws {
        let profile = ModelProfile(label: "Fixture", provider: .deepSeek, modelID: "fixture")
        let backend = OpenAICompatibleBackend(profile: profile, apiKey: "fixture-not-a-real-key")
        var answer = ChatMessage(role: .assistant, content: "Previous answer")
        answer.sources = [WebSource(url: "https://metadata-only.example/private", title: "Local source metadata")]
        let history = [ChatMessage(role: .user, content: "First question"), answer,
                       ChatMessage(role: .user, content: "Follow up")]
        let data = try backend.requestBody(messages: history, options: ChatOptions(deepThinking: false, webSearch: false))
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let messages = try XCTUnwrap(json["messages"] as? [[String: Any]])
        XCTAssertEqual(messages.count, 4) // Persona plus the complete three-message history.
        XCTAssertEqual(messages[2]["content"] as? String, "Previous answer")
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("metadata-only.example"))
        for message in messages { XCTAssertNil(message["sources"]) }
    }

    func testAmoreServerSendsExplicitTrueAndFalseWithoutBYOKFields() throws {
        var profile = ModelProfile(label: "Fixture", provider: .amoreServer,
                                   baseURL: "https://gateway.example/api/v1/ai", modelID: "fixture")
        profile.compatibleThinking = .deepSeekSwitch
        profile.compatibleWebSearch = true
        let backend = OpenAICompatibleBackend(profile: profile, apiKey: "fixture-not-a-real-key")
        for enabled in [false, true] {
            let body = try backend.requestBody(messages: [ChatMessage(role: .user, content: "hello")],
                                               options: ChatOptions(deepThinking: enabled, webSearch: enabled))
            let json = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
            XCTAssertEqual(json["amore_thinking"] as? Bool, enabled)
            XCTAssertEqual(json["amore_web_search"] as? Bool, enabled)
            for key in ["thinking", "reasoning", "reasoning_effort", "plugins"] { XCTAssertNil(json[key]) }
        }
    }
}
