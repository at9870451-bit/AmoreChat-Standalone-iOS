import SwiftUI
import UIKit
import XCTest
@testable import AmoreChatStandalone

@MainActor
final class MessageAvatarLayoutTests: XCTestCase {
    private final class Input: ObservableObject {
        @Published var user = true
        @Published var avatar = true
        @Published var wide = false
        @Published var width: CGFloat = 320
        @Published var text = "短消息"
        var avatarFrame = CGRect.zero
        var bubbleFrame = CGRect.zero
        var rowFrame = CGRect.zero
    }
    private struct Probe: View {
        @ObservedObject var input: Input
        private var layout: MessageAvatarLayout {
            .init(user: input.user, showAvatar: input.avatar, wide: input.wide)
        }
        var body: some View {
            MessageAvatarRow(layout: layout, columnWidth: input.width) {
                Group {
                    if input.user {
                        UserMessageBubble(source: input.text,
                            maximumWidth: min(layout.bodyMaximumWidth(in: input.width), input.width * 0.78))
                    } else {
                        RichTextView(source: input.text, isStreaming: false)
                    }
                }
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { input.bubbleFrame = $0 }
            } avatar: {
                Rectangle().fill(.red)
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { input.avatarFrame = $0 }
            }
            .frame(width: input.width)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { input.rowFrame = $0 }
            .environment(\.dynamicTypeSize, .large)
        }
    }
    func testRealMessageBodiesSitBesideTheirAvatarsWithoutOverflow() async throws {
        let input = Input()
        let host = UIHostingController(rootView: Probe(input: input))
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 850, height: 1700))
        window.rootViewController = host; window.makeKeyAndVisible()
        defer { window.isHidden = true }
        func settle() async throws {
            for _ in 0..<20 {
                host.view.setNeedsLayout(); host.view.layoutIfNeeded()
                try await Task.sleep(nanoseconds: 10_000_000)
            }
        }
        for user in [true, false] {
            input.user = user; input.avatar = true
            for width in [CGFloat(240), 320, 700] {
                input.width = width
                for source in ["短消息", "多行消息\n第二行", String(repeating: "长文本 width ", count: 45)] {
                    input.text = source; try await settle()
                    XCTAssertEqual(input.avatarFrame.width, 36, accuracy: 1)
                    XCTAssertEqual(input.avatarFrame.height, 36, accuracy: 1)
                    XCTAssertEqual(input.avatarFrame.minY, input.bubbleFrame.minY, accuracy: 1,
                                   "Avatar must align to the message body, never a separate identity row")
                    if user {
                        XCTAssertEqual(input.avatarFrame.maxX, input.rowFrame.maxX, accuracy: 1)
                        XCTAssertEqual(input.avatarFrame.minX - input.bubbleFrame.maxX, 8, accuracy: 1)
                    } else {
                        XCTAssertEqual(input.avatarFrame.minX, input.rowFrame.minX, accuracy: 1)
                        XCTAssertEqual(input.bubbleFrame.minX - input.avatarFrame.maxX, 8, accuracy: 1)
                    }
                    XCTAssertGreaterThan(input.bubbleFrame.width, 10)
                    XCTAssertGreaterThanOrEqual(input.bubbleFrame.minX + 1, input.rowFrame.minX)
                    XCTAssertLessThanOrEqual(input.bubbleFrame.maxX, input.rowFrame.maxX + 1)
                }
            }
        }
        input.avatar = false; input.user = true; input.width = 320; input.text = "没有头像"
        try await settle()
        XCTAssertEqual(input.bubbleFrame.maxX, input.rowFrame.maxX, accuracy: 1)
        input.user = false; try await settle()
        XCTAssertEqual(input.bubbleFrame.minX, input.rowFrame.minX, accuracy: 1)
    }
    func testOnlyVisibleAvatarsReserveColumnSpaceAndCustomCursorAvatarWorks() {
        for width in [CGFloat(180), 240, 390, 780] {
            for user in [true, false] {
                let normal = MessageAvatarLayout(user: user, showAvatar: false, wide: false)
                let avatar = MessageAvatarLayout(user: user, showAvatar: true, wide: false)
                XCTAssertEqual(normal.bodyMaximumWidth(in: width) - avatar.bodyMaximumWidth(in: width), 44)
            }
        }
        var values = OperitThemeValues()
        XCTAssertFalse(values.messageShowsAvatar(user: true))
        values.strings["custom_user_avatar_uri"] = "operitasset://local/user.png"
        XCTAssertTrue(values.messageShowsAvatar(user: true))
        XCTAssertFalse(values.messageShowsAvatar(user: false))
        values.strings["custom_ai_avatar_uri"] = "operitasset://local/ai.png"
        XCTAssertTrue(values.messageShowsAvatar(user: false))
        values.booleans["bubble_show_avatar"] = false
        XCTAssertFalse(values.messageShowsAvatar(user: true)); XCTAssertFalse(values.messageShowsAvatar(user: false))
    }
}
