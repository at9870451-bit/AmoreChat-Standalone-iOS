import Foundation
import XCTest
@testable import AmoreChatStandalone

/// Synthetic metadata and local JSON only; no credentials or external services.
final class SkillInjectionReceiptTests: XCTestCase {
    func testValidEmptyAndMissingAreDistinct() throws {
        XCTAssertNil(SkillInjectionReceipt.parse(nil))
        XCTAssertEqual(SkillInjectionReceipt.parse([] as [Any]), [])
        let raw: [[String: Any]] = [["id": 1, "name": "对话风格", "version": 2]]
        XCTAssertEqual(SkillInjectionReceipt.parse(raw), [SkillInjectionReceipt(id: 1, name: "对话风格", version: 2)])
        let maximum = (1...8).map { SkillInjectionReceipt(id: $0, name: String(repeating: "字", count: 64), version: 1) }
        XCTAssertEqual(SkillInjectionReceipt.validated(maximum), maximum)
    }

    func testMalformedNeverBecomesEvaluatedEmptyOrPartialReceipt() {
        let good: [String: Any] = ["id": 1, "name": "good", "version": 1]
        let invalid: [[String: Any]] = [
            ["id": 0, "name": "a", "version": 1],
            ["id": -1, "name": "a", "version": 1],
            ["id": true, "name": "a", "version": 1],
            ["id": "1", "name": "a", "version": 1],
            ["id": 1.5, "name": "a", "version": 1],
            ["id": 1, "name": "a", "version": 0],
            ["id": 1, "name": "a", "version": true],
            ["id": 1, "name": "", "version": 1],
            ["id": 1, "name": "  ", "version": 1],
            ["id": 1, "name": " bad", "version": 1],
            ["id": 1, "name": "bad\nname", "version": 1],
            ["id": 1, "name": "bad\u{202E}name", "version": 1],
            ["id": 1, "name": String(repeating: "字", count: 65), "version": 1],
            ["id": 1, "version": 1]
        ]
        for entry in invalid {
            XCTAssertNil(SkillInjectionReceipt.parse([entry]))
            XCTAssertNil(SkillInjectionReceipt.parse([good, entry]))
        }
        XCTAssertNil(SkillInjectionReceipt.parse([good, good]))
        XCTAssertNil(SkillInjectionReceipt.parse((1...9).map { ["id": $0, "name": "a", "version": 1] as [String: Any] }))
        let wrongContainers: [Any] = [NSNull(), "[]", ["id": 1], [NSNull()]]
        for raw in wrongContainers {
            XCTAssertNil(SkillInjectionReceipt.parse(raw))
        }
    }

    func testOptionalReceiptArchiveRoundTripAndLegacyUnknown() throws {
        var message = ChatMessage(role: .assistant, content: "local answer")
        let encoder = JSONEncoder(), decoder = JSONDecoder()
        let legacy = try encoder.encode(message)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: legacy) as? [String: Any])
        XCTAssertNil(json["injectedSkills"])
        XCTAssertNil(try decoder.decode(ChatMessage.self, from: legacy).injectedSkills)
        message.injectedSkills = []
        let empty = try decoder.decode(ChatMessage.self, from: encoder.encode(message))
        XCTAssertEqual(empty.injectedSkills, [])
        message.injectedSkills = [SkillInjectionReceipt(id: 3, name: "fixture", version: 4)]
        XCTAssertEqual(try decoder.decode(ChatMessage.self, from: encoder.encode(message)), message)
        let session = ChatSession(messages: [message])
        XCTAssertEqual(try decoder.decode(ChatSession.self, from: encoder.encode(session)), session)
    }

    @MainActor func testSkillMetadataDoesNotBecomeOutputOrTiming() {
        let buffer = ReplyStreamBuffer(sessionID: UUID(), replyID: UUID())
        buffer.append(.skills([SkillInjectionReceipt(id: 1, name: "fixture", version: 1)]), now: 1)
        XCTAssertFalse(buffer.hasPending)
        XCTAssertEqual(buffer.answer, "")
        let delta = buffer.takePending(now: 2)
        XCTAssertEqual(delta.content, "")
        XCTAssertNil(delta.reasoning)
        XCTAssertNil(delta.reasoningDuration)
    }
}
