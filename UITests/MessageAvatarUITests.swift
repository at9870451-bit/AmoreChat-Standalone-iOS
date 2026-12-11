import XCTest

final class MessageAvatarUITests: XCTestCase {
    func testCustomAvatarsUseOppositeSidesBesideMessageContent() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--isolated-ui-test", "--message-layout-ui-test",
            "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN", "-standalone.appearance", "light"]
        app.launch()
        let scroll = app.scrollViews["transcript.scroll"]
        XCTAssertTrue(scroll.waitForExistence(timeout: 20))
        let users = app.descendants(matching: .any).matching(identifier: "message.avatar.user")
        let bots = app.descendants(matching: .any).matching(identifier: "message.avatar.assistant")
        XCTAssertTrue(users.firstMatch.waitForExistence(timeout: 10))
        XCTAssertTrue(bots.firstMatch.waitForExistence(timeout: 10))
        let midpoint = app.frame.midX
        for i in 0..<users.count {
            XCTAssertGreaterThan(users.element(boundBy: i).frame.midX, midpoint)
        }
        for i in 0..<bots.count {
            XCTAssertLessThan(bots.element(boundBy: i).frame.midX, midpoint)
        }
        let bubbles = app.descendants(matching: .any).matching(identifier: "message.user.bubble")
        XCTAssertGreaterThanOrEqual(bubbles.count, 1)
        let lastUser = users.element(boundBy: users.count - 1)
        let lastBubble = bubbles.element(boundBy: bubbles.count - 1)
        XCTAssertGreaterThan(lastUser.frame.minX, lastBubble.frame.maxX)
        XCTAssertEqual(lastUser.frame.minY, lastBubble.frame.minY, accuracy: 2)
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "custom-avatar-message-rows"; shot.lifetime = .keepAlways; add(shot)
        XCTAssertTrue(app.buttons["root.chat.new"].exists)
        XCTAssertTrue(app.textFields["composer.message"].exists || app.textViews["composer.message"].exists)
    }
}
