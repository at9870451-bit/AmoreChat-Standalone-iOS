import AppIntents

/// 快捷指令动作「回到 AmoreChat」：只打开本 App，不锁其他 App（iOS 锁不了）。
struct OpenAmoreChatIntent: AppIntent {
    static var title: LocalizedStringResource = "回到 AmoreChat"
    static var description = IntentDescription("打开 AmoreChat。不会锁其他 App。")
    static var openAppWhenRun: Bool = true

    func perform() async throws -> some IntentResult {
        return .result()
    }
}

/// 快捷指令自动化回传「打开了哪个应用」。
/// openAppWhenRun=false：自动化触发时在后台记录，不打开 AmoreChat、不打断用户。
/// 用法：快捷指令→自动化→App→已打开（勾一个 App）→立即运行、关通知→
/// 新建空白自动化→搜 AmoreChat「记录打开了应用」→应用名填那个 App。
/// 一个自动化勾多个 App 时系统不告诉是哪个，所以想知道名字就一个 App 建一条。
struct ReportAppOpenedIntent: AppIntent {
    static var title: LocalizedStringResource = "记录打开了应用"
    static var description = IntentDescription("记录刚打开了哪个应用，供 AmoreChat 的其他应用检测查看。不会打开 AmoreChat。")
    static var openAppWhenRun: Bool = false

    @Parameter(title: "应用名")
    var appName: String

    static var parameterSummary: some ParameterSummary {
        Summary("记录打开了 \(\.$appName)")
    }

    func perform() async throws -> some IntentResult {
        let name = appName
        await MainActor.run {
            AppOpenReportStore.shared.recordOpened(appName: name, source: "快捷指令")
        }
        return .result()
    }
}

/// 快捷指令「App 已关闭」自动化回传：与打开记录配对算停留时长。
/// 用法同打开：自动化→App→已关闭（勾一个 App）→立即运行→「记录关闭了应用」填同名。
struct ReportAppClosedIntent: AppIntent {
    static var title: LocalizedStringResource = "记录关闭了应用"
    static var description = IntentDescription("记录刚关闭了哪个应用，与打开记录配对算停留时长。不会打开 AmoreChat。")
    static var openAppWhenRun: Bool = false

    @Parameter(title: "应用名")
    var appName: String

    static var parameterSummary: some ParameterSummary {
        Summary("记录关闭了 \(\.$appName)")
    }

    func perform() async throws -> some IntentResult {
        let name = appName
        await MainActor.run {
            AppOpenReportStore.shared.recordClosed(appName: name)
        }
        return .result()
    }
}

/// 其他自动化事件回传：专注模式开/关、连上某个 Wi-Fi/蓝牙设备、充电、睡眠等
/// 系统不直接给 App，只能建对应自动化触发时回传事件名（如「专注模式开」）。
struct ReportPhoneEventIntent: AppIntent {
    static var title: LocalizedStringResource = "记录手机事件"
    static var description = IntentDescription("记录一个手机事件（如专注模式开、连上家里 Wi-Fi），供其他应用检测查看。不会打开 AmoreChat。")
    static var openAppWhenRun: Bool = false

    @Parameter(title: "事件名")
    var eventName: String

    static var parameterSummary: some ParameterSummary {
        Summary("记录事件 \(\.$eventName)")
    }

    func perform() async throws -> some IntentResult {
        let name = eventName
        await MainActor.run {
            AppOpenReportStore.shared.recordEvent(name: name)
        }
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
