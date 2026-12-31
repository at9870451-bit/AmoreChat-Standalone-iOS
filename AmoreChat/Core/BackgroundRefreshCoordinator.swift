import BackgroundTasks
import Foundation
import UIKit

/// Registers before application launch finishes. This is not a permission prompt;
/// only iOS/the user can enable Background App Refresh and choose execution time.
@MainActor
final class BackgroundRefreshAppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        BackgroundRefreshCoordinator.shared.register()
        return true
    }

    /// 方向掩码动态切换（fix53）：默认竖屏，进蜜桃农场由
    /// OrientationLock 切横屏、退出恢复竖屏。Info.plist 已声明
    /// 竖+左右横，这里决定当前真正允许哪组。
    func application(_ application: UIApplication,
                     supportedInterfaceOrientationsFor window: UIWindow?)
        -> UIInterfaceOrientationMask {
        OrientationLock.shared.mask
    }
}

/// Background tasks refresh anonymous public configuration, and — only when the
/// user enabled persona autonomous mode — best-effort run one autonomous round
/// with the user's own BYOK model (see PersonaAutonomyEngine.backgroundRunOnce).
/// They do not restore an account, rotate JWTs, or read conversations; server
/// models are never invoked in background (foreground catch-up covers them).
@MainActor
final class BackgroundRefreshCoordinator {
    static let shared = BackgroundRefreshCoordinator()
    private let scheduler = BGTaskScheduler.shared
    private let defaults = UserDefaults.standard
    private var registered = false
    private var active: Run?

    private final class Run {
        let task: BGTask
        var worker: Task<Void, Never>?
        var deadline: Task<Void, Never>?
        var completed = false
        init(task: BGTask) { self.task = task }
    }

    private init() {}

    private var enabled: Bool {
        defaults.object(forKey: BackgroundRefreshPolicy.preferenceKey) == nil ||
        defaults.bool(forKey: BackgroundRefreshPolicy.preferenceKey)
    }
    private var isolatedTest: Bool {
        let arguments = ProcessInfo.processInfo.arguments
        return arguments.contains("--isolated-ui-test") || arguments.contains("--ui-test-bypass-auth") ||
            arguments.contains("--signed-out-ui-test") || ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }
    private var allowed: Bool {
        BackgroundRefreshPolicy.canSchedule(isEnabled: enabled,
            isSystemAvailable: UIApplication.shared.backgroundRefreshStatus == .available &&
                !ProcessInfo.processInfo.isLowPowerModeEnabled,
            isTestMode: isolatedTest)
    }

    func register() {
        guard !registered, !isolatedTest else { return }
        let refreshOK = scheduler.register(forTaskWithIdentifier: BackgroundRefreshPolicy.taskIdentifier,
                                        using: .main) { task in
            MainActor.assumeIsolated {
                BackgroundRefreshCoordinator.shared.handle(task)
            }
        }
        // BGProcessingTask 时间窗更长，适合自主模式真调一轮模型；
        // 与 AppRefresh 双排，系统给哪个跑哪个（同一时刻只跑一个，见 handle）。
        let processingOK = scheduler.register(forTaskWithIdentifier: BackgroundRefreshPolicy.processingIdentifier,
                                        using: .main) { task in
            MainActor.assumeIsolated {
                BackgroundRefreshCoordinator.shared.handle(task)
            }
        }
        registered = refreshOK || processingOK
    }

    /// Called on background transition or explicit preference changes. A single
    /// pending identifier is replaced, not a timer/loop or a new task per message.
    func schedule() {
        guard registered, allowed else {
            scheduler.cancel(taskRequestWithIdentifier: BackgroundRefreshPolicy.taskIdentifier)
            scheduler.cancel(taskRequestWithIdentifier: BackgroundRefreshPolicy.processingIdentifier)
            return
        }
        let earliest = BackgroundRefreshPolicy.earliestBeginDate(now: Date())
        let refresh = BGAppRefreshTaskRequest(identifier: BackgroundRefreshPolicy.taskIdentifier)
        refresh.earliestBeginDate = earliest
        try? scheduler.submit(refresh)
        let processing = BGProcessingTaskRequest(identifier: BackgroundRefreshPolicy.processingIdentifier)
        processing.earliestBeginDate = earliest
        processing.requiresNetworkConnectivity = true
        processing.requiresExternalPower = false
        try? scheduler.submit(processing)
        // Disabled/limited scheduling is normal; never poll or tight-retry.
    }

    func preferenceDidChange() {
        if !allowed, let run = active { complete(run, success: false) }
        schedule()
    }

    private func handle(_ task: BGTask) {
        guard active == nil, allowed else {
            task.setTaskCompleted(success: false)
            schedule()
            return
        }
        let run = Run(task: task)
        active = run
        schedule() // A hint for the next system-chosen opportunity, never fixed timing.
        task.expirationHandler = { [weak self, weak run] in
            Task { @MainActor in
                guard let self, let run else { return }
                self.complete(run, success: false)
            }
        }
        run.deadline = Task { [weak self, weak run] in
            // 自主模式开启时给模型一轮多留几秒（系统仍可能提前过期，属尽力而为）。
            let isProcessing = task.identifier == BackgroundRefreshPolicy.processingIdentifier
            let limit = PersonaAutonomyEngine.shared.isEnabled
                ? (isProcessing ? 150 : max(BackgroundRefreshPolicy.refreshTimeout, 28))
                : BackgroundRefreshPolicy.refreshTimeout
            do { try await Task.sleep(for: .seconds(limit)) }
            catch { return }
            guard let self, let run else { return }
            self.complete(run, success: false)
        }
        run.worker = Task { [weak self, weak run] in
            // 自主模式后台尽力一轮（真调自有 API 模型；未开启/未到期直接跳过）。
            await PersonaAutonomyEngine.shared.backgroundRunOnce()
            do {
                let snapshot = try await BackgroundPublicConfigFetcher.fetch()
                try Task.checkCancellation()
                guard let self, let run, self.active === run, !run.completed else { return }
                guard self.allowed else { self.complete(run, success: false); return }
                try await BackgroundPublicConfigStore.shared.save(snapshot, origin: BackendConfig.baseURL)
                try Task.checkCancellation()
                self.complete(run, success: true)
            } catch {
                guard let self, let run else { return }
                self.complete(run, success: false)
            }
        }
    }

    private func complete(_ run: Run, success: Bool) {
        guard active === run, !run.completed else { return }
        run.completed = true
        active = nil
        run.task.expirationHandler = nil
        run.worker?.cancel()
        run.deadline?.cancel()
        run.worker = nil
        run.deadline = nil
        run.task.setTaskCompleted(success: success)
    }
}

private enum BackgroundPublicConfigFetcher {
    private enum Failure: Error { case unavailable }

    static func fetch() async throws -> BackgroundRefreshSnapshot {
        try Task.checkCancellation()
        let url = BackendConfig.apiURL("/api/v1/public/config")
        guard sameOrigin(url, BackendConfig.baseURL) else { throw Failure.unavailable }
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.waitsForConnectivity = false
        config.timeoutIntervalForRequest = BackgroundRefreshPolicy.refreshTimeout
        config.timeoutIntervalForResource = BackgroundRefreshPolicy.refreshTimeout
        let session = URLSession(configuration: config, delegate: ModelNoRedirect.shared, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.timeoutInterval = BackgroundRefreshPolicy.refreshTimeout
        request.httpShouldHandleCookies = false
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        // No Authorization header, Keychain access, or CDN verification cookies.
        let (bytes, response) = try await session.bytes(for: request, delegate: ModelNoRedirect.shared)
        defer { bytes.task.cancel() }
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              let actual = http.url, sameOrigin(actual, url),
              let mime = http.mimeType?.lowercased(), mime == "application/json" || mime.hasSuffix("+json"),
              http.expectedContentLength <= 262_144 else { throw Failure.unavailable }
        var data = Data()
        for try await byte in bytes {
            try Task.checkCancellation()
            guard data.count < 262_144 else { throw Failure.unavailable }
            data.append(byte)
        }
        try Task.checkCancellation()
        let value = try JSONDecoder().decode(BackendPublicConfig.self, from: data)
        return BackgroundRefreshSnapshot(origin: BackendConfig.baseURL.absoluteString,
                                         fetchedAt: Date(), publicConfig: value)
    }

    private static func sameOrigin(_ lhs: URL, _ rhs: URL) -> Bool {
        lhs.scheme?.lowercased() == "https" && rhs.scheme?.lowercased() == "https" &&
        lhs.host?.lowercased() == rhs.host?.lowercased() &&
        (lhs.port ?? 443) == (rhs.port ?? 443) && lhs.user == nil && lhs.password == nil
    }
}
