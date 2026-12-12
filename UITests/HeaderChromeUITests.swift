import XCTest

/// One bounded, offline case: fresh temporary archives in both appearances.
final class HeaderChromeUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        super.setUp()
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
    }

    override func tearDown() {
        app?.terminate()
        super.tearDown()
    }

    func testGlassHeaderActionsAndNavigationInLightAndDark() {
        for appearance in ["light", "dark"] {
            XCTContext.runActivity(named: "Header chrome – \(appearance)") { _ in
                app = XCUIApplication()
                app.launchArguments = ["--isolated-ui-test", "--message-layout-ui-test",
                                       "-standalone.appearance", appearance,
                                       "-standalone.appLanguage", "zh-Hans",
                                       "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
                app.launch()
                let sidebar = app.buttons["root.sidebar.open"]
                let mute = app.buttons["root.reader.mute"]
                let newChat = app.buttons["root.chat.new"]
                let title = app.buttons["root.model.select"]
                XCTAssertTrue(sidebar.waitForExistence(timeout: 15))
                XCTAssertTrue(title.waitForExistence(timeout: 5), "An existing offline conversation retains its title")
                XCTAssertFalse(app.staticTexts["home.welcome"].exists)
                assertHeaderFrames(sidebar: sidebar, mute: mute, newChat: newChat, title: title)
                capture("header-\(appearance)-existing-chat")

                // Do not depend on persisted reader preferences. Prove both
                // directions through the shipping binding and localized label.
                let initialLabel = mute.label
                XCTAssertTrue(["开启朗读", "静音朗读"].contains(initialLabel))
                let changedLabel = initialLabel == "开启朗读" ? "静音朗读" : "开启朗读"
                tapVisible(mute)
                wait("Reader action changes its real label") { mute.label == changedLabel }
                capture("header-\(appearance)-reader-toggled")
                tapVisible(mute)
                wait("Reader action restores its real label") { mute.label == initialLabel }

                // The capsule is a real Menu. Opening it alone is insufficient:
                // select its item and verify the old conversation was replaced.
                tapVisible(newChat)
                let create = app.buttons.matching(NSPredicate(format: "label == %@", "新建对话")).firstMatch
                XCTAssertTrue(create.waitForExistence(timeout: 5), "New-chat capsule opens its menu")
                capture("header-\(appearance)-new-chat-menu")
                tapVisible(create)
                let welcome = app.staticTexts["home.welcome"]
                XCTAssertTrue(welcome.waitForExistence(timeout: 5), "Selecting 新建对话 reaches the welcome screen")
                wait("An empty chat hides the title") { !title.exists }
                XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "composer.message").firstMatch.exists)
                assertHeaderFrames(sidebar: sidebar, mute: mute, newChat: newChat, title: nil)
                capture("header-\(appearance)-new-chat-welcome")

                tapVisible(sidebar)
                let close = app.buttons["root.sidebar.close"]
                let search = app.buttons["sidebar.search"]
                XCTAssertTrue(search.waitForExistence(timeout: 5))
                wait("Drawer transform settles with an enabled visible search control") {
                    self.visibleAndEnabled(search) && self.visibleAndEnabled(close)
                }
                tapVisible(search)
                let back = app.buttons["history.search.back"]
                XCTAssertTrue(back.waitForExistence(timeout: 5), "Sidebar search opens the real search page")
                let query = app.textFields["history.search.query"]
                XCTAssertTrue(query.waitForExistence(timeout: 5), "Search page has its functional query field")
                capture("header-\(appearance)-sidebar-search")
                tapVisible(back)
                wait("Search returns to the open drawer") {
                    self.visibleAndEnabled(search) && self.visibleAndEnabled(close) && !back.exists
                }
                tapVisible(close)
                wait("Closing the drawer restores the chat") {
                    !close.exists && !query.exists && self.visibleAndEnabled(sidebar) && welcome.exists
                }
                // A further action proves returned header interaction, even if
                // transformed SwiftUI AX reports isHittable inconsistently.
                tapVisible(mute)
                wait("Returned header still dispatches reader taps") { mute.label == changedLabel }
                tapVisible(mute)
                wait("Reader preference is restored") { mute.label == initialLabel }
                capture("header-\(appearance)-returned-chat")
                app.terminate()
            }
        }
    }

    private func assertHeaderFrames(sidebar: XCUIElement, mute: XCUIElement,
                                    newChat: XCUIElement, title: XCUIElement?,
                                    file: StaticString = #filePath, line: UInt = #line) {
        for control in [sidebar, mute, newChat] {
            XCTAssertTrue(visibleAndEnabled(control), "Header control must be on screen: \(control.identifier)", file: file, line: line)
            XCTAssertGreaterThanOrEqual(control.frame.width, 43.5, "44pt minimum touch width", file: file, line: line)
            XCTAssertGreaterThanOrEqual(control.frame.height, 43.5, "44pt minimum touch height", file: file, line: line)
            XCTAssertTrue(app.frame.contains(control.frame), file: file, line: line)
            XCTAssertEqual(control.frame.midY, sidebar.frame.midY, accuracy: 1, file: file, line: line)
        }
        XCTAssertEqual(sidebar.frame.width, 44, accuracy: 1, file: file, line: line)
        XCTAssertEqual(sidebar.frame.height, 44, accuracy: 1, file: file, line: line)
        let capsule = mute.frame.union(newChat.frame)
        XCTAssertEqual(capsule.width, 88, accuracy: 1, file: file, line: line)
        XCTAssertEqual(capsule.height, 44, accuracy: 1, file: file, line: line)
        XCTAssertEqual(mute.frame.maxX, newChat.frame.minX, accuracy: 1, file: file, line: line)
        XCTAssertEqual(sidebar.frame.minX - app.frame.minX, 16, accuracy: 1, file: file, line: line)
        XCTAssertEqual(app.frame.maxX - capsule.maxX, 16, accuracy: 1, file: file, line: line)
        if let title {
            XCTAssertGreaterThanOrEqual(title.frame.height, 43.5, file: file, line: line)
            XCTAssertGreaterThanOrEqual(title.frame.minX - sidebar.frame.maxX, 11, file: file, line: line)
            XCTAssertGreaterThanOrEqual(mute.frame.minX - title.frame.maxX, 11, file: file, line: line)
            XCTAssertEqual(title.frame.midY, sidebar.frame.midY, accuracy: 1, file: file, line: line)
            XCTAssertTrue(app.frame.contains(title.frame), file: file, line: line)
        }
    }

    private func visibleAndEnabled(_ element: XCUIElement) -> Bool {
        guard element.exists, element.isEnabled else { return false }
        let frame = element.frame
        return frame.width > 1 && frame.height > 1 && frame.midX.isFinite && frame.midY.isFinite
            && app.frame.contains(CGPoint(x: frame.midX, y: frame.midY))
    }

    private func tapVisible(_ element: XCUIElement,
                            file: StaticString = #filePath, line: UInt = #line) {
        guard visibleAndEnabled(element) else {
            XCTFail("No enabled on-screen touch target: \(element.identifier)", file: file, line: line)
            return
        }
        // Tap the measured screen frame; do not use the transformed AX
        // activation point. Every call is followed by a functional assertion.
        let frame = element.frame, screen = app.frame
        app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: frame.midX - screen.minX, dy: frame.midY - screen.minY)).tap()
    }

    private func wait(_ reason: String, _ predicate: @escaping () -> Bool) {
        let state = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in predicate() }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [state], timeout: 5), .completed, reason)
    }

    private func capture(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
