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
        let task: BGAppRefreshTask
        var worker: Task<Void, Never>?
        var deadline: Task<Void, Never>?
        var completed = false
        init(task: BGAppRefreshTask) { self.task = task }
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
        registered = scheduler.register(forTaskWithIdentifier: BackgroundRefreshPolicy.taskIdentifier,
                                        using: .main) { task in
            // BGTaskScheduler dispatches onto the main queue requested above.
            MainActor.assumeIsolated {
                guard let refresh = task as? BGAppRefreshTask else {
                    task.setTaskCompleted(success: false)
                    return
                }
                BackgroundRefreshCoordinator.shared.handle(refresh)
            }
        }
    }

    /// Called on background transition or explicit preference changes. A single
    /// pending identifier is replaced, not a timer/loop or a new task per message.
    func schedule() {
        guard registered, allowed else {
            scheduler.cancel(taskRequestWithIdentifier: BackgroundRefreshPolicy.taskIdentifier)
            return
        }
        let request = BGAppRefreshTaskRequest(identifier: BackgroundRefreshPolicy.taskIdentifier)
        request.earliestBeginDate = BackgroundRefreshPolicy.earliestBeginDate(now: Date())
        do { try scheduler.submit(request) }
        catch {
            // Disabled/limited scheduling is normal. Do not poll, log auth data,
            // show a false permission grant, or retry in a tight loop.
        }
    }

    func preferenceDidChange() {
        if !allowed, let run = active { complete(run, success: false) }
        schedule()
    }

    private func handle(_ task: BGAppRefreshTask) {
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
            let limit = PersonaAutonomyEngine.shared.isEnabled
                ? max(BackgroundRefreshPolicy.refreshTimeout, 28)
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
