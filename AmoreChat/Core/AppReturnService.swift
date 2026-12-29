//
//  AppReturnService.swift
//  AmoreChat
//
//  私有 API 弹回：用户切到其他 App 后自动拉回本 App（约 1 秒内）。
//  生效条件：
//    1) 签名时注入 entitlements（见 app-return-entitlements.plist）：
//       com.apple.springboard.launchapplications
//       com.apple.backboardd.launchapplications
//    2) Info.plist 增加 UIBackgroundModes = audio（后台静音音频保活）
//    3) 仅侧载/自签（esign、TrollStore 等）；上架会被拒（私有 API）
//

import AVFoundation
import Combine
import Darwin
import UIKit

// MARK: - SpringBoardServices 私有桥

private enum SpringBoardServices {

    private static let handle: UnsafeMutableRawPointer? = {
        dlopen("SpringBoardServices", RTLD_LAZY)
            ?? dlopen("/System/Library/PrivateFrameworks/SpringBoardServices.framework/SpringBoardServices", RTLD_LAZY)
    }()

    static var available: Bool { handle != nil }

    private static func symbol(_ name: String) -> UnsafeMutableRawPointer? {
        guard let h = handle else { return nil }
        return dlsym(h, name)
    }

    static func springBoardPort() -> mach_port_t {
        typealias Fn = @convention(c) () -> mach_port_t
        guard let p = symbol("SBSSpringBoardServerPort") else { return 0 }
        return unsafeBitCast(p, to: Fn.self)()
    }

    static func frontmostIdentifier(port: mach_port_t) -> String? {
        typealias Fn = @convention(c) (mach_port_t) -> CFString?
        guard let p = symbol("SBSCopyFrontmostApplicationDisplayIdentifier") else { return nil }
        let fn = unsafeBitCast(p, to: Fn.self)
        guard let cf = fn(port) else { return nil }
        // SBSCopy* 遵循 Copy 规则（+1），用 passUnretained+takeRetainedValue 正好消费该引用，不泄漏。
        return Unmanaged<CFString>.passUnretained(cf).takeRetainedValue() as String
    }

    @discardableResult
    static func launch(_ identifier: String) -> Bool {
        typealias FnA = @convention(c) (CFString, CFDictionary?) -> Int32
        typealias FnB = @convention(c) (CFString, Bool) -> Void
        if let p = symbol("SBSLaunchApplicationWithIdentifierAndLaunchOptions") {
            let fn = unsafeBitCast(p, to: FnA.self)
            return fn(identifier as CFString, nil) == 0
        }
        if let p = symbol("SBSLaunchApplicationWithIdentifier") {
            let fn = unsafeBitCast(p, to: FnB.self)
            fn(identifier as CFString, false)
            return true
        }
        return false
    }
}

// MARK: - 服务

@MainActor
final class AppReturnService: NSObject, ObservableObject {

    static let shared = AppReturnService()
    private static let enabledKey = "appReturn.autoBounce.enabled"

    /// 设置里的总开关
    @Published var isEnabled: Bool = UserDefaults.standard.bool(forKey: "appReturn.autoBounce.enabled") {
        didSet {
            UserDefaults.standard.set(isEnabled, forKey: Self.enabledKey)
            if isEnabled { start() } else { stop() }
        }
    }

    /// 运行状态（用于设置页展示「已生效 / 权限未生效」）
    @Published private(set) var running: Bool = false
    /// 调试用：最近一次读到的前台 App
    @Published private(set) var lastFrontmost: String?
    /// 启动探活没读到前台 App：私有权限可能未注入（仍继续尝试轮询，不直接判死）。
    @Published private(set) var permissionProbeFailed: Bool = false

    private var timer: Timer?
    private var player: AVAudioPlayer?
    private var bgTask: UIBackgroundTaskIdentifier = .invalid
    private var interruptionObserver: NSObjectProtocol?
    private var graceUntil: Date = .distantPast
    /// 白名单 Bundle ID：这些 App 能打开不弹回，其余弹回。
    private(set) var whitelist: Set<String> = []

    private let pollInterval: TimeInterval = 0.6
    /// 这些「前台」不算切走：主屏幕 / 空值
    private let skipIdentifiers: Set<String> = ["", "com.apple.springboard"]

    private var myBundleID: String { Bundle.main.bundleIdentifier ?? "" }

    private override init() { super.init() }

    /// 临时放行：打开链接、跳快捷指令等场景，N 秒内不拉回
    func allowExit(for seconds: TimeInterval = 60) {
        graceUntil = Date().addingTimeInterval(seconds)
        // B 方案通知弹回共用同一放行窗口（打开快捷指令/支付页不弹通知）。
        AppReturnNotifyService.shared.allowExit(for: seconds)
    }

    /// 与当前启用人设的「锁其他 App」开关同步（人设是唯一开关来源）。
    func syncWithPersonaLock(enabled: Bool, whitelist: [String] = []) {
        self.whitelist = Set(whitelist)
        if isEnabled != enabled {
            isEnabled = enabled
        } else if enabled {
            start()
        }
    }

    func start() {
        guard !running else { return }
        guard SpringBoardServices.available else {
            NSLog("[AppReturn] SpringBoardServices 不可用（私有符号缺失）")
            return
        }
        running = true
        // 探活：前台时应能读到自己；读不到多半是 entitlements 没注入，界面据此提示重签/快捷指令兜底。
        let front = SpringBoardServices.frontmostIdentifier(port: SpringBoardServices.springBoardPort())
        lastFrontmost = front
        permissionProbeFailed = (front == nil)
        beginAudioKeepAlive()
        beginBackgroundTask()
        schedulePollTimer()
    }

    func stop() {
        running = false
        timer?.invalidate(); timer = nil
        endBackgroundTask()
        player?.stop(); player = nil
        if let obs = interruptionObserver {
            NotificationCenter.default.removeObserver(obs)
            interruptionObserver = nil
        }
        // 不 setActive(false)：避免关锁时打断正在播放的语音条/TTS；静音播放器已停，session 保持 mixWithOthers 无碍。
    }

    // MARK: 轮询

    private func schedulePollTimer() {
        timer?.invalidate()
        let t = Timer(timeInterval: pollInterval, repeats: true) { [weak self] _ in
            guard let self else { return }
            Task { @MainActor in self.tick() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func tick() {
        guard running, isEnabled else { return }
        // 本 App 在前台时没必要查
        guard UIApplication.shared.applicationState != .active else { return }
        let port = SpringBoardServices.springBoardPort()
        guard let front = SpringBoardServices.frontmostIdentifier(port: port) else { return }
        lastFrontmost = front
        guard !skipIdentifiers.contains(front), front != myBundleID, !whitelist.contains(front) else { return }
        if Date() < graceUntil { return }
        // 弹回后出惩罚卡片（AI 真写文案），回前台时消费。
        AppLockCardState.shared.markPendingReturn()
        SpringBoardServices.launch(myBundleID)
    }

    // MARK: 后台保活（静音音频）

    private func beginAudioKeepAlive() {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            try session.setActive(true)
            let p = try AVAudioPlayer(contentsOf: Self.silentAudioURL())
            p.numberOfLoops = -1
            p.volume = 0.01
            p.prepareToPlay()
            p.play()
            player = p
            interruptionObserver = NotificationCenter.default.addObserver(
                forName: AVAudioSession.interruptionNotification, object: nil, queue: nil
            ) { [weak self] _ in
                Task { @MainActor in self?.player?.play() }
            }
        } catch {
            NSLog("[AppReturn] 音频保活失败: \(error.localizedDescription)")
        }
    }

    /// 生成 0.2 秒纯静音 wav（8000Hz 单声道 16bit）
    private static func silentAudioURL() -> URL {
        let url = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("amore_silence.wav")
        if !FileManager.default.fileExists(atPath: url.path) {
            let sampleRate = 8000
            let frames = Int(Double(sampleRate) * 0.2)
            var data = Data()
            func append(_ s: String) { data.append(s.data(using: .ascii)!) }
            func append32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
            func append16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
            append("RIFF"); append32(UInt32(36 + frames * 2)); append("WAVE")
            append("fmt "); append32(16); append16(1); append16(1)
            append32(UInt32(sampleRate)); append32(UInt32(sampleRate * 2)); append16(2); append16(16)
            append("data"); append32(UInt32(frames * 2))
            data.append(contentsOf: [UInt8](repeating: 0, count: frames * 2))
            try? data.write(to: url)
        }
        return url
    }

    // MARK: 后台任务兜底

    private func beginBackgroundTask() {
        endBackgroundTask()
        bgTask = UIApplication.shared.beginBackgroundTask(withName: "AppReturn.keepAlive") { [weak self] in
            self?.endBackgroundTask()
        }
    }

    private func endBackgroundTask() {
        guard bgTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(bgTask)
        bgTask = .invalid
    }
}
