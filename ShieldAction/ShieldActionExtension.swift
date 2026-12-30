import Foundation
import ManagedSettings

/// 锁屏按钮动作：「回到桌面」点下关闭被盾的应用、回主屏幕。
/// 盾本身不解除，锁定期内再打开其他应用仍被拦；到期/解锁由主 App
/// 或 DeviceActivity 监控扩展清盾。本扩展 entitlements 必须带
/// com.apple.developer.family-controls + App Group。
final class ShieldActionExtension: ShieldActionDelegate {
    override func handle(action: ShieldAction, for application: ApplicationToken,
                         completionHandler: @escaping (ShieldActionResponse) -> Void) {
        completionHandler(.close)
    }

    override func handle(action: ShieldAction, for webDomain: WebDomainToken,
                         completionHandler: @escaping (ShieldActionResponse) -> Void) {
        completionHandler(.close)
    }

    override func handle(action: ShieldAction, for category: ActivityCategoryToken,
                         completionHandler: @escaping (ShieldActionResponse) -> Void) {
        completionHandler(.close)
    }
}
