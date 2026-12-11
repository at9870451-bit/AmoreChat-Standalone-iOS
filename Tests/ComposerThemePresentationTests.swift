import SwiftUI
import UIKit
import XCTest
@testable import AmoreChatStandalone

@MainActor
final class ComposerThemePresentationTests: XCTestCase {
    private final class Measurement { var composer = CGRect.zero }
    private struct NativeComposer: View {
        let controller: ChatController
        let config: ThemeConfig
        let account: BackendAuthStore
        let measurement: Measurement
        var body: some View {
            VStack(spacing: 0) {
                Spacer(minLength: 0)
                ComposerView(controller: controller, onVoiceModeEntered: {}, onSpeechStart: {}, onSpeechStop: {},
                             bottomSafeAreaInset: 34, themeConfig: config)
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { measurement.composer = $0 }
            }
            .environment(account)
            .environment(\.colorScheme, .light)
            .environment(\.dynamicTypeSize, .large)
            .background(Color.purple)
            .ignoresSafeArea()
        }
    }

    func testNativeComposerColorOnlyFixtureKeepsInputBounds() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let controller = ChatController(archive: ChatArchive(root: root.appendingPathComponent("chat")), backend: UnconfiguredBackend())
        await controller.load()
        let source = try XCTUnwrap(ThemeJSONValue.parse(Data(#"{"operit":{"booleans":{"use_custom_colors":true},"ints":{"custom_primary_color":-15654349}}}"#.utf8)))
        let store = ThemeLocalStore(root: root.appendingPathComponent("theme"))
        try store.save(ThemeLocalState(applied: source), account: nil)
        let fixture = ThemeManager(store: store)
        let account = BackendAuthStore()
        var bounds: [CGRect] = []
        var textBounds: [[CGRect]] = []
        for config in [ThemeConfig.default, fixture.config] {
            let measurement = Measurement()
            let host = UIHostingController(rootView: NativeComposer(controller: controller, config: config, account: account, measurement: measurement))
            let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 320))
            window.rootViewController = host; window.makeKeyAndVisible()
            defer { window.isHidden = true }
            for _ in 0..<12 {
                host.view.setNeedsLayout(); host.view.layoutIfNeeded()
                try await Task.sleep(nanoseconds: 10_000_000)
            }
            bounds.append(measurement.composer)
            func fields(in view: UIView) -> [CGRect] {
                if view is UITextField || view is UITextView { return [view.convert(view.bounds, to: host.view)] }
                return view.subviews.flatMap { fields(in: $0) }
            }
            textBounds.append(fields(in: host.view))
        }
        XCTAssertGreaterThan(bounds[0].height, 100)
        XCTAssertEqual(bounds[0].width, 390, accuracy: 1)
        XCTAssertEqual(bounds[0].height, bounds[1].height, accuracy: 1)
        XCTAssertEqual(bounds[0].minY, bounds[1].minY, accuracy: 1)
        XCTAssertFalse(textBounds[0].isEmpty, "Measure a native SwiftUI text input, not only an outer placeholder")
        XCTAssertEqual(textBounds[0].count, textBounds[1].count)
        for (original, diy) in zip(textBounds[0], textBounds[1]) {
            XCTAssertEqual(original.minX, diy.minX, accuracy: 1)
            XCTAssertEqual(original.minY, diy.minY, accuracy: 1)
            XCTAssertEqual(original.width, diy.width, accuracy: 1)
            XCTAssertEqual(original.height, diy.height, accuracy: 1)
        }
    }

    private func config(_ source: String) throws -> ThemeConfig {
        let document = try XCTUnwrap(ThemeJSONValue.parse(Data(source.utf8)))
        return try XCTUnwrap(ThemeProtocol.decode(document)?.0).resolvingOperit()
    }

    func testColorAndFontOnlyDIYKeepNativeGeometryAndLegacyInputValues() throws {
        for source in [
            #"{"operit":{"booleans":{"use_custom_colors":true},"ints":{"custom_primary_color":-15654349}}}"#,
            #"{"operit":{"booleans":{"use_custom_font":true},"strings":{"system_font_name":"serif"}}}"#
        ] {
            let resolved = try config(source)
            XCTAssertNil(resolved.inputBar, "Sparse DIY must not synthesize input geometry")
            let appearance = ThemeComposerAppearance(original: resolved.inputBar)
            let presentation = ThemeComposerPresentation(values: resolved.operit)
            XCTAssertEqual(appearance.radius, 29)
            XCTAssertEqual(appearance.bottom, 10)
            XCTAssertEqual(presentation.horizontalInset, 12)
            XCTAssertFalse(presentation.attachmentFirst)
            for safeArea in [CGFloat(0), 21, 34] {
                XCTAssertEqual(presentation.bottomInset(appearance: appearance, safeArea: safeArea), max(10, safeArea))
            }
            XCTAssertFalse(presentation.transparent)
            XCTAssertFalse(presentation.waterGlass)
            XCTAssertFalse(presentation.liquidGlass)
        }
        let legacy = #"{"inputBar":{"radius":37,"shadow":6,"bottomInset":19,"paddingX":23,"states":{"focus":{"radius":41}}},"navigation":{"bottom":{"radius":33}},"operit":{"booleans":{"use_custom_colors":true}}}"#
        let raw = try XCTUnwrap(ThemeJSONValue.parse(Data(legacy.utf8)))
        let original = try XCTUnwrap(ThemeProtocol.decode(raw)?.0)
        XCTAssertEqual(original.resolvingOperit().inputBar, original.inputBar)
        XCTAssertEqual(ThemeComposerAppearance(original: original.resolvingOperit().inputBar, active: ["focus"]).radius, 41)
        var draft = OperitThemeDraft(raw)
        var values = draft.values
        values.strings["input_style"] = "original"
        draft.values = values
        XCTAssertEqual(draft.document.dictionary?["inputBar"], raw.dictionary?["inputBar"])
    }

    func testOnlyExplicitChoicesReorderOrChangeGeometryAndGlass() throws {
        for style in ["original", "classic", "agent"] {
            let resolved = try config("{\"operit\":{\"strings\":{\"input_style\":\"\(style)\"}}}")
            let presentation = ThemeComposerPresentation(values: resolved.operit)
            XCTAssertEqual(presentation.attachmentFirst, style == "agent")
            XCTAssertEqual(presentation.horizontalInset, 12)
            XCTAssertEqual(ThemeComposerAppearance(original: resolved.inputBar).radius, 29)
        }
        for floating in [false, true] {
            let resolved = try config("{\"operit\":{\"booleans\":{\"chat_input_floating\":\(floating)}}}")
            let presentation = ThemeComposerPresentation(values: resolved.operit)
            let appearance = ThemeComposerAppearance(original: resolved.inputBar)
            XCTAssertEqual(presentation.horizontalInset, floating ? 14 : 0)
            XCTAssertEqual(appearance.radius, floating ? 28 : 8)
            XCTAssertEqual(resolved.inputBar?.shadow, floating ? 8 : 0)
            XCTAssertEqual(presentation.bottomInset(appearance: appearance, safeArea: 34), floating ? 42 : 34)
        }
        var values = OperitThemeValues(booleans: ["chat_input_liquid_glass": true])
        XCTAssertFalse(ThemeComposerPresentation(values: values).liquidGlass)
        values.booleans["chat_input_transparent"] = true
        XCTAssertTrue(ThemeComposerPresentation(values: values).liquidGlass)
        values.setToggle("chat_input_water_glass", true)
        XCTAssertTrue(ThemeComposerPresentation(values: values).waterGlass)
        XCTAssertFalse(ThemeComposerPresentation(values: values).liquidGlass)
    }

    func testResetRemovesInputOptInsAndPreservesLegacyDocumentAndOtherDefaults() throws {
        let source = try XCTUnwrap(ThemeJSONValue.parse(Data(#"{"inputBar":{"radius":35,"shadow":5,"bottomInset":17},"operit":{"strings":{"input_style":"agent","custom_chat_title":"keep"},"booleans":{"chat_input_floating":false,"chat_input_transparent":true,"chat_input_water_glass":true}}}"#.utf8)))
        var draft = OperitThemeDraft(source)
        draft.reset()
        XCTAssertNil(draft.values.strings["input_style"])
        for key in ["chat_input_floating", "chat_input_transparent", "chat_input_water_glass", "chat_input_liquid_glass"] {
            XCTAssertNil(draft.values.booleans[key])
        }
        XCTAssertEqual(draft.values.string("custom_chat_title"), "keep")
        XCTAssertTrue(draft.values.bool("use_system_theme"))
        XCTAssertEqual(draft.values.float("font_scale"), 1)
        XCTAssertEqual(draft.document.dictionary?["inputBar"], source.dictionary?["inputBar"])
        let resolved = try XCTUnwrap(ThemeProtocol.decode(draft.document)?.0).resolvingOperit()
        XCTAssertEqual(resolved.inputBar?.radius, 35)
        XCTAssertEqual(resolved.inputBar?.shadow, 5)
        XCTAssertFalse(ThemeComposerPresentation(values: resolved.operit).attachmentFirst)
        XCTAssertEqual(ThemeComposerPresentation(values: resolved.operit).horizontalInset, 12)
    }
}
