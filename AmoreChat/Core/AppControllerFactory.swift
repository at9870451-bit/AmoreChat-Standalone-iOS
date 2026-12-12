import Foundation
#if DEBUG
import UIKit
#endif

@MainActor enum AppControllerFactory {
    static func make() -> ChatController {
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("--isolated-ui-test") {
            if arguments.contains("--import-folder-ui-test") { UITestDocuments.seedImportFolder() }
            let root = FileManager.default.temporaryDirectory
                .appendingPathComponent("ChatUITest-\(UUID().uuidString)", isDirectory: true)
            let archive = ChatArchive(root: root)
            if HeaderChromeUITestFixture.enabled {
                do { try HeaderChromeUITestFixture.seed(root: root) }
                catch { fatalError("Unable to seed isolated header fixture: \(error)") }
                return ChatController(archive: archive, backend: UITestReplyBackend(), injectedModelName: "顶栏验收")
            }
            if DrawerBackgroundUITestFixture.enabled {
                do { try DrawerBackgroundUITestFixture.seed(root: root) }
                catch { fatalError("Unable to seed isolated drawer wallpaper fixture: \(error)") }
                return ChatController(archive: archive, backend: UITestReplyBackend(), injectedModelName: "抽屉背景验收")
            }
            if ThemeCoverageUITestFixture.enabled {
                do { try ThemeCoverageUITestFixture.seed(root: root) }
                catch { fatalError("Unable to seed isolated theme coverage fixture: \(error)") }
                return ChatController(archive: archive, backend: UITestReplyBackend(), injectedModelName: "主题逐项验收")
            }
            if arguments.contains("--message-layout-ui-test") {
                do {
                    try MessageLayoutUITestFixture.seed(root: root)
                } catch {
                    fatalError("Unable to create message layout fixture: \(error)")
                }
                return ChatController(archive: archive, backend: UITestReplyBackend(), injectedModelName: "本机布局验收")
            }
            // These modes intentionally require the existing isolated flag: it also
            // bypasses auth/discovery, so no stored token or real API is involved.
            if arguments.contains("--interaction-ui-test") || arguments.contains("--long-history-ui-test") {
                let count = arguments.contains("--long-history-ui-test") ? 160 : 120
                do {
                    try InteractionUITestFixture.seed(root: root, count: count)
                } catch {
                    // Fail closed instead of falling back to the production archive.
                    fatalError("Unable to create temporary interaction fixture: \(error)")
                }
                return ChatController(archive: archive, backend: InteractionUITestBackend(),
                                      injectedModelName: "本机交互验收")
            }
            if arguments.contains("--stream-ui-test") {
                return ChatController(archive: archive, backend: UITestReplyBackend(), injectedModelName: "11")
            }
            return ChatController(archive: archive, backend: UnconfiguredBackend())
        }
        #endif
        return ChatController()
    }
}

#if DEBUG
/// Synthetic data only. IDs/dates stay stable across launches, but every archive
/// lives under a fresh temporary directory; never modify a real user's history.
@MainActor enum MessageLayoutUITestFixture {
    static func seed(root: URL) throws {
        let messages: [ChatMessage] = [
            ChatMessage(role: .assistant, content: "这是 AI 的短消息。", thinkingRequested: false),
            ChatMessage(role: .assistant, content: "同一侧连续消息也保留头像。", thinkingRequested: false),
            ChatMessage(role: .user, content: "这是用户消息。"),
            ChatMessage(role: .assistant, content: "这是 AI 的多行回复。\n第二行仍与内容列对齐。", thinkingRequested: false),
            ChatMessage(role: .user, content: "多行用户消息。\n头像在内容右边，与气泡顶部对齐。")
        ]
        let session = ChatSession(title: "消息布局验收", messages: messages)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try JSONEncoder().encode([session]).write(to: root.appendingPathComponent("sessions.json"), options: .atomic)
    }
    static func applyTheme() async {
        func avatar(_ tint: UIColor, _ symbol: String) -> Data {
            UIGraphicsImageRenderer(size: CGSize(width: 72, height: 72)).pngData { context in
                tint.setFill(); context.fill(CGRect(x: 0, y: 0, width: 72, height: 72))
                UIImage(systemName: symbol)?.withTintColor(.white, renderingMode: .alwaysOriginal)
                    .draw(in: CGRect(x: 16, y: 16, width: 40, height: 40))
            }
        }
        var library = ContextLibraryStore.shared.library
        library.selectedPersonaID = nil
        ContextLibraryStore.shared.replace(library)
        let manager = ThemeManager.shared
        guard let user = try? manager.saveOwned(avatar(.systemIndigo, "person.fill"), extension: "png"),
              let ai = try? manager.saveOwned(avatar(.systemTeal, "sparkles"), extension: "png") else { return }
        var values = OperitThemeValues()
        values.strings["chat_style"] = "bubble"
        values.strings["avatar_shape"] = "square"
        values.strings["custom_user_avatar_uri"] = user
        values.strings["custom_ai_avatar_uri"] = ai
        values.booleans["bubble_show_avatar"] = true
        values.booleans["show_user_name"] = false
        values.booleans["show_role_name"] = false
        _ = await manager.applyTarget(values.document(over: .object([:])), target: nil, scope: manager.resourceScope)
    }
}

private enum InteractionUITestFixture {
    static let sessionID = UUID(uuidString: "11111111-1111-4111-8111-111111111111")!

    static func seed(root: URL, count: Int) throws {
        let createdAt = Date(timeIntervalSince1970: 1_700_000_000)
        var messages: [ChatMessage] = []
        messages.reserveCapacity(count)
        for index in 0..<count {
            let number = String(format: "%03d", index + 1)
            let id = UUID(uuidString: String(format: "22222222-2222-4222-8222-%012d", index + 1))!
            let role: ChatRole = index.isMultiple(of: 2) ? .user : .assistant
            var content = role == .user
                ? "历史用户 \(number) · 本机交互验收，保留这条原始消息。"
                : "历史回复 \(number) · 离线合成内容，可用于滚动、抽屉与文字选择验收。"
            // Just four small code blocks at most, not pages of stress text.
            if role == .assistant && (index + 1).isMultiple(of: 40) {
                content += "\n\n```swift\nlet turn = \(index + 1)\nprint(turn)\n```"
            }
            messages.append(ChatMessage(id: id, role: role, content: content,
                                        thinkingRequested: false,
                                        createdAt: createdAt.addingTimeInterval(Double(index))))
        }
        let session = ChatSession(id: sessionID, title: "交互验收 · \(count) 条",
                                  createdAt: createdAt,
                                  updatedAt: createdAt.addingTimeInterval(Double(count)),
                                  messages: messages)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try encoder.encode([session]).write(to: root.appendingPathComponent("sessions.json"), options: .atomic)
    }
}

/// 40 independently delivered text chunks over ~2.8 seconds. Uses real suspensions
/// and the controller's normal buffering/publication path, not a single fake reply.
/// There is no transport, credential lookup, or special UI state injection.
private struct InteractionUITestBackend: ChatBackend {
    let isConfigured = true

    func stream(messages: [ChatMessage], options: ChatOptions) async throws -> AsyncThrowingStream<BackendChunk, Error> {
        let prompt = messages.last(where: { $0.role == .user })?.content ?? ""
        let chunks = ["交互回复开始。"]
            + (1...38).map { "分帧\($0) " }
            + ["\n交互回复完成：\(String(prompt.prefix(48)))"]
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let clock = ContinuousClock()
                    for chunk in chunks {
                        try Task.checkCancellation()
                        continuation.yield(.text(chunk))
                        try await clock.sleep(for: .milliseconds(prompt == "scroll interaction" ? 350 : 70))
                    }
                    continuation.finish()
                } catch { continuation.finish(throwing: error) }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

/// In-process fixture only, explicitly enabled by the isolated XCUI test.
private struct UITestReplyBackend: ChatBackend {
    let isConfigured = true
    let supportsThinking = true
    let supportsWebSearch = true

    func stream(messages: [ChatMessage], options: ChatOptions) async throws -> AsyncThrowingStream<BackendChunk, Error> {
        let prompt = messages.last?.content
        let hold = prompt == "stop fixture"
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let clock = ContinuousClock()
                    continuation.yield(.reasoning("仅供模拟器测试的思考内容。"))
                    if hold { try await clock.sleep(for: .seconds(30)) }
                    else { try await clock.sleep(for: .milliseconds(310)) }
                    if prompt == "options fixture" {
                        continuation.yield(.text("测试请求：思考\(options.deepThinking ? "开" : "关")／搜索\(options.webSearch ? "开" : "关")"))
                    } else {
                        continuation.yield(.text("这是用于模拟器验收的回复。"))
                    }
                    continuation.finish()
                } catch { continuation.finish(throwing: error) }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
#endif
