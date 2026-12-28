import SwiftUI
import UIKit
import XCTest
@testable import AmoreChatStandalone

@MainActor
final class AgentComposerLayoutTests: XCTestCase {
    private struct LayoutBackend: ChatBackend {
        let isConfigured = true
        let supportsThinking = true
        let supportsWebSearch = true
        func stream(messages: [ChatMessage], options: ChatOptions) async throws -> AsyncThrowingStream<BackendChunk, Error> {
            AsyncThrowingStream { $0.finish() }
        }
    }
    private final class Measurements { var frames: [String: CGRect] = [:] }
    private struct Canvas: View {
        let controller: ChatController
        let config: ThemeConfig
        let account: BackendAuthStore
        let measured: Measurements
        var bottom: CGFloat = 34
        var recording = false
        var body: some View {
            GeometryReader { _ in
                VStack(spacing: 0) {
                    Spacer(minLength: 0)
                    ComposerView(controller: controller, onVoiceModeEntered: {}, onSpeechStart: {}, onSpeechStop: {},
                                 speechInputActive: recording, speechPartial: recording ? "正在测试录音" : "",
                                 bottomSafeAreaInset: bottom, themeConfig: config,
                                 onLayoutChange: { measured.frames[$0] = $1 })
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { measured.frames["canvas"] = $0 }
            }
            .environment(account)
            .environment(\.dynamicTypeSize, .large)
            .environment(\.colorScheme, .light)
        }
    }
    @MainActor private struct Mounted {
        let host: UIHostingController<Canvas>
        let window: UIWindow
        let measured: Measurements
        func close() { window.isHidden = true; window.rootViewController = nil }
    }
    private func config(_ style: String? = nil, extra: String = "") throws -> ThemeConfig {
        let styleJSON = style.map { "\"strings\":{\"input_style\":\"\($0)\"}" } ?? "\"strings\":{}"
        let json = "{\(extra)\"operit\":{\(styleJSON)}}"
        let document = try XCTUnwrap(ThemeJSONValue.parse(Data(json.utf8)))
        return try XCTUnwrap(ThemeProtocol.decode(document)?.0).resolvingOperit()
    }
    private func controller(_ root: URL) async -> ChatController {
        let value = ChatController(archive: ChatArchive(root: root), backend: LayoutBackend())
        await value.load()
        value.draft = "真实编辑区"
        return value
    }
    private func mount(_ controller: ChatController, config: ThemeConfig, size: CGSize,
                       recording: Bool = false) async throws -> Mounted {
        let measured = Measurements()
        let host = UIHostingController(rootView: Canvas(controller: controller, config: config,
                                                        account: BackendAuthStore(), measured: measured, recording: recording))
        let window = UIWindow(frame: CGRect(origin: .zero, size: size))
        window.rootViewController = host
        host.additionalSafeAreaInsets = UIEdgeInsets(top: 8, left: size.width > 700 ? 44 : 0,
                                                     bottom: 0, right: size.width > 700 ? 44 : 0)
        window.makeKeyAndVisible()
        try await settle(host)
        return Mounted(host: host, window: window, measured: measured)
    }
    private func settle(_ host: UIViewController) async throws {
        for _ in 0..<12 {
            host.view.setNeedsLayout(); host.view.layoutIfNeeded()
            try await Task.sleep(nanoseconds: 10_000_000)
        }
    }
    private func frame(_ key: String, _ mounted: Mounted, file: StaticString = #filePath, line: UInt = #line) throws -> CGRect {
        let value = try XCTUnwrap(mounted.measured.frames[key], "Missing rendered \(key)", file: file, line: line)
        XCTAssertGreaterThan(value.width, 0, file: file, line: line)
        XCTAssertGreaterThan(value.height, 0, file: file, line: line)
        return value
    }
    private func inside(_ child: CGRect, _ parent: CGRect, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertGreaterThanOrEqual(child.minX, parent.minX - 1, file: file, line: line)
        XCTAssertGreaterThanOrEqual(child.minY, parent.minY - 1, file: file, line: line)
        XCTAssertLessThanOrEqual(child.maxX, parent.maxX + 1, file: file, line: line)
        XCTAssertLessThanOrEqual(child.maxY, parent.maxY + 1, file: file, line: line)
    }
    /// 单行胶囊：左 +、中间输入、右发送/停止/麦克风；无深度思考/智能搜索胶囊、无模型行。
    private func assertAgent(_ mounted: Mounted, textVisible: Bool = true, action: String = "send") throws {
        let canvas = try frame("canvas", mounted)
        for key in ["composer", "attach.toggle", action] {
            inside(try frame(key, mounted), canvas)
        }
        XCTAssertNil(mounted.measured.frames["modes"], "深度思考/智能搜索胶囊已移除")
        XCTAssertNil(mounted.measured.frames["mode.thinking"])
        XCTAssertNil(mounted.measured.frames["mode.search"])
        XCTAssertNil(mounted.measured.frames["model"])
        let attach = try frame("attach.toggle", mounted)
        let send = try frame(action, mounted)
        XCTAssertLessThanOrEqual(attach.maxX, send.minX + 1)
        XCTAssertEqual(attach.midY, send.midY, accuracy: 2)
        for key in ["attach.toggle", action] {
            let control = try frame(key, mounted)
            XCTAssertGreaterThanOrEqual(control.width, 44)
            XCTAssertGreaterThanOrEqual(control.height, 44)
        }
        if textVisible {
            let text = try frame("message", mounted)
            inside(text, canvas)
            XCTAssertLessThanOrEqual(attach.maxX, text.minX + 1)
            XCTAssertLessThanOrEqual(text.maxX, send.minX + 1)
        }
        XCTAssertGreaterThanOrEqual(canvas.maxY - send.maxY, 30)
    }

    func testAgentControlsVisibleAt320390AndLandscapeWidths() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let controller = await controller(root)
        for size in [CGSize(width: 320, height: 640), CGSize(width: 390, height: 844), CGSize(width: 844, height: 390)] {
            let mounted = try await mount(controller, config: config("agent"), size: size)
            defer { mounted.close() }
            try assertAgent(mounted)
            let text = try frame("message", mounted)
            let attach = try frame("attach.toggle", mounted)
            XCTAssertEqual(text.midY, attach.midY, accuracy: 2, "单行：输入与 + 同行")
            // Check the real UIKit text input as well as SwiftUI's rendered geometry.
            func inputs(_ view: UIView) -> [UIView] {
                (view is UITextField || view is UITextView ? [view] : []) + view.subviews.flatMap(inputs)
            }
            let native = inputs(mounted.host.view)
            XCTAssertFalse(native.isEmpty)
            for input in native { XCTAssertGreaterThan(input.bounds.width, 100) }
        }
    }

    func testDefaultOriginalAndColorOnlyLegacyGeometryRemainIdentical() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let controller = await controller(root)
        let legacy = "\"inputBar\":{\"radius\":37,\"paddingX\":23,\"bottomInset\":19},"
        let baselineConfig = try config(extra: legacy)
        let colorJSON = "{" + legacy + "\"operit\":{\"booleans\":{\"use_custom_colors\":true},\"ints\":{\"custom_primary_color\":-15654349}}}"
        let colorDocument = try XCTUnwrap(ThemeJSONValue.parse(Data(colorJSON.utf8)))
        let colorConfig = try XCTUnwrap(ThemeProtocol.decode(colorDocument)?.0).resolvingOperit()
        var frames: [[String: CGRect]] = []
        for value in [baselineConfig, try config("original", extra: legacy), colorConfig] {
            let mounted = try await mount(controller, config: value, size: CGSize(width: 390, height: 640))
            defer { mounted.close() }
            frames.append(mounted.measured.frames)
            XCTAssertNil(mounted.measured.frames["model"])
            XCTAssertEqual(try frame("message", mounted).midY,
                           try frame("attach.toggle", mounted).midY, accuracy: 2)
        }
        for candidate in frames.dropFirst() {
            for key in ["composer", "message", "attach.toggle", "send"] {
                let expected = try XCTUnwrap(frames[0][key])
                let actual = try XCTUnwrap(candidate[key])
                XCTAssertEqual(actual.minX, expected.minX, accuracy: 1, key)
                XCTAssertEqual(actual.minY, expected.minY, accuracy: 1, key)
                XCTAssertEqual(actual.width, expected.width, accuracy: 1, key)
                XCTAssertEqual(actual.height, expected.height, accuracy: 1, key)
            }
        }
    }

    func testAllStylesShareSingleLineRow() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let controller = await controller(root)
        let classic = try await mount(controller, config: config("classic"), size: CGSize(width: 390, height: 640))
        defer { classic.close() }
        let agent = try await mount(controller, config: config("agent"), size: CGSize(width: 390, height: 640))
        defer { agent.close() }
        let text = try frame("message", classic)
        let attach = try frame("attach.toggle", classic)
        XCTAssertEqual(text.midY, attach.midY, accuracy: 1)
        XCTAssertLessThan(text.maxX, attach.minX)
        XCTAssertNil(classic.measured.frames["model"])
        XCTAssertEqual(try frame("message", agent).midY,
                       try frame("attach.toggle", agent).midY, accuracy: 2, "agent 样式也单行")
        XCTAssertEqual(try frame("message", agent).width, text.width, accuracy: 1)
    }

    func testAgentRelayoutsForKeyboardSafeAreaMultilineAttachmentsAndGeneration() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let controller = await controller(root)
        controller.draft = Array(repeating: "多行编辑内容", count: 8).joined(separator: "\n")
        controller.attachments = [ChatAttachment(name: "fixture.txt", localURL: root.appendingPathComponent("fixture.txt"), type: "text/plain")]
        let mounted = try await mount(controller, config: config("agent"), size: CGSize(width: 390, height: 844))
        defer { mounted.close() }
        try assertAgent(mounted)
        inside(try frame("attachment.card", mounted), try frame("composer", mounted))
        let before = try frame("send", mounted)
        // A real hosting-controller safe-area change models UIKit's keyboard
        // layout-guide reduction and reflows the existing rendered hierarchy.
        mounted.host.additionalSafeAreaInsets.bottom = 300
        NotificationCenter.default.post(name: UIResponder.keyboardWillShowNotification, object: nil)
        try await settle(mounted.host)
        try assertAgent(mounted)
        let after = try frame("send", mounted)
        XCTAssertLessThan(after.maxY, before.maxY - 250)
        XCTAssertLessThan(try frame("canvas", mounted).height, 600)
        controller.isGenerating = true
        try await settle(mounted.host)
        try assertAgent(mounted, action: "stop")
        NotificationCenter.default.post(name: UIResponder.keyboardWillHideNotification, object: nil)
        controller.isGenerating = false
        mounted.host.additionalSafeAreaInsets.bottom = 0
        try await settle(mounted.host)
        XCTAssertEqual(try frame("send", mounted).maxY, before.maxY, accuracy: 1)
    }

    func testAgentRecordingKeepsModeAndActionTargetsVisible() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let controller = await controller(root)
        let mounted = try await mount(controller, config: config("agent"), size: CGSize(width: 320, height: 390), recording: true)
        defer { mounted.close() }
        try assertAgent(mounted, textVisible: false, action: "speech")
        inside(try frame("speech.hold", mounted), try frame("composer", mounted))
    }
}
