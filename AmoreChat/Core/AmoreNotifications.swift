import Foundation
import Observation
import UserNotifications
#if canImport(ActivityKit)
import ActivityKit
#endif

/// 通知模式：本地通知 + 灵动岛 Live Activity。
/// 限制（iOS 系统决定）：灵动岛只在支持的机型（iPhone 14 Pro 及以后）显示，
/// 其他机型显示在锁屏；Live Activity 需用户在系统设置允许，单次最长约 8 小时
/// 后系统自动结束；App 被杀/后台时不能保证实时推送（无远程推送服务器时
/// 靠本地通知与打开 App 时更新）。通知需用户授权，拒绝后只能去系统设置开。
@MainActor
@Observable
final class AmoreNotifications: NSObject, UNUserNotificationCenterDelegate {
    static let shared = AmoreNotifications()
    static let enabledKey = "amore.notifications.enabled"

    static let askedKey = "amore.notifications.asked"
    /// 灵动岛/通知模式默认开启：从未设置过时为 true，用户手动关过则尊重关闭。
    var enabled: Bool {
        get {
            if UserDefaults.standard.object(forKey: Self.enabledKey) == nil { return true }
            return UserDefaults.standard.bool(forKey: Self.enabledKey)
        }
        set { UserDefaults.standard.set(newValue, forKey: Self.enabledKey) }
    }

    /// 首次启动默认开启：请求授权并启动灵动岛；之后尊重用户开关，不反复弹授权。
    func enableByDefaultIfNeeded(personaName: String) async {
        guard !UserDefaults.standard.bool(forKey: Self.askedKey) else {
            if enabled {
                startOrUpdateActivity(personaName: personaName,
                                      title: "AmoreChat",
                                      message: "TA 的新动态会出现在这里")
            }
            return
        }
        UserDefaults.standard.set(true, forKey: Self.askedKey)
        _ = await enable(personaName: personaName)
    }
    var authorizationDenied = false
    #if canImport(ActivityKit)
    private var activity: Activity<AmoreActivityAttributes>?
    #endif

    private override init() {
        super.init()
        UNUserNotificationCenter.current().delegate = self
    }

    /// 开启：请求通知授权 + 启动灵动岛。返回是否真的开启。
    func enable(personaName: String) async -> Bool {
        let center = UNUserNotificationCenter.current()
        let granted = (try? await center.requestAuthorization(
            options: [.alert, .badge, .sound])) ?? false
        authorizationDenied = !granted
        enabled = granted
        if granted {
            startOrUpdateActivity(personaName: personaName,
                                  title: "通知模式已开启",
                                  message: "TA 的新动态会出现在这里")
            notify(title: "AmoreChat 通知模式已开启",
                   body: "自主模式新动态、AI 回复完成会通知你，灵动岛同步显示。")
        }
        return granted
    }

    func disable() {
        UserDefaults.standard.set(true, forKey: Self.askedKey)
        enabled = false
        #if canImport(ActivityKit)
        let current = activity
        activity = nil
        Task { await current?.end(nil, dismissalPolicy: .immediate) }
        #endif
    }

    /// 发一条本地通知并同步更新灵动岛；未开启时什么都不做。
    func notify(title: String, body: String, personaName: String = "TA") {
        guard enabled else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = String(body.prefix(180))
        content.sound = .default
        let request = UNNotificationRequest(
            identifier: "amore-\(UUID().uuidString)", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
        startOrUpdateActivity(personaName: personaName, title: title, message: body)
    }

    /// 只更新已有的 Live Activity（灵动岛/锁屏显示最近打开的应用），不新建、不发通知。
    func updateActivityOnly(title: String, message: String) {
        #if canImport(ActivityKit)
        guard enabled else { return }
        let state = AmoreActivityAttributes.ContentState(
            title: String(title.prefix(40)),
            message: String(message.prefix(90)),
            updatedAt: .now)
        let content = ActivityContent(state: state,
                                      staleDate: Date.now.addingTimeInterval(8 * 3600))
        for running in Activity<AmoreActivityAttributes>.activities {
            Task { await running.update(content) }
        }
        #endif
    }

    private func startOrUpdateActivity(personaName: String, title: String, message: String) {
        #if canImport(ActivityKit)
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        let state = AmoreActivityAttributes.ContentState(
            title: String(title.prefix(40)),
            message: String(message.prefix(90)),
            updatedAt: .now)
        let content = ActivityContent(state: state,
                                      staleDate: Date.now.addingTimeInterval(8 * 3600))
        if let activity {
            Task { await activity.update(content) }
        } else {
            activity = try? Activity.request(
                attributes: AmoreActivityAttributes(personaName: personaName),
                content: content, pushType: nil)
        }
        #endif
    }

    // B 版探针横幅被点：记下点击时刻供推断结算（点横幅回来）。
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        if response.notification.request.identifier == AppInferenceStore.probeIdentifier {
            await AppInferenceStore.shared.noteProbeTapped()
        }
    }

    // 前台也弹横幅（通知模式开启时）。
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .sound, .list]
    }

}

/// AI 想检查小手机的同意门：弹窗同意才放行，拒绝/超时不给看。
@MainActor
@Observable
final class PhoneAccessGate {
    static let shared = PhoneAccessGate()
    var pendingPersonaName: String?
    private var continuation: CheckedContinuation<Bool, Never>?

    /// 请求查看小手机，挂起等用户在弹窗里点同意/拒绝。
    func request(personaName: String) async -> Bool {
        if continuation != nil { return false }
        pendingPersonaName = personaName
        return await withCheckedContinuation { continuation = $0 }
    }

    func resolve(approved: Bool) {
        pendingPersonaName = nil
        continuation?.resume(returning: approved)
        continuation = nil
    }

    /// AI 回复里是否在请求查看/检查小手机。
    static func wantsPhoneAccess(_ text: String) -> Bool {
        let keywords = ["看看你的小手机", "看你的小手机", "检查你的小手机", "查你的小手机",
                        "翻你的小手机", "看看小手机", "检查小手机", "查小手机",
                        "翻小手机", "让我看看你的手机", "检查你的手机", "查你的手机",
                        "查我小手机", "查我的小手机", "看我小手机", "看我的小手机",
                        "小手机给我看", "手机给我看", "手机给我看看", "把手机给我",
                        "翻你手机", "查你手机", "看你手机"]
        return keywords.contains { text.contains($0) }
    }

    /// 同意后给 AI 的小手机摘要（只含标题/条数，不含专属空间原文）。
    static func phoneSummary() -> String {
        let phone = PhoneSpaceStore.shared.data
        let local = MiniPhoneLocalStore.shared.data
        var parts: [String] = []
        parts.append("日记 \(phone.diary.count) 条"
            + (phone.diary.first.map { "，最新「\($0.title)」" } ?? ""))
        let openTodos = phone.todos.filter { !$0.done }.map(\.title)
        parts.append("待办未完成 \(openTodos.count) 项"
            + (openTodos.isEmpty ? "" : "：\(openTodos.prefix(5).joined(separator: "、"))"))
        parts.append("任务 \(local.tasks.filter { !$0.done }.count) 项未完成")
        parts.append("收藏 \(local.favorites.count) 条，记忆墙 \(local.memoryNotes.count) 条")
        parts.append("钱包流水 \(local.wallet.count) 笔")
        return parts.joined(separator: "；")
    }
}
