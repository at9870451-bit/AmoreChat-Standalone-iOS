import CoreGraphics
import ImageIO
import XCTest

/// Real RootView + normal ThemeCanvas/owned PNG, with only synthetic conversations.
/// No editor, debug presentation, geometry derived from the drawer transform, or CI hook.
final class DrawerBackgroundUITests: XCTestCase {
    private var app: XCUIApplication!
    private let teal = RGB(r: 24, g: 212, b: 193)
    private let orange = RGB(r: 255, g: 168, b: 57)

    override func setUp() {
        super.setUp()
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
    }
    override func tearDown() {
        app?.terminate()
        super.tearDown()
    }

    func testOwnedBackgroundReachesStatusBarAndDrawerPreviewInLightAndDark() throws {
        try assertRasterCoordinates()
        // Two fresh launches in one case; short history and in-process replies keep
        // this bounded (normally <3 minutes), without a network or appearance CI job.
        for appearance in ["light", "dark"] {
            try XCTContext.runActivity(named: "Real Root – \(appearance)") { _ in
                try verifyRoot(appearance: appearance)
            }
            app.terminate()
        }
    }

    private func verifyRoot(appearance: String) throws {
        app = XCUIApplication()
        app.launchArguments = ["--isolated-ui-test", "--drawer-background-ui-test",
                               "--drawer-background-appearance", appearance,
                               "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN",
                               "-standalone.appearance", appearance]
        app.launch()
        let header = app.buttons["root.sidebar.open"]
        XCTAssertTrue(header.waitForExistence(timeout: 15))
        let title = app.buttons["root.model.select"]
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        wait("Fixture theme applied after account bind", timeout: 6) {
            title.label == "背景验收 \(appearance)"
        }
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "背景回复"))
            .firstMatch.waitForExistence(timeout: 5), "The real transcript must contain the two-message fixture")
        XCTAssertFalse(app.keyboards.firstMatch.exists)

        // iOS 26 does not consistently expose SpringBoard's status-bar node
        // through an app query. Read actual UIWindow/UIStatusBarManager geometry
        // from the transparent, two-flag DEBUG probe instead of guessing an inset.
        let probe = app.descendants(matching: .any).matching(identifier: "drawer.background.windowMetrics").firstMatch
        XCTAssertTrue(probe.waitForExistence(timeout: 5))
        wait("Window geometry is available") { (probe.value as? String)?.contains("safeTop") == true }
        let raw = try XCTUnwrap(probe.value as? String)
        let metrics = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any])
        let screen = app.frame
        let safeTop = try XCTUnwrap(metrics["safeTop"] as? NSNumber).doubleValue
        let statusHeight = try XCTUnwrap(metrics["statusHeight"] as? NSNumber).doubleValue
        XCTAssertFalse(try XCTUnwrap(metrics["statusHidden"] as? Bool), "Status bar must remain visible")
        XCTAssertGreaterThan(statusHeight, 15)
        XCTAssertGreaterThan(safeTop, 15)
        XCTAssertEqual(try XCTUnwrap(metrics["width"] as? NSNumber).doubleValue, screen.width, accuracy: 1)
        XCTAssertEqual(try XCTUnwrap(metrics["height"] as? NSNumber).doubleValue, screen.height, accuracy: 1)
        let statusFrame = CGRect(x: screen.minX, y: screen.minY, width: screen.width, height: safeTop)
        let metricAttachment = XCTAttachment(string: raw)
        metricAttachment.name = "window-metrics-" + appearance
        metricAttachment.lifetime = .keepAlways; add(metricAttachment)
        XCTAssertEqual(screen.minY, 0, accuracy: 1)
        XCTAssertEqual(screen.minX, 0, accuracy: 1)
        assertBelowStatus(header, status: statusFrame)
        assertBelowStatus(title, status: statusFrame)

        // The quarter-width strip avoids the physical rounded-corner mask,
        // the time glyphs, and the central island. Several image bands distinguish
        // a wallpaper from a solid fill; points and screenshot both start at top-left.
        let top = CGRect(x: screen.minX + screen.width * 0.25, y: screen.minY + 12, width: 5,
                         height: min(20, statusFrame.maxY - screen.minY - 14))
        XCTAssertGreaterThan(top.height, 0)
        XCTAssertLessThan(top.maxY, statusFrame.maxY)
        let blank = CGRect(x: screen.maxX - 18, y: screen.minY + screen.height * 0.51,
                           width: 6, height: screen.height * 0.12)
        let closed = try capture("drawer-background-\(appearance)-closed")
        let closedTop = try assertPattern(closed, points: top, screen: screen, name: "closed status-bar outside")
        let closedBlank = try assertPattern(closed, points: blank, screen: screen, name: "closed blank transcript")

        // Use the existing window edge gesture, without setting sidebar state.
        pan(fromX: 0.018, toX: 0.76, y: 0.42)
        let close = app.buttons["root.sidebar.close"]
        XCTAssertTrue(close.waitForExistence(timeout: 5), "Left-edge pan must open the actual drawer")
        let search = app.buttons["sidebar.search"], settings = app.buttons["sidebar.settings"]
        // Transformed SwiftUI controls can have invalid AX activation points on
        // iOS 26. Wait for their real frames, then prove actions with screen taps.
        wait("Drawer controls settle inside the screen") {
            [search, settings, close].allSatisfy { self.visibleAndEnabled($0) }
                && close.frame.minX > screen.midX
        }
        assertBelowStatus(search, status: statusFrame)
        assertBelowStatus(settings, status: statusFrame)
        let session = app.buttons["sidebar.session.55555555-5555-4555-8555-555555555555"]
        XCTAssertTrue(visibleAndEnabled(session), "Only the synthetic session is shown on screen")

        // Measure the actual preview hit target, never reproduce sidebarWidth,
        // progress, scaleEffect, previewTop or any production layout formula.
        XCTAssertTrue(close.frame.contains(blank), "Blank sample must be inside the exposed chat preview: \(close.frame)")
        XCTAssertGreaterThan(close.frame.minX, screen.midX, "Drawer visibly translated the chat")
        XCTAssertGreaterThan(close.frame.width, 24)
        XCTAssertFalse(search.frame.intersects(blank))
        XCTAssertFalse(settings.frame.intersects(blank))
        let opened = try capture("drawer-background-\(appearance)-open")
        let openTop = try assertPattern(opened, points: top, screen: screen, name: "open status-bar outside")
        let openBlank = try assertPattern(opened, points: blank, screen: screen, name: "open right chat preview")
        assertSamePalette(closedTop, openTop, name: "status background survives opening")
        assertSamePalette(closedBlank, openBlank, name: "preview keeps the original theme colors")

        // Prove the visible search action with a real screen tap. AX hittability
        // can throw for transformed controls even when touch dispatch succeeds.
        tapVisible(search)
        let searchBack = app.buttons["history.search.back"]
        XCTAssertTrue(searchBack.waitForExistence(timeout: 5), "Drawer search opens the real search page")
        tapVisible(searchBack)
        wait("Search returns to the open drawer") { self.visibleAndEnabled(search) && self.visibleAndEnabled(close) }

        // Existing tap-to-close path, followed by a real keyboard/send round trip.
        tapVisible(close)
        wait("Drawer closes and restores header interaction") { !close.exists && self.visibleAndEnabled(header) }
        assertBelowStatus(header, status: statusFrame)
        assertBelowStatus(title, status: statusFrame)
        let reclosed = try capture("drawer-background-\(appearance)-reclosed")
        let restoredTop = try assertPattern(reclosed, points: top, screen: screen, name: "reclosed status-bar outside")
        let restoredBlank = try assertPattern(reclosed, points: blank, screen: screen, name: "reclosed blank transcript")
        assertSamePalette(closedTop, restoredTop, name: "status background restored")
        assertSamePalette(closedBlank, restoredBlank, name: "chat background restored")

        let field = app.descendants(matching: .any).matching(identifier: "composer.message").firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 4) && field.isEnabled)
        XCTAssertTrue(app.frame.contains(CGPoint(x: field.frame.midX, y: field.frame.midY)))
        field.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 4), "Composer accepts focus after closing")
        let prompt = "drawer \(appearance)"
        // Each injected key must reach the actual SwiftUI binding before the
        // next key is sent; do not mistake a queued AX value for lost input.
        var typed = ""
        for character in prompt {
            field.typeText(String(character))
            typed.append(character)
            let expected = typed
            wait("Composer publishes the typed prefix: \(expected)") {
                let current = self.app.descendants(matching: .any)
                    .matching(identifier: "composer.message").firstMatch
                return current.value as? String == expected
            }
        }
        XCTAssertEqual(field.value as? String, prompt)
        let send = app.buttons["composer.send"]
        XCTAssertTrue(send.waitForExistence(timeout: 4) && send.isEnabled)
        XCTAssertTrue(app.frame.contains(CGPoint(x: send.frame.midX, y: send.frame.midY)))
        send.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        // AppControllerFactory uses its existing UITestReplyBackend for this flag.
        let response = app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "用于模拟器验收的回复")).firstMatch
        XCTAssertTrue(response.waitForExistence(timeout: 8), "Sending after close must reach the local backend")
        XCTAssertNotEqual(field.value as? String, prompt, "The sent draft must clear")
        XCTAssertFalse(app.staticTexts["message.failureReason"].exists)
    }

    private func visibleAndEnabled(_ element: XCUIElement) -> Bool {
        guard element.exists, element.isEnabled else { return false }
        let frame = element.frame
        return frame.width > 1 && frame.height > 1
            && frame.midX.isFinite && frame.midY.isFinite
            && app.frame.contains(CGPoint(x: frame.midX, y: frame.midY))
    }
    private func tapVisible(_ element: XCUIElement,
                            file: StaticString = #filePath, line: UInt = #line) {
        guard visibleAndEnabled(element) else {
            XCTFail("Control has no enabled on-screen touch target: \(element.identifier)", file: file, line: line)
            return
        }
        let frame = element.frame, screen = app.frame
        app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: frame.midX - screen.minX, dy: frame.midY - screen.minY)).tap()
    }

    private func assertBelowStatus(_ element: XCUIElement, status: CGRect,
                                   file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(element.exists, file: file, line: line)
        XCTAssertGreaterThanOrEqual(element.frame.minY, status.maxY - 1,
                                   "\(element.identifier) overlaps the measured system status bar: \(element.frame), status: \(status)",
                                   file: file, line: line)
        XCTAssertTrue(app.frame.contains(element.frame), "Control stays on screen", file: file, line: line)
    }
    private func wait(_ reason: String, timeout: TimeInterval = 5, _ predicate: @escaping () -> Bool) {
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in predicate() }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: timeout), .completed, reason)
    }
    private func pan(fromX: CGFloat, toX: CGFloat, y: CGFloat) {
        app.coordinate(withNormalizedOffset: CGVector(dx: fromX, dy: y))
            .press(forDuration: 0.08,
                   thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: toX, dy: y)),
                   withVelocity: .slow, thenHoldForDuration: 0)
    }
    private func capture(_ name: String) throws -> Raster {
        let screenshot = app.screenshot()
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
        return try Raster(png: screenshot.pngRepresentation)
    }

    private struct RGB: Equatable {
        let r: Int, g: Int, b: Int
        func distance(_ other: RGB) -> Int {
            max(abs(r - other.r), max(abs(g - other.g), abs(b - other.b)))
        }
        func distanceFromSegment(_ start: RGB, _ end: RGB) -> Double {
            let dr = Double(end.r - start.r), dg = Double(end.g - start.g), db = Double(end.b - start.b)
            let lengthSquared = dr * dr + dg * dg + db * db
            guard lengthSquared > 0 else { return Double(distance(start)) }
            let projection = (Double(r - start.r) * dr + Double(g - start.g) * dg + Double(b - start.b) * db) / lengthSquared
            let t = min(1, max(0, projection))
            return max(abs(Double(r - start.r) - t * dr),
                       max(abs(Double(g - start.g) - t * dg), abs(Double(b - start.b) - t * db)))
        }
        static func mean(_ pixels: [RGB]) -> RGB {
            let count = max(1, pixels.count)
            return RGB(r: pixels.reduce(0) { $0 + $1.r } / count,
                       g: pixels.reduce(0) { $0 + $1.g } / count,
                       b: pixels.reduce(0) { $0 + $1.b } / count)
        }
    }
    private struct Palette { let teal: RGB, orange: RGB }

    @discardableResult
    private func assertPattern(_ raster: Raster, points: CGRect, screen: CGRect, name: String,
                               file: StaticString = #filePath, line: UInt = #line) throws -> Palette {
        let pixels = try raster.pixels(in: points, screen: screen)
        let tealPixels = pixels.filter { $0.distance(teal) <= 50 }
        let orangePixels = pixels.filter { $0.distance(orange) <= 50 }
        // Scaling the moving card interpolates stripe edges. Every such pixel
        // must stay on the known two-color segment, not just be nonblack.
        let wallpaperPixels = pixels.filter { $0.distanceFromSegment(teal, orange) <= 16 }
        let blackPixels = pixels.filter { max($0.r, max($0.g, $0.b)) < 40 }
        let count = Double(pixels.count)
        XCTAssertGreaterThan(count, 0, file: file, line: line)
        let report = "\(name): pointRect=\(points), PNG=\(raster.image.width)x\(raster.image.height), "
            + "teal=\(tealPixels.count)/\(pixels.count), orange=\(orangePixels.count)/\(pixels.count), "
            + "wallpaperIncludingInterpolation=\(wallpaperPixels.count)/\(pixels.count), "
            + "black=\(blackPixels.count)/\(pixels.count), mean=\(RGB.mean(pixels))"
        let detail = XCTAttachment(string: report)
        detail.name = name + "-pixels"; detail.lifetime = .keepAlways; add(detail)
        // A black overlay, light/dark default canvas or a solid status-bar color
        // cannot pass by merely being nonblack. BOTH known image colors must survive.
        XCTAssertGreaterThanOrEqual(Double(tealPixels.count) / count, 0.18, report, file: file, line: line)
        XCTAssertGreaterThanOrEqual(Double(orangePixels.count) / count, 0.18, report, file: file, line: line)
        XCTAssertGreaterThanOrEqual(Double(wallpaperPixels.count) / count, 0.98,
                                   report, file: file, line: line)
        XCTAssertLessThan(Double(blackPixels.count) / count, 0.03, report, file: file, line: line)
        return Palette(teal: RGB.mean(tealPixels), orange: RGB.mean(orangePixels))
    }
    private func assertSamePalette(_ first: Palette, _ second: Palette, name: String,
                                   file: StaticString = #filePath, line: UInt = #line) {
        // Compare observed clusters, allowing resampling at band edges. Never
        // assume that a scaled/translated preview has the same stripe phase.
        XCTAssertLessThanOrEqual(first.teal.distance(second.teal), 28, name, file: file, line: line)
        XCTAssertLessThanOrEqual(first.orange.distance(second.orange), 28, name, file: file, line: line)
    }

    private struct Raster {
        let image: CGImage
        private enum DecodeError: Error { case outOfBounds, transparentPixel }
        init(png: Data) throws {
            let source = try XCTUnwrap(CGImageSourceCreateWithData(png as CFData, nil))
            image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        }
        func pixels(in points: CGRect, screen: CGRect) throws -> [RGB] {
            guard screen.width > 0, screen.height > 0, points.width > 0, points.height > 0,
                  screen.contains(points) else { throw DecodeError.outOfBounds }
            let scaleX = CGFloat(image.width) / screen.width
            let scaleY = CGFloat(image.height) / screen.height
            let columns = min(3, max(1, Int(points.width * scaleX)))
            let rows = min(64, max(1, Int(points.height * scaleY)))
            var result: [RGB] = []
            result.reserveCapacity(columns * rows)
            for row in 0..<rows {
                for column in 0..<columns {
                    // XCUI points and CGImage crop rectangles both start at the
                    // upper-left of this portrait PNG. Convert each axis by its
                    // measured PNG/point scale; do NOT apply height-y here.
                    let x = Int(((points.minX - screen.minX) + points.width * (CGFloat(column) + 0.5) / CGFloat(columns)) * scaleX)
                    let y = Int(((points.minY - screen.minY) + points.height * (CGFloat(row) + 0.5) / CGFloat(rows)) * scaleY)
                    guard x >= 0, x < image.width, y >= 0, y < image.height else { throw DecodeError.outOfBounds }
                    let one = try XCTUnwrap(image.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)))
                    var rgba = [UInt8](repeating: 0, count: 4)
                    try rgba.withUnsafeMutableBytes { buffer in
                        let context = try XCTUnwrap(CGContext(data: buffer.baseAddress, width: 1, height: 1,
                            bitsPerComponent: 8, bytesPerRow: 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue))
                        context.setBlendMode(.copy)
                        // CGContext draws from a bottom-left origin. A 1x1 crop
                        // has one row, so no vertical flip or row-order ambiguity
                        // remains. Explicit 32-bit big-endian premultiplied-last
                        // makes bytes [R,G,B,A] on either simulator architecture.
                        context.draw(one, in: CGRect(x: 0, y: 0, width: 1, height: 1))
                    }
                    guard rgba[3] >= 250 else { throw DecodeError.transparentPixel }
                    result.append(RGB(r: Int(rgba[0]), g: Int(rgba[1]), b: Int(rgba[2])))
                }
            }
            return result
        }
    }

    private func assertRasterCoordinates() throws {
        // Independently encoded PNG scanlines: upper row teal, lower row orange.
        // Calibrate channel order AND top/bottom mapping before measuring the UI.
        let png = try XCTUnwrap(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAIAAAACCAYAAABytg0kAAAAFUlEQVR4nGOQuHLwPwgz/F9h+R+EAV/aCxejyn7yAAAAAElFTkSuQmCC"))
        let raster = try Raster(png: png)
        let screen = CGRect(x: 0, y: 0, width: 2, height: 2)
        XCTAssertEqual(try raster.pixels(in: CGRect(x: 0, y: 0, width: 2, height: 1), screen: screen), [teal, teal])
        XCTAssertEqual(try raster.pixels(in: CGRect(x: 0, y: 1, width: 2, height: 1), screen: screen), [orange, orange])
        // Calibrate interpolation independently: a blended stripe edge is valid,
        // while the former dark cover and plain white/gray canvases must fail.
        XCTAssertLessThan(RGB(r: 140, g: 190, b: 125).distanceFromSegment(teal, orange), 1)
        for solid in [RGB(r: 0, g: 0, b: 0), RGB(r: 30, g: 30, b: 30),
                      RGB(r: 128, g: 128, b: 128), RGB(r: 255, g: 255, b: 255)] {
            XCTAssertGreaterThan(solid.distanceFromSegment(teal, orange), 16)
        }
    }
}
