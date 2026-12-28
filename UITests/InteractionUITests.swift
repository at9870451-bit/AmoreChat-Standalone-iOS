import XCTest

/// Offline interaction acceptance. Every launch explicitly opts into the existing
/// auth bypass AND a temporary archive. No keys, requests, production data or FPS
/// assumptions. Six bounded tests include native scroll signpost measurements.
final class InteractionUITests: XCTestCase {
    private let originalSessionID = "11111111-1111-4111-8111-111111111111"

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    func testFirstSendShowsBothRowsAndFinishesWithoutBlankCanvas() {
        let app = launchFixture()
        tap(app.buttons["root.chat.new"])
        XCTAssertTrue(app.staticTexts["home.welcome"].waitForExistence(timeout: 5))
        send("first interaction", in: app)
        let user = userBubble("first interaction", in: app)
        XCTAssertTrue(user.waitForExistence(timeout: 5))
        assertVisible(user, in: transcript(in: app))
        let answer = reply(containing: "交互回复开始。", in: app)
        XCTAssertTrue(answer.waitForExistence(timeout: 5))
        assertVisible(answer, in: transcript(in: app))
        waitForCompletion("first interaction", in: app)
        assertVisible(user, in: transcript(in: app))
        assertVisible(reply(containing: "交互回复完成：first interaction", in: app), in: transcript(in: app))
        XCTAssertFalse(app.staticTexts["home.welcome"].exists)
        capture(app, "interaction-first-send-complete")
    }

    func testStreamingDoesNotStealOlderViewportAndJumpResumesLatest() {
        let app = launchFixture(longHistory: true)
        send("scroll interaction", in: app)
        let stop = app.buttons["composer.stop"]
        XCTAssertTrue(stop.waitForExistence(timeout: 5))
        let canvas = transcript(in: app)
        // A held drag avoids an unbounded inertial fling. Capture an actually
        // visible old row instead of assuming a row fits every simulator size.
        canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.28))
            .press(forDuration: 0.01,
                   thenDragTo: canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.78)),
                   withVelocity: .fast, thenHoldForDuration: 0.1)
        let jump = latestButton(in: app)
        XCTAssertTrue(jump.waitForExistence(timeout: 3))
        let anchor = visibleHistoryUser(in: app, canvas: canvas)
        let retainedY = anchor.frame.midY
        // Assert the drag happened during an actual multi-chunk response, not
        // after it. Waiting for a middle chunk is an event wait, not a sleep.
        XCTAssertTrue(reply(containing: "分帧15", in: app).waitForExistence(timeout: 10))
        XCTAssertTrue(stop.exists, "The fixture must still be streaming when the old viewport is checked")
        XCTAssertTrue(jump.exists)
        XCTAssertEqual(anchor.frame.midY, retainedY, accuracy: 8,
                       "New streamed chunks must not pull the user's old row down")
        waitForCompletion("scroll interaction", in: app)
        XCTAssertTrue(jump.exists, "Finishing a response must not force an opted-out viewport to bottom")
        assertVisible(anchor, in: canvas)
        XCTAssertEqual(anchor.frame.midY, retainedY, accuracy: 8)
        capture(app, "interaction-stream-retained-history")
        tap(jump)
        waitUntil("Jump to latest should clear the away-from-bottom control") { !jump.exists }
        assertVisible(reply(containing: "交互回复完成：scroll interaction", in: app), in: canvas)
        // A second real turn verifies follow-latest has been restored, rather
        // than merely moving the viewport once.
        send("follow interaction", in: app)
        waitForCompletion("follow interaction", in: app)
        assertVisible(reply(containing: "交互回复完成：follow interaction", in: app), in: canvas)
        XCTAssertFalse(latestButton(in: app).exists)
    }

    func testKeyboardAndRepeatedDrawerCyclesKeepDraftAndRemainResponsive() {
        let app = launchFixture()
        let field = composer(in: app)
        tap(field)
        field.typeText("local draft")
        for _ in 0..<3 {
            tap(field)
            let keyboard = app.keyboards.firstMatch
            XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
            waitUntil("Composer must remain above the keyboard") {
                field.exists && field.frame.height > 0 && field.frame.maxY <= keyboard.frame.minY + 3
            }
            // The transcript's simultaneous tap dismisses focus, without typing
            // Return (which would send) or invoking hardware-keyboard shortcuts.
            transcript(in: app).coordinate(withNormalizedOffset: CGVector(dx: 0.08, dy: 0.18)).tap()
            waitUntil("Tapping the canvas should dismiss the keyboard") { !keyboard.exists }
            XCTAssertEqual(field.value as? String, "local draft")
            tap(app.buttons["root.sidebar.open"])
            XCTAssertTrue(app.buttons["sidebar.search"].waitForExistence(timeout: 5))
            XCTAssertTrue(app.buttons["root.sidebar.close"].waitForExistence(timeout: 5))
            XCTAssertFalse(keyboard.exists)
            tap(app.buttons["root.sidebar.close"])
            waitUntil("Drawer must finish closing") { !app.buttons["root.sidebar.close"].exists }
            XCTAssertTrue(field.waitForExistence(timeout: 5))
            XCTAssertEqual(field.value as? String, "local draft")
        }
        // Readiness is proven with a real local turn, not just an existing button.
        capture(app, "drawer-cycles-before-send")
        let tree = XCTAttachment(string: app.debugDescription)
        tree.name = "drawer-cycles-before-send-tree"; tree.lifetime = .keepAlways; add(tree)
        let send = app.buttons["composer.send"]
        XCTAssertTrue(send.exists && send.isEnabled)
        send.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        waitForCompletion("local draft", in: app)
        capture(app, "drawer-cycles-after-send")
        let completedTree = XCTAttachment(string: app.debugDescription)
        completedTree.name = "drawer-cycles-after-send-tree"; completedTree.lifetime = .keepAlways; add(completedTree)
        // Stream completion can replace the SwiftUI row's AX element. Requery
        // both actual elements during layout settling instead of retaining the
        // wrapper selected before its final text/layout transaction.
        waitUntil("Completed reply stays in the actual transcript viewport", timeout: 10) {
            let answer = self.reply(containing: "交互回复完成：local draft", in: app)
            let canvas = self.transcript(in: app)
            guard answer.exists, canvas.exists else { return false }
            let intersection = answer.frame.intersection(canvas.frame)
            return !intersection.isNull && intersection.width > 8 && intersection.height > 8
        }
        capture(app, "interaction-keyboard-drawer-responsive")
    }

    func testLongPressReexecuteCreatesBranchAndPreservesOriginalConversation() {
        let app = launchFixture()
        let prompt = "branch interaction"
        send(prompt, in: app)
        waitForCompletion(prompt, in: app)
        let originalReply = reply(containing: "交互回复完成：\(prompt)", in: app)
        assertVisible(originalReply, in: transcript(in: app))
        let user = userBubble(prompt, in: app)
        revealTowardEarlier(user, in: app)
        user.press(forDuration: 1)
        tap(app.buttons["message.reexecute"])
        waitForCompletion(prompt, in: app)
        XCTAssertTrue(userBubble(prompt, in: app).exists)
        tap(app.buttons["root.sidebar.open"])
        let original = app.buttons["sidebar.session.\(originalSessionID)"]
        let branch = app.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH %@ AND label == %@",
            "sidebar.session.", "交互验收 · 120 条 · 重新执行")).firstMatch
        XCTAssertTrue(original.waitForExistence(timeout: 5))
        XCTAssertTrue(branch.waitForExistence(timeout: 5))
        XCTAssertTrue(branch.isSelected, "Reexecute should select a different conversation")
        XCTAssertFalse(original.isSelected)
        let branchID = branch.identifier
        XCTAssertNotEqual(branchID, original.identifier)
        tap(original)
        waitUntil("Selecting the original should close the drawer") { !app.buttons["root.sidebar.close"].exists }
        XCTAssertTrue(reply(containing: "交互回复完成：\(prompt)", in: app).waitForExistence(timeout: 5))
        assertVisible(reply(containing: "交互回复完成：\(prompt)", in: app), in: transcript(in: app))
        tap(app.buttons["root.sidebar.open"])
        XCTAssertTrue(original.waitForExistence(timeout: 5))
        XCTAssertTrue(original.isSelected)
        XCTAssertTrue(app.buttons[branchID].exists, "Returning to the original must not discard the branch")
        tap(app.buttons[branchID])
        waitUntil("Branch should reopen") { !app.buttons["root.sidebar.close"].exists }
        XCTAssertTrue(reply(containing: "交互回复完成：\(prompt)", in: app).waitForExistence(timeout: 5))
        capture(app, "interaction-reexecute-preserves-both-sessions")
    }

    func testPartialCopyOpensNativeTextViewAndReturnsToConversation() {
        let app = launchFixture()
        send("selection interaction", in: app)
        waitForCompletion("selection interaction", in: app)
        let user = userBubble("selection interaction", in: app)
        revealTowardEarlier(user, in: app)
        user.press(forDuration: 1)
        tap(app.buttons["message.selectText"])
        // Query .textViews, not an arbitrary matching element: this explicitly
        // verifies that partial-copy uses the native selectable UITextView path.
        let text = app.textViews["message.selection.text"]
        XCTAssertTrue(text.waitForExistence(timeout: 5))
        XCTAssertEqual(text.value as? String, "selection interaction")
        let copy = app.buttons["message.selection.copy"]
        XCTAssertTrue(copy.waitForExistence(timeout: 5))
        XCTAssertFalse(copy.isEnabled, "Opening selection must not silently select/copy the whole message")
        // Long-press within the first word. Do not use Select All as a substitute
        // for native partial selection or inspect the system-wide pasteboard.
        text.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0))
            .withOffset(CGVector(dx: 44, dy: 28)).press(forDuration: 1.1)
        waitUntil("A native word selection should enable Copy Selected") { copy.exists && copy.isEnabled }
        capture(app, "interaction-native-partial-selection")
        tap(copy)
        tap(app.buttons["message.selection.done"])
        waitUntil("Done should dismiss the native selection page") { !text.exists }
        XCTAssertTrue(composer(in: app).waitForExistence(timeout: 5))
        XCTAssertTrue(userBubble("selection interaction", in: app).exists)
        tap(app.buttons["root.sidebar.open"])
        XCTAssertTrue(app.buttons["sidebar.search"].waitForExistence(timeout: 5))
        tap(app.buttons["root.sidebar.close"])
        XCTAssertTrue(composer(in: app).waitForExistence(timeout: 5))
    }

    func testLongTranscriptScrollMetrics() {
        let app = launchFixture(longHistory: true)
        let canvas = transcript(in: app)
        let options = XCTMeasureOptions()
        options.iterationCount = 3
        // Native XCTest scrolling metrics (when supported by this runtime),
        // not an assumed 60/120 FPS derived from CI wall-clock test duration.
        measure(metrics: [XCTOSSignpostMetric.scrollingAndDecelerationMetric], options: options) {
            canvas.swipeDown(velocity: .fast)
            canvas.swipeUp(velocity: .fast)
        }
        XCTAssertTrue(composer(in: app).exists)
        capture(app, "interaction-scroll-metrics")
    }

    // MARK: - Event-based helpers

    private func launchFixture(longHistory: Bool = false) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += ["--isolated-ui-test",
                                longHistory ? "--long-history-ui-test" : "--interaction-ui-test",
                                "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN",
                                "-standalone.appLanguage", "zh-Hans", "-standalone.appearance", "dark",
                                "-standalone.fontScale", "1", "-standalone.reader.muted", "YES"]
        app.launch()
        XCTAssertTrue(composer(in: app).waitForExistence(timeout: 15))
        // The final completed row is a readiness condition for archive loading;
        // an early composer/header alone does not prove the seeded history loaded.
        XCTAssertTrue(reply(containing: longHistory ? "历史回复 160" : "历史回复 120", in: app)
            .waitForExistence(timeout: 10))
        return app
    }

    private func composer(in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: "composer.message").firstMatch
    }

    private func transcript(in app: XCUIApplication) -> XCUIElement {
        app.scrollViews["transcript.scroll"]
    }

    private func latestButton(in app: XCUIApplication) -> XCUIElement {
        app.buttons["transcript.latest"]
    }

    private func userBubble(_ content: String, in app: XCUIApplication) -> XCUIElement {
        app.staticTexts.matching(NSPredicate(format: "identifier == %@ AND label == %@",
                                            "message.user.bubble", content)).firstMatch
    }

    private func visibleHistoryUser(in app: XCUIApplication, canvas: XCUIElement) -> XCUIElement {
        let visible = canvas.frame.insetBy(dx: 0, dy: 12)
        let bubbles = app.staticTexts.matching(NSPredicate(
            format: "identifier == %@ AND label BEGINSWITH %@", "message.user.bubble", "历史用户 "))
        if let anchor = bubbles.allElementsBoundByIndex.reversed().first(where: {
            let overlap = $0.frame.intersection(visible)
            return !overlap.isNull && overlap.height >= min(30, $0.frame.height)
        }) { return anchor }
        XCTFail("The upward history gesture should expose at least one old user bubble")
        return bubbles.firstMatch
    }

    private func reply(containing content: String, in app: XCUIApplication) -> XCUIElement {
        let predicate = NSPredicate(format: "label CONTAINS %@", content)
        let identified = app.descendants(matching: .any).matching(identifier: "message.assistant.content")
        let direct = identified.matching(predicate).firstMatch
        if direct.exists { return direct }
        let child = identified.descendants(matching: .staticText).matching(predicate).firstMatch
        if child.exists { return child }
        // SwiftUI may flatten a non-element wrapper; text still proves the
        // actual content is present, not merely a nonempty ancestor rectangle.
        return app.staticTexts.matching(predicate).firstMatch
    }

    private func send(_ content: String, in app: XCUIApplication) {
        let field = composer(in: app)
        tap(field)
        field.typeText(content)
        tap(app.buttons["composer.send"])
    }

    private func waitForCompletion(_ prompt: String, in app: XCUIApplication) {
        XCTAssertTrue(reply(containing: "交互回复完成：\(prompt)", in: app).waitForExistence(timeout: 20))
        waitUntil("The local response must finish, not just publish its last text chunk") {
            !app.buttons["composer.stop"].exists
        }
        XCTAssertTrue(app.buttons["重新生成"].firstMatch.waitForExistence(timeout: 5))
    }

    private func tap(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(element.waitForExistence(timeout: 5), file: file, line: line)
        // Only controls we intend to touch must be hittable. Offscreen history
        // rows are never failed merely because their accessibility nodes exist.
        waitUntil("Control should become tappable: \(element.identifier)", file: file, line: line) {
            element.exists && element.isEnabled && element.isHittable
        }
        element.tap()
    }

    private func waitUntil(_ message: String, timeout: TimeInterval = 5,
                           file: StaticString = #filePath, line: UInt = #line,
                           _ condition: @escaping () -> Bool) {
        let event = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in condition() }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [event], timeout: timeout), .completed, message, file: file, line: line)
    }

    private func assertVisible(_ element: XCUIElement, in canvas: XCUIElement,
                               file: StaticString = #filePath, line: UInt = #line) {
        waitUntil("Message should have a nonempty onscreen frame", file: file, line: line) {
            guard element.exists, canvas.exists else { return false }
            let intersection = element.frame.intersection(canvas.frame)
            return !intersection.isNull && intersection.width > 8 && intersection.height > 8
        }
    }

    private func revealTowardEarlier(_ element: XCUIElement, in app: XCUIApplication,
                                     file: StaticString = #filePath, line: UInt = #line) {
        let canvas = transcript(in: app)
        for _ in 0..<4 {
            if element.exists {
                let intersection = element.frame.intersection(canvas.frame.insetBy(dx: 0, dy: 12))
                if !intersection.isNull && intersection.height >= min(30, element.frame.height) { return }
            }
            canvas.swipeDown(velocity: .slow)
        }
        assertVisible(element, in: canvas, file: file, line: line)
    }

    private func capture(_ app: XCUIApplication, _ name: String) {
        let image = XCTAttachment(screenshot: app.screenshot())
        image.name = name
        image.lifetime = .keepAlways
        add(image)
    }
}
