import XCTest

/// Real window pan gestures, temporary offline conversations, no live account.
final class SidebarInteractionUITests: XCTestCase {
    private var app: XCUIApplication!
    private let originalID = "11111111-1111-4111-8111-111111111111"

    override func setUp() { super.setUp(); continueAfterFailure = false }
    private func launch() {
        app = XCUIApplication()
        app.launchArguments = ["--isolated-ui-test", "--interaction-ui-test", "-AppleLanguages", "(zh-Hans)",
                               "-AppleLocale", "zh_CN", "-standalone.appearance", "light"]
        app.launch()
        XCTAssertTrue(app.buttons["root.sidebar.open"].waitForExistence(timeout: 20))
    }
    private var field: XCUIElement { app.descendants(matching: .any).matching(identifier: "composer.message").firstMatch }
    private var close: XCUIElement { app.buttons["root.sidebar.close"] }
    private func wait(_ description: String, _ predicate: @escaping () -> Bool) {
        let condition = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in predicate() }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [condition], timeout: 8), .completed, description)
    }
    private func pan(fromX: CGFloat, toX: CGFloat, y: CGFloat, hold: TimeInterval = 0) {
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: fromX, dy: y))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: toX, dy: y))
        start.press(forDuration: 0.08, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: hold)
    }
    private func tapVisible(_ item: XCUIElement) {
        XCTAssertTrue(item.waitForExistence(timeout: 5) && item.isEnabled)
        XCTAssertTrue(app.frame.contains(CGPoint(x: item.frame.midX, y: item.frame.midY)))
        item.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
    }
    private func openByEdgePan() {
        pan(fromX: 0.018, toX: 0.76, y: 0.42)
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["sidebar.search"].isHittable)
        XCTAssertTrue(app.buttons["sidebar.settings"].exists)
    }
    private func assertClosed() {
        wait("Sidebar returns full interaction to the chat") { !self.close.exists }
        XCTAssertTrue(app.buttons["root.sidebar.open"].isHittable)
        tapVisible(field)
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), "Chat accepts input after drawer closes")
        app.buttons["root.sidebar.open"].tap()
        close.tap()
    }
    private func capture(_ name: String) {
        let item = XCTAttachment(screenshot: app.screenshot()); item.name = name; item.lifetime = .keepAlways; add(item)
    }

    func testEdgeOpenLeftCloseTapCloseAndRepeatedCyclesKeepDraft() {
        launch()
        field.tap(); field.typeText("保留侧栏草稿")
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        for index in 0..<3 {
            openByEdgePan()
            wait("Accepted edge drag dismisses the keyboard") {
                !self.app.keyboards.firstMatch.keys.allElementsBoundByIndex.contains(where: { $0.isHittable })
            }
            let original = app.buttons["sidebar.session." + originalID]
            XCTAssertTrue(original.exists && original.isHittable)
            if index == 1 { close.tap() }
            else { pan(fromX: 0.64, toX: 0.04, y: 0.45) }
            assertClosed()
            XCTAssertEqual(field.value as? String, "保留侧栏草稿")
        }
        capture("sidebar-gesture-draft-restored")
    }

    func testPartialDragReturnsAndVerticalTranscriptScrollDoesNotOpenDrawer() {
        launch()
        pan(fromX: 0.018, toX: 0.18, y: 0.42, hold: 0.6)
        assertClosed()
        let scroll = app.scrollViews["transcript.scroll"]
        scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.03, dy: 0.26))
            .press(forDuration: 0.05, thenDragTo: scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.03, dy: 0.72)),
                   withVelocity: .slow, thenHoldForDuration: 0.2)
        XCTAssertFalse(close.exists, "Vertical history reading must not be interpreted as drawer movement")
        // Non-edge horizontal pans remain chat interactions.
        pan(fromX: 0.45, toX: 0.85, y: 0.35)
        XCTAssertFalse(close.exists)
        openByEdgePan()
        pan(fromX: 0.67, toX: 0.57, y: 0.45, hold: 0.6)
        XCTAssertTrue(close.exists, "An incomplete close returns to the fully open drawer")
        XCTAssertTrue(app.buttons["sidebar.settings"].exists)
        capture("sidebar-short-close-returns-open")
        close.tap(); assertClosed()
    }

    func testSwipedOpenDrawerSettingsSearchAndConversationSelectionRemainTappable() {
        launch()
        openByEdgePan()
        capture("sidebar-gesture-open")
        tapVisible(app.buttons["sidebar.settings"])
        let settingsClose = app.buttons["settings.close"]
        XCTAssertTrue(settingsClose.waitForExistence(timeout: 5))
        // A pan over a sheet must not move the hidden chat behind it.
        pan(fromX: 0.018, toX: 0.76, y: 0.4)
        XCTAssertTrue(settingsClose.exists)
        settingsClose.tap(); assertClosed()
        openByEdgePan()
        app.buttons["sidebar.search"].tap()
        let searchClose = app.buttons["history.search.back"]
        XCTAssertTrue(searchClose.waitForExistence(timeout: 5))
        searchClose.tap()
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        app.buttons["sidebar.session." + originalID].tap()
        assertClosed()
        XCTAssertTrue(app.scrollViews["transcript.scroll"].exists)
        capture("sidebar-session-selection-returns-chat")
    }
}
