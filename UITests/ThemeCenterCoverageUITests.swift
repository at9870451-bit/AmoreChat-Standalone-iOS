import XCTest

/// Runs the shipping editor. Only resource seeding uses the explicitly gated DEBUG
/// fixture; system Photos/Files pickers are deliberately outside this automation.
final class ThemeCenterCoverageUITests: XCTestCase {
    private var app: XCUIApplication!
    override func setUp() { super.setUp(); continueAfterFailure = false }

    private func launch(video: Bool = false) {
        app = XCUIApplication()
        app.launchArguments = ["--isolated-ui-test", "--theme-coverage-ui-test", "-AppleLanguages", "(zh-Hans)",
                               "-AppleLocale", "zh_CN", "-standalone.appearance", "light"]
        if video { app.launchArguments.append("--theme-coverage-video") }
        app.launch()
        XCTAssertTrue(app.buttons["root.sidebar.open"].waitForExistence(timeout: 20))
    }
    private func openEditor(fromRoot: Bool = true) {
        if fromRoot {
            app.buttons["root.sidebar.open"].tap()
            XCTAssertTrue(app.buttons["sidebar.settings"].waitForExistence(timeout: 8))
            app.buttons["sidebar.settings"].tap()
        }
        if !app.buttons["theme.custom.new"].exists {
            let entry = app.buttons["settings.row.themes"]
            reveal(entry); entry.tap()
        }
        let customNew = app.buttons["theme.custom.new"]
        XCTAssertTrue(customNew.waitForExistence(timeout: 8))
        for _ in 0..<8 { if customNew.isHittable { break }; app.swipeUp() }
        customNew.tap()
        XCTAssertTrue(app.buttons["operit.theme.tab.basic"].waitForExistence(timeout: 8))
    }
    private func element(_ identifier: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }
    private var contentScroll: XCUIElement {
        let editor = app.scrollViews["operit.theme.content"]
        if editor.exists { return editor }
        return app.scrollViews.allElementsBoundByIndex.first(where: {
            $0.isHittable && $0.identifier != "transcript.scroll" && $0.frame.height > 150
        }) ?? app.scrollViews.firstMatch
    }
    private func move(_ scroll: XCUIElement, up: Bool) {
        // Start inside the padded edge, away from native preview text/video views.
        let start = scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.06, dy: up ? 0.82 : 0.2))
        let end = scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.06, dy: up ? 0.2 : 0.82))
        start.press(forDuration: 0.05, thenDragTo: end)
    }
    private func textValue(_ field: XCUIElement) -> String {
        let value = field.value as? String ?? ""
        return value == field.placeholderValue ? "" : value
    }
    private func reveal(_ item: XCUIElement) {
        for attempt in 0..<24 {
            let scroll = contentScroll
            let frame = scroll.frame
            if item.exists && item.isHittable && item.frame.midY > frame.minY + 12 && item.frame.midY < frame.maxY - 12 { return }
            if item.exists && item.frame.midY < frame.minY + 12 { move(scroll, up: false) }
            else if item.exists && item.frame.midY > frame.maxY - 12 { move(scroll, up: true) }
            else if attempt < 12 { move(scroll, up: true) } else { move(scroll, up: false) }
        }
        let tree = XCTAttachment(string: app.debugDescription); tree.name = "unreachable-control"; tree.lifetime = .keepAlways; add(tree)
        XCTFail("Missing or unreachable: \(item)")
    }
    private func tab(_ key: String) {
        let button = app.buttons["operit.theme.tab." + key]
        for _ in 0..<4 {
            if button.exists && button.isHittable { break }
            let strips = app.scrollViews.allElementsBoundByIndex.filter { $0.frame.height < 100 && $0.frame.width > 200 }
            guard let strip = strips.first else { break }
            if key == "basic" { strip.swipeRight() } else { strip.swipeLeft() }
        }
        XCTAssertTrue(button.exists && button.isHittable, key); button.tap()
    }
    private func toggle(_ key: String, _ enabled: Bool) {
        let id = key == "use_system_theme" ? "operit.theme.system" : "operit." + key
        let item = app.switches[id]; reveal(item)
        if (item.value as? String == "1") != enabled {
            item.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        }
        let settled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", enabled ? "1" : "0"), object: item)
        XCTAssertEqual(XCTWaiter.wait(for: [settled], timeout: 4), .completed, key)
        XCTAssertEqual(item.value as? String, enabled ? "1" : "0", key)
    }
    private func exerciseToggles(_ keys: [String]) {
        for key in keys { toggle(key, false); toggle(key, true) }
    }
    private func choice(_ key: String, _ value: String) {
        let picker = element("operit." + key); reveal(picker); picker.tap()
        let option = element("operit.option." + key + "." + value)
        XCTAssertTrue(option.waitForExistence(timeout: 4), key + "=" + value); option.tap()
    }
    private func slider(_ key: String, position: CGFloat = 0.72) {
        let item = app.sliders["operit.slider." + key]; reveal(item)
        let before = String(describing: item.value)
        item.adjust(toNormalizedSliderPosition: position)
        // Nine-patch imports can already equal the first requested step. Exercise
        // the opposite side as well rather than mistaking an unchanged step for a bug.
        if String(describing: item.value) == before {
            item.adjust(toNormalizedSliderPosition: position < 0.5 ? 0.9 : 0.1)
        }
        XCTAssertNotEqual(String(describing: item.value), before, key)
    }
    private func replace(_ field: XCUIElement, _ text: String) {
        reveal(field); field.tap()
        let previous = textValue(field)
        if !previous.isEmpty { field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: previous.count)) }
        field.typeText(text)
    }
    private func color(_ key: String, hex: String = "#336699") {
        let field = app.textFields["operit.hex." + key]
        replace(field, hex)
        app.buttons["operit.hex.apply." + key].tap()
        let expected = hex.count == 7 ? hex + "FF" : hex
        XCTAssertEqual(field.value as? String, expected, key)
        let keyboard = app.keyboards.firstMatch
        let dismissed = XCTNSPredicateExpectation(predicate: NSPredicate { [self] _, _ in
            guard keyboard.exists, keyboard.frame.intersects(app.frame) else { return true }
            return !keyboard.keys.allElementsBoundByIndex.contains(where: { $0.isHittable })
        }, object: keyboard)
        XCTAssertEqual(XCTWaiter.wait(for: [dismissed], timeout: 8), .completed,
                       "No interactive keyboard key may remain after color confirmation")
    }
    private func screenshot(_ name: String) {
        let item = XCTAttachment(screenshot: app.screenshot()); item.name = name; item.lifetime = .keepAlways; add(item)
    }
    private func save() {
        let button = app.buttons["operit.theme.apply"]
        let previous = button.value as? String ?? ""
        button.tap()
        let completed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value BEGINSWITH %@ AND value != %@", "完成", previous), object: button)
        XCTAssertEqual(XCTWaiter.wait(for: [completed], timeout: 8), .completed)
        XCTAssertTrue(app.staticTexts["主题已保存并应用"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.staticTexts["主题本机文件不可用或路径不安全。"].exists)
    }
    private func closeToRoot() {
        app.buttons["operit.theme.close"].tap()
        XCTAssertTrue(app.buttons["theme.center.close"].waitForExistence(timeout: 5)); app.buttons["theme.center.close"].tap()
        XCTAssertTrue(app.buttons["settings.close"].waitForExistence(timeout: 5)); app.buttons["settings.close"].tap()
    }
    private func font(_ prefix: String) {
        toggle(prefix + "use_custom_font", false); toggle(prefix + "use_custom_font", true)
        choice(prefix + "font_type", "system")
        for name in ["default", "serif", "sans-serif", "monospace", "cursive"] { choice(prefix + "system_font_name", name) }
        choice(prefix + "font_type", "file")
        let filename = app.staticTexts["operit.resource.name." + prefix + "custom_font_path"]
        reveal(filename); XCTAssertTrue(filename.label.hasSuffix(".ttf"))
    }

    func testBasicModesColorsAndAllGlobalFontChoices() {
        launch(); openEditor()
        exerciseToggles(["use_system_theme"]); toggle("use_system_theme", false)
        choice("theme_mode", "dark"); screenshot("basic-dark-preview"); choice("theme_mode", "light")
        exerciseToggles(["use_custom_colors"])
        color("custom_primary_color"); color("custom_secondary_color", hex: "#CC663380")
        for value in ["auto", "light", "dark"] { choice("on_color_mode", value) }
        app.buttons["operit.hex.auto.custom_primary_color"].tap()
        XCTAssertEqual(textValue(app.textFields["operit.hex.custom_primary_color"]), "")
        color("custom_primary_color", hex: "#112233")
        font(""); slider("font_scale")
        save(); screenshot("basic-saved-font-file")
        app.buttons["operit.theme.close"].tap(); openEditor(fromRoot: false)
        XCTAssertEqual(app.switches["operit.theme.system"].value as? String, "0")
    }

    func testImageBackgroundSavedResourceRecropBlurOpacityAndRemove() {
        launch(); openEditor(); tab("background")
        exerciseToggles(["use_background_image"])
        choice("background_media_type", "image")
        let resource = app.staticTexts["operit.resource.name.background_image_uri"]
        reveal(resource); let oldName = resource.label
        let recrop = app.buttons["operit.resource.crop.background_image_uri"]
        reveal(recrop); recrop.tap()
        XCTAssertTrue(app.navigationBars["裁剪背景"].waitForExistence(timeout: 5))
        for name in ["左边界", "右边界", "上边界", "下边界"] { XCTAssertTrue(app.sliders["operit.crop." + name].exists) }
        app.sliders["operit.crop.左边界"].adjust(toNormalizedSliderPosition: 0.2)
        app.sliders["operit.crop.上边界"].adjust(toNormalizedSliderPosition: 0.2)
        screenshot("background-real-crop")
        app.buttons["使用裁剪结果"].tap()
        XCTAssertTrue(app.buttons["operit.resource.crop.background_image_uri"].waitForExistence(timeout: 5))
        XCTAssertNotEqual(resource.label, oldName)
        exerciseToggles(["use_background_blur"])
        slider("background_blur_radius"); slider("background_image_opacity")
        save(); screenshot("background-image-saved")
        let remove = app.buttons["operit.resource.remove.background_image_uri"]
        reveal(remove); remove.tap()
        XCTAssertFalse(resource.exists)
        save()
    }

    func testVideoFixtureTypeMuteLoopOpacityOwnedResourceAndRemove() {
        launch(video: true); openEditor(); tab("background")
        let resource = app.staticTexts["operit.resource.name.background_image_uri"]
        reveal(resource); XCTAssertTrue(resource.label.hasSuffix(".mp4"))
        exerciseToggles(["video_background_muted", "video_background_loop"])
        slider("background_image_opacity")
        choice("background_media_type", "image")
        XCTAssertTrue(app.buttons["operit.resource.crop.background_image_uri"].exists)
        choice("background_media_type", "video")
        save(); screenshot("background-video-decoder-tested-separately")
        let remove = app.buttons["operit.resource.remove.background_image_uri"]
        reveal(remove); remove.tap(); XCTAssertFalse(resource.exists); save()
    }

    func testChatDisplayFlagsReallyHideAndRestoreReasoningBody() {
        launch(); openEditor(); tab("chat")
        let keys = ["show_thinking_process", "show_model_provider", "show_model_name", "show_role_name", "show_user_name",
                    "show_message_token_stats", "show_message_timing_stats", "show_message_timestamp", "show_status_tags",
                    "show_input_processing_status", "show_chat_floating_dots_animation"]
        exerciseToggles(keys)
        let title = app.textFields["operit.custom_chat_title"]
        replace(title, "主题标题持久化"); app.navigationBars["自定义主题"].tap()
        save(); closeToRoot()
        let reasoning = app.buttons["message.reasoning"]
        XCTAssertTrue(reasoning.waitForExistence(timeout: 8)); reasoning.tap()
        XCTAssertTrue(element("message.reasoning.content").waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "THEME_COVERAGE_REASONING")).firstMatch.exists)
        screenshot("thinking-process-visible-real-message")
        openEditor(); tab("chat")
        for key in keys { toggle(key, false) }
        save(); closeToRoot()
        XCTAssertFalse(app.buttons["message.reasoning"].exists)
        XCTAssertFalse(element("message.reasoning.content").exists)
        XCTAssertFalse(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "THEME_COVERAGE_REASONING")).firstMatch.exists)
        screenshot("thinking-process-hidden-real-message")
        openEditor(); tab("chat"); toggle("show_thinking_process", true); save(); closeToRoot()
        XCTAssertTrue(reasoning.waitForExistence(timeout: 5)); reasoning.tap()
        XCTAssertTrue(element("message.reasoning.content").waitForExistence(timeout: 5))
    }

    func testBothBubbleSourcesGlassModesAllNineSliceSlidersFontsAndAvatarShape() {
        launch(); openEditor(); tab("chat")
        choice("chat_style", "cursor")
        exerciseToggles(["cursor_user_bubble_follow_theme"]); toggle("cursor_user_bubble_follow_theme", false)
        color("cursor_user_bubble_color")
        exerciseToggles(["cursor_user_bubble_liquid_glass", "cursor_user_bubble_water_glass"])
        XCTAssertEqual(app.switches["operit.cursor_user_bubble_liquid_glass"].value as? String, "0")
        choice("chat_style", "bubble")
        exerciseToggles(["bubble_show_avatar", "bubble_wide_layout_enabled"])
        for mode in ["tiled_nine_slice", "nine_patch"] { choice("bubble_image_render_mode", mode) }
        for side in ["user", "ai"] {
            exerciseToggles(["bubble_\(side)_bubble_liquid_glass", "bubble_\(side)_bubble_water_glass",
                             side == "user" ? "bubble_rounded_corners_enabled" : "bubble_ai_rounded_corners_enabled"])
            color("bubble_\(side)_bubble_color"); color("bubble_\(side)_text_color", hex: "#113355")
            exerciseToggles(["bubble_\(side)_use_image"])
            XCTAssertEqual(app.switches["operit.bubble_\(side)_bubble_water_glass"].value as? String, "0")
            let source = app.staticTexts["operit.resource.name.bubble_\(side)_image_uri"]
            reveal(source); XCTAssertTrue(source.label.hasSuffix(".png"))
            XCTAssertTrue(element("operit.image.guide." + side).exists)
            for suffix in ["crop_left", "crop_top", "crop_right", "crop_bottom", "repeat_start", "repeat_end", "repeat_y_start", "repeat_y_end", "scale"] {
                slider("bubble_\(side)_image_" + suffix, position: suffix.hasSuffix("start") ? 0.2 : 0.75)
            }
            for edge in ["left", "right"] { slider(side == "user" ? "bubble_content_padding_" + edge : "bubble_ai_content_padding_" + edge) }
            font("bubble_\(side)_")
        }
        choice("avatar_shape", "circle"); choice("avatar_shape", "square"); slider("avatar_corner_radius")
        save(); screenshot("both-bubble-image-font-settings-saved")
        for key in ["custom_user_avatar_uri", "custom_ai_avatar_uri", "bubble_user_image_uri", "bubble_ai_image_uri", "bubble_user_custom_font_path", "bubble_ai_custom_font_path"] {
            let remove = app.buttons["operit.resource.remove." + key]; reveal(remove); remove.tap()
            XCTAssertFalse(app.staticTexts["operit.resource.name." + key].exists)
        }
        save()
    }

    func testEveryInputLayoutFloatingTransparencyAndExclusiveGlass() {
        launch(); openEditor(); tab("input")
        for style in ["original", "classic", "agent"] {
            choice("input_style", style)
            exerciseToggles(["chat_input_floating", "chat_input_transparent"])
            toggle("chat_input_liquid_glass", true); toggle("chat_input_water_glass", true)
            XCTAssertEqual(app.switches["operit.chat_input_liquid_glass"].value as? String, "0")
            toggle("chat_input_water_glass", false); toggle("chat_input_liquid_glass", true)
            XCTAssertEqual(app.switches["operit.chat_input_water_glass"].value as? String, "0")
            toggle("chat_input_liquid_glass", false)
            save(); screenshot("input-" + style)
        }
        closeToRoot()
        let input = element("composer.message")
        XCTAssertTrue(input.waitForExistence(timeout: 8)); input.tap(); input.typeText("键盘与多行输入验收\n第二行消息")
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
        // 单行输入栏：无深度思考/智能搜索胶囊，左 +、中输入、右发送同行。
        XCTAssertFalse(app.buttons["composer.mode.thinking"].exists)
        XCTAssertFalse(app.buttons["composer.mode.search"].exists)
        let send = app.buttons["composer.send"], attach = app.buttons["composer.attach.toggle"]
        for control in [send, attach] { XCTAssertTrue(control.exists && control.isHittable) }
        XCTAssertLessThanOrEqual(attach.frame.maxX, input.frame.minX + 2)
        XCTAssertLessThanOrEqual(input.frame.maxX, send.frame.minX + 2)
        XCTAssertEqual(attach.frame.midY, send.frame.midY, accuracy: 3)
        XCTAssertLessThanOrEqual(send.frame.maxY, keyboard.frame.minY + 2)
        screenshot("agent-real-keyboard-all-controls-visible")
    }

    func testInterfaceStatusToolbarHeaderDrawerEverySwitchChoiceAndColor() {
        launch(); openEditor(); tab("interface")
        exerciseToggles(["status_bar_hidden"]); toggle("status_bar_hidden", false)
        exerciseToggles(["status_bar_transparent"]); toggle("status_bar_transparent", false)
        exerciseToggles(["use_custom_status_bar_color"]); color("custom_status_bar_color")
        exerciseToggles(["toolbar_transparent"]); toggle("toolbar_transparent", false)
        exerciseToggles(["use_custom_app_bar_color"]); color("custom_app_bar_color")
        exerciseToggles(["chat_header_transparent", "chat_header_overlay_mode"])
        toggle("chat_header_transparent", false)
        exerciseToggles(["force_app_bar_content_color_enabled"])
        for mode in ["light", "dark"] { choice("app_bar_content_color_mode", mode) }
        color("chat_header_history_icon_color")
        exerciseToggles(["navigation_drawer_water_glass", "navigation_drawer_button_liquid_glass",
                         "use_custom_navigation_drawer_background_color"])
        color("custom_navigation_drawer_background_color")
        exerciseToggles(["use_custom_navigation_drawer_accent_color"]); color("custom_navigation_drawer_accent_color")
        save(); closeToRoot(); screenshot("interface-applied-real-chat")
        app.buttons["root.sidebar.open"].tap(); screenshot("interface-applied-real-drawer")
    }

    func testDraftCancelDiscardSaveContinueResetTargetsAndFixtureAvatarCrop() {
        launch()
        // Explicit DEBUG entry, not the system photo/file picker. Uses the real cropper.
        let avatarCrop = app.buttons["theme.coverage.avatar.crop"]
        XCTAssertTrue(avatarCrop.waitForExistence(timeout: 5)); avatarCrop.tap()
        XCTAssertTrue(app.navigationBars["裁剪头像"].waitForExistence(timeout: 5))
        for name in ["横向位置", "纵向位置", "缩放"] { XCTAssertTrue(app.sliders["operit.crop." + name].exists) }
        app.sliders["operit.crop.横向位置"].adjust(toNormalizedSliderPosition: 0.25)
        app.sliders["operit.crop.纵向位置"].adjust(toNormalizedSliderPosition: 0.4)
        app.sliders["operit.crop.缩放"].adjust(toNormalizedSliderPosition: 0.5)
        app.buttons["使用裁剪结果"].tap()
        XCTAssertTrue(app.staticTexts["owned-square-decoded"].waitForExistence(timeout: 8))
        openEditor(); toggle("use_system_theme", false)
        app.buttons["operit.theme.close"].tap()
        XCTAssertTrue(app.alerts["有未保存的主题更改"].buttons.matching(identifier: "operit.theme.leave.cancel").firstMatch.waitForExistence(timeout: 5))
        app.alerts["有未保存的主题更改"].buttons.matching(identifier: "operit.theme.leave.cancel").firstMatch.tap()
        app.buttons["operit.theme.draft"].tap()
        XCTAssertTrue(app.staticTexts["草稿已保存在本机，尚未应用"].waitForExistence(timeout: 5))
        app.buttons["operit.theme.close"].tap(); app.alerts["有未保存的主题更改"].buttons.matching(identifier: "operit.theme.leave.discard").firstMatch.tap()
        openEditor(fromRoot: false)
        XCTAssertEqual(app.switches["operit.theme.system"].value as? String, "0")
        save(); toggle("use_system_theme", true)
        app.buttons["operit.theme.close"].tap(); app.alerts["有未保存的主题更改"].buttons.matching(identifier: "operit.theme.leave.save").firstMatch.tap()
        XCTAssertTrue(app.buttons["theme.center.close"].waitForExistence(timeout: 8))
        app.buttons["theme.center.close"].tap()
        XCTAssertTrue(app.buttons["settings.close"].waitForExistence(timeout: 8))
        openEditor(fromRoot: false)
        XCTAssertEqual(app.switches["operit.theme.system"].value as? String, "1")
        // Target picker has a unique label even though it is outside the editable ID files.
        let target = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "主题目标")).firstMatch
        XCTAssertTrue(target.exists); target.tap()
        let persona = app.buttons["人设：主题验收人设"]
        XCTAssertTrue(persona.waitForExistence(timeout: 5)); persona.tap()
        toggle("use_system_theme", false); save()
        target.tap(); app.buttons["默认主题（本账户）"].tap()
        XCTAssertEqual(app.switches["operit.theme.system"].value as? String, "1")
        toggle("use_custom_colors", true); color("custom_primary_color")
        app.buttons["operit.theme.reset"].tap()
        XCTAssertTrue(app.staticTexts["重置将在保存后生效"].exists)
        XCTAssertEqual(app.switches["operit.use_custom_colors"].value as? String, "0")
        save(); screenshot("reset-saved-default-target")
    }
}
