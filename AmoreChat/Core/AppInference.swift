import Foundation
import Combine
#if canImport(UIKit)
import UIKit
#endif
#if canImport(AVFoundation)
import AVFoundation
#endif
#if canImport(Network)
import Network
#endif
import UserNotifications

/// 无私有权限推断「离开期间打开了哪个 App」（fix37）。
///
/// iOS 沙盒拿不到前台 App（私有 API 要 springboard 权限，全能签导不进）。
/// 能组合的公开信号只有这些，全部是推断、不是实测：
/// 1. 快捷指令回传（已有）：离开窗口内有回传 = 实测确定，直接定案；
/// 2. B 版通知探针（用户开关，默认关）：离开 30 秒弹 Time-Sensitive 横幅，
///    回来时查横幅是否还在（没点）/ 是否点了横幅回来，区分「随手切走」
///    与「在外面待住了」；
/// 3. 音频会话：isOtherAudioPlaying / 中断通知 / 次要音频静音提示，
///    说明外面在放音乐/视频/通话，偏向影音类 App；
/// 4. 剪贴板 changeCount：只比计数、不读内容（读内容会弹隐私提示），
///    变了说明在外面复制了东西，偏向社交/购物/浏览器；
/// 5. 网络路径变化（Wi-Fi/蜂窝切换）、电量/充电/低电量变化：弱信号，
///    只作记录与微调，不单独定性；
/// 6. 历史先验：快捷指令实测过的打开次数、同时段习惯、配对停留时长，
///    与本次离开时长越接近越像。
/// 结果按概率排序并写明理由；没有快捷指令回传时最高也只是推断，
/// 界面必须标注，不能冒充实测。
struct InferenceSignals: Codable, Equatable {
    var awaySeconds: Double = 0
    var clipboardChanged: Bool = false
    var otherAudioPlaying: Bool = false
    var audioInterrupted: Bool = false
    var networkChanged: Bool = false
    var probeDeliveredUntapped: Bool = false
    var probeTapped: Bool = false
    var hour: Int = 12
}

struct InferenceCandidate: Codable, Identifiable, Equatable {
    var name: String
    var percent: Int
    var reasons: [String]
    var id: String { name }
}

struct InferenceResult: Codable, Identifiable, Equatable {
    var id = UUID()
    var date: Date
    var awaySeconds: Double
    var candidates: [InferenceCandidate]
    var signalTexts: [String]
    /// true = 快捷指令实测回传定案；false = 信号组合推断。
    var exact: Bool
}

enum AppInferenceEngine {
    /// 常用 App 类别（与 OtherAppPresence.probes 名字对齐）。
    static let categories: [String: String] = [
        "微信": "社交", "QQ": "社交", "Telegram": "社交", "WhatsApp": "社交",
        "支付宝": "支付", "淘宝": "购物", "拼多多": "购物", "京东": "购物",
        "美团": "生活", "饿了么": "生活", "高德地图": "出行", "百度地图": "出行",
        "抖音": "影音", "哔哩哔哩": "影音", "YouTube": "影音",
        "QQ音乐": "音乐", "网易云音乐": "音乐",
        "小红书": "内容", "微博": "内容", "知乎": "内容", "X": "内容",
        "Chrome": "浏览器", "Gmail": "邮件",
    ]

    /// 纯推断：候选池 = 已安装 ∩ 预设 ∪ 历史实测过的名字。
    static func infer(signals: InferenceSignals,
                      installedNames: [String],
                      history: [AppOpenEvent]) -> [InferenceCandidate] {
        let confirmed = history.filter { $0.awaySeconds == nil }
        var pool = Set(installedNames)
        for event in confirmed { pool.insert(event.appName) }
        guard !pool.isEmpty else { return [] }

        var openCounts: [String: Int] = [:]
        var sameHourCounts: [String: Int] = [:]
        for event in confirmed {
            openCounts[event.appName, default: 0] += 1
            let hour = Calendar.current.component(.hour, from: event.date)
            if abs(hour - signals.hour) <= 1 { sameHourCounts[event.appName, default: 0] += 1 }
        }
        var stays: [String: [Double]] = [:]
        for event in history where event.source.contains("关闭") {
            if let seconds = event.awaySeconds, seconds > 0 {
                stays[event.appName, default: []].append(seconds)
            }
        }

        var scored: [(name: String, score: Double, reasons: [String])] = []
        for name in pool {
            var score = 1.0
            var reasons: [String] = []
            let category = categories[name] ?? "其他"

            if let count = openCounts[name], count > 0 {
                score += log(Double(count) + 1) * 2
                reasons.append("历史实测打开 \(count) 次")
            }
            if let count = sameHourCounts[name], count > 0 {
                score += Double(count) * 1.5
                reasons.append("这个时段常打开")
            }
            if let list = stays[name], !list.isEmpty, signals.awaySeconds > 0 {
                let sorted = list.sorted()
                let median = sorted[sorted.count / 2]
                if median > 0 {
                    let ratio = max(signals.awaySeconds, median) / min(signals.awaySeconds, median)
                    if ratio < 2 {
                        score += 3
                        reasons.append("离开时长接近它平时的停留")
                    } else if ratio < 4 {
                        score += 1.5
                    }
                }
            }

            if signals.otherAudioPlaying || signals.audioInterrupted {
                if category == "音乐" || category == "影音" {
                    score += 6
                    reasons.append("外面有音频在放")
                } else if category == "社交" {
                    score += 1.5
                    reasons.append("外面有音频（也可能是通话）")
                }
            }
            if signals.clipboardChanged {
                if ["社交", "购物", "浏览器", "内容"].contains(category) {
                    score += 4
                    reasons.append("剪贴板在外面变过（复制了内容）")
                }
            }
            if signals.awaySeconds > 0, signals.awaySeconds < 45 {
                if ["社交", "支付", "邮件"].contains(category) {
                    score += 3
                    reasons.append("离开很短，像随手回消息/付款")
                }
            } else if signals.awaySeconds >= 600 {
                if ["影音", "内容", "购物"].contains(category) {
                    score += 3
                    reasons.append("离开较久，像刷视频/逛内容")
                }
            }
            if signals.probeDeliveredUntapped, signals.awaySeconds >= 30 {
                if ["影音", "内容", "购物", "社交"].contains(category) {
                    score += 1
                    reasons.append("通知横幅没点，在外面待住了")
                }
            }
            if signals.networkChanged, category == "出行" {
                score += 1.5
                reasons.append("网络切换过，可能在路上")
            }
            scored.append((name, score, reasons))
        }

        let total = scored.reduce(0) { $0 + $1.score }
        guard total > 0 else { return [] }
        return scored
            .sorted { $0.score > $1.score }
            .prefix(5)
            .map { item in
                InferenceCandidate(
                    name: item.name,
                    percent: max(1, Int((item.score / total * 100).rounded())),
                    reasons: item.reasons.isEmpty ? ["已安装，无其他信号"] : item.reasons)
            }
    }

    static func signalTexts(_ signals: InferenceSignals) -> [String] {
        var texts: [String] = []
        let away = Int(signals.awaySeconds)
        texts.append(away >= 60 ? "离开 \(away / 60) 分 \(away % 60) 秒" : "离开 \(away) 秒")
        if signals.clipboardChanged { texts.append("剪贴板计数变了（未读内容）") }
        if signals.otherAudioPlaying { texts.append("回来时其他音频在放") }
        if signals.audioInterrupted { texts.append("离开期间音频会话被打断") }
        if signals.networkChanged { texts.append("网络路径变了") }
        if signals.probeTapped { texts.append("点了 B 版横幅回来") }
        if signals.probeDeliveredUntapped { texts.append("B 版横幅弹了没点") }
        return texts
    }
}

/// 离开快照（持久化，杀进程回来也能结算）。
private struct AwaySnapshot: Codable {
    var date: Date
    var pasteboardChangeCount: Int
    var networkInterface: String
    var batteryLevel: Float
    var batteryCharging: Bool
}

@MainActor
final class AppInferenceStore: ObservableObject {
    static let shared = AppInferenceStore()
    static let probeIdentifier = "amore.inference.probe"

    @Published private(set) var results: [InferenceResult] = []
    /// B 版通知探针开关（默认关：离开 30 秒弹横幅，点横幅回来）。
    @Published var probeEnabled: Bool {
        didSet { defaults.set(probeEnabled, forKey: Self.probeEnabledKey) }
    }

    private let defaults: UserDefaults
    private static let resultsKey = "amorechat.inferenceResults.v1"
    private static let snapshotKey = "amorechat.awaySnapshot.v1"
    private static let probeEnabledKey = "amorechat.inferenceProbe.enabled"
    private static let audioSignalKey = "amorechat.audioSignalAt.v1"
    private static let probeTappedKey = "amorechat.probeTappedAt.v1"
    private var observers: [NSObjectProtocol] = []
    private var networkInterface = "未知"
    #if canImport(Network)
    private let pathMonitor = NWPathMonitor()
    #endif

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        probeEnabled = defaults.bool(forKey: Self.probeEnabledKey)
        if let data = defaults.data(forKey: Self.resultsKey),
           let decoded = try? JSONDecoder().decode([InferenceResult].self, from: data) {
            results = decoded
        }
        startSignalObservers()
    }

    var latest: InferenceResult? { results.first }

    private func startSignalObservers() {
        #if canImport(AVFoundation)
        let center = NotificationCenter.default
        observers.append(center.addObserver(
            forName: AVAudioSession.interruptionNotification, object: nil, queue: nil
        ) { [weak self] _ in
            Task { @MainActor in self?.noteAudioSignal() }
        })
        observers.append(center.addObserver(
            forName: AVAudioSession.secondaryAudioShouldBeSilencedHintNotification,
            object: nil, queue: nil
        ) { [weak self] _ in
            Task { @MainActor in self?.noteAudioSignal() }
        })
        #endif
        #if canImport(Network)
        pathMonitor.pathUpdateHandler = { [weak self] path in
            let kind: String
            if path.usesInterfaceType(.wifi) { kind = "Wi-Fi" }
            else if path.usesInterfaceType(.cellular) { kind = "蜂窝" }
            else if path.usesInterfaceType(.wiredEthernet) { kind = "有线" }
            else { kind = path.status == .satisfied ? "其他" : "无网络" }
            Task { @MainActor in self?.networkInterface = kind }
        }
        pathMonitor.start(queue: DispatchQueue(label: "amore.inference.path"))
        #endif
    }

    private func noteAudioSignal() {
        defaults.set(Date().timeIntervalSince1970, forKey: Self.audioSignalKey)
    }

    /// B 版横幅被点（AmoreNotifications 代理转发）。
    func noteProbeTapped() {
        defaults.set(Date().timeIntervalSince1970, forKey: Self.probeTappedKey)
    }

    /// 进后台：拍信号快照 + （开关开时）排 B 版探针横幅。
    func captureAway(at date: Date = Date()) {
        #if canImport(UIKit)
        UIDevice.current.isBatteryMonitoringEnabled = true
        let snapshot = AwaySnapshot(
            date: date,
            pasteboardChangeCount: UIPasteboard.general.changeCount,
            networkInterface: networkInterface,
            batteryLevel: UIDevice.current.batteryLevel,
            batteryCharging: UIDevice.current.batteryState == .charging
                || UIDevice.current.batteryState == .full)
        #else
        let snapshot = AwaySnapshot(date: date, pasteboardChangeCount: 0,
                                    networkInterface: networkInterface,
                                    batteryLevel: -1, batteryCharging: false)
        #endif
        if let data = try? JSONEncoder().encode(snapshot) {
            defaults.set(data, forKey: Self.snapshotKey)
        }
        if probeEnabled { scheduleProbe() }
    }

    private func scheduleProbe() {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [Self.probeIdentifier])
        center.removeDeliveredNotifications(withIdentifiers: [Self.probeIdentifier])
        let content = UNMutableNotificationContent()
        content.title = "回来继续聊呀"
        content.body = "你刚走开，我还在这边等你。"
        content.sound = .default
        content.interruptionLevel = .timeSensitive
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: 30, repeats: false)
        center.add(UNNotificationRequest(identifier: Self.probeIdentifier,
                                         content: content, trigger: trigger))
    }

    /// 回前台：结算信号 → 快捷指令实测优先，否则组合推断。
    func settleReturn(at date: Date = Date()) {
        guard let data = defaults.data(forKey: Self.snapshotKey),
              let snapshot = try? JSONDecoder().decode(AwaySnapshot.self, from: data)
        else { return }
        defaults.removeObject(forKey: Self.snapshotKey)
        let away = date.timeIntervalSince(snapshot.date)
        guard away >= 5 else {
            cancelProbe()
            return
        }
        // B 版探针：回来时横幅还在 = 弹了没点；查完撤掉。
        let center = UNUserNotificationCenter.current()
        center.getDeliveredNotifications { [weak self] delivered in
            let untapped = delivered.contains {
                $0.request.identifier == Self.probeIdentifier
            }
            Task { @MainActor in
                self?.cancelProbe()
                self?.finishSettle(snapshot: snapshot, away: away,
                                   probeUntapped: untapped, at: date)
            }
        }
    }

    private func cancelProbe() {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [Self.probeIdentifier])
        center.removeDeliveredNotifications(withIdentifiers: [Self.probeIdentifier])
    }

    private func finishSettle(snapshot: AwaySnapshot, away: Double,
                              probeUntapped: Bool, at date: Date) {
        // 快捷指令/AppIntent 可能在后台进程写了回传，先重读。
        AppOpenReportStore.shared.reload()
        let history = AppOpenReportStore.shared.events
        if let exact = history.first(where: {
            $0.awaySeconds == nil
                && $0.date >= snapshot.date.addingTimeInterval(-5)
                && $0.date <= date.addingTimeInterval(2)
        }) {
            insert(InferenceResult(
                date: date, awaySeconds: away,
                candidates: [InferenceCandidate(name: exact.appName, percent: 100,
                                                reasons: ["快捷指令实测回传"])],
                signalTexts: ["离开 \(Int(away)) 秒", "快捷指令回传：\(exact.appName)"],
                exact: true))
            return
        }

        var signals = InferenceSignals()
        signals.awaySeconds = away
        signals.hour = Calendar.current.component(.hour, from: snapshot.date)
        signals.networkChanged = networkInterface != snapshot.networkInterface
            && snapshot.networkInterface != "未知" && networkInterface != "未知"
        signals.probeDeliveredUntapped = probeUntapped
        let tappedAt = defaults.double(forKey: Self.probeTappedKey)
        signals.probeTapped = tappedAt >= snapshot.date.timeIntervalSince1970
        let audioAt = defaults.double(forKey: Self.audioSignalKey)
        signals.audioInterrupted = audioAt >= snapshot.date.timeIntervalSince1970
            && audioAt <= date.timeIntervalSince1970
        #if canImport(UIKit)
        signals.clipboardChanged =
            UIPasteboard.general.changeCount != snapshot.pasteboardChangeCount
        #endif
        #if canImport(AVFoundation)
        signals.otherAudioPlaying = AVAudioSession.sharedInstance().isOtherAudioPlaying
        #endif

        let installed = OtherAppPresence.installedSchemes()
        let installedNames = OtherAppPresence.probes
            .filter { installed.contains($0.scheme) }
            .map(\.name)
        let candidates = AppInferenceEngine.infer(
            signals: signals, installedNames: installedNames, history: history)
        guard !candidates.isEmpty else { return }
        insert(InferenceResult(
            date: date, awaySeconds: away, candidates: candidates,
            signalTexts: AppInferenceEngine.signalTexts(signals), exact: false))
    }

    private func insert(_ result: InferenceResult) {
        results.insert(result, at: 0)
        if results.count > 50 { results = Array(results.prefix(50)) }
        if let data = try? JSONEncoder().encode(results) {
            defaults.set(data, forKey: Self.resultsKey)
        }
    }

    func clear() {
        results = []
        defaults.removeObject(forKey: Self.resultsKey)
    }
}
