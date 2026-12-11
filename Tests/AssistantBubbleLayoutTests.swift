import SwiftUI
import UIKit
import XCTest
@testable import AmoreChatStandalone

@MainActor
final class AssistantBubbleLayoutTests: XCTestCase {
    private final class Input: ObservableObject {
        @Published var text = "W"
        @Published var column: CGFloat = 320
        @Published var ratio = 0.8
        @Published var padding = 10.0
        @Published var streaming = false
        var measured = CGSize.zero
    }
    private struct Probe: View {
        @ObservedObject var input: Input
        var body: some View {
            var skin = ThemeConfig.Bubble()
            skin.paddingX = input.padding; skin.paddingY = 4
            skin.maxWidthRatio = input.ratio
            return VStack(alignment: .leading) {
                Text("已思考（用时 123 秒）")
                RichTextView(source: input.text, isStreaming: input.streaming, assistantBubble: skin)
                    .onGeometryChange(for: CGSize.self) { $0.size } action: { input.measured = $0 }
                HStack { Text("复制"); Spacer(); Text("重新生成") }
            }
            .frame(width: input.column, alignment: .leading)
            .environment(\.dynamicTypeSize, .large)
        }
    }
    func testPaintedBodyFollowsTextAndActualColumn() async throws {
        let input = Input()
        let host = UIHostingController(rootView: Probe(input: input))
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 850, height: 1400))
        window.rootViewController = host; window.makeKeyAndVisible()
        defer { window.isHidden = true }
        func settle() async throws -> CGSize {
            for _ in 0..<24 {
                host.view.setNeedsLayout(); host.view.layoutIfNeeded()
                try await Task.sleep(nanoseconds: 10_000_000)
            }
            return input.measured
        }
        let one = try await settle()
        XCTAssertGreaterThan(one.width, 20); XCTAssertLessThan(one.width, 100)
        input.padding = 18
        let padded = try await settle()
        XCTAssertEqual(padded.width - one.width, 16, accuracy: 1)
        input.padding = 10; input.streaming = true
        var previous = one.width
        for text in ["WW", "WWW", "WWWW"] {
            input.text = text
            let size = try await settle()
            XCTAssertGreaterThan(size.width, previous); previous = size.width
        }
        input.streaming = false; input.text = "WWWW\nW"
        let lines = try await settle()
        XCTAssertEqual(lines.width, previous, accuracy: 2); XCTAssertGreaterThan(lines.height, padded.height)
        input.text = String(repeating: "width ", count: 100)
        let phone = try await settle()
        XCTAssertLessThanOrEqual(phone.width, 257); XCTAssertGreaterThan(phone.width, 200)
        input.column = 760; input.ratio = 0.9
        let wide = try await settle()
        XCTAssertGreaterThan(wide.width, 600); XCTAssertLessThanOrEqual(wide.width, 685)
        XCTAssertLessThan(wide.height, phone.height)
        input.column = 240; input.ratio = 0.65
        input.text = "| Header A | Header B | Header C | Header D |\n| --- | --- | --- | --- |\n| one | two | three | four |"
        let table = try await settle()
        XCTAssertGreaterThan(table.width, 100); XCTAssertLessThanOrEqual(table.width, 157)
        input.text = "**W**"
        let rendered = try await settle()
        XCTAssertGreaterThan(rendered.width, 20); XCTAssertLessThan(rendered.width, one.width + 7)
        input.column = 320; input.ratio = 0.91; input.padding = 12
        input.text = "你好！有什么我可以帮你的吗？"
        let greeting = try await settle()
        for outside in ["\n\n", "\r\n \t\r\n", "\n\n\n\n"] {
            input.text = outside + "你好！有什么我可以帮你的吗？" + outside
            let normalized = try await settle()
            XCTAssertEqual(normalized.width, greeting.width, accuracy: 1)
            XCTAssertEqual(normalized.height, greeting.height, accuracy: 1,
                           "Leading/trailing empty model lines must not leave a tall painted bubble")
        }
        input.streaming = true
        input.text = "\n\n你好！"
        let streamed = try await settle()
        XCTAssertLessThanOrEqual(streamed.height, greeting.height + 1)
        XCTAssertLessThan(streamed.width, greeting.width)
        print("assistant bubble simulator dimensions: short=\(one) padded=\(padded) multi=\(lines) phone=\(phone) wide=\(wide) table=\(table) Markdown=\(rendered) greeting=\(greeting) streamedTrimmed=\(streamed)")
    }
}
