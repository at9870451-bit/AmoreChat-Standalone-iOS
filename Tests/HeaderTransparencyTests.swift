import SwiftUI
import UIKit
import XCTest
@testable import AmoreChatStandalone

@MainActor
final class HeaderTransparencyTests: XCTestCase {
    private final class Measurement: ObservableObject {
        @Published var showHeader = false
        @Published var reversed = false
        var header = CGRect.zero
    }
    private struct Canvas: View {
        let controller: ChatController
        let reader: SpeechReader
        let config: ThemeConfig
        let scheme: ColorScheme
        @ObservedObject var measurement: Measurement
        private let red = Color(red: 0.88, green: 0.16, blue: 0.23)
        private let blue = Color(red: 0.10, green: 0.25, blue: 0.88)
        var body: some View {
            ZStack(alignment: .top) {
                // Swapping both halves proves each glass surface responds to its
                // backdrop. The inverted lower band also detects upside-down reads.
                VStack(spacing: 0) {
                    HStack(spacing: 0) {
                        (measurement.reversed ? blue : red)
                        (measurement.reversed ? red : blue)
                    }.frame(height: 140)
                    HStack(spacing: 0) {
                        (measurement.reversed ? red : blue)
                        (measurement.reversed ? blue : red)
                    }
                }
                if measurement.showHeader {
                    ChatHeaderView(controller: controller, reader: reader, readerMuted: .constant(true),
                                   onSidebar: {}, onModels: {}, onPersona: {}, onWorldBook: {}, onMarket: {},
                                   themeConfig: config)
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("header.canvas")) } action: { measurement.header = $0 }
                        .padding(.top, 60)
                }
            }
            .coordinateSpace(name: "header.canvas")
            .environment(\.colorScheme, scheme)
            .environment(\.dynamicTypeSize, .large)
            .environment(\.accessibilityReduceTransparency, false)
            // Inherited bordered styling must not create extra native chrome.
            .buttonStyle(.bordered)
            .ignoresSafeArea()
        }
    }

    func testDefaultGlassIsVisibleAndOnlyPaintsTwoLocalSurfaces() async throws {
        try await verifyGlass(config: .default, name: "default")
    }

    func testExplicitLegacyToolbarColorNeverFillsHeaderOrHidesBackdrop() async throws {
        var config = ThemeConfig.default
        config.navigation = ThemeConfig.Navigation(bg: "#19E083", blur: 20)
        // Exercise the actual old opt-in, not merely use_custom_colors. Both
        // transparency switches are false so they cannot mask a full-bar fill.
        var values = OperitThemeValues(booleans: [
            "use_custom_colors": true, "use_custom_app_bar_color": true,
            "toolbar_transparent": false, "chat_header_transparent": false
        ])
        values.setHex("#19E083", "custom_app_bar_color")
        XCTAssertEqual(values.hex("custom_app_bar_color"), "#19E083FF")
        config.operit = values
        try await verifyGlass(config: config, name: "explicit toolbar color")
    }

    private func verifyGlass(config: ThemeConfig, name: String) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let controller = ChatController(archive: ChatArchive(root: root), backend: UnconfiguredBackend())
        await controller.load()
        for scheme in [ColorScheme.light, .dark] {
            let measurement = Measurement()
            let host = UIHostingController(rootView: Canvas(controller: controller, reader: SpeechReader(),
                config: config, scheme: scheme, measurement: measurement))
            host.overrideUserInterfaceStyle = scheme == .dark ? .dark : .light
            let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 220))
            window.rootViewController = host
            window.makeKeyAndVisible()
            defer { window.isHidden = true }
            var glassSamples: [[RGB]] = []
            var backdropSamples: [[RGB]] = []
            for reversed in [false, true] {
                measurement.reversed = reversed
                measurement.showHeader = false
                try await settle(host)
                let reference = try snapshot(host)
                // Known opposite-color bands calibrate channel order and y before
                // any assertion about header pixels can accidentally pass blank.
                let top = reference.pixel(8, 10), bottom = reference.pixel(8, 180)
                XCTAssertGreaterThan(reversed ? top.b - top.r : top.r - top.b, 80)
                XCTAssertGreaterThan(reversed ? bottom.r - bottom.b : bottom.b - bottom.r, 80)
                measurement.showHeader = true
                try await settle(host)
                let rendered = try snapshot(host)
                let rect = measurement.header
                let detail = "\(name), \(scheme), reversed=\(reversed)"
                XCTAssertEqual(rect.width, 390, accuracy: 1, detail)
                XCTAssertEqual(rect.height, 56, accuracy: 1, "44pt targets + 4pt top + 8pt bottom: \(detail)")
                guard rect.height >= 44, rect.minY >= 0, rect.maxY + 5 < host.view.bounds.height else {
                    XCTFail("Missing real header geometry: \(rect), \(detail)")
                    continue
                }
                let y = rect.minY
                // Patches are in the clear padding above the icons, well inside
                // each rounded surface. Glyph-only / bare-button renders fail.
                let patches = [CGRect(x: 32, y: y + 10, width: 12, height: 4),
                               CGRect(x: 303, y: y + 10, width: 10, height: 4),
                               CGRect(x: 347, y: y + 10, width: 10, height: 4)]
                var samples: [RGB] = [], backdrops: [RGB] = []
                for patch in patches {
                    let pixels = rendered.pixels(in: patch), baseline = reference.pixels(in: patch)
                    let changed = zip(pixels, baseline).filter { $0.0.distance($0.1) > 5 }.count
                    XCTAssertGreaterThan(changed, pixels.count / 3, "Missing local glass in \(patch): \(detail)")
                    let mean = RGB.mean(pixels)
                    // A weak tint/material may change brightness substantially,
                    // but it must retain the strong underlying red/blue ordering.
                    let redBackdrop = patch.midX < rect.midX ? !reversed : reversed
                    XCTAssertGreaterThan(redBackdrop ? mean.r - mean.b : mean.b - mean.r, 8,
                                         "Glass obscures backdrop color: \(mean), \(detail)")
                    samples.append(mean); backdrops.append(RGB.mean(baseline))
                }
                glassSamples.append(samples); backdropSamples.append(backdrops)
                // A shared right capsule also paints the gap between its two
                // buttons. This location is outside either individual 44pt circle.
                let seam = CGRect(x: 329, y: y + 8, width: 2, height: 4)
                XCTAssertGreaterThan(RGB.mean(rendered.pixels(in: seam)).distance(RGB.mean(reference.pixels(in: seam))),
                                     5, "Missing continuous 88pt capsule: \(detail)")
                // The whole middle gap, top/bottom padding and outer corners
                // compare against the actual same-host background-only capture.
                let clearAreas = [CGRect(x: 74, y: y + 6, width: 196, height: 40),
                                  CGRect(x: 2, y: y + 1, width: 386, height: 2),
                                  CGRect(x: 2, y: rect.maxY - 5, width: 386, height: 4),
                                  CGRect(x: 2, y: rect.maxY + 1, width: 386, height: 4),
                                  CGRect(x: 2, y: y + 6, width: 8, height: 40),
                                  CGRect(x: 380, y: y + 6, width: 8, height: 40),
                                  CGRect(x: 17, y: y + 5, width: 3, height: 3),
                                  CGRect(x: 287, y: y + 5, width: 3, height: 3),
                                  CGRect(x: 370, y: y + 5, width: 3, height: 3)]
                for area in clearAreas {
                    let delta = zip(rendered.pixels(in: area), reference.pixels(in: area))
                        .map { $0.0.distance($0.1) }.max() ?? 0
                    XCTAssertLessThanOrEqual(delta, 4, "Unexpected header fill/shadow in \(area): \(detail)")
                }
            }
            XCTAssertEqual(glassSamples.count, 2)
            guard glassSamples.count == 2 else { continue }
            for index in 0..<3 {
                let response = glassSamples[0][index].distance(glassSamples[1][index])
                let backdropChange = backdropSamples[0][index].distance(backdropSamples[1][index])
                XCTAssertGreaterThan(Double(response), Double(backdropChange) * 0.12,
                                     "Glass must visibly transmit a changed backdrop: \(name), \(scheme)")
            }
        }
    }

    private func settle(_ host: UIViewController) async throws {
        for _ in 0..<15 {
            host.view.setNeedsLayout(); host.view.layoutIfNeeded()
            try await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    private func snapshot(_ host: UIViewController) throws -> Pixels {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1; format.opaque = true
        let image = UIGraphicsImageRenderer(bounds: host.view.bounds, format: format).image { _ in
            XCTAssertTrue(host.view.drawHierarchy(in: host.view.bounds, afterScreenUpdates: true))
        }
        return try rgba(image)
    }

    private struct RGB: CustomStringConvertible {
        let r: Int, g: Int, b: Int
        var description: String { "rgb(\(r),\(g),\(b))" }
        func distance(_ other: RGB) -> Int {
            max(abs(r - other.r), max(abs(g - other.g), abs(b - other.b)))
        }
        static func mean(_ values: [RGB]) -> RGB {
            let n = max(1, values.count)
            return RGB(r: values.reduce(0) { $0 + $1.r } / n,
                       g: values.reduce(0) { $0 + $1.g } / n,
                       b: values.reduce(0) { $0 + $1.b } / n)
        }
    }
    private struct Pixels {
        let bytes: [UInt8]
        let width: Int
        let height: Int
        func pixel(_ x: Int, _ y: Int) -> RGB {
            guard (0..<width).contains(x), (0..<height).contains(y) else {
                XCTFail("Pixel outside captured host: \(x),\(y) / \(width)x\(height)")
                return RGB(r: 0, g: 0, b: 0)
            }
            let offset = (y * width + x) * 4
            return RGB(r: Int(bytes[offset]), g: Int(bytes[offset + 1]), b: Int(bytes[offset + 2]))
        }
        func pixels(in rect: CGRect) -> [RGB] {
            var result: [RGB] = []
            for y in Int(rect.minY.rounded(.up))..<Int(rect.maxY.rounded(.down)) {
                for x in Int(rect.minX.rounded(.up))..<Int(rect.maxX.rounded(.down)) {
                    result.append(pixel(x, y))
                }
            }
            return result
        }
    }
    private func rgba(_ image: UIImage) throws -> Pixels {
        let cg = try XCTUnwrap(image.cgImage)
        var bytes = [UInt8](repeating: 0, count: cg.width * cg.height * 4)
        try bytes.withUnsafeMutableBytes { storage in
            // CGImage crop coordinates start at the image's upper-left. A
            // one-row bitmap has no vertical orientation ambiguity; append rows
            // explicitly in UIKit point order instead of guessing a CTM flip.
            for y in 0..<cg.height {
                let row = try XCTUnwrap(cg.cropping(to: CGRect(x: 0, y: y, width: cg.width, height: 1)))
                let context = try XCTUnwrap(CGContext(data: storage.baseAddress!.advanced(by: y * cg.width * 4),
                    width: cg.width, height: 1, bitsPerComponent: 8, bytesPerRow: cg.width * 4,
                    space: CGColorSpace(name: CGColorSpace.sRGB)!,
                    bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue))
                context.setBlendMode(.copy)
                context.draw(row, in: CGRect(x: 0, y: 0, width: cg.width, height: 1))
            }
        }
        return Pixels(bytes: bytes, width: cg.width, height: cg.height)
    }
}
