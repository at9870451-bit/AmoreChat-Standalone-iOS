import XCTest
@testable import AmoreChatStandalone

final class FeatureLinkageTests: XCTestCase {
    func testMemoryGateBindsPersona() {
        var a = PersonaProfile(); a.name = "A"; a.memoryEnabled = true
        a.recallPast = true; a.memoryCount = 8
        var b = PersonaProfile(); b.name = "B"
        let own = ChatSession(messages: [ChatMessage(role: .user, content: "我答应给你买猫粮记住")], personaID: a.id)
        let other = ChatSession(messages: [ChatMessage(role: .user, content: "秘密计划不要告诉别人记住")], personaID: b.id)
        var library = ContextLibrary(personas: [a, b], selectedPersonaID: a.id)
        let text = library.injectionText(query: "猫粮 秘密", sessions: [own, other], currentSessionID: nil) ?? ""
        XCTAssertTrue(text.contains("猫粮"))
        XCTAssertFalse(text.contains("秘密计划"))
        library.personas[0].memoryEnabled = false
        let off = library.injectionText(query: "猫粮", sessions: [own], currentSessionID: nil) ?? ""
        XCTAssertFalse(off.contains("猫粮"))
        library.selectedPersonaID = nil
        let none = library.injectionText(query: "猫粮", sessions: [own], currentSessionID: nil) ?? ""
        XCTAssertFalse(none.contains("猫粮"))
    }

    func testLockMarkerOnlyStandaloneLine() {
        XCTAssertTrue(AppLockMarker.decided("好\n[[锁手机]]"))
        XCTAssertFalse(AppLockMarker.decided("不会锁你手机"))
        XCTAssertFalse(AppLockMarker.decided("```\n[[锁手机]]\n```"))
        XCTAssertEqual(AppLockMarker.strip("好\n[[锁手机]]"), "好")
    }

    func testVoiceFrequency() {
        XCTAssertFalse(ProactiveFrequency.never.shouldTrigger(replyCount: 4))
        XCTAssertTrue(ProactiveFrequency.occasional.shouldTrigger(replyCount: 4))
        XCTAssertTrue(ProactiveFrequency.often.shouldTrigger(replyCount: 2))
        XCTAssertTrue(ProactiveFrequency.always.shouldTrigger(replyCount: 1))
    }

    func testSessionPersonaRoundTrip() throws {
        let id = UUID()
        let session = ChatSession(title: "t", personaID: id)
        let data = try JSONEncoder().encode(session)
        XCTAssertEqual(try JSONDecoder().decode(ChatSession.self, from: data).personaID, id)
    }
}
