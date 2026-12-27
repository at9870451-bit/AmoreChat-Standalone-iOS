import XCTest

final class OperitThemeUITests: XCTestCase {
    private func launchEditor() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--isolated-ui-test", "-AppleLanguages", "(zh-Hans)",
                               "-AppleLocale", "zh_CN", "-standalone.appearance", "light"]
        app.launch()
        XCTAssertTrue(app.buttons["root.sidebar.open"].waitForExistence(timeout: 20))
        app.buttons["root.sidebar.open"].tap()
        XCTAssertTrue(app.buttons["sidebar.settings"].waitForExistence(timeout: 8))
        app.buttons["sidebar.settings"].tap()
        let entry = app.buttons["settings.row.themes"]
        XCTAssertTrue(entry.waitForExistence(timeout: 8))
        if !entry.isHittable { app.swipeUp() }
        entry.tap()
        let customNew = app.buttons["theme.custom.new"]
        XCTAssertTrue(customNew.waitForExistence(timeout: 8))
        for _ in 0..<8 { if customNew.isHittable { break }; app.swipeUp() }
        customNew.tap()
        XCTAssertTrue(app.buttons["operit.theme.tab.basic"].waitForExistence(timeout: 10))
        return app
    }

    func testSaveApplyAndReopenThemeOnDeviceContainer() {
        continueAfterFailure = false
        let app = launchEditor()
        let follow = app.switches["operit.theme.system"]
        XCTAssertTrue(follow.waitForExistence(timeout: 5))
        follow.tap()
        app.buttons["operit.theme.apply"].tap()
        XCTAssertTrue(app.staticTexts["主题已保存并应用"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.staticTexts["主题本机文件不可用或路径不安全。"].exists)
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "theme-save-apply-succeeded"; shot.lifetime = .keepAlways; add(shot)
        app.buttons["operit.theme.close"].tap()
        XCTAssertTrue(app.buttons["theme.center.close"].waitForExistence(timeout: 8))
        app.buttons["theme.center.close"].tap()
        XCTAssertTrue(app.buttons["settings.close"].waitForExistence(timeout: 8))
        app.buttons["settings.row.themes"].tap()
        let customNew = app.buttons["theme.custom.new"]
        XCTAssertTrue(customNew.waitForExistence(timeout: 8))
        for _ in 0..<8 { if customNew.isHittable { break }; app.swipeUp() }
        customNew.tap()
        XCTAssertTrue(app.buttons["operit.theme.tab.basic"].waitForExistence(timeout: 8))
        XCTAssertEqual(app.switches["operit.theme.system"].value as? String, "0")
        app.buttons["operit.theme.reset"].tap()
        app.buttons["operit.theme.apply"].tap()
        XCTAssertTrue(app.staticTexts["主题已保存并应用"].waitForExistence(timeout: 8))
    }

    func testFiveThemeTabsAndDirtyDraftExit() {
        let app = launchEditor()
        for tab in ["background", "chat", "input", "interface", "basic"] {
            let button = app.buttons["operit.theme.tab.\(tab)"]
            if !button.isHittable {
                let strip = app.scrollViews.firstMatch
                if tab == "basic" { strip.swipeRight() } else { strip.swipeLeft() }
            }
            XCTAssertTrue(button.waitForExistence(timeout: 5))
            button.tap()
            let shot = XCTAttachment(screenshot: app.screenshot())
            shot.name = "operit-theme-\(tab)"; shot.lifetime = .keepAlways; add(shot)
        }
        let follow = app.switches["operit.theme.system"]
        XCTAssertTrue(follow.waitForExistence(timeout: 5))
        follow.tap()
        app.buttons["operit.theme.close"].tap()
        let cancel = app.alerts["有未保存的主题更改"].buttons.matching(identifier: "operit.theme.leave.cancel").firstMatch
        XCTAssertTrue(cancel.waitForExistence(timeout: 5))
        cancel.tap()
        XCTAssertTrue(app.buttons["operit.theme.tab.basic"].exists)
        app.buttons["operit.theme.close"].tap()
        let discard = app.alerts["有未保存的主题更改"].buttons.matching(identifier: "operit.theme.leave.discard").firstMatch
        XCTAssertTrue(discard.waitForExistence(timeout: 5))
        discard.tap()
        XCTAssertTrue(app.buttons["settings.close"].waitForExistence(timeout: 8))
    }
}
