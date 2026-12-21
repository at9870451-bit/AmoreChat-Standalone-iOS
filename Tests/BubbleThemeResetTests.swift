import SwiftUI
import UIKit
import XCTest
@testable import AmoreChatStandalone

final class BubblePresentationTests: XCTestCase {
    func testOnlyPerimeterBlankLinesAreRemovedAndSourceIsUnchanged() {
        let source = "\r\n \t\r\n    indented\r\n\r\n```swift\n\nlet x = 1\n\n```\n\t\n"
        let visible = MessageBubblePresentation.visibleText(source)
        XCTAssertEqual(visible, "    indented\r\n\r\n```swift\n\nlet x = 1\n\n```")
        XCTAssertTrue(source.hasPrefix("\r\n")); XCTAssertTrue(source.hasSuffix("\n\t\n"))
        XCTAssertEqual(MessageBubblePresentation.visibleText("  hello  "), "  hello  ")
        XCTAssertEqual(MessageBubblePresentation.visibleText("\n\n \t\r\n"), "")
        XCTAssertEqual(MessageBubblePresentation.visibleText("你好\n\n世界"), "你好\n\n世界")
    }

    @MainActor func testUserBubbleEqualityIncludesThemeAndWidth() {
        var spring = ThemeConfig.Bubble(); spring.bg = "#C8102E"; spring.fg = "#FFE08A"
        let active = UserMessageBubble(source: "你好", maximumWidth: 200, bubble: spring)
        XCTAssertNotEqual(active, UserMessageBubble(source: "你好", maximumWidth: 200))
        XCTAssertNotEqual(active, UserMessageBubble(source: "你好", maximumWidth: 180, bubble: spring))
    }
}

@MainActor
final class BubbleThemeResetTests: XCTestCase {
    private final class Input: ObservableObject {
        @Published var bubble: ThemeConfig.Bubble?
        var rect = CGRect.zero
        init() {
            var spring = ThemeConfig.Bubble(); spring.bg = "#C8102E"; spring.fg = "#FFE08A"
            bubble = spring
        }
    }
    private struct Probe: View {
        @ObservedObject var input: Input
        var body: some View {
            UserMessageBubble(source: "你好 World", maximumWidth: 260, bubble: input.bubble)
                .equatable()
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { input.rect = $0 }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
    private func pixels(_ image: UIImage, rect: CGRect, matching: (Double, Double, Double) -> Bool) throws -> Int {
        let cg = try XCTUnwrap(image.cgImage)
        let scale = image.scale
        let crop = rect.applying(CGAffineTransform(scaleX: scale, y: scale)).integral
        let area = try XCTUnwrap(cg.cropping(to: crop))
        let width = area.width, height = area.height
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        return try bytes.withUnsafeMutableBytes { raw -> Int in
            let ctx = try XCTUnwrap(CGContext(data: raw.baseAddress, width: width, height: height,
                bitsPerComponent: 8, bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue))
            ctx.draw(area, in: CGRect(x: 0, y: 0, width: width, height: height))
            let b = raw.bindMemory(to: UInt8.self)
            return stride(from: 0, to: b.count, by: 4).filter { i in
                b[i+3] > 200 && matching(Double(b[i])/255, Double(b[i+1])/255, Double(b[i+2])/255)
            }.count
        }
    }
    func testThemedThenDefaultUserTextRemainsVisibleInDarkAndLight() async throws {
        for dark in [true, false] {
            let input = Input()
            let host = UIHostingController(rootView: Probe(input: input).preferredColorScheme(dark ? .dark : .light))
            host.overrideUserInterfaceStyle = dark ? .dark : .light
            let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 360, height: 240))
            window.overrideUserInterfaceStyle = host.overrideUserInterfaceStyle
            window.rootViewController = host; window.makeKeyAndVisible()
            defer { window.isHidden = true }
            func settle() async throws -> UIImage {
                for _ in 0..<24 {
                    host.view.setNeedsLayout(); host.view.layoutIfNeeded()
                    try await Task.sleep(nanoseconds: 10_000_000)
                }
                let format = UIGraphicsImageRendererFormat(); format.scale = 1
                return UIGraphicsImageRenderer(bounds: host.view.bounds, format: format).image { _ in
                    host.view.drawHierarchy(in: host.view.bounds, afterScreenUpdates: true)
                }
            }
            let themed = try await settle()
            XCTAssertGreaterThan(input.rect.width, 30)
            let gold = try pixels(themed, rect: input.rect) { r,g,b in r > 0.75 && g > 0.65 && b < 0.75 }
            XCTAssertGreaterThan(gold, 15, "Spring text must be painted, not just accessible")
            input.bubble = nil // Exactly the current row's explicit parameter after resetToDefault().
            let reset = try await settle()
            let textPixels = try pixels(reset, rect: input.rect) { r,g,b in
                dark ? min(r,g,b) > 0.7 : max(r,g,b) < 0.3
            }
            XCTAssertGreaterThan(textPixels, 15, "Default user text disappeared against gray bubble; dark=\(dark)")
            let attachment = XCTAttachment(image: reset); attachment.name = dark ? "default-user-dark" : "default-user-light"
            attachment.lifetime = .keepAlways; add(attachment)
            print("default user visible text pixels: dark=\(dark) themedGold=\(gold) resetText=\(textPixels)")
        }
    }
}
