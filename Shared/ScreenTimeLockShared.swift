import Foundation

/// 屏幕时间锁 App：主 App 与三个扩展（Shield 配置 / Shield 动作 /
/// DeviceActivity 监控）共用的常量与锁屏文案。只依赖 Foundation，
/// 可安全编译进 Widget 等其他 target。
enum ScreenTimeLockShared {
    /// App Group：主 App 与三个扩展必须同组，锁屏文案与解锁时间靠它传递。
    /// 签名时主 App 和每个扩展的 entitlements 都要带这个组（见 docs/screen-time-lock/）。
    static let appGroupID = "group.app.amorechat.standalone"
    /// ManagedSettingsStore 命名：只清自己的 store，不动其他 App 的屏幕时间设置。
    static let storeName = "amore.appLock"
    /// DeviceActivity 监控名：到期由监控扩展清盾（主 App 被杀也能解）。
    static let activityName = "amore.appLock.expiry"

    static let copyKey = "amore.screenTimeLock.copy"
    static let whitelistKey = "amore.screenTimeLock.whitelist"

    /// 锁屏文案：AI 决定锁时由主 App 写入 App Group，Shield 配置扩展读出来显示。
    struct Copy: Codable, Equatable {
        var personaName: String
        /// AI 真写的惩罚标题（生成前为 nil，盾先用通用文案，生成后主 App 更新）。
        var title: String?
        /// AI 真写的惩罚正文。
        var body: String?
        var unlockAt: Date

        var shieldTitle: String { "\(personaName) 已锁定 iOS 应用" }

        var shieldSubtitle: String {
            let parts = [title, body]
                .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            if !parts.isEmpty { return parts.joined(separator: "\n") }
            return "锁定期内其他应用不可用，回到 AmoreChat 等倒计时结束。"
        }

        var isExpired: Bool { unlockAt <= Date() }
    }

    /// App Group 不可用（签名没带组）时退回标准 defaults：主 App 内仍能记，
    /// 但扩展读不到文案、盾显示通用文案——不崩、不假装生效。
    static var defaults: UserDefaults {
        UserDefaults(suiteName: appGroupID) ?? .standard
    }

    static var hasAppGroup: Bool {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupID) != nil
    }

    static func saveCopy(_ copy: Copy?) {
        let d = defaults
        if let copy, let data = try? JSONEncoder().encode(copy) {
            d.set(data, forKey: copyKey)
        } else {
            d.removeObject(forKey: copyKey)
        }
    }

    static func loadCopy() -> Copy? {
        guard let data = defaults.data(forKey: copyKey) else { return nil }
        return try? JSONDecoder().decode(Copy.self, from: data)
    }

    /// 纯判定（可单测）：只有 AI 已决定锁、未到期、且屏幕时间已授权才上盾。
    /// 打开「给 AI 锁手机权利」只是授权，presented=false 时绝不上盾。
    static func shouldShield(presented: Bool, unlockAt: Date?,
                             authorized: Bool, now: Date = Date()) -> Bool {
        guard presented, authorized, let unlockAt else { return false }
        return unlockAt > now
    }
}
