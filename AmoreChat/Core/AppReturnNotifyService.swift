//
//  AppReturnNotifyService.swift
//  AmoreChat
//
//  免 entitlements 方案：切到其他 App 后 1 秒弹 Time-Sensitive 本地通知，
//  点横幅立即回到本 App。全能签默认签名即可用，无需任何自定义权限。
//  （勾选「时间敏感通知」权限可穿透专注模式，未勾选则普通横幅）
//

import UIKit
import UserNotifications
import Combine

@MainActor
final class AppReturnNotifyService: ObservableObject {

    static let shared = AppReturnNotifyService()
    private static let enabledKey = "appReturn.notify.enabled"
    private static let notifyId = "appReturn.notify.bounce"

    /// 设置里的总开关
    @Published var isEnabled: Bool = UserDefaults.standard.bool(forKey: "appReturn.notify.enabled") {
        didSet {
            UserDefaults.standard.set(isEnabled, forKey: Self.enabledKey)
            if isEnabled { start() } else { stop() }
        }
    }

    /// 横幅文案，可在设置页做成可自定义
    var title = "回来继续聊呀 💕"
    var bodyText = "你刚走开，我还在这边等你。"
    /// 切走后多久弹横幅（秒）
    var delay: TimeInterval = 1.0

    private var observers: [NSObjectProtocol] = []
    private var graceUntil: Date = .distantPast

    private init() {}

    /// 与当前启用人设的「锁其他 App」同步（人设是唯一开关来源，B 方案免权限兜底）。
    /// 白名单为空时始终兜底；有白名单且私有 API 弹回可用时不启用（通知分不清打开了哪个 App，
    /// 避免打开白名单 App 误报）；私有权限未生效时启用兜底，此时打开白名单 App 也会弹通知。
    func syncWithPersonaLock(enabled: Bool, whitelist: [String] = [],
                             personaName: String = "TA",
                             privateBounceAvailable: Bool = false) {
        let name = personaName.trimmingCharacters(in: .whitespacesAndNewlines)
        title = "回来 AmoreChat"
        bodyText = "\(name.isEmpty ? "TA" : name) 锁了其他 App，点这里回到 AmoreChat。"
        let shouldEnable = enabled && (whitelist.isEmpty || !privateBounceAvailable)
        if isEnabled != shouldEnable {
            isEnabled = shouldEnable
        } else if shouldEnable {
            start()
        }
    }

    /// 临时放行：打开快捷指令、支付页等场景，N 秒内不弹通知（与私有 API 弹回共用放行窗口）。
    func allowExit(for seconds: TimeInterval = 60) {
        graceUntil = Date().addingTimeInterval(seconds)
        cancelPending()
    }

    func start() {
        guard observers.isEmpty else { return }
        // 通知代理由 AmoreNotifications 统一担任（前台横幅/点横幅回 App），不抢代理避免覆盖其处理。
        _ = AmoreNotifications.shared
        // 首次请求通知权限（弹系统授权框）
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }

        // 真正切到后台（打开别的 App）→ 定时弹通知
        observers.append(NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: nil
        ) { [weak self] _ in
            Task { @MainActor in self?.schedule() }
        }))

        // 回到本 App（点横幅或手动切回）→ 撤掉还没弹的
        observers.append(NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification, object: nil, queue: nil
        ) { [weak self] _ in
            Task { @MainActor in self?.cancelPending() }
        }))
    }

    func stop() {
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        observers.removeAll()
        cancelPending()
    }

    private func schedule() {
        guard isEnabled, Date() >= graceUntil else { return }
        cancelPending()
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = bodyText
        content.sound = .default
        // Time-Sensitive：穿透专注/勿扰（签名勾了时间敏感通知权限时生效）
        content.interruptionLevel = .timeSensitive
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: delay, repeats: false)
        let req = UNNotificationRequest(identifier: Self.notifyId, content: content, trigger: trigger)
        UNUserNotificationCenter.current().add(req)
    }

    private func cancelPending() {
        UNUserNotificationCenter.current()
            .removePendingNotificationRequests(withIdentifiers: [Self.notifyId])
        // 已回到本 App：顺手清掉已弹出的弹回横幅，不留残留通知。
        UNUserNotificationCenter.current()
            .removeDeliveredNotifications(withIdentifiers: [Self.notifyId])
    }
}

