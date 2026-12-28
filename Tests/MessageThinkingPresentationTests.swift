import XCTest
import SwiftUI
import UIKit
@testable import AmoreChatStandalone

@MainActor final class MessageThinkingPresentationTests: XCTestCase {
    func testOptedInStreamHasVisibleWaitingStateBeforeReasoningArrives() {
        var reply = ChatMessage(role: .assistant, content: "", thinkingRequested: true, status: .streaming)
        var state = MessageThinkingPresentation(message: reply, showProcess: true)
        XCTAssertTrue(state.visible)
        XCTAssertTrue(state.awaitingReasoning)
        XCTAssertFalse(state.hasReasoning)
        XCTAssertEqual(state.title, "正在思考…")
        reply.reasoning = "fixture thought"
        state = .init(message: reply, showProcess: true)
        XCTAssertTrue(state.visible); XCTAssertTrue(state.hasReasoning)
        reply.content = "fixture answer"
        reply.status = .complete; reply.reasoningDuration = 1.8
        state = .init(message: reply, showProcess: true)
        XCTAssertTrue(state.visible); XCTAssertFalse(state.awaitingReasoning)
        XCTAssertEqual(state.title, "已思考（用时 2 秒）")
    }
    func testMissingProviderReasoningIsLabeledWithoutInventingThoughts() {
        let reply = ChatMessage(role: .assistant, content: "answer only", thinkingRequested: true)
        let state = MessageThinkingPresentation(message: reply, showProcess: true)
        XCTAssertTrue(state.visible); XCTAssertFalse(state.hasReasoning)
        XCTAssertEqual(state.title, "思考已开启，模型未返回思考过程")
        XCTAssertNil(reply.reasoning)
    }
    func testOffRequestsAndThemeOptOutNeverRevealUnsolicitedReasoning() {
        var reply = ChatMessage(role: .assistant, content: "answer", reasoning: "unsolicited fixture", thinkingRequested: false)
        XCTAssertFalse(MessageThinkingPresentation(message: reply, showProcess: true).visible)
        reply.thinkingRequested = true
        XCTAssertFalse(MessageThinkingPresentation(message: reply, showProcess: false).visible)
        let user = ChatMessage(role: .user, content: "user", reasoning: "not assistant", thinkingRequested: true)
        XCTAssertFalse(MessageThinkingPresentation(message: user, showProcess: true).visible)
    }
    func testLegacyUsesItsOwnReasoningAndFailedStreamKeepsInterruptedState() {
        var legacy = ChatMessage(role: .assistant, content: "imported", reasoning: "original reasoning")
        XCTAssertTrue(MessageThinkingPresentation(message: legacy, showProcess: true).visible)
        legacy.reasoning = nil
        XCTAssertFalse(MessageThinkingPresentation(message: legacy, showProcess: true).visible)
        let failed = ChatMessage(role: .assistant, content: "", thinkingRequested: true, status: .failed)
        let state = MessageThinkingPresentation(message: failed, showProcess: true)
        XCTAssertTrue(state.visible); XCTAssertFalse(state.awaitingReasoning)
        XCTAssertEqual(state.title, "思考已中断")
    }
    private final class Measurement { var frame = CGRect.zero }
    private struct NativeProbe: View {
        let message: ChatMessage
        let show: Bool
        let measurement: Measurement
        var body: some View {
            VStack(alignment: .leading, spacing: 0) {
                MessageThinkingView(message: message, showProcess: show)
            }
            .frame(width: 320, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { measurement.frame = $0 }
        }
    }
    func testNativeComponentRendersHeaderAndTextInBothSchemes() async throws {
        let key = "standalone.reasoning.autoFold"
        let previous = UserDefaults.standard.object(forKey: key)
        UserDefaults.standard.set(false, forKey: key)
        defer {
            if let previous { UserDefaults.standard.set(previous, forKey: key) }
            else { UserDefaults.standard.removeObject(forKey: key) }
        }
        let reply = ChatMessage(role: .assistant, content: "answer", reasoning: "VISIBLE REASONING FIXTURE", thinkingRequested: true)
        for scheme in [ColorScheme.light, .dark] {
            var heights: [CGFloat] = []
            for show in [true, false] {
                let measured = Measurement()
                let host = UIHostingController(rootView: NativeProbe(message: reply, show: show, measurement: measured)
                    .environment(\.colorScheme, scheme).environment(\.dynamicTypeSize, .large))
                let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 600))
                window.rootViewController = host; window.makeKeyAndVisible()
                defer { window.isHidden = true }
                for _ in 0..<18 {
                    host.view.setNeedsLayout(); host.view.layoutIfNeeded()
                    try await Task.sleep(nanoseconds: 10_000_000)
                }
                heights.append(measured.frame.height)
                if show {
                    let screenshot = UIGraphicsImageRenderer(bounds: host.view.bounds).image { _ in
                        host.view.drawHierarchy(in: host.view.bounds, afterScreenUpdates: true)
                    }
                    let attachment = XCTAttachment(image: screenshot)
                    attachment.name = scheme == .dark ? "thinking-visible-dark" : "thinking-visible-light"
                    attachment.lifetime = .keepAlways; add(attachment)
                }
            }
            XCTAssertGreaterThan(heights[0], 60, "Expanded native reasoning must contain its header and original text")
            XCTAssertLessThan(heights[1], 1, "The explicit theme opt-out removes the whole reasoning block")
        }
    }
}
