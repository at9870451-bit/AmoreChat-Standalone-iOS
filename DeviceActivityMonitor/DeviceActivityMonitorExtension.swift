import DeviceActivity
import Foundation
import ManagedSettings

/// 到期清盾兜底：主 App 被杀/没打开时，监控区间结束由系统唤起本扩展清盾，
/// 盾不会无限期挂着。区间由主 App 上盾时排定（见 ScreenTimeLockService）。
/// 本扩展 entitlements 必须带 com.apple.developer.family-controls + App Group。
final class DeviceActivityMonitorExtension: DeviceActivityMonitor {
    override func intervalDidStart(for activity: DeviceActivityName) {
        super.intervalDidStart(for: activity)
        clearIfExpired()
    }

    override func intervalDidEnd(for activity: DeviceActivityName) {
        super.intervalDidEnd(for: activity)
        clearIfExpired()
    }

    private func clearIfExpired() {
        // 文案已清（主 App 已解锁）或已到期才清；未到期说明是新一轮锁，
        // 不能把刚上的盾误清。
        if let copy = ScreenTimeLockShared.loadCopy(), !copy.isExpired {
            return
        }
        let store = ManagedSettingsStore(
            named: ManagedSettingsStore.Name(ScreenTimeLockShared.storeName))
        store.clearAllSettings()
        ScreenTimeLockShared.saveCopy(nil)
    }
}
