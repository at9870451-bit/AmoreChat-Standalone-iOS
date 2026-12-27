import XCTest

final class ConversationUITests: XCTestCase {
    func testReplyLayoutVoicePadAndIndependentStop() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments += ["--isolated-ui-test", "--stream-ui-test", "-AppleLanguages", "(zh-Hans)",
                                "-AppleLocale", "zh_CN", "-standalone.appearance", "dark",
                                "-standalone.reasoning.autoFold", "YES"]
        app.launch()
        let speech = app.buttons["composer.speech"]
        XCTAssertTrue(speech.waitForExistence(timeout: 20))
        XCTAssertFalse(app.staticTexts["11"].exists)
        XCTAssertFalse(app.buttons["root.model.select"].exists, "An empty chat must not show the model label")
        speech.tap()
        XCTAssertTrue(app.staticTexts["composer.speech.hold"].waitForExistence(timeout: 8))
        capture(app, "06-voice-mode")
        app.buttons["composer.keyboard"].tap()
        // 深度思考/智能搜索已内置默认开，输入栏无胶囊开关。
        XCTAssertFalse(app.buttons["composer.mode.thinking"].exists)
        XCTAssertFalse(app.buttons["composer.mode.search"].exists)
        type("你好", app)
        app.buttons["composer.send"].tap()
        let thinking = app.buttons["message.reasoning"].firstMatch
        XCTAssertTrue(thinking.waitForExistence(timeout: 15))
        let answer = app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "用于模拟器验收的回复")).firstMatch
        XCTAssertTrue(answer.waitForExistence(timeout: 15))
        XCTAssertTrue(app.buttons["重新生成"].firstMatch.waitForExistence(timeout: 8))
        expectValue("已折叠", of: thinking)
        XCTAssertFalse(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "仅供模拟器测试的思考内容")).firstMatch.exists,
                       "Completed reasoning must be hidden until expanded")
        capture(app, "07-chat-collapsed")
        app.buttons["root.sidebar.open"].tap()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "sidebar.session.menu.")).firstMatch.waitForExistence(timeout: 8))
        capture(app, "15-sidebar-selected")
        app.buttons["root.sidebar.close"].tap()
        let reasoningReachable = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == true AND hittable == true"), object: thinking)
        XCTAssertEqual(XCTWaiter.wait(for: [reasoningReachable], timeout: 8), .completed,
                       "Reasoning must be reachable after the sidebar closes")
        thinking.tap()
        expectValue("已展开", of: thinking)
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "仅供模拟器测试的思考内容")).firstMatch.waitForExistence(timeout: 8))
        capture(app, "08-chat-expanded")

        type("stop fixture", app)
        app.buttons["composer.send"].tap()
        let stop = app.buttons["composer.stop"]
        XCTAssertTrue(stop.waitForExistence(timeout: 10))
        let plus = app.buttons["composer.attach.toggle"]
        XCTAssertTrue(plus.exists)
        XCTAssertEqual(plus.frame.midY, stop.frame.midY, accuracy: 3)
        XCTAssertLessThan(plus.frame.midX, stop.frame.midX)
        // The shipping composer hides voice while generating, then restores it.
        XCTAssertFalse(speech.exists)
        XCTAssertFalse(app.buttons["composer.send"].exists)
        capture(app, "09-stop-and-voice")
        stop.tap()
        let ended = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: stop)
        XCTAssertEqual(XCTWaiter.wait(for: [ended], timeout: 12), .completed)
        XCTAssertTrue(speech.isEnabled)
    }

    func testThinkingAndSearchBuiltInOnWithoutModeChips() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments += ["--isolated-ui-test", "--stream-ui-test", "-AppleLanguages", "(zh-Hans)",
                                "-AppleLocale", "zh_CN", "-standalone.appearance", "dark"]
        app.launch()
        XCTAssertTrue(app.buttons["composer.speech"].waitForExistence(timeout: 20))
        XCTAssertFalse(app.buttons["composer.mode.thinking"].exists, "深度思考胶囊已移除")
        XCTAssertFalse(app.buttons["composer.mode.search"].exists, "智能搜索胶囊已移除")
        capture(app, "13-singleline-composer")
        type("options fixture", app)
        app.buttons["composer.send"].tap()
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "思考开／搜索开")).firstMatch.waitForExistence(timeout: 15),
                      "发送时深度思考+智能搜索强制开")
        capture(app, "14-builtin-modes-on")
    }

    private func expectValue(_ value: String, of element: XCUIElement,
                             file: StaticString = #filePath, line: UInt = #line) {
        let state = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", value), object: element)
        XCTAssertEqual(XCTWaiter.wait(for: [state], timeout: 8), .completed,
                       "Expected accessibility value: \(value)", file: file, line: line)
    }

    private func type(_ text: String, _ app: XCUIApplication) {
        let field = app.descendants(matching: .any).matching(identifier: "composer.message").firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 8))
        field.tap()
        field.typeText(text)
        XCTAssertTrue(app.buttons["composer.send"].waitForExistence(timeout: 8))
    }

    private func capture(_ app: XCUIApplication, _ name: String) {
        let image = XCTAttachment(screenshot: app.screenshot())
        image.name = name
        image.lifetime = .keepAlways
        add(image)
    }
}
