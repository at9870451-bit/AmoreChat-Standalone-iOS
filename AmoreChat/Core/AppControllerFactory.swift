import Foundation

@MainActor enum AppControllerFactory {
    static func make() -> ChatController {
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("--isolated-ui-test") {
            if arguments.contains("--import-folder-ui-test") { UITestDocuments.seedImportFolder() }
            let root = FileManager.default.temporaryDirectory
                .appendingPathComponent("ChatUITest-\(UUID().uuidString)", isDirectory: true)
            let archive = ChatArchive(root: root)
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
