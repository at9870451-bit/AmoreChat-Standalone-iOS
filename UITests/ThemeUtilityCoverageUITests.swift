import XCTest

/// Shipping settings -> theme UI. No mocked pickers, permissions, or imported user data.
final class ThemeUtilityCoverageUITests: XCTestCase {
    private var app: XCUIApplication!
    override func setUp() { super.setUp(); continueAfterFailure = false }

    private func launchEditor() {
        app = XCUIApplication()
        app.launchArguments = ["--isolated-ui-test", "--theme-coverage-ui-test", "-AppleLanguages", "(zh-Hans)",
                               "-AppleLocale", "zh_CN", "-standalone.appearance", "light"]
        app.launch()
        XCTAssertTrue(app.buttons["root.sidebar.open"].waitForExistence(timeout: 20))
        app.buttons["root.sidebar.open"].tap()
        XCTAssertTrue(app.buttons["sidebar.settings"].waitForExistence(timeout: 8))
        app.buttons["sidebar.settings"].tap()
        openFromSettings()
    }
    private func openFromSettings() {
        if !app.buttons["theme.custom.new"].exists {
            let entry = app.buttons["settings.row.themes"]
            XCTAssertTrue(entry.waitForExistence(timeout: 8))
            for _ in 0..<5 { if entry.isHittable { break }; app.swipeUp() }
            XCTAssertTrue(entry.isHittable); entry.tap()
        }
        let customNew = app.buttons["theme.custom.new"]
        XCTAssertTrue(customNew.waitForExistence(timeout: 8))
        for _ in 0..<8 { if customNew.isHittable { break }; app.swipeUp() }
        customNew.tap()
        XCTAssertTrue(app.buttons["operit.theme.tab.basic"].waitForExistence(timeout: 8))
    }
    private func waitGone(_ item: XCUIElement) {
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: item)
        XCTAssertEqual(XCTWaiter.wait(for: [gone], timeout: 8), .completed)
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
        let scroll = app.scrollViews["operit.theme.content"]
        XCTAssertTrue(scroll.waitForExistence(timeout: 5))
        for attempt in 0..<22 {
            if item.exists && item.isHittable && item.frame.midY > scroll.frame.minY + 12
                && item.frame.midY < scroll.frame.maxY - 12 { return }
            if item.exists && item.frame.midY < scroll.frame.minY + 12 { move(scroll, up: false) }
            else if item.exists && item.frame.midY > scroll.frame.maxY - 12 { move(scroll, up: true) }
            else if attempt < 11 { move(scroll, up: true) } else { move(scroll, up: false) }
        }
        record("unreachable-" + item.identifier); XCTFail("Unreachable theme control: \(item.identifier)")
    }
    private func toggle(_ key: String, _ on: Bool) {
        let control = app.switches[key == "use_system_theme" ? "operit.theme.system" : "operit." + key]
        reveal(control)
        if (control.value as? String == "1") != on {
            control.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        }
        let value = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", on ? "1" : "0"), object: control)
        XCTAssertEqual(XCTWaiter.wait(for: [value], timeout: 4), .completed)
    }
    private func replace(_ field: XCUIElement, with text: String) {
        XCTAssertTrue(field.waitForExistence(timeout: 5)); field.tap()
        let previous = textValue(field)
        if field.elementType == .textView && !previous.isEmpty {
            // Native edit menu avoids unsupported desktop command-key events on iOS.
            field.press(forDuration: 1.1)
            let selectAll = app.descendants(matching: .any).matching(NSPredicate(format: "label IN %@", ["全选", "Select All"])).firstMatch
            if selectAll.waitForExistence(timeout: 2) && selectAll.isHittable {
                selectAll.tap(); field.typeText(XCUIKeyboardKey.delete.rawValue)
            } else {
                field.tap()
                // Move the native text view to its end before deleting backwards.
                for _ in 0..<16 {
                    if !(field.value as? String ?? "").isEmpty { field.swipeUp() }
                }
                field.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.95)).tap()
                field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: previous.count))
            }
        } else if !previous.isEmpty {
            field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: previous.count))
        }
        field.typeText(text)
        XCTAssertEqual(field.value as? String, text, "Text replacement must finish before invoking validation")
    }
    private func record(_ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = name; shot.lifetime = .keepAlways; add(shot)
        let tree = XCTAttachment(string: app.debugDescription); tree.name = name + "-accessibility"; tree.lifetime = .keepAlways; add(tree)
    }
    private func menu(_ action: String) {
        app.buttons["operit.theme.menu"].tap()
        let button = app.buttons["operit.theme.menu." + action]
        XCTAssertTrue(button.waitForExistence(timeout: 5)); button.tap()
    }
    private func openJSON() -> XCUIElement {
        menu("json")
        let text = app.textViews["operit.theme.json.text"]
        XCTAssertTrue(text.waitForExistence(timeout: 5))
        let loaded = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value CONTAINS %@", "{"), object: text)
        XCTAssertEqual(XCTWaiter.wait(for: [loaded], timeout: 5), .completed)
        return text
    }
    private func object(in field: XCUIElement) throws -> [String: Any] {
        let raw = try XCTUnwrap(field.value as? String)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any])
    }
    private func jsonString(_ object: [String: Any]) throws -> String {
        String(decoding: try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]), as: UTF8.self)
    }
    private func cancelJSON() {
        let bar = app.navigationBars["JSON 高级编辑"]
        let cancel = bar.buttons.matching(identifier: "operit.theme.json.cancel").firstMatch
        XCTAssertTrue(cancel.waitForExistence(timeout: 5)); cancel.tap()
        let restored = XCTNSPredicateExpectation(predicate: NSPredicate(format: "hittable == true"),
                                                 object: app.buttons["operit.theme.menu"])
        XCTAssertEqual(XCTWaiter.wait(for: [restored], timeout: 10), .completed)
        XCTAssertFalse(app.textViews["operit.theme.json.text"].isHittable,
                       "A dismissed JSON editor must not intercept the theme controls")
    }
    private func readDocument() throws -> [String: Any] {
        let field = openJSON(); let document = try object(in: field); cancelJSON(); return document
    }
    private func primary(in document: [String: Any]) -> NSNumber? {
        let operit = document["operit"] as? [String: Any]
        return (operit?["ints"] as? [String: Any])?["custom_primary_color"] as? NSNumber
    }
    private func save() {
        let button = app.buttons["operit.theme.apply"], previous = app.buttons["operit.theme.apply"].value as? String ?? ""
        button.tap()
        let completed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value BEGINSWITH %@ AND value != %@", "完成", previous), object: button)
        XCTAssertEqual(XCTWaiter.wait(for: [completed], timeout: 10), .completed)
        XCTAssertTrue(app.staticTexts["主题已保存并应用"].exists)
    }
    private func color(_ raw: String) {
        let field = app.textFields["operit.hex.custom_primary_color"]
        reveal(field); replace(field, with: raw)
        app.buttons["operit.hex.apply.custom_primary_color"].tap()
        let keyboard = app.keyboards.firstMatch
        let inactive = XCTNSPredicateExpectation(predicate: NSPredicate { [self] _, _ in
            guard keyboard.exists, keyboard.frame.intersects(app.frame) else { return true }
            return !keyboard.keys.allElementsBoundByIndex.contains(where: { $0.isHittable })
        }, object: keyboard)
        XCTAssertEqual(XCTWaiter.wait(for: [inactive], timeout: 8), .completed,
                       "No interactive keyboard key may remain after color confirmation")
    }
    private func background() -> XCUIElement {
        app.buttons["operit.theme.tab.background"].tap()
        let resource = app.staticTexts["operit.resource.name.background_image_uri"]
        reveal(resource); XCTAssertTrue(resource.exists); return resource
    }
    private func cancelCrop() {
        let bar = app.navigationBars["裁剪背景"]
        XCTAssertTrue(bar.waitForExistence(timeout: 5))
        let cancel = bar.buttons.matching(NSPredicate(format: "label IN %@", ["取消", "Cancel"])).firstMatch
        XCTAssertTrue(cancel.exists); cancel.tap(); waitGone(bar)
    }

    func testPrimaryInvalidShortHEXNativeSlidersAndRecentColors() throws {
        launchEditor(); toggle("use_system_theme", false); toggle("use_custom_colors", true)
        color("#123456")
        XCTAssertEqual(app.textFields["operit.hex.custom_primary_color"].value as? String, "#123456FF")
        save()
        let applied = try readDocument()
        XCTAssertNotNil(primary(in: applied))
        color("#BAD-NOT-HEX")
        XCTAssertEqual(primary(in: try readDocument()), primary(in: applied), "Invalid HEX must leave the effective draft color unchanged")
        save()
        app.buttons["operit.theme.close"].tap(); openFromSettings()
        toggle("use_system_theme", false); toggle("use_custom_colors", true)
        let hex = app.textFields["operit.hex.custom_primary_color"]
        reveal(hex); XCTAssertEqual(hex.value as? String, "#123456FF", "Invalid input must not replace the applied color")
        color("#3A7")
        XCTAssertEqual(hex.value as? String, "#33AA77FF")
        XCTAssertEqual(primary(in: try readDocument())?.int64Value, Int64(Int32(bitPattern: 0xFF33AA77)))
        let automatic = app.buttons["operit.hex.auto.custom_primary_color"]
        reveal(automatic); automatic.tap(); XCTAssertEqual(textValue(hex), "")
        XCTAssertNil(primary(in: try readDocument()))
        color("#3A7")
        let picker = app.descendants(matching: .any).matching(identifier: "operit.color.custom_primary_color").firstMatch
        reveal(picker)
        picker.tap()
        let panelDone = app.buttons["operit.color.done"].firstMatch
        XCTAssertTrue(panelDone.waitForExistence(timeout: 8), "The color button must present the actual native editor")
        // The system picker offers Grid/Spectrum/Sliders, unlike the shipping editor.
        let slidersTab = app.buttons.matching(NSPredicate(format: "label IN %@", ["滑块", "滑杆", "Sliders"])).firstMatch
        let segmentedTab = app.segmentedControls.buttons.matching(NSPredicate(format: "label IN %@", ["滑块", "滑杆", "Sliders"])).firstMatch
        let tab = segmentedTab.exists ? segmentedTab : slidersTab
        record("native-color-open")
        var changedSystemSlider = false
        var changedHueSlider = false
        if tab.waitForExistence(timeout: 5) {
            tab.tap()
            record("native-color-sliders-actual-structure")
            // Find a named native RGB channel; never touch an editor slider behind the panel.
            let red = app.sliders.matching(NSPredicate(format: "label CONTAINS[c] %@ OR label CONTAINS[c] %@", "红", "Red")).firstMatch
            if red.waitForExistence(timeout: 3) && red.isHittable {
                let before = String(describing: red.value)
                red.adjust(toNormalizedSliderPosition: 0.74)
                XCTAssertNotEqual(String(describing: red.value), before)
                changedSystemSlider = true
            }
            // Some UIKit runtimes also expose an HSB/HSV model menu. Use it only
            // when its native named control and hue slider are actually present.
            let model = app.buttons.matching(NSPredicate(format: "label IN %@", ["RGB", "RGB 滑块", "RGB Sliders"])).firstMatch
            if model.exists && model.isHittable {
                model.tap()
                let hsv = app.buttons.matching(NSPredicate(format: "label IN %@", ["HSB", "HSV", "HSB 滑块", "HSV 滑块", "HSB Sliders", "HSV Sliders"])).firstMatch
                if hsv.waitForExistence(timeout: 2) && hsv.isHittable {
                    hsv.tap()
                    let hue = app.sliders.matching(NSPredicate(format: "label CONTAINS[c] %@ OR label CONTAINS[c] %@", "色相", "Hue")).firstMatch
                    if hue.waitForExistence(timeout: 3) && hue.isHittable {
                        let before = String(describing: hue.value)
                        hue.adjust(toNormalizedSliderPosition: 0.42)
                        XCTAssertNotEqual(String(describing: hue.value), before)
                        changedHueSlider = true
                    }
                } else {
                    model.tap() // Dismiss an unsupported model menu before closing the panel.
                }
            }
        }
        record(changedSystemSlider && changedHueSlider ? "native-color-rgb-and-hsv-adjusted" : "native-color-notfull-rgb-hsv-structure")
        panelDone.tap()
        waitGone(panelDone)
        XCTAssertTrue(app.buttons["operit.theme.menu"].isHittable)
        guard changedSystemSlider else {
            throw XCTSkip("notfull: native ColorPicker opened/closed with structure attached; no stable RGB/HSV channel. Recent-color selection remains unverified on this runtime.")
        }
        let chosen = try XCTUnwrap(hex.value as? String)
        XCTAssertNotEqual(chosen, "#33AA77FF")
        let recent = app.buttons["operit.color.recent.custom_primary_color." + chosen]
        reveal(recent); XCTAssertTrue(recent.exists)
        automatic.tap(); XCTAssertEqual(textValue(hex), "")
        reveal(recent); recent.tap(); XCTAssertEqual(hex.value as? String, chosen)
        XCTAssertNotNil(primary(in: try readDocument()))
    }

    func testJSONValidationLosslessUnknownObjectCancelDiscardAndLicense() throws {
        launchEditor()
        let field = openJSON(), original = try object(in: field)
        replace(field, with: "{invalid-theme-json")
        app.buttons["operit.theme.json.update"].tap()
        let error = app.staticTexts["operit.theme.json.error"]
        XCTAssertTrue(error.waitForExistence(timeout: 5))
        XCTAssertTrue(error.label.contains("有效的主题 JSON")); XCTAssertTrue(field.exists)
        record("json-invalid-error")
        // Seed an unknown object through the real JSON editor before testing title-only changes.
        let unknown: [String: Any] = ["nested": ["enabled": true, "values": [1, 2, 3]], "marker": "synthetic-utility"]
        var seeded = original; seeded["utility_unknown_object"] = unknown
        replace(field, with: try jsonString(seeded))
        app.buttons["operit.theme.json.update"].tap(); waitGone(field)
        let seededDocument = try readDocument()
        XCTAssertEqual(try jsonString(seededDocument), try jsonString(seeded))
        let titleField = openJSON()
        var edited = try object(in: titleField)
        edited["themeName"] = "Synthetic Utility Draft Title"
        replace(titleField, with: try jsonString(edited))
        app.buttons["operit.theme.json.update"].tap(); waitGone(titleField)
        let updated = try readDocument()
        XCTAssertEqual(updated["themeName"] as? String, "Synthetic Utility Draft Title")
        XCTAssertEqual(try jsonString(try XCTUnwrap(updated["utility_unknown_object"] as? [String: Any])), try jsonString(unknown))
        var withoutTitle = updated; withoutTitle.removeValue(forKey: "themeName")
        var baselineWithoutTitle = seededDocument; baselineWithoutTitle.removeValue(forKey: "themeName")
        XCTAssertEqual(try jsonString(withoutTitle), try jsonString(baselineWithoutTitle), "Title editing must preserve all other fields")
        let abandoned = openJSON()
        var cancelled = updated; cancelled["themeName"] = "Cancelled JSON must not leak"
        replace(abandoned, with: try jsonString(cancelled)); cancelJSON()
        XCTAssertEqual(try jsonString(try readDocument()), try jsonString(updated))
        menu("license")
        let licenseBar = app.navigationBars["开源许可与来源"]
        XCTAssertTrue(licenseBar.waitForExistence(timeout: 5))
        let licenseText = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@", "Operit", "LGPL")).firstMatch
        XCTAssertTrue(licenseText.waitForExistence(timeout: 8))
        record("license-operit-lgpl-synthetic-draft")
        let done = licenseBar.buttons.matching(NSPredicate(format: "label IN %@", ["完成", "Done"])).firstMatch
        XCTAssertTrue(done.exists); done.tap(); waitGone(licenseBar)
        XCTAssertEqual(try jsonString(try readDocument()), try jsonString(updated), "Returning from license must preserve the whole draft")
        app.buttons["operit.theme.close"].tap()
        let alert = app.alerts["有未保存的主题更改"]
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        alert.buttons.matching(identifier: "operit.theme.leave.cancel").firstMatch.tap()
        XCTAssertEqual(try jsonString(try readDocument()), try jsonString(updated))
        app.buttons["operit.theme.close"].tap()
        alert.buttons.matching(identifier: "operit.theme.leave.discard").firstMatch.tap()
        XCTAssertTrue(app.buttons["theme.center.close"].waitForExistence(timeout: 8))
        app.buttons["theme.center.close"].tap()
        XCTAssertTrue(app.buttons["settings.close"].waitForExistence(timeout: 8))
        openFromSettings()
        XCTAssertEqual(try jsonString(try readDocument()), try jsonString(original), "Discard must restore the applied document including removal of the new unknown object")
    }

    func testSystemPhotoAndDocumentPickerCancelAndRecropCancelPreserveResource() throws {
        launchEditor(); let resource = background(), before = resource.label
        let documentBefore = try readDocument()
        let photos = app.buttons["operit.resource.photos.background_image_uri"]
        reveal(photos); photos.tap()
        let cancel = app.buttons.matching(NSPredicate(format: "label IN %@", ["取消", "Cancel"])).firstMatch
        XCTAssertTrue(cancel.waitForExistence(timeout: 10), "Real PhotosPicker must present its native cancel control")
        XCTAssertFalse(app.navigationBars["裁剪背景"].exists)
        if ProcessInfo.processInfo.environment["THEME_UTILITY_SYNTHETIC_PHOTO"] == "1" {
            record("system-photo-picker-cancel-synthetic-library-only")
        }
        cancel.tap(); waitGone(cancel)
        XCTAssertEqual(resource.label, before)
        XCTAssertEqual(try jsonString(try readDocument()), try jsonString(documentBefore))
        let files = app.buttons["operit.resource.files.background_image_uri"]
        reveal(files); files.tap()
        XCTAssertTrue(cancel.waitForExistence(timeout: 10), "Real UIDocumentPicker must present its native cancel control")
        record("system-document-picker-cancel-empty-simulator")
        cancel.tap(); waitGone(cancel)
        XCTAssertEqual(resource.label, before)
        XCTAssertEqual(try jsonString(try readDocument()), try jsonString(documentBefore))
        let recrop = app.buttons["operit.resource.crop.background_image_uri"]
        reveal(recrop); recrop.tap()
        XCTAssertTrue(app.navigationBars["裁剪背景"].waitForExistence(timeout: 5))
        let left = app.sliders["operit.crop.左边界"]
        XCTAssertTrue(left.exists); let previous = String(describing: left.value)
        left.adjust(toNormalizedSliderPosition: 0.27)
        XCTAssertNotEqual(String(describing: left.value), previous)
        record("background-recrop-adjusted-before-cancel")
        cancelCrop()
        XCTAssertEqual(resource.label, before, "Crop cancel must not replace the owned resource filename")
        XCTAssertEqual(try jsonString(try readDocument()), try jsonString(documentBefore))
        save(); app.buttons["operit.theme.close"].tap(); openFromSettings()
        XCTAssertEqual(background().label, before, "Cancel must survive save and reopening")
    }

    func testSyntheticPhotoImportThroughNativePickerCropAndSave() throws {
        launchEditor()
        guard ProcessInfo.processInfo.environment["THEME_UTILITY_SYNTHETIC_PHOTO"] == "1" else {
            throw XCTSkip("Requires an isolated simulator with one newly seeded synthetic PNG and runner env THEME_UTILITY_SYNTHETIC_PHOTO=1; only its uniquely dated thumbnail is selected.")
        }
        let resource = background(), previousName = resource.label
        let photos = app.buttons["operit.resource.photos.background_image_uri"]
        reveal(photos); photos.tap()
        let cancel = app.buttons.matching(NSPredicate(format: "label IN %@", ["取消", "Cancel"])).firstMatch
        XCTAssertTrue(cancel.waitForExistence(timeout: 10))
        record("synthetic-photo-native-picker-actual-structure")
        // The hosted simulator also contains old Apple sample photos. Match the
        // synthetic photo imported today, using the real Photos grid identifier.
        let formatter = DateFormatter(); formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "MMMM d"
        let day = formatter.string(from: Date())
        let images = app.images.matching(identifier: "PXGGridLayout-Info")
            .matching(NSPredicate(format: "label CONTAINS %@", day))
        let photo = images.firstMatch
        XCTAssertTrue(photo.waitForExistence(timeout: 30), "Native Photos must finish loading the seeded thumbnail")
        let thumbnails = images.allElementsBoundByIndex.filter {
            !$0.frame.isEmpty && $0.frame.intersects(app.frame)
        }
        XCTAssertEqual(thumbnails.count, 1, "Select only the uniquely dated synthetic photo, not a sample image")
        guard thumbnails.count == 1 else { cancel.tap(); return }
        // Photos exposes thumbnails as non-actionable Image children. Tap the
        // visible image coordinate; successful real crop/import is verified below.
        thumbnails[0].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        let crop = app.navigationBars["裁剪背景"]
        if !crop.waitForExistence(timeout: 5) {
            let done = app.buttons.matching(NSPredicate(format: "label IN %@", ["添加", "完成", "Add", "Done"])).firstMatch
            XCTAssertTrue(done.waitForExistence(timeout: 3)); done.tap()
        }
        XCTAssertTrue(crop.waitForExistence(timeout: 8), "Native photo loading must reach the production cropper")
        record("synthetic-photo-real-import-crop")
        crop.buttons["使用裁剪结果"].tap(); waitGone(crop)
        XCTAssertTrue(resource.waitForExistence(timeout: 5))
        XCTAssertNotEqual(resource.label, previousName)
        XCTAssertTrue(resource.label.hasSuffix(".png"))
        let importedName = resource.label
        save(); app.buttons["operit.theme.close"].tap(); openFromSettings()
        XCTAssertEqual(background().label, importedName, "Native photo import must remain owned after apply and reopen")
        record("synthetic-photo-import-saved")
    }
}
