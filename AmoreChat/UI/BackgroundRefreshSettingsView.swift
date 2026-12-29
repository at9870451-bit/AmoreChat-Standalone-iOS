import SwiftUI
import UIKit

@MainActor
struct BackgroundRefreshSettingsView: View {
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(BackgroundRefreshPolicy.preferenceKey) private var enabled = true
    @State private var backgroundRefreshStatus = UIApplication.shared.backgroundRefreshStatus
    @State private var isLowPowerModeEnabled = ProcessInfo.processInfo.isLowPowerModeEnabled

    var body: some View {
        Form {
            Section {
                Toggle("允许后台刷新", isOn: $enabled)
                    .accessibilityIdentifier("settings.backgroundRefresh.enabled")
            } header: {
                Text("应用内偏好")
            } footer: {
                Text("此开关仅控制本 App 是否请求后台刷新，不会更改系统开关。用于更新公开配置，并在开启人设自主模式时尽力真调模型写一轮；时机由 iOS 调度，不保证固定间隔执行。")
                    .foregroundStyle(AmoreThemed.isActive ? AmoreThemed.muted : ChatTheme.muted)
            }
            .amorePinkSecondaryRow()

            Section {
                LabeledContent("系统后台刷新状态") {
                    Text(systemStatusText).foregroundStyle(AmoreThemed.isActive ? AmoreThemed.text : ChatTheme.text)
                }
                .accessibilityIdentifier("settings.backgroundRefresh.systemStatus")
                LabeledContent("低电量模式") {
                    Text(isLowPowerModeEnabled ? "已开启" : "已关闭")
                        .foregroundStyle(AmoreThemed.isActive ? AmoreThemed.text : ChatTheme.text)
                }
                .accessibilityIdentifier("settings.backgroundRefresh.lowPowerMode")
                Text(readinessText)
                    .font(.footnote)
                    .foregroundStyle(AmoreThemed.isActive ? AmoreThemed.muted : ChatTheme.muted)
            } header: {
                Text("系统状态")
            }
            .amorePinkSecondaryRow()

            Section {
                Button("打开本 App 系统设置") {
                    guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
                    openURL(url)
                }
                .foregroundStyle(AmoreThemed.isActive ? AmoreThemed.accentText : ChatTheme.accent)
                .accessibilityIdentifier("settings.backgroundRefresh.openSystemSettings")
            } header: {
                Text("系统设置")
            } footer: {
                Text("后台 App 刷新由 iOS 管理。若暂不可用，可关闭低电量模式，并前往系统设置 → 通用 → 后台 App 刷新检查总开关及本 App 开关；系统限制可能需要由设备管理者调整。")
                    .foregroundStyle(AmoreThemed.isActive ? AmoreThemed.muted : ChatTheme.muted)
            }
            .amorePinkSecondaryRow()

            Section("使用说明") {
                Text("更新公开配置；人设自主模式开启时，后台会用你当前模型（服务器模型或自有 API）生成一轮笔记/日记等，可能消耗模型额度。")
                Text("后台刷新不能保证准时或每次执行，也不是永久保活；强制退出 App 后不会自动唤醒，错过的自主轮次打开 App 时补跑（最多 3 轮）。请保持系统设置 → 通用 → 后台 App 刷新开启，并关闭低电量模式。")
            }
            .font(.footnote)
            .foregroundStyle(AmoreThemed.isActive ? AmoreThemed.muted : ChatTheme.muted)
            .amorePinkSecondaryRow()
        }
        .amorePinkSecondaryList()
        .navigationTitle("后台 App 刷新")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { refreshSystemState() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { refreshSystemState() }
        }
        .onChange(of: enabled) { _, _ in
            BackgroundRefreshCoordinator.shared.preferenceDidChange()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.backgroundRefreshStatusDidChangeNotification)
            .receive(on: RunLoop.main)) { _ in
            refreshSystemState()
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)
            .receive(on: RunLoop.main)) { _ in
            refreshSystemState()
        }
    }

    private var systemStatusText: String {
        switch backgroundRefreshStatus {
        case .available: "可用（available）"
        case .denied: "已关闭（denied）"
        case .restricted: "受限制（restricted）"
        @unknown default: "未知状态"
        }
    }

    private var readinessText: String {
        if !enabled {
            return "本 App 已关闭后台刷新；系统状态不会覆盖你的应用内偏好。"
        }
        if isLowPowerModeEnabled {
            return "低电量模式已开启，后台刷新会暂停；关闭后仍需满足系统条件。"
        }
        switch backgroundRefreshStatus {
        case .available:
            return "当前系统允许后台刷新，是否以及何时执行仍由 iOS 决定。"
        case .denied:
            return "系统后台刷新当前已关闭，请在系统设置中检查相关开关。"
        case .restricted:
            return "系统限制了后台刷新，本 App 无法直接解除限制。"
        @unknown default:
            return "无法判断系统是否允许后台刷新，请检查系统设置。"
        }
    }

    private func refreshSystemState() {
        backgroundRefreshStatus = UIApplication.shared.backgroundRefreshStatus
        isLowPowerModeEnabled = ProcessInfo.processInfo.isLowPowerModeEnabled
    }
}
