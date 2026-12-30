import Combine
import DeviceActivity
import FamilyControls
import Foundation
import ManagedSettings

/// 屏幕时间真锁其他 App（FamilyControls + ManagedSettings）：
/// - 授权：AuthorizationCenter .individual（本机自用，系统弹 Face ID/密码确认，
///   设置里出现「屏幕时间访问限制」开关）。没授权绝不上盾，只锁 AmoreChat 内锁卡。
/// - 上盾：只有 AI 自己决定锁（AppLockCardState.present）才调用 applyShield，
///   打开人设权利开关不触发。盾 = 全部应用类别 + 全部网站类别，
///   例外是用户在系统选择器里勾的白名单（电话/设置等系统应用本就盾不了）。
/// - 清盾：解锁/到期/关授权/删人设都走 clearShield；主 App 被杀时
///   DeviceActivity 监控扩展在到期时清盾，盾不会无限期挂着。
/// 前提：签名 entitlements 带 com.apple.developer.family-controls + App Group，
/// 否则授权请求会失败并在此显示原因（见 docs/screen-time-lock/README.md）。
@MainActor
final class ScreenTimeLockService: ObservableObject {
    static let shared = ScreenTimeLockService()

    @Published private(set) var authorizationStatus: AuthorizationStatus
    /// 白名单：锁定期仍可用的应用/网站（系统选择器勾选，令牌不透明、读不到名字）。
    @Published var whitelist = FamilyActivitySelection() {
        didSet { persistWhitelist() }
    }
    @Published private(set) var isShieldApplied = false
    @Published private(set) var lastError: String?

    private let store = ManagedSettingsStore(
        named: ManagedSettingsStore.Name(ScreenTimeLockShared.storeName))
    private let activityCenter = DeviceActivityCenter()

    var isAuthorized: Bool { authorizationStatus == .approved }

    var statusText: String {
        switch authorizationStatus {
        case .approved:
            return isShieldApplied
                ? "屏幕时间已授权，盾已上：其他应用打开即被锁屏拦下。"
                : "屏幕时间已授权。AI 决定锁时自动盾住其他应用，解锁自动清除。"
        case .denied:
            return "屏幕时间授权被拒绝：只能锁 AmoreChat 内。到系统设置 → AmoreChat → "
                + "屏幕时间访问限制打开，或点下面重新请求。"
        case .notDetermined:
            return "还没请求屏幕时间授权：现在 AI 决定锁也只能锁 AmoreChat 内，"
                + "其他应用锁不了。点下面授权后才能真锁。"
        @unknown default:
            return "屏幕时间授权状态未知。"
        }
    }

    private init() {
        authorizationStatus = AuthorizationCenter.shared.authorizationStatus
        if let data = ScreenTimeLockShared.defaults.data(forKey: ScreenTimeLockShared.whitelistKey),
           let saved = try? JSONDecoder().decode(FamilyActivitySelection.self, from: data) {
            whitelist = saved
        }
    }

    func refreshStatus() {
        authorizationStatus = AuthorizationCenter.shared.authorizationStatus
        // 授权被系统设置里关掉时令牌作废、盾由系统撤下，同步本地状态。
        if !isAuthorized { isShieldApplied = false }
    }

    /// 请求屏幕时间授权（.individual 本机自用）。必须由用户点按钮触发，不自动弹。
    func requestAuthorization() async {
        do {
            try await AuthorizationCenter.shared.requestAuthorization(for: .individual)
            lastError = nil
        } catch {
            lastError = "授权失败：\(error.localizedDescription)。"
                + "若提示 entitlement/权限问题，是签名没带 family-controls，见签名说明。"
        }
        refreshStatus()
    }

    /// AI 决定锁时上盾。未授权返回 false 且不上盾（锁卡照常显示，不假装锁了其他 App）。
    @discardableResult
    func applyShield(personaName: String, title: String?, body: String?,
                     unlockAt: Date) -> Bool {
        refreshStatus()
        guard ScreenTimeLockShared.shouldShield(
            presented: true, unlockAt: unlockAt, authorized: isAuthorized) else {
            if !isAuthorized {
                lastError = "未授权屏幕时间，其他应用没锁上（只锁 AmoreChat 内）。"
            }
            return false
        }
        ScreenTimeLockShared.saveCopy(.init(
            personaName: personaName, title: title, body: body, unlockAt: unlockAt))
        // 全部类别上盾，白名单例外；不按单个应用盾，避免漏掉没勾的应用。
        store.shield.applications = nil
        store.shield.webDomains = nil
        store.shield.applicationCategories = .all(except: whitelist.applicationTokens)
        store.shield.webDomainCategories = .all(except: whitelist.webDomainTokens)
        isShieldApplied = true
        lastError = nil
        scheduleExpiryClear(unlockAt: unlockAt)
        return true
    }

    /// AI 文案生成后更新锁屏文案（盾已上时扩展下次显示即读到新文案）。
    func updateCopy(personaName: String, title: String?, body: String?, unlockAt: Date) {
        guard isShieldApplied else { return }
        ScreenTimeLockShared.saveCopy(.init(
            personaName: personaName, title: title, body: body, unlockAt: unlockAt))
    }

    /// 解锁清除：到期/关授权/删人设/AI 解锁都走这里，盾与文案一起清。
    func clearShield() {
        store.clearAllSettings()
        activityCenter.stopMonitoring(
            [DeviceActivityName(ScreenTimeLockShared.activityName)])
        ScreenTimeLockShared.saveCopy(nil)
        isShieldApplied = false
    }

    /// 到期自动清盾的兜底：DeviceActivity 监控扩展 intervalDidEnd 清盾。
    /// 系统要求监控区间至少 15 分钟，锁期只有 10 分钟，故区间取
    /// [unlockAt-15分钟, unlockAt]；若系统拒绝过去的开始时间，退回
    /// [现在, unlockAt+5分钟]（最迟晚 5 分钟清，主 App 前台到期会先清）。
    private func scheduleExpiryClear(unlockAt: Date) {
        let name = DeviceActivityName(ScreenTimeLockShared.activityName)
        let cal = Calendar.current
        func components(_ date: Date) -> DateComponents {
            cal.dateComponents([.hour, .minute, .second], from: date)
        }
        let primary = DeviceActivitySchedule(
            intervalStart: components(unlockAt.addingTimeInterval(-15 * 60)),
            intervalEnd: components(unlockAt),
            repeats: false)
        do {
            try activityCenter.startMonitoring(name, during: primary)
            return
        } catch {
            let fallback = DeviceActivitySchedule(
                intervalStart: components(Date()),
                intervalEnd: components(unlockAt.addingTimeInterval(5 * 60)),
                repeats: false)
            try? activityCenter.startMonitoring(name, during: fallback)
        }
    }

    private func persistWhitelist() {
        if let data = try? JSONEncoder().encode(whitelist) {
            ScreenTimeLockShared.defaults.set(data, forKey: ScreenTimeLockShared.whitelistKey)
        }
        // 锁定期改白名单立即生效：按当前文案重上盾。
        if isShieldApplied, let copy = ScreenTimeLockShared.loadCopy(), !copy.isExpired {
            applyShield(personaName: copy.personaName, title: copy.title,
                        body: copy.body, unlockAt: copy.unlockAt)
        }
    }
}
