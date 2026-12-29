import XCTest
@testable import AmoreChatStandalone

final class Fix38Tests: XCTestCase {
    // 同安卓容错：尾逗号 + items 对象数组 + 数字温度，微信能建。
    func testWeChatTolerantJSON() throws {
        let raw = """
        好的 ```json
        {"apps":[{"name":"微信","type":"chat","content":{"title":"微信","items":[{"title":"通讯录","subtitle":""}],},}]}
        ```
        """
        let apps = try AICustomize.parseMiniPhoneApps(raw)
        XCTAssertEqual(apps.first?.type, "wechat")
        XCTAssertEqual(apps.first?.content.messages, [])
    }

    func testSingleObjectAndTopArray() throws {
        XCTAssertEqual(try AICustomize.parseMiniPhoneApps(
            #"{"name":"天气","content":{"temperature":22,"city":"深圳"}}"#).first?.type, "weather")
        XCTAssertEqual(try AICustomize.parseMiniPhoneApps(
            #"[{"title":"笔记","content":"正文"}]"#).first?.content.body, "正文")
    }

    func testCustomIntervalsClamp() {
        var persona = PersonaProfile()
        persona.chatAutonomousInterval = 7
        XCTAssertEqual(persona.chatAutonomousInterval, 7)
        persona.chatAutonomousInterval = 0
        XCTAssertEqual(persona.chatAutonomousInterval, 1)
        persona.autonomousInterval = 0.5
        XCTAssertEqual(persona.autonomousInterval, 0.5, accuracy: 0.001)
    }
}
