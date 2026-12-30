import AppIntents
import Foundation

/// 锁定期回前台判定（纯函数，可单测）：只有 AI 已决定锁且倒计时未到才返回。
/// 开关只是给 AI 权利、没在锁定期时一律不返回，不把「授权」变成「打开就锁」。
enum AppLockReturnGate {
    static func shouldReturn(unlockAt: Date?, now: Date = Date()) -> Bool {
        guard let unlockAt else { return false }
        return unlockAt > now
    }
}

/// 快捷指令动作「锁定期回到 AmoreChat」：灵动岛虚拟点击的系统内替代。
///
/// 为什么不能虚拟点击灵动岛/浏览器：灵动岛 Live Activity 由系统渲染，
/// App 在后台被挂起、读不到当前前台是哪个 App，iOS 也没有给第三方 App
/// 合成触摸（虚拟点击）的公开 API，Widget 扩展更不能在后台轮询或点击。
/// 能走通的只有系统自己的触发器：用户建「App 已打开」自动化，
/// 打开其他 App 时系统唤醒本动作；本动作先在后台判断是否处于 AI 决定
/// 的锁定期，是才请求系统把 AmoreChat 带回前台（ForegroundContinuableIntent），
/// 不是锁定期则什么都不做、不打断用户。
/// 注意：系统可能先弹确认才回前台（由 iOS 决定），不是无声虚拟点击，
/// 需真机验证自动化立即运行时是否直接回、还是要先点确认。
struct ReturnIfLockedIntent: ForegroundContinuableIntent {
    static var title: LocalizedStringResource = "锁定期回到 AmoreChat"
    static var description = IntentDescription(
        "配合「App 已打开」自动化：处于 AI 决定的锁定期时回到 AmoreChat，没在锁时不打断。")
    static var openAppWhenRun: Bool = false

    @Parameter(title: "应用名（可选）")
    var appName: String?

    @MainActor
    func perform() async throws -> some IntentResult {
        let name = (appName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty {
            AppOpenReportStore.shared.recordOpened(appName: name, source: "锁定期自动化")
        }
        // presented 由持久化锁状态恢复（含人设仍授权校验）；再按 unlockAt 判未过期。
        let state = AppLockCardState.shared
        if state.presented, AppLockReturnGate.shouldReturn(unlockAt: state.unlockAt) {
            throw needsToContinueInForegroundError()
        }
        return .result()
    }
}

/// 快捷指令动作「回到 AmoreChat」：只打开本 App。真锁其他 App 走屏幕时间盾（ScreenTimeLockService），本动作只是兜底回前台。
struct OpenAmoreChatIntent: AppIntent {
    static var title: LocalizedStringResource = "回到 AmoreChat"
    static var description = IntentDescription("打开 AmoreChat。")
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
