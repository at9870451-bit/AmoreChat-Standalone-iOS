import ManagedSettings
import ManagedSettingsUI
import UIKit

/// 锁屏自定义文案：AI 决定锁后打开其他应用，系统盾显示这张卡
/// （深色底、头像位图标、「<人设> 已锁定 iOS 应用」、AI 真写的惩罚文案、
/// 青色「回到桌面」按钮）。文案由主 App 写入 App Group，这里只读。
/// 本扩展 entitlements 必须带 com.apple.developer.family-controls + App Group，
/// 否则系统不调用本扩展、盾退回系统默认样式。
final class ShieldConfigurationExtension: ShieldConfigurationDataSource {
    override func configuration(shielding application: Application) -> ShieldConfiguration {
        makeConfiguration()
    }

    override func configuration(shielding application: Application,
                                in category: ActivityCategory) -> ShieldConfiguration {
        makeConfiguration()
    }

    override func configuration(shielding webDomain: WebDomain) -> ShieldConfiguration {
        makeConfiguration()
    }

    override func configuration(shielding webDomain: WebDomain,
                                in category: ActivityCategory) -> ShieldConfiguration {
        makeConfiguration()
    }

    private func makeConfiguration() -> ShieldConfiguration {
        let copy = ScreenTimeLockShared.loadCopy()
        let title = copy?.shieldTitle ?? "已锁定 iOS 应用"
        let subtitle = copy?.shieldSubtitle
            ?? "锁定期内其他应用不可用，回到 AmoreChat 等倒计时结束。"
        return ShieldConfiguration(
            backgroundBlurStyle: .systemMaterialDark,
            backgroundColor: UIColor(red: 0.11, green: 0.11, blue: 0.12, alpha: 1),
            icon: UIImage(systemName: "lock.fill"),
            title: ShieldConfiguration.Label(text: title, color: .white),
            subtitle: ShieldConfiguration.Label(
                text: subtitle, color: UIColor(white: 1, alpha: 0.85)),
            primaryButtonLabel: ShieldConfiguration.Label(
                text: "回到桌面", color: .white),
            primaryButtonBackgroundColor: UIColor(
                red: 0.35, green: 0.90, blue: 0.95, alpha: 1))
    }
}
