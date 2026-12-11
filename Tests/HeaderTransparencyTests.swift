import SwiftUI
import UIKit
import XCTest
@testable import AmoreChatStandalone

@MainActor
final class HeaderTransparencyTests: XCTestCase {
    private final class Measurement { var header = CGRect.zero }
    private struct Canvas: View {
        let controller: ChatController
        let reader: SpeechReader
        let config: ThemeConfig
        let scheme: ColorScheme
        let muted: Bool
        let measurement: Measurement
        var body: some View {
            ZStack(alignment: .top) {
                Color(red: 0.17, green: 0.48, blue: 0.72)
                ChatHeaderView(controller: controller, reader: reader, readerMuted: .constant(muted),
                               onSidebar: {}, onModels: {}, onPersona: {}, onWorldBook: {}, onMarket: {},
                               themeConfig: config)
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("header.canvas")) } action: { measurement.header = $0 }
                    .padding(.top, 50)
            }
            .coordinateSpace(name: "header.canvas")
            .environment(\.colorScheme, scheme)
            .environment(\.dynamicTypeSize, .large)
            // The header must override even a parent requesting native bordered chrome.
            .buttonStyle(.bordered)
            .ignoresSafeArea()
        }
    }

    func testHeaderHasNoNativeMenuCapsuleShadowOrBottomStripOnColoredCanvas() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let controller = ChatController(archive: ChatArchive(root: root), backend: UnconfiguredBackend())
        await controller.load()
        let reader = SpeechReader()
        var legacy = ThemeConfig.default
        // A legacy nav fill must not paint the header unless explicitly opted in.
        legacy.navigation = ThemeConfig.Navigation(bg: "#FFFFFF", blur: 20)
        var diy = legacy
        diy.operit = OperitThemeValues(strings: ["custom_chat_title": "Header"], booleans: ["use_custom_colors": true])
        for (themeName, config) in [("native", legacy), ("color-only DIY", diy)] {
            for scheme in [ColorScheme.light, .dark] {
                for muted in [false, true] {
                    let measurement = Measurement()
                    let host = UIHostingController(rootView: Canvas(controller: controller, reader: reader, config: config,
                                                                   scheme: scheme, muted: muted, measurement: measurement))
                    let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 200))
                    window.rootViewController = host
                    window.makeKeyAndVisible()
                    defer { window.isHidden = true }
                    for _ in 0..<12 {
                        host.view.setNeedsLayout(); host.view.layoutIfNeeded()
                        try await Task.sleep(nanoseconds: 10_000_000)
                    }
                    let rect = measurement.header
                    XCTAssertEqual(rect.width, 390, accuracy: 1)
                    XCTAssertEqual(rect.height, 56, accuracy: 1, "44pt targets plus 4pt top and 8pt bottom")
                    guard rect.height >= 44, rect.maxY + 20 < host.view.bounds.height else {
                        XCTFail("Header failed to produce measurable native geometry")
                        continue
                    }
                    let format = UIGraphicsImageRendererFormat()
                    format.scale = 1; format.opaque = true
                    let image = UIGraphicsImageRenderer(bounds: host.view.bounds, format: format).image { _ in
                        host.view.drawHierarchy(in: host.view.bounds, afterScreenUpdates: true)
                    }
                    let pixels = try rgba(image)
                    let baseline = pixels.pixel(5, Int(rect.maxY + 20))
                    let description = "\(themeName), \(scheme), muted=\(muted)"
                    // Button bounds: history x=16...60; reader x=285...329;
                    // Menu x=330...374. Sample their padded interior away from glyphs.
                    for x in [24, 293, 338, 366] {
                        for y in [rect.minY + 12, rect.minY + 40] {
                            assertSame(pixels.pixel(x, Int(y)), baseline, description)
                        }
                    }
                    // Header gaps, lower white strip, and a possible cast shadow.
                    for x in [8, 80, 180, 280, 380] {
                        for y in [rect.maxY - 4, rect.maxY + 1, rect.maxY + 4] {
                            assertSame(pixels.pixel(x, Int(y)), baseline, description)
                        }
                    }
                    assertSame(pixels.pixel(180, Int(rect.minY + 7)), baseline, description)
                    // Prove all three controls actually rendered in the sampled image.
                    // Otherwise a blank capture could falsely pass transparency checks.
                    for range in [16..<60, 285..<329, 330..<374] {
                        var glyphPixels = 0
                        for x in range {
                            for y in Int(rect.minY + 4)..<Int(rect.minY + 48) {
                                if zip(pixels.pixel(x, y), baseline).contains(where: { abs($0.0 - $0.1) > 12 }) {
                                    glyphPixels += 1
                                }
                            }
                        }
                        XCTAssertGreaterThan(glyphPixels, 10, "Missing header glyph: \(description)")
                    }
                }
            }
        }
    }

    private struct Pixels {
        let bytes: [UInt8]
        let width: Int
        func pixel(_ x: Int, _ y: Int) -> [Int] {
            let offset = (y * width + x) * 4
            return bytes[offset..<offset + 4].map(Int.init)
        }
    }
    private func rgba(_ image: UIImage) throws -> Pixels {
        let cg = try XCTUnwrap(image.cgImage)
        var bytes = [UInt8](repeating: 0, count: cg.width * cg.height * 4)
        let drawn = bytes.withUnsafeMutableBytes { storage -> Bool in
            guard let context = CGContext(data: storage.baseAddress, width: cg.width, height: cg.height,
                                          bitsPerComponent: 8, bytesPerRow: cg.width * 4,
                                          space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
            return true
        }
        XCTAssertTrue(drawn)
        return Pixels(bytes: bytes, width: cg.width)
    }
    private func assertSame(_ actual: [Int], _ expected: [Int], _ description: String,
                            file: StaticString = #filePath, line: UInt = #line) {
        for (a, e) in zip(actual, expected) {
            XCTAssertEqual(Double(a), Double(e), accuracy: 3, "Header painted over canvas: \(description)", file: file, line: line)
        }
    }
}
