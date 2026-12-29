import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// 其他应用检测页。
///
/// iOS 沙盒读不到其他 App 的后台进程/前台状态，能拿到的信号只有三路：
/// 1. 快捷指令自动化回传（首选）：打开某 App 时后台记录，不打开 AmoreChat；
/// 2. URL 回传 amorechat://app-opened?name=微信（备选，会拉起本 App）；
/// 3. 本 App 离开时长（只知离开多久，不知去向）+ URL Scheme 已安装检测。
/// 屏幕使用时间/DeviceActivity、读其他 App 通知、剪贴板都走不通，页内写清。
struct OtherAppPresenceView: View {
    @ObservedObject private var report = AppOpenReportStore.shared
    @ObservedObject private var inference = AppInferenceStore.shared
    @State private var installed: Set<String> = []
    @State private var checkedAt: Date?
    @State private var copiedSteps = false
    @State private var copiedLockSteps = false
    @State private var copiedAssistiveSteps = false

    private static let lockReturnSteps = """
    锁定期自动返回设置（替代虚拟点击灵动岛）：
    1. 打开「快捷指令」→底部「自动化」→右上角 + →「App」
    2. 勾选要拦的应用（可多选），选「已打开」
    3. 选「立即运行」，关掉「运行时通知」
    4. 点「下一步」→「新建空白自动化」→添加操作，搜 AmoreChat，选「锁定期回到 AmoreChat」
    5. 保存。之后 AI 决定锁的 10 分钟内打开这些应用，系统会把你带回 AmoreChat；没在锁时不打断。
    若系统先弹确认才回（由 iOS 决定、不是无声虚拟点击），改用动作「回到 AmoreChat」可直接回，但没在锁时打开也会回，需不用时手动关掉这条自动化。
    """

    private static let assistiveTouchSteps = """
    辅助触控一键回 AmoreChat 设置（手动点悬浮球）：
    1. 打开「快捷指令」→右上角 + 新建快捷指令，添加操作搜 AmoreChat，选「回到 AmoreChat」，改名为「回AmoreChat」保存
    2. 打开系统「设置」→「辅助功能」→「触控」→「辅助触控」，打开「辅助触控」
    3. 在「自定操作」里点「单点」（单点已被占用就用「轻点两下」或「长按」），滑到列表底部「快捷指令」区，选「回AmoreChat」
    4. 之后在任何应用里点一下悬浮球（按你选的单点/轻点两下/长按），就会回 AmoreChat
    也可以把快捷指令放进「自定顶层菜单」某个格子，但那样要点悬浮球再点图标两下，不如自定操作一键。
    注意：必须真人点悬浮球。AmoreChat 不能替你点辅助触控，也不知道你打开了哪个应用；录制的自定手势同样要手动选、手动放位置，不会在打开其他应用时自己运行。想自动回来仍用上面的「锁定期回到 AmoreChat」自动化。
    """

    private static let setupSteps = """
    快捷指令自动化回传设置（每个想记录的应用建一条）：
    1. 打开「快捷指令」→底部「自动化」→右上角 + →「App」
    2. 勾选一个应用（如微信），选「已打开」
    3. 选「立即运行」，关掉「运行时通知」
    4. 点「下一步」→「新建空白自动化」→添加操作，搜 AmoreChat，选「记录打开了应用」
    5. 「应用名」填微信，保存
    之后每次打开微信都会在后台记一条，不会打开 AmoreChat。
    想记录几个应用就重复建几条（一条勾多个应用时系统不说是哪个，名字会对不上）。
    """

    var body: some View {
        List {
            Section("最近打开记录") {
                if report.events.isEmpty {
                    Text("还没有记录。按下面步骤建快捷指令自动化后，打开被记录的应用就会出现在这里；离开 AmoreChat 超过 5 秒回来也会记一条离开时长。")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    ForEach(Array(report.events.prefix(30))) { event in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(event.appName).font(.subheadline)
                                Text(detail(for: event))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(event.date.formatted(date: .omitted, time: .standard))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Button(role: .destructive) { report.clear() } label: {
                        Label("清空记录", systemImage: "trash")
                    }
                }
            }

            if !report.todaySummary.isEmpty {
                Section("今日统计") {
                    ForEach(report.todaySummary) { item in
                        HStack {
                            Text(item.name)
                            Spacer()
                            Text(item.staySeconds > 0
                                 ? "打开 \(item.openCount) 次 · 停留 \(durationText(item.staySeconds))"
                                 : "打开 \(item.openCount) 次")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        .font(.subheadline)
                    }
                }
            }


            Section("组合推断（无私有权限）") {
                Text("没有快捷指令回传时，用公开信号组合推断刚才可能打开了哪个应用：离开时长、剪贴板计数变化（不读内容）、外面是否有音频在放/音频被打断、网络切换、B 版横幅点没点，再结合历史实测习惯排序。这是推断、不是实测，概率仅供参考；有快捷指令回传时直接以回传为准。")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("B 版通知探针（离开 30 秒弹横幅）", isOn: $inference.probeEnabled)
                    .font(.subheadline)
                Text("探针开着时切到其他应用约 30 秒会弹「回来继续聊呀」横幅（时间敏感通知），点横幅回 AmoreChat；回来时横幅还在说明在外面待住了。默认关，不想被打扰就别开，推断照样能用其他信号。")
                    .font(.caption).foregroundStyle(.secondary)
                if let latest = inference.latest {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(latest.exact ? "最近一次：实测确定" : "最近一次：推断（非实测）")
                            .font(.subheadline).bold()
                        Text(latest.signalTexts.joined(separator: " · "))
                            .font(.caption).foregroundStyle(.secondary)
                        ForEach(latest.candidates) { candidate in
                            HStack(alignment: .top) {
                                Text(candidate.name).font(.subheadline)
                                Spacer()
                                VStack(alignment: .trailing, spacing: 2) {
                                    Text("\(candidate.percent)%").font(.subheadline).bold()
                                    Text(candidate.reasons.joined(separator: "；"))
                                        .font(.caption2).foregroundStyle(.secondary)
                                        .multilineTextAlignment(.trailing)
                                }
                            }
                        }
                        Text(latest.date.formatted(date: .omitted, time: .standard))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if inference.results.count > 1 {
                        ForEach(Array(inference.results.dropFirst().prefix(9))) { result in
                            HStack {
                                Text(result.candidates.first.map {
                                    "\($0.name) \($0.percent)%\(result.exact ? "（实测）" : "（推断）")"
                                } ?? "无结果")
                                    .font(.caption)
                                Spacer()
                                Text(result.date.formatted(date: .omitted, time: .shortened))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    Button(role: .destructive) { inference.clear() } label: {
                        Label("清空推断记录", systemImage: "trash")
                    }
                } else {
                    Text("还没有推断记录。离开 AmoreChat 超过 5 秒再回来，这里会出现组合推断结果。")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }

            Section("锁定期自动返回（替代虚拟点击）") {
                Text("灵动岛识别+虚拟点击做不到：灵动岛 Live Activity 由系统渲染，AmoreChat 在后台被挂起、读不到当前前台是哪个应用，iOS 也没有给第三方 App 合成触摸（虚拟点击灵动岛或浏览器里 AmoreChat）的公开 API。能走通的是系统自己的触发器：建「App 已打开」自动化，打开其他应用时系统唤醒 AmoreChat 的动作，锁定期才带回 AmoreChat。")
                    .font(.caption).foregroundStyle(.secondary)
                Text(Self.lockReturnSteps)
                    .font(.caption).foregroundStyle(.secondary)
                Button {
                    openShortcuts()
                } label: {
                    Label("打开快捷指令", systemImage: "bolt.fill")
                }
                .accessibilityIdentifier("otherApps.openShortcutsLock")
                Button {
                    #if canImport(UIKit)
                    UIPasteboard.general.string = Self.lockReturnSteps
                    copiedLockSteps = true
                    #endif
                } label: {
                    Label(copiedLockSteps ? "已复制步骤" : "复制锁定期返回步骤", systemImage: "doc.on.doc")
                }
                Text("手动点灵动岛/锁屏卡片也能回 AmoreChat（已设直达），但那是真人点击，App 不能替你点。")
                    .font(.caption).foregroundStyle(.secondary)
            }


            Section("辅助触控一键回（手动点悬浮球）") {
                Text("辅助触控能做的是：悬浮球的单点/轻点两下/长按可以绑定一个快捷指令，所以能一键回 AmoreChat。做不到的是自动：辅助触控是系统功能，AmoreChat 没有接口能替你点它，也读不到当前前台是哪个应用；「创建新手势」录的虚拟点击也要你手动在菜单里选、手动点位置，不会因打开其他应用自动触发。所以这是手动一键回，不是自动弹回。")
                    .font(.caption).foregroundStyle(.secondary)
                Text(Self.assistiveTouchSteps)
                    .font(.caption).foregroundStyle(.secondary)
                Button {
                    openShortcuts()
                } label: {
                    Label("打开快捷指令建「回AmoreChat」", systemImage: "bolt.fill")
                }
                .accessibilityIdentifier("otherApps.openShortcutsAssistive")
                Button {
                    #if canImport(UIKit)
                    UIPasteboard.general.string = Self.assistiveTouchSteps
                    copiedAssistiveSteps = true
                    #endif
                } label: {
                    Label(copiedAssistiveSteps ? "已复制步骤" : "复制辅助触控步骤", systemImage: "doc.on.doc")
                }
            }

            Section("快捷指令回传（能知道打开了哪个）") {
                Text(Self.setupSteps)
                    .font(.caption).foregroundStyle(.secondary)
                Button {
                    openShortcuts()
                } label: {
                    Label("打开快捷指令", systemImage: "bolt.fill")
                }
                .accessibilityIdentifier("otherApps.openShortcuts")
                Button {
                    copySteps()
                } label: {
                    Label(copiedSteps ? "已复制步骤" : "复制步骤", systemImage: "doc.on.doc")
                }
                Text("备选：自动化里也可以用「打开 URL」填 amorechat://app-opened?name=微信 回传，但这样会把 AmoreChat 拉到前台，不如上面的「记录打开了应用」后台记录。")
                    .font(.caption).foregroundStyle(.secondary)
                Text("停留时长：再建一条「App→已关闭」自动化，动作选「记录关闭了应用」填同名，打开与关闭自动配对算停留多久，今日统计里汇总。")
                    .font(.caption).foregroundStyle(.secondary)
                Text("其他事件：专注模式开/关、连上某个 Wi-Fi/蓝牙、充电、睡眠，建对应自动化、动作选「记录手机事件」填事件名（如「专注模式开」），触发时后台记录。打开应用时还会同步更新灵动岛/锁屏 Live Activity 显示刚打开了什么（通知模式开着时）。")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("其他路为什么走不通") {
                Text("屏幕使用时间 / DeviceActivity：要苹果单独批准的 FamilyControls 权限（全能签没有），而且数据是脱敏令牌，App 拿不到「哪个应用打开了」的名单，建了也用不了。")
                    .font(.caption).foregroundStyle(.secondary)
                Text("通知：iOS 不允许读取其他应用的通知。剪贴板内容：强读会弹隐私提示，所以推断只比 changeCount 计数、不读内容。后台进程/在线状态：沙盒完全读不到。")
                    .font(.caption).foregroundStyle(.secondary)
                Text("私有 API（全能签）：读前台应用要 springboard 等私有权限，全能签导不进 entitlements（已实测没有导入口），没权限沙盒直接拦截，硬加只会让包不干净，所以没集成。")
                    .font(.caption).foregroundStyle(.secondary)
                Text("VPN / 代理 / DNS：要苹果批的 NetworkExtension 权限（全能签没有），且要用户手动开 VPN；就算能开也只看到域名、定不了是哪个应用。本地网络/蓝牙扫描只能看到周围设备，定不了应用。桌面小组件无 App Group 权限读不到主 App 数据，所以改用 Live Activity 显示。")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section {
                Text("下面只能检测常用应用是否已安装（通过其 URL Scheme），「已安装」不代表它正在后台运行或在线；「未检测到」也可能只是对方没有可检测的 Scheme，不能断定没装。")
                    .font(.caption).foregroundStyle(.secondary)
                Button {
                    refresh()
                } label: {
                    Label("重新检测", systemImage: "arrow.clockwise")
                }
                .accessibilityIdentifier("otherApps.refresh")
                if let checkedAt {
                    Text("上次检测：\(checkedAt.formatted(date: .omitted, time: .standard))，已安装 \(installed.count) / \(OtherAppPresence.probes.count)")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Section("常用应用") {
                ForEach(OtherAppPresence.probes) { probe in
                    HStack {
                        Text(probe.name)
                        Spacer()
                        if installed.contains(probe.scheme) {
                            Label("已安装", systemImage: "checkmark.circle.fill")
                                .foregroundStyle(.green)
                        } else {
                            Text("未检测到").foregroundStyle(.secondary)
                        }
                    }
                    .font(.subheadline)
                }
            }
        }
        .navigationTitle("其他应用检测")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { if checkedAt == nil { refresh() } }
    }

    private func durationText(_ seconds: Double) -> String {
        let total = Int(seconds)
        let minutes = total / 60
        return minutes > 0 ? "\(minutes) 分 \(total % 60) 秒" : "\(total) 秒"
    }

    private func detail(for event: AppOpenEvent) -> String {
        if event.source.contains("关闭") {
            if let stay = event.awaySeconds, stay >= 0 {
                return "\(event.source) · 停留了 \(durationText(stay))"
            }
            return event.source
        }
        if let away = event.awaySeconds, away >= 0 {
            return "\(event.source) · 离开了 \(durationText(away))"
        }
        return event.source
    }

    private func refresh() {
        installed = OtherAppPresence.installedSchemes()
        checkedAt = Date()
    }

    private func openShortcuts() {
        #if canImport(UIKit)
        if let url = URL(string: "shortcuts://") {
            UIApplication.shared.open(url)
        }
        #endif
    }

    private func copySteps() {
        #if canImport(UIKit)
        UIPasteboard.general.string = Self.setupSteps
        copiedSteps = true
        #endif
    }
}
