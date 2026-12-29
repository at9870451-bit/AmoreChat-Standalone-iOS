import Foundation

/// 其他 App 打开回传记录（iOS 限制内真正能拿到的信号）。
///
/// iOS 沙盒读不到其他 App 的进程/前台状态（见 OtherAppPresence）。
/// 能拿到的只有用户自己建的「快捷指令」自动化在打开某个 App 时回传：
/// - 首选：AppIntent「记录打开了应用」（openAppWhenRun=false，后台执行，
///   不打开 AmoreChat、不打断用户），自动化里填应用名；
/// - 备选：打开 URL `amorechat://app-opened?name=微信`（会把 AmoreChat 拉到前台）。
/// 另外记录本 App 的离开时长：只能知道「离开了多久」，不知道去了哪个 App。
struct AppOpenEvent: Codable, Identifiable, Equatable {
    var id = UUID()
    var appName: String
    var date: Date
    /// 来源：快捷指令 / URL / 离开记录
    var source: String
    /// 离开记录的时长（秒），打开回传为 nil。
    var awaySeconds: Double?
}

@MainActor
final class AppOpenReportStore: ObservableObject {
    static let shared = AppOpenReportStore()

    @Published private(set) var events: [AppOpenEvent] = []

    private let defaults: UserDefaults
    private static let storageKey = "amorechat.appOpenEvents.v1"
    private static let awayStartKey = "amorechat.awayStartAt.v1"
    private static let maxEvents = 200

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        events = Self.load(from: defaults)
    }

    private static func load(from defaults: UserDefaults) -> [AppOpenEvent] {
        guard let data = defaults.data(forKey: storageKey),
              let decoded = try? JSONDecoder().decode([AppOpenEvent].self, from: data) else { return [] }
        return decoded
    }

    /// 后台 AppIntent 可能写了新回传，回前台结算前重读。
    func reload() { events = Self.load(from: defaults) }

    private func save() {
        if let data = try? JSONEncoder().encode(events) {
            defaults.set(data, forKey: Self.storageKey)
        }
    }

    /// 快捷指令自动化 / URL 回传：记录打开了哪个 App。
    func recordOpened(appName: String, source: String, at date: Date = Date()) {
        let name = appName.trimmingCharacters(in: .whitespacesAndNewlines)
        let shown = name.isEmpty ? "未知应用" : name
        insert(AppOpenEvent(appName: shown, date: date, source: source))
        // 灵动岛/锁屏 Live Activity 同步显示最近打开（只更新已有活动，不新建、不发声）。
        if defaults === UserDefaults.standard {
            AmoreNotifications.shared.updateActivityOnly(
                title: "刚打开了\(shown)", message: "快捷指令回传 · \(date.formatted(date: .omitted, time: .shortened))")
        }
    }

    /// 快捷指令「App 已关闭」自动化回传：与最近一次同名打开配对算停留时长。
    func recordClosed(appName: String, source: String = "快捷指令·关闭", at date: Date = Date()) {
        let name = appName.trimmingCharacters(in: .whitespacesAndNewlines)
        let shown = name.isEmpty ? "未知应用" : name
        var duration: Double?
        // events 按时间倒序：先遇到同名关闭说明已配对过；先遇到同名打开才配对。
        for event in events {
            guard event.appName == shown else { continue }
            if event.source.contains("关闭") { break }
            if event.awaySeconds == nil {
                let seconds = date.timeIntervalSince(event.date)
                if seconds >= 0, seconds <= 12 * 3600 { duration = seconds }
                break
            }
        }
        insert(AppOpenEvent(appName: shown, date: date, source: source, awaySeconds: duration))
    }

    /// 其他自动化事件回传（专注模式开/关、连上 Wi-Fi/蓝牙、充电、睡眠等）：
    /// 系统不给 App 这些状态，只能靠用户建对应自动化回传事件名。
    func recordEvent(name: String, at date: Date = Date()) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        insert(AppOpenEvent(appName: trimmed.isEmpty ? "未知事件" : trimmed,
                            date: date, source: "快捷指令事件", awaySeconds: -1))
    }

    private func insert(_ event: AppOpenEvent) {
        events.insert(event, at: 0)
        if events.count > Self.maxEvents { events = Array(events.prefix(Self.maxEvents)) }
        save()
    }

    struct TodaySummary: Identifiable {
        var name: String
        var openCount: Int
        var staySeconds: Double
        var id: String { name }
    }

    /// 今日每个应用打开次数与已配对停留总时长（关闭回传配对到的才计）。
    var todaySummary: [TodaySummary] {
        let start = Calendar.current.startOfDay(for: Date())
        var counts: [String: Int] = [:]
        var stays: [String: Double] = [:]
        for event in events where event.date >= start {
            if event.source.contains("关闭") {
                if let seconds = event.awaySeconds, seconds >= 0 {
                    stays[event.appName, default: 0] += seconds
                }
            } else if event.awaySeconds == nil {
                counts[event.appName, default: 0] += 1
            }
        }
        return counts.map { TodaySummary(name: $0.key, openCount: $0.value,
                                         staySeconds: stays[$0.key] ?? 0) }
            .sorted { $0.openCount > $1.openCount }
    }

    /// 解析 `amorechat://app-opened?name=微信`。返回是否已处理。
    @discardableResult
    func handle(url: URL) -> Bool {
        guard url.scheme?.lowercased() == "amorechat" else { return false }
        let host = (url.host ?? "").lowercased()
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let name = items.first(where: { $0.name == "name" || $0.name == "app" })?.value ?? ""
        if host == "app-opened" || host == "appopened" {
            recordOpened(appName: name, source: "URL 回传")
            return true
        }
        if host == "app-closed" || host == "appclosed" {
            recordClosed(appName: name, source: "URL 回传·关闭")
            return true
        }
        return host.isEmpty || host == "open"
    }

    /// 本 App 进后台时记下离开时刻（持久化，杀进程后回来也能算）。
    func markAway(at date: Date = Date()) {
        defaults.set(date.timeIntervalSince1970, forKey: Self.awayStartKey)
    }

    /// 回到前台时结算离开时长；太短（<5 秒，多为通知/控制中心误触）不记。
    func settleAway(at date: Date = Date()) {
        let start = defaults.double(forKey: Self.awayStartKey)
        guard start > 0 else { return }
        defaults.removeObject(forKey: Self.awayStartKey)
        let seconds = date.timeIntervalSince1970 - start
        guard seconds >= 5 else { return }
        events.insert(AppOpenEvent(appName: "离开 AmoreChat（去向未知）", date: date,
                                   source: "离开记录", awaySeconds: seconds), at: 0)
        if events.count > Self.maxEvents { events = Array(events.prefix(Self.maxEvents)) }
        save()
    }

    func clear() {
        events = []
        save()
    }

    /// 最近一次回传（不含离开记录），供界面/AI 上下文引用时用。
    var latestOpened: AppOpenEvent? { events.first(where: { $0.awaySeconds == nil }) }
}
