import XCTest
import SwiftUI
import UIKit
import AVFoundation
@testable import AmoreChatStandalone

@MainActor final class ThemeRendererCoverageTests: XCTestCase {
    private var references = Set<String>()
    private func discardResources() {
        ThemeManager.shared.discardStaged(references)
        references = []
    }
    private func resources() throws -> OperitThemeValues {
        let values = try ThemeCoverageUITestFixture.resourceValues()
        references.formUnion(ThemeLocalStore.ownedReferences(values.document(over: .object([:]))))
        return values
    }
    private func config(_ values: OperitThemeValues) throws -> ThemeConfig {
        try XCTUnwrap(ThemeProtocol.decode(values.document(over: .object([:])))?.0).resolvingOperit()
    }
    private func render<V: View>(_ view: V, width: CGFloat = 240, height: CGFloat = 100) throws -> UIImage {
        let renderer = ImageRenderer(content: view.frame(width: width, height: height).environment(\.colorScheme, .light))
        renderer.scale = 1
        return try XCTUnwrap(renderer.uiImage)
    }
    private func pixels(_ image: UIImage) throws -> Data {
        let cg = try XCTUnwrap(image.cgImage)
        var bytes = [UInt8](repeating: 0, count: cg.width * cg.height * 4)
        let ok = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: cg.width, height: cg.height,
                bitsPerComponent: 8, bytesPerRow: cg.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height)); return true
        }
        XCTAssertTrue(ok)
        return Data(bytes)
    }

    func testBasicColorHEXRGBHSVProjectToSameActualPixels() throws {
        defer { discardResources() }
        var values = OperitThemeValues(booleans: ["use_custom_colors": true, "use_system_theme": false])
        let colors = ["#336699", Color(uiColor: UIColor(red: 0.2, green: 0.4, blue: 0.6, alpha: 1)).hexString,
                      Color(uiColor: UIColor(hue: 210.0/360, saturation: 2.0/3, brightness: 0.6, alpha: 1)).hexString]
        var samples: [Data] = []
        for hex in colors {
            values.setHex(hex, "custom_primary_color")
            values.setHex("#CC663380", "custom_secondary_color")
            let resolved = try config(values)
            XCTAssertEqual(resolved.buttons?.primaryBg, "#336699FF")
            XCTAssertEqual(resolved.icons?.tint, "#CC663380")
            samples.append(try pixels(render(ThemeColor.parse(resolved.buttons?.primaryBg, fallback: .clear))))
        }
        XCTAssertEqual(samples[0], samples[1]); XCTAssertEqual(samples[1], samples[2])
        XCTAssertTrue(samples[0].contains { $0 > 0 })
        values.strings["theme_mode"] = "dark"; XCTAssertEqual(values.appearance, .dark)
        values.strings["theme_mode"] = "light"; XCTAssertEqual(values.appearance, .light)
        values.booleans["use_system_theme"] = true; XCTAssertEqual(values.appearance, .system)
        values.booleans["use_custom_colors"] = false
        XCTAssertNil(try config(values).buttons?.primaryBg)
    }

    func testFontSourcesAllScopesRegisterOwnedFileAndChangeRenderedText() throws {
        defer { discardResources() }
        var values = try resources()
        for prefix in ["", "bubble_user_", "bubble_ai_"] {
            values.booleans[prefix + "use_custom_font"] = true
            let reference = values.string(prefix + "custom_font_path")
            XCTAssertNotNil(ThemeManager.shared.ownedURL(reference))
            XCTAssertNotNil(OperitFontRegistry.name(reference))
            let user: Bool? = prefix.isEmpty ? nil : prefix == "bubble_user_"
            var rendered = Set<Data>()
            values.strings[prefix + "font_type"] = "system"
            for font in ["default", "serif", "sans-serif", "monospace", "cursive"] {
                values.strings[prefix + "system_font_name"] = font
                rendered.insert(try pixels(render(Text("Theme 0123 iWM").font(OperitRuntime.font(22, user: user, values: values)))))
            }
            XCTAssertGreaterThanOrEqual(rendered.count, 3, prefix)
            values.strings[prefix + "font_type"] = "file"
            let filePixels = try pixels(render(Text("Theme 0123 iWM").font(OperitRuntime.font(22, user: user, values: values))))
            XCTAssertFalse(filePixels.isEmpty)
            values.floats["font_scale"] = 0.8
            let small = try pixels(render(Text("Scale").font(OperitRuntime.font(22, user: user, values: values))))
            values.floats["font_scale"] = 1.5
            XCTAssertNotEqual(small, try pixels(render(Text("Scale").font(OperitRuntime.font(22, user: user, values: values)))))
            values.floats["font_scale"] = 1
        }
    }

    func testBackgroundImageOpacityBlurAndAvatarShapeChangePixels() throws {
        defer { discardResources() }
        var values = try resources()
        let original = try pixels(render(OperitBackground(values: values)))
        values.floats["background_image_opacity"] = 1
        let opaque = try pixels(render(OperitBackground(values: values)))
        XCTAssertNotEqual(original, opaque)
        values.booleans["use_background_blur"] = true; values.floats["background_blur_radius"] = 12
        XCTAssertNotEqual(opaque, try pixels(render(OperitBackground(values: values))))
        for user in [true, false] {
            values.strings["avatar_shape"] = "circle"
            let circle = try pixels(render(OperitAvatar(values: values, user: user), width: 36, height: 36))
            values.strings["avatar_shape"] = "square"; values.floats["avatar_corner_radius"] = 0
            let square = try pixels(render(OperitAvatar(values: values, user: user), width: 36, height: 36))
            XCTAssertNotEqual(circle, square)
            values.floats["avatar_corner_radius"] = 16
            XCTAssertNotEqual(square, try pixels(render(OperitAvatar(values: values, user: user), width: 36, height: 36)))
            XCTAssertTrue(values.messageShowsAvatar(user: user))
            values.booleans["bubble_show_avatar"] = false
            XCTAssertFalse(values.messageShowsAvatar(user: user))
            values.booleans["bubble_show_avatar"] = true
        }
    }

    func testNinePatchImportAndEveryCropRepeatScaleChangesActualDrawing() throws {
        defer { discardResources() }
        let result = try OperitResourceImporter.importData(ThemeCoverageUITestFixture.imageData(ninePatch: true), filename: "source.9.png", key: "bubble_user_image_uri")
        references.insert(result.reference)
        XCTAssertTrue(result.ninePatch)
        XCTAssertEqual(result.numbers["repeat_start"] ?? -1, 0.25, accuracy: 0.001)
        XCTAssertEqual(result.numbers["repeat_end"] ?? -1, 0.75, accuracy: 0.001)
        XCTAssertEqual(result.numbers["repeat_y_start"] ?? -1, 0.25, accuracy: 0.001)
        XCTAssertEqual(result.numbers["repeat_y_end"] ?? -1, 0.75, accuracy: 0.001)
        let url = try XCTUnwrap(ThemeManager.shared.ownedURL(result.reference))
        let image = try XCTUnwrap(UIImage(contentsOfFile: url.path)?.cgImage)
        XCTAssertEqual(image.width, 32); XCTAssertEqual(image.height, 32)
        func draw(_ values: OperitThemeValues, _ side: String) throws -> Data {
            let view = NineSliceView(frame: CGRect(x: 0, y: 0, width: 213, height: 127))
            view.image = image; view.values = values; view.side = side
            let format = UIGraphicsImageRendererFormat(); format.scale = 1
            let output = UIGraphicsImageRenderer(size: view.bounds.size, format: format).image { _ in view.draw(view.bounds) }
            return try pixels(output)
        }
        for side in ["user", "ai"] {
            let prefix = "bubble_\(side)_image_"
            var baseline = OperitThemeValues(strings: ["chat_style": "bubble", "bubble_image_render_mode": "nine_patch"])
            for (key, value) in result.numbers { baseline.floats[prefix + key] = value }
            let before = try draw(baseline, side)
            XCTAssertTrue(before.contains { $0 > 0 })
            let changes: [(String, Double)] = [("crop_left", 0.2), ("crop_right", 0.2), ("crop_top", 0.2), ("crop_bottom", 0.2),
                ("repeat_start", 0.1), ("repeat_end", 0.9), ("repeat_y_start", 0.1), ("repeat_y_end", 0.9), ("scale", 2.5)]
            for (key, value) in changes {
                var changed = baseline; changed.floats[prefix + key] = value
                XCTAssertNotEqual(before, try draw(changed, side), prefix + key)
            }
            baseline.strings["bubble_image_render_mode"] = "tiled_nine_slice"
            XCTAssertNotEqual(before, try draw(baseline, side), "tiled \(side)")
        }
    }

    func testNinePatchAsymmetricMarkersUseTopAndLeftPNGCoordinates() throws {
        defer { discardResources() }
        // Non-square PNG with off-centre spans and different bottom/right padding marks.
        let format = UIGraphicsImageRendererFormat(); format.scale = 1
        format.preferredRange = .standard
        let data = UIGraphicsImageRenderer(size: CGSize(width: 34, height: 26), format: format).pngData { context in
            UIColor(red: 0.2, green: 0.5, blue: 0.8, alpha: 1).setFill()
            context.fill(CGRect(x: 1, y: 1, width: 32, height: 24))
            UIColor.black.setFill()
            context.fill(CGRect(x: 5, y: 0, width: 8, height: 1))     // x = 5...12
            context.fill(CGRect(x: 0, y: 10, width: 1, height: 9))    // y = 10...18
            context.fill(CGRect(x: 21, y: 25, width: 8, height: 1))   // padding, not stretch
            context.fill(CGRect(x: 33, y: 3, width: 1, height: 4))
        }
        let nine = try OperitResourceImporter.importData(data, filename: "asymmetric.9.png", key: "bubble_user_image_uri")
        references.insert(nine.reference)
        XCTAssertTrue(nine.ninePatch)
        XCTAssertEqual(nine.numbers["repeat_start"] ?? -1, 0.125, accuracy: 0.001)
        XCTAssertEqual(nine.numbers["repeat_end"] ?? -1, 0.375, accuracy: 0.001)
        XCTAssertEqual(nine.numbers["repeat_y_start"] ?? -1, 0.375, accuracy: 0.001)
        XCTAssertEqual(nine.numbers["repeat_y_end"] ?? -1, 0.75, accuracy: 0.001)
        XCTAssertEqual(nine.numbers["scale"], 1)
        let nineURL = try XCTUnwrap(ThemeManager.shared.ownedURL(nine.reference))
        let stripped = try XCTUnwrap(UIImage(contentsOfFile: nineURL.path)?.cgImage)
        XCTAssertEqual(stripped.width, 32); XCTAssertEqual(stripped.height, 24)
        let source = try XCTUnwrap(UIImage(data: data)?.cgImage)
        let content = try XCTUnwrap(source.cropping(to: CGRect(x: 1, y: 1, width: 32, height: 24)))
        XCTAssertEqual(try pixels(UIImage(cgImage: stripped)), try pixels(UIImage(cgImage: content)))

        // The same bytes imported as an ordinary PNG retain all border pixels.
        let plain = try OperitResourceImporter.importData(data, filename: "asymmetric.png", key: "bubble_user_image_uri")
        references.insert(plain.reference)
        XCTAssertFalse(plain.ninePatch)
        XCTAssertTrue(plain.numbers.isEmpty)
        let plainURL = try XCTUnwrap(ThemeManager.shared.ownedURL(plain.reference))
        let unstripped = try XCTUnwrap(UIImage(contentsOfFile: plainURL.path)?.cgImage)
        XCTAssertEqual(unstripped.width, 34); XCTAssertEqual(unstripped.height, 26)
        XCTAssertEqual(try pixels(UIImage(cgImage: unstripped)), try pixels(UIImage(cgImage: source)))
    }

    func testOwnedVideoReallyDecodesFrameAndPersistsReference() async throws {
        defer { discardResources() }
        let imported = try OperitResourceImporter.importData(ThemeCoverageUITestFixture.videoData, filename: "appearance.mp4", key: "background_image_uri")
        references.insert(imported.reference)
        let url = try XCTUnwrap(ThemeManager.shared.ownedURL(imported.reference))
        let asset = AVURLAsset(url: url)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        XCTAssertFalse(tracks.isEmpty)
        let duration = try await asset.load(.duration)
        XCTAssertGreaterThan(CMTimeGetSeconds(duration), 0)
        let generator = AVAssetImageGenerator(asset: asset)
        let frame = try await generator.image(at: .zero).image
        XCTAssertEqual(frame.width, 96); XCTAssertEqual(frame.height, 64)
        var values = OperitThemeValues(strings: ["background_image_uri": imported.reference, "background_media_type": "video"])
        values.setToggle("video_background_muted", false); values.setToggle("video_background_loop", false)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ThemeLocalStore(root: root)
        let document = values.document(over: .object([:]))
        try store.save(ThemeLocalState(applied: document), account: nil)
        XCTAssertEqual(ThemeLocalStore(root: root).state(account: nil)?.applied, document)
        XCTAssertEqual(ThemeLocalStore.ownedReferences(document), [imported.reference])
    }

    func testInputAndInterfaceRendererProjectionsAndGlassExclusion() throws {
        defer { discardResources() }
        for style in ["original", "classic", "agent"] {
            var values = OperitThemeValues(strings: ["input_style": style])
            XCTAssertEqual(ThemeComposerPresentation(values: values).attachmentFirst, style == "agent")
            for floating in [false, true] {
                values.setToggle("chat_input_floating", floating)
                XCTAssertEqual(try config(values).inputBar?.radius, floating ? 28 : 8)
                XCTAssertEqual(ThemeComposerPresentation(values: values).horizontalInset, floating ? 14 : 0)
            }
            values.setToggle("chat_input_transparent", true)
            XCTAssertEqual(try config(values).inputBar?.bg, "#00000000")
            for water in [false, true] {
                values.setToggle(water ? "chat_input_water_glass" : "chat_input_liquid_glass", true)
                XCTAssertEqual(ThemeComposerPresentation(values: values).waterGlass, water)
                XCTAssertEqual(ThemeComposerPresentation(values: values).liquidGlass, !water)
            }
        }
        var values = OperitThemeValues()
        for key in ["custom_app_bar_color", "custom_navigation_drawer_background_color"] { values.setHex("#123456", key) }
        values.setToggle("use_custom_app_bar_color", true)
        values.setToggle("use_custom_navigation_drawer_background_color", true)
        XCTAssertEqual(try config(values).navigation?.bg, "#123456FF")
        XCTAssertEqual(try config(values).navigation?.drawer?.bg, "#123456FF")
        for key in ["toolbar_transparent", "chat_header_transparent"] {
            values.setToggle(key, true); XCTAssertEqual(try config(values).navigation?.bg, "#00000000"); values.setToggle(key, false)
        }
        values.setToggle("force_app_bar_content_color_enabled", true)
        for mode in ["light", "dark"] {
            values.strings["app_bar_content_color_mode"] = mode
            XCTAssertEqual(try config(values).navigation?.fg, mode == "light" ? "#FFFFFF" : "#000000")
        }
        for prefix in ["cursor_user_bubble", "bubble_user_bubble", "bubble_ai_bubble"] {
            values.setToggle(prefix + "_water_glass", true); values.setToggle(prefix + "_liquid_glass", true)
            XCTAssertFalse(values.bool(prefix + "_water_glass")); XCTAssertTrue(values.bool(prefix + "_liquid_glass"))
        }
    }

    func testBubbleStyleColorsCornersWidthPaddingAndReasoningVisibilityProject() throws {
        defer { discardResources() }
        var values = OperitThemeValues(strings: ["chat_style": "bubble"])
        for side in ["user", "ai"] {
            values.setHex("#123456", "bubble_\(side)_bubble_color")
            values.setHex("#ABCDEF", "bubble_\(side)_text_color")
            values.floats[side == "user" ? "bubble_content_padding_left" : "bubble_ai_content_padding_left"] = 25
        }
        var resolved = try config(values)
        for bubble in [resolved.userBubble, resolved.assistantBubble] {
            XCTAssertEqual(bubble?.bg, "#123456FF"); XCTAssertEqual(bubble?.fg, "#ABCDEFFF")
            XCTAssertEqual(bubble?.radius, 18); XCTAssertEqual(bubble?.paddingX, 25)
        }
        values.setToggle("bubble_wide_layout_enabled", true)
        values.setToggle("bubble_rounded_corners_enabled", false); values.setToggle("bubble_ai_rounded_corners_enabled", false)
        resolved = try config(values)
        for bubble in [resolved.userBubble, resolved.assistantBubble] { XCTAssertEqual(bubble?.maxWidthRatio, 1); XCTAssertEqual(bubble?.radius, 0) }
        var message = ChatMessage(role: .assistant, content: "answer", reasoning: ThemeCoverageUITestFixture.reasoning, thinkingRequested: true)
        XCTAssertTrue(MessageThinkingPresentation(message: message, showProcess: true).visible)
        XCTAssertFalse(MessageThinkingPresentation(message: message, showProcess: false).visible)
        message.thinkingRequested = false
        XCTAssertFalse(MessageThinkingPresentation(message: message, showProcess: true).visible)
    }
}
