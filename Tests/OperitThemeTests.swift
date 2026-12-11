import XCTest
import SwiftUI
@testable import AmoreChatStandalone

@MainActor final class OperitThemeTests: XCTestCase {
    private func document(_ text: String) throws -> ThemeJSONValue {
        try XCTUnwrap(ThemeJSONValue.parse(Data(text.utf8)))
    }
    func testSparseAndroidTypedMapsDecodeWithoutErasingExistingTheme() throws {
        let source = try document("""
        {"user_bubble":{"bg":"#112233"},"future":{"keep":42},"operit":{"booleans":{"use_system_theme":false},"futureGroup":{"keep":true}}}
        """)
        let (config, original) = try XCTUnwrap(ThemeProtocol.decode(source))
        XCTAssertEqual(config.operit?.bool("use_system_theme"), false)
        XCTAssertEqual(config.operit?.string("theme_mode"), "light")
        var values = OperitThemeValues.read(original)
        values.strings["theme_mode"] = "dark"
        let updated = values.document(over: original)
        XCTAssertEqual(updated.dictionary?["future"], original.dictionary?["future"])
        XCTAssertEqual(updated.dictionary?["operit"]?.dictionary?["futureGroup"], original.dictionary?["operit"]?.dictionary?["futureGroup"])
        XCTAssertEqual(ThemeProtocol.decode(updated)?.0.userBubble?.bg, "#112233")
        XCTAssertEqual(ThemeProtocol.decode(updated)?.0.operit?.appearance, .dark)
    }
    func testARGBRGBAConversionMatchesAndroidSignedIntegerStorage() throws {
        var values = OperitThemeValues()
        values.setHex("#FF000080", "custom_primary_color")
        XCTAssertEqual(values.hex("custom_primary_color"), "#FF000080")
        XCTAssertEqual(values.ints["custom_primary_color"], Int64(Int32(bitPattern: 0x80FF0000)))
        values.setHex("#112233", "custom_secondary_color")
        XCTAssertEqual(values.hex("custom_secondary_color"), "#112233FF")
        let sparse = try document("{\"operit\":{\"ints\":{\"custom_primary_color\":-2130771968}}}")
        XCTAssertEqual(ThemeProtocol.decode(sparse)?.0.operit?.hex("custom_primary_color"), "#FF000080")
    }
    func testDraftDiscardAndSaveDoNotMutateAppliedDocument() throws {
        let original = try document("{\"future\":\"retained\"}")
        var draft = OperitThemeDraft(original)
        var values = draft.values
        values.booleans["use_custom_colors"] = true
        values.setHex("#123456", "custom_primary_color")
        draft.values = values
        XCTAssertTrue(draft.dirty)
        XCTAssertNil(original.dictionary?["operit"])
        draft.discard()
        XCTAssertEqual(draft.document, original)
        XCTAssertFalse(draft.dirty)
        draft.values = values
        draft.saved()
        XCTAssertFalse(draft.dirty)
        draft.reset()
        XCTAssertTrue(draft.dirty)
        XCTAssertEqual(draft.document.dictionary?["future"], .string("retained"))
        draft.discard()
        XCTAssertTrue(draft.values.bool("use_custom_colors"))
    }
    func testResetPreservesTargetTitleAndAIAvatarOnly() {
        var values = OperitThemeValues(strings: ["custom_chat_title":"existing title", "custom_ai_avatar_uri":"owned-ai", "custom_user_avatar_uri":"owned-user"], booleans: ["use_custom_colors":true])
        values.setHex("#112233", "custom_primary_color")
        var draft = OperitThemeDraft(values.document(over: .object([:])))
        draft.reset()
        XCTAssertEqual(draft.values.string("custom_chat_title"), "existing title")
        XCTAssertEqual(draft.values.string("custom_ai_avatar_uri"), "owned-ai")
        XCTAssertEqual(draft.values.string("custom_user_avatar_uri"), "")
        XCTAssertNil(draft.values.ints["custom_primary_color"])
        XCTAssertTrue(draft.values.bool("use_system_theme"))
    }
    func testGlassModesAndBubbleImageAreExclusive() {
        var values = OperitThemeValues()
        values.setToggle("bubble_user_use_image", true)
        values.setToggle("bubble_user_bubble_water_glass", true)
        XCTAssertFalse(values.bool("bubble_user_use_image"))
        values.setToggle("bubble_user_bubble_liquid_glass", true)
        XCTAssertFalse(values.bool("bubble_user_bubble_water_glass"))
        values.setToggle("bubble_user_use_image", true)
        XCTAssertFalse(values.bool("bubble_user_bubble_liquid_glass"))
        values.setToggle("chat_input_water_glass", true)
        values.setToggle("chat_input_liquid_glass", true)
        XCTAssertFalse(values.bool("chat_input_water_glass"))
    }
    func testOwnedResourcesSurviveStateRoundTripAndRejectPathTraversal() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: base) }
        let store = ThemeLocalStore(root: base)
        let reference = try store.saveOwned(Data("synthetic-font".utf8), extension: "ttf")
        let source = OperitThemeValues(strings: ["custom_font_path":reference]).document(over: .object([:]))
        try store.save(ThemeLocalState(applied: source, draft: source), account: nil)
        let reloaded = ThemeLocalStore(root: base)
        XCTAssertNotNil(reloaded.ownedURL(reference))
        XCTAssertEqual(reloaded.state(account: nil)?.applied, source)
        XCTAssertEqual(ThemeLocalStore.ownedReferences(source), [reference])
        XCTAssertNil(reloaded.ownedURL("amoretheme://owned/../outside.ttf"))
        XCTAssertNil(reloaded.ownedURL("file:///tmp/outside.ttf"))
    }
}
