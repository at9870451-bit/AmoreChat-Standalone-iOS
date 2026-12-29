import AppIntents

/// 快捷指令动作「回到 AmoreChat」：在快捷指令自动化里选这个动作（或系统「打开 App → AmoreChat」），
/// 打开其他 App 时就会被拉回 AmoreChat。openAppWhenRun 让系统直接打开本 App。
struct OpenAmoreChatIntent: AppIntent {
    static var title: LocalizedStringResource = "回到 AmoreChat"
    static var description = IntentDescription("打开 AmoreChat。配合快捷指令自动化「打开其他 App 时」使用，可锁其他 App。")
    static var openAppWhenRun: Bool = true

    func perform() async throws -> some IntentResult {
        // 快捷指令自动化拉回：回前台后出惩罚卡片（人设锁开着才出）。
        await MainActor.run { AppLockCardState.shared.markPendingReturn() }
        return .result()
    }
}

struct AmoreChatShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: OpenAmoreChatIntent(),
            phrases: ["回到 \(.applicationName)", "打开 \(.applicationName)"],
            shortTitle: "回到 AmoreChat",
            systemImageName: "lock.fill")
    }
}
