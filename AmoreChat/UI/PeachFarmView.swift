import Foundation
import GLKit
import Observation
import SwiftUI
import UIKit

/// 蜜桃农场（PeachFarm）C++ + Swift 薄壳版（fix50，fix53 修白屏/横屏）：
/// 游戏逻辑/渲染/几何/动画/碰撞寻路/粒子/昼夜/存档序列化/
/// AI 角色状态机/气泡投影排队全在共享 C++17 核心
/// （AmoreChat/PeachFarmCpp/farm_*，与安卓 fix37 同一份源码，
/// 经 PeachFarmBridge Objective-C++ 桥调用），旧 Swift
/// PeachFarmEngine/PeachFarmScene/PeachFarmModels 已删除，
/// 无双份逻辑。本文件只留宿主必须部分：
/// - 小手机入口与全屏视图容器（GLKView + EAGLContext 接入
///   C++ OpenGL ES 3.0 渲染，与安卓同一渲染代码）；
/// - 触摸转发（摇杆/拖动转视角/视角切换）；
/// - HUD/气泡原生 SwiftUI 文字渲染（跟随 C++ 投影坐标）；
/// - App 内部服务调用：AI 决策走 ChatController.structuredReply
///   现有管线（当前线路失败自动切候选域名、已输出不重试，
///   见 OpenAICompatibleBackend 线路切换；当前人设与记忆经
///   AICustomize.personaSystemPrompt 注入；后端下发模型与账号
///   防掉同主聊天），游戏层不另写模型请求、不写死接口/密钥、
///   不绕过线路切换；TTS 走人设音色 + 人设语音开关。
/// 渲染选型说明：OpenGL ES 在 iOS 已被 Apple 弃用（deprecated，
/// 仍可用、未移除），GLKit 同样弃用；当前系统（含 iOS 18/26）
/// EAGLContext OpenGLES3 仍可创建并正常渲染，弃用≠下线，短期
/// 风险低，但未来大版本存在被移除的可能，届时需把核心渲染层
/// 换 Metal 后端（逻辑/几何/状态机不受影响）。选它是因为与
/// 安卓共用同一份渲染代码、编译把握最高，且能做到 Retina
/// 全分辨率 + MSAA 4x 抗锯齿 + 120Hz；备选 SceneKit 适配层
/// 要在 Swift 重写一层场景同步、等于双份渲染逻辑，故不选。
/// fix53 白屏根因：GLKView enableSetNeedsDisplay=false 后必须有
/// GLKViewController 或 CADisplayLink 逐帧调 display() 才会跑
/// draw 回调，fix50-52 两者都没有（注释误以为关掉即持续渲染），
/// 首帧又可能在 session.start() 前被 guard 挡掉，连清屏都没
/// 发生，SwiftUI 白底透出=整屏白只有 HUD。现由 Coordinator 的
/// CADisplayLink（120Hz）驱动，并加渲染自检诊断条。横屏根因：
/// Info.plist 缺 UISupportedInterfaceOrientations（只有
/// project.yml INFOPLIST_KEY，与显式 info 文件并存不生效）+
/// 无人请求旋转；现 OrientationLock 动态掩码 + iOS16
/// requestGeometryUpdate，进农场自动横屏、退出恢复竖屏。
/// 决策只在进农场 / 玩家发消息 / 走近 TA / 45–90 秒定时触发，
/// 失败不发假台词，TA 在 C++ 状态机内保持自主活动。
/// 语音：气泡必发；朗读只在当前人设「主动语音」开时走人设音色
/// TTS（失败降级本地朗读，受本地朗读静音开关约束），人设关
/// 语音时全局开关也不能覆盖、只出气泡。同时只播一条，
/// 新 say 打断旧的。存档按人设分开（序列化在 C++，落盘在宿主）。

// MARK: - 存档落盘（宿主只管位置，序列化在 C++）

enum PeachFarmSaveStore {
    private static let keyPrefix = "amore.peachFarm.native.v2."
    private static let legacyDataKey = "amore.peachFarm.save.v1"

    static func key(personaID: UUID?) -> String {
        keyPrefix + (personaID?.uuidString ?? "default")
    }

    /// 读出可直接喂 pf_load_save 的 JSON 字符串：
    /// - fix50 起存的是核心 v2 JSON 字符串，原样返回；
    /// - fix49 Swift 版存的是 Data（字段名不同），在此一次性
    ///   迁移成核心 v2（金币/天数/时刻/田地葡萄/库存/位置/
    ///   衣服/电视衣柜都带过去，小麦→玉米、胡萝卜→向日葵，
    ///   因核心作物表无此二种，进度不丢）；
    /// - 更旧的 WebView 存档原样返回，核心只继承金币/天数。
    static func loadJSON(personaID: UUID?,
                         defaults: UserDefaults = .standard) -> String? {
        if let raw = defaults.string(forKey: key(personaID: personaID)),
           !raw.isEmpty {
            return raw
        }
        if let data = defaults.data(forKey: key(personaID: personaID)),
           let object = (try? JSONSerialization.jsonObject(with: data))
               as? [String: Any] {
            return migrateFix49Save(object)
        }
        if let legacy = defaults.data(forKey: legacyDataKey),
           let text = String(data: legacy, encoding: .utf8) {
            return text
        }
        return nil
    }

    static func storeJSON(_ json: String, personaID: UUID?,
                          defaults: UserDefaults = .standard) {
        defaults.set(json, forKey: key(personaID: personaID))
    }

    /// fix49 存档对象 -> 核心 v2 JSON（纯函数，可单测）。
    static func migrateFix49Save(_ old: [String: Any]) -> String? {
        func number(_ key: String) -> Double? {
            (old[key] as? NSNumber)?.doubleValue
        }
        func plot(_ raw: Any?) -> [String: Any] {
            guard let dict = raw as? [String: Any],
                  let crop = dict["crop"] as? String else {
                return ["kind": NSNull(), "stage": 0, "progress": 0]
            }
            let kind: String
            switch crop {
            case "strawberry": kind = "STRAWBERRY"
            case "peach": kind = "PEACH"
            case "grape": kind = "GRAPE"
            case "wheat": kind = "CORN"
            case "carrot": kind = "SUNFLOWER"
            default: return ["kind": NSNull(), "stage": 0, "progress": 0]
            }
            let progress = (dict["progress"] as? NSNumber)?.doubleValue ?? 0
            let watered = (dict["watered"] as? NSNumber)?.boolValue ?? false
            // 核心 stage：1 已种待浇水 2 生长中 3 可收获
            let stage = progress >= 1 ? 3 : (watered ? 2 : 1)
            return ["kind": kind, "stage": stage,
                    "progress": min(1, max(0, progress))]
        }
        var plots: [[String: Any]] = []
        let field = old["plots"] as? [Any] ?? []
        let grapes = old["grapes"] as? [Any] ?? []
        for index in 0..<12 {
            plots.append(plot(index < field.count ? field[index] : nil))
        }
        for index in 0..<4 {
            plots.append(plot(index < grapes.count ? grapes[index] : nil))
        }
        // 库存键：旧 rawValue -> 核心中文标签
        let inventoryNames = [
            "strawberry": "草莓", "peach": "桃子", "grape": "葡萄",
            "wheat": "玉米", "carrot": "向日葵",
            "egg": "鸡蛋", "wool": "羊毛", "milk": "牛奶",
        ]
        var inventory: [String: Int] = [:]
        if let rawInventory = old["inventory"] as? [String: Any] {
            for (key, value) in rawInventory {
                if let name = inventoryNames[key],
                   let count = (value as? NSNumber)?.intValue, count > 0 {
                    inventory[name] = count
                }
            }
        }
        let migrated: [String: Any] = [
            "v": 2,
            "coins": Int(number("coins") ?? 60),
            "day": Int(number("day") ?? 1),
            "hour": number("timeOfDay") ?? 8.5,
            "outfit": min(4, max(0, Int(number("outfitIndex") ?? 0))),
            "tvOn": (old["tvOn"] as? NSNumber)?.boolValue ?? false,
            "wardrobeOpen":
                (old["wardrobeOpen"] as? NSNumber)?.boolValue ?? false,
            "playerX": number("playerX") ?? 0,
            "playerZ": number("playerZ") ?? 4,
            "taX": number("taX") ?? 2.5,
            "taZ": number("taZ") ?? 1,
            "plots": plots,
            "inventory": inventory,
        ]
        guard let data = try? JSONSerialization.data(
            withJSONObject: migrated) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}

// MARK: - 农场会话（宿主：AI 决策 + 语音 + HUD 快照）

@MainActor
@Observable
final class PeachFarmSession: NSObject {
    /// C++ 核心桥（懒创建：SwiftUI 会反复求值 @State initialValue，
    /// 被丢弃的 session 不能白建一个游戏实例）。
    @ObservationIgnored lazy var bridge: PeachFarmBridge = {
        let persona = ContextLibraryStore.shared.library.selectedPersona
        let bridge = PeachFarmBridge(
            seed: UInt64(Date().timeIntervalSince1970 * 1000),
            taColorARGB: Self.taColorARGB(for: persona))
        bridge.loadSaveJSON(PeachFarmSaveStore.loadJSON(
            personaID: persona?.id))
        return bridge
    }()

    // HUD 快照（C++ 生成，SwiftUI 原生渲染）
    private(set) var coins = 0
    private(set) var day = 1
    private(set) var hour: Float = 8.5
    private(set) var actionLabel = ""
    private(set) var seedLabel = ""
    private(set) var bubbleText = ""
    private(set) var bubbleX: Float = 0.5
    private(set) var bubbleY: Float = 0.3
    private(set) var bubbleVisible = false
    private(set) var toastText: String?
    /// 玩家消息真回复失败时的小提示（原生提示，不是 TA 台词）。
    private(set) var notice: String?
    private(set) var speaking = false
    private(set) var firstPerson = false
    /// 渲染自检诊断（fix53）：非空时 HUD 顶部显示小条，
    /// 如降级路径在用/着色器错误/渲染循环没跑，不再静默白屏。
    private(set) var renderDiagnostic: String?

    // 触摸状态（宿主转发给 C++，不含逻辑）
    @ObservationIgnored var joyX: Float = 0
    @ObservationIgnored var joyY: Float = 0 // 屏幕方向：下为正（同安卓）
    @ObservationIgnored var camYaw: Float = 0.785
    @ObservationIgnored var camPitch: Float = 0

    @ObservationIgnored private weak var controller: ChatController?
    @ObservationIgnored private let onExit: () -> Void
    @ObservationIgnored private var closed = false
    @ObservationIgnored private var started = false
    @ObservationIgnored private var commands: [() -> Void] = []
    @ObservationIgnored private var recentDialogue: [String] = []
    @ObservationIgnored private var decisionInFlight = false
    @ObservationIgnored private var queuedPlayerMessage: String?
    @ObservationIgnored private var lastDecisionAt: Date?
    @ObservationIgnored private var periodicTask: Task<Void, Never>?
    @ObservationIgnored private var enteredTask: Task<Void, Never>?
    @ObservationIgnored private var noticeTask: Task<Void, Never>?
    @ObservationIgnored private var toastTask: Task<Void, Never>?
    @ObservationIgnored private var lastToastSeq = 0
    @ObservationIgnored private var lastTaStateJSON = "{}"
    @ObservationIgnored private var frameCount = 0
    @ObservationIgnored private let reader = SpeechReader()
    @ObservationIgnored private var voiceTask: Task<Void, Never>?
    @ObservationIgnored private var voiceGeneration = 0

    private static let allowedActions: Set<String> = [
        "farm", "feed", "home", "sit", "sleep", "follow", "idle",
    ]

    init(controller: ChatController, onExit: @escaping () -> Void) {
        self.controller = controller
        self.onExit = onExit
        super.init()
    }

    private var persona: PersonaProfile? {
        ContextLibraryStore.shared.library.selectedPersona
    }

    var taName: String {
        let name = persona?.name.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return name.isEmpty ? "TA" : name
    }

    var clockText: String {
        let total = Int(hour * 60) % (24 * 60)
        return String(format: "%02d:%02d", total / 60, total % 60)
    }

    /// 人设没有颜色字段：按人设 id 稳定取一个蜜桃系颜色，换人设颜色跟着换。
    private static func taColorARGB(for persona: PersonaProfile?) -> UInt32 {
        let palette: [UInt32] = [0xFFFF8FA3, 0xFFFFB26B, 0xFFFF7BAC,
                                 0xFFF6A5C0, 0xFFFFA07A, 0xFFE88CA0,
                                 0xFFF2B880, 0xFFD98CB3]
        let seed = persona?.id.uuidString ?? persona?.name ?? "TA"
        let hash = seed.unicodeScalars.reduce(0) { $0 &+ Int($1.value) }
        return palette[abs(hash) % palette.count]
    }

    func noteRenderDiagnostic(_ text: String?) {
        if renderDiagnostic != text { renderDiagnostic = text }
    }

    func start() {
        guard !started, !closed else { return }
        started = true
        startPeriodicDecisions()
        // 进农场先让 TA 真决策一次（打招呼/干活），不发预设台词。
        enteredTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(6))
            guard let self, !self.closed else { return }
            self.decide(trigger: .entered)
        }
    }

    func stop() {
        guard !closed else { return }
        closed = true
        periodicTask?.cancel(); periodicTask = nil
        enteredTask?.cancel(); enteredTask = nil
        noticeTask?.cancel(); noticeTask = nil
        toastTask?.cancel(); toastTask = nil
        stopVoice()
        // 离开兜底落盘：排空命令后取 C++ 存档快照按人设存。
        if started {
            drainCommands()
            PeachFarmSaveStore.storeJSON(bridge.saveJSON(),
                                         personaID: persona?.id)
        }
    }

    func exitFarm() {
        guard !closed else { return }
        stop()
        // 先恢复竖屏再关 cover，旋转与关闭动画一起完成；
        // onDisappear 还会再调一次（幂等）兜底其他关闭路径。
        OrientationLock.exitToPortrait()
        onExit()
    }

    func sendPlayerMessage(_ raw: String) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !closed else { return }
        let clipped = String(text.prefix(500))
        appendDialogue("主人：\(clipped)")
        decide(trigger: .playerMessage(clipped))
    }

    // MARK: 触摸转发（只排队/改宿主状态，逻辑在 C++）

    func lookDrag(delta: CGSize) {
        camYaw -= Float(delta.width) * 0.005
        if firstPerson {
            camPitch = min(1.1, max(-1.1,
                camPitch - Float(delta.height) * 0.004))
        }
    }

    func toggleCamera() {
        firstPerson.toggle()
        if firstPerson { camPitch = 0 }
    }

    func performInteract() {
        enqueue { [bridge] in bridge.interact() }
    }

    func cycleSeed() {
        enqueue { [bridge] in bridge.cycleSeed() }
    }

    private func enqueue(_ command: @escaping () -> Void) {
        commands.append(command)
    }

    private func drainCommands() {
        let pending = commands
        commands.removeAll()
        for command in pending { command() }
    }

    // MARK: 每帧（GLKView draw 回调，主线程）

    /// 返回需要应用的 contentScaleFactor 倍率变化（C++ 自适应降档）。
    func drawFrame(dt: Float) -> Float? {
        guard started, !closed else { return nil }
        drainCommands()
        let enteredNear = bridge.drawFrame(
            withDt: dt, joyX: joyX, joyY: joyY,
            camYaw: camYaw, camPitch: camPitch,
            firstPerson: firstPerson)
        if enteredNear { decide(trigger: .nearTA) }

        let snap = bridge.hudSnapshot()
        publish(snap)

        // 存档脏标记：C++ 生成快照，宿主按人设落盘。
        if bridge.saveDirty {
            let json = bridge.saveJSON()
            bridge.clearSaveDirty()
            PeachFarmSaveStore.storeJSON(json, personaID: persona?.id)
        }
        frameCount += 1
        if frameCount % 30 == 0 {
            lastTaStateJSON = bridge.taStateJSON()
        }
        return snap.qualityChanged ? snap.qualityScale : nil
    }

    private func publish(_ snap: PeachFarmHudSnapshot) {
        // 只在变化时写 Observable，避免 120Hz 无谓刷新 SwiftUI；
        // 气泡坐标跟随头部需逐帧（气泡可见时）。
        if coins != Int(snap.coins) { coins = Int(snap.coins) }
        if day != Int(snap.day) { day = Int(snap.day) }
        if abs(hour - snap.hour) > 0.01 { hour = snap.hour }
        if actionLabel != snap.actionLabel { actionLabel = snap.actionLabel }
        if seedLabel != snap.seedLabel { seedLabel = snap.seedLabel }
        if bubbleText != snap.bubble { bubbleText = snap.bubble }
        if bubbleVisible != snap.bubbleVisible {
            bubbleVisible = snap.bubbleVisible
        }
        if snap.bubbleVisible {
            if bubbleX != snap.bubbleX { bubbleX = snap.bubbleX }
            if bubbleY != snap.bubbleY { bubbleY = snap.bubbleY }
        }
        if Int(snap.toastSeq) != lastToastSeq {
            lastToastSeq = Int(snap.toastSeq)
            if lastToastSeq > 0, !snap.toast.isEmpty {
                toastText = snap.toast
                toastTask?.cancel()
                toastTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .seconds(2.6))
                    guard let self, !Task.isCancelled else { return }
                    self.toastText = nil
                }
            }
        }
    }

    // MARK: AI 决策（App 内部管线，游戏层不写模型请求）

    private enum Trigger {
        case entered
        case periodic
        case nearTA
        case playerMessage(String)

        var isPlayerMessage: Bool {
            if case .playerMessage = self { return true }
            return false
        }
    }

    private func startPeriodicDecisions() {
        guard periodicTask == nil else { return }
        periodicTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                // 45–90 秒随机一轮，不每帧/每秒调模型。
                try? await Task.sleep(for: .seconds(Double.random(in: 45...90)))
                guard let self, !self.closed else { return }
                self.decide(trigger: .periodic)
            }
        }
    }

    private func decide(trigger: Trigger, attempt: Int = 0) {
        guard !closed, let controller else { return }
        if decisionInFlight {
            // 玩家消息必须真回复：在途决策结束后补跑最新一条，不丢。
            if case .playerMessage(let text) = trigger {
                queuedPlayerMessage = text
            }
            return
        }
        // 非玩家消息触发先节流：主聊天正忙/刚决策过就跳过，TA 自主活动即可。
        if !trigger.isPlayerMessage {
            guard !controller.isGenerating else { return }
            if let lastDecisionAt,
               Date.now.timeIntervalSince(lastDecisionAt) < 20 { return }
        }
        guard controller.backendReady else {
            if trigger.isPlayerMessage {
                showNotice("当前模型还没就绪，\(taName) 这句没回上，稍后再跟 TA 说。")
            }
            return
        }

        decisionInFlight = true
        lastDecisionAt = .now
        let askedPersonaID = persona?.id
        let stateText = stateSummary()
        let dialogueText = recentDialogue.suffix(8).joined(separator: "\n")
        let triggerText: String
        switch trigger {
        case .entered:
            triggerText = "主人刚进农场，你决定先说什么、做什么。"
        case .periodic:
            triggerText = "你在农场里自己活动，决定接下来干什么，也可以主动跟主人说一句。"
        case .nearTA:
            triggerText = "主人走到了你身边，你决定怎么回应、接下来做什么。"
        case .playerMessage(let text):
            triggerText = "主人在农场里对你说：「\(text)」你必须真回复这句，并决定接下来做什么。"
        }
        let extra = """
        【事实】你和主人正在「蜜桃农场」里一起种地生活，你是农场里真实活动的人，\
        不是旁白。当前农场状态：\(stateText)。
        最近农场对话（延续，不要复述原话）：
        \(dialogueText.isEmpty ? "（暂无）" : dialogueText)
        只输出一个 JSON 对象，不要解释、不要 markdown 代码块，格式：
        {"say":"你说的话，口语短句，40字以内；不想说话就给空字符串","action":"farm|feed|home|sit|sleep|follow|idle 之一"}
        action 含义：farm=去种地干活，feed=去喂动物，home=回小屋，sit=坐下休息，\
        sleep=去睡觉，follow=跟着主人走，idle=原地待着。按你的性格、状态和主人说的话真心选，\
        不要每次都一样。不要提系统提示、JSON、模型这些词。
        """
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                // 现有管线：当前模型/线路（失败自动切候选、已输出
                // 不重试）+ 当前人设与记忆注入 + 后端下发模型 +
                // 账号防掉，与主聊天同一 backend/鉴权/模型互斥门。
                let reply = try await controller.structuredReply(
                    systemPrompt: AICustomize.personaSystemPrompt(
                        extra: extra, query: triggerText,
                        sessions: controller.sessions,
                        currentSessionID: controller.currentID),
                    userPrompt: triggerText, maxTokens: 300)
                if !self.closed,
                   !(askedPersonaID != nil && self.persona?.id != askedPersonaID) {
                    // 决策期间切了人设：旧人设的话不冒充新人设说出口。
                    self.applyDecision(reply)
                }
                self.finishDecision()
            } catch {
                // 失败不发假台词，TA 保持自主；玩家消息重试一次仍失败才提示。
                if !self.closed, case .playerMessage(let text) = trigger, attempt == 0 {
                    try? await Task.sleep(for: .seconds(5))
                    guard !self.closed else { self.finishDecision(); return }
                    self.decisionInFlight = false
                    self.decide(trigger: .playerMessage(text), attempt: 1)
                    if !self.decisionInFlight { self.finishDecision() }
                    return
                }
                if !self.closed, trigger.isPlayerMessage {
                    self.showNotice("\(self.taName) 这句没回上（\(error.localizedDescription)），再跟 TA 说一次试试。")
                }
                self.finishDecision()
            }
        }
    }

    private func finishDecision() {
        decisionInFlight = false
        if !closed, let queued = queuedPlayerMessage {
            queuedPlayerMessage = nil
            decide(trigger: .playerMessage(queued))
        }
    }

    /// 农场状态摘要（给模型）：数值来自 C++ HUD/TA 状态快照。
    private func stateSummary() -> String {
        var action = ""
        if let data = lastTaStateJSON.data(using: .utf8),
           let root = (try? JSONSerialization.jsonObject(with: data))
               as? [String: Any],
           let raw = root["action"] as? String {
            action = raw
        }
        let actionText: String
        switch action {
        case "farm": actionText = "正在种地干活"
        case "feed": actionText = "正在喂动物"
        case "home": actionText = "在小屋里或往小屋走"
        case "sit": actionText = "坐着休息"
        case "sleep": actionText = "在睡觉"
        case "follow": actionText = "跟着主人"
        case "walk": actionText = "在农场里走动"
        default: actionText = "在农场里活动"
        }
        return "第\(day)天\(clockText)，金币\(coins)，\(taName)\(actionText)"
    }

    /// 解析模型输出：优先 JSON {say,action}（可带 x/z 时移动 TA），
    /// 纯文本则整段当 say。空输出什么都不发，不拿模板充数。
    static func parseDecision(
        _ reply: String
    ) -> (say: String, action: String?, x: Double?, z: Double?) {
        var say = ""
        var action: String?
        var moveX: Double?
        var moveZ: Double?
        if let data = try? AICustomize.extractJSON(reply),
           let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
            say = ((root["say"] as? String) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if let raw = root["action"] as? String,
               allowedActions.contains(raw) {
                action = raw
            }
            moveX = (root["x"] as? NSNumber)?.doubleValue
            moveZ = (root["z"] as? NSNumber)?.doubleValue
        } else {
            var text = reply.trimmingCharacters(in: .whitespacesAndNewlines)
            if text.hasPrefix("```") {
                text = text.components(separatedBy: "\n").dropFirst()
                    .joined(separator: "\n")
                    .replacingOccurrences(of: "```", with: "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }
            say = text
        }
        return (String(say.prefix(160)), action, moveX, moveZ)
    }

    private func applyDecision(_ reply: String) {
        let decision = Self.parseDecision(reply)
        if !decision.say.isEmpty {
            appendDialogue("\(taName)：\(decision.say)")
            // 气泡排队/投影在 C++，宿主只下发 say 并原生渲染。
            let say = decision.say
            enqueue { [bridge] in bridge.taSay(say) }
            speak(decision.say)
        }
        if let x = decision.x, let z = decision.z {
            enqueue { [bridge] in bridge.taMoveX(x, z: z) }
        }
        if let action = decision.action {
            enqueue { [bridge] in bridge.taAction(action) }
        }
    }

    private func appendDialogue(_ line: String) {
        recentDialogue.append(line)
        if recentDialogue.count > 12 {
            recentDialogue = Array(recentDialogue.suffix(12))
        }
    }

    private func showNotice(_ text: String) {
        notice = text
        noticeTask?.cancel()
        noticeTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(6))
            guard let self, !Task.isCancelled else { return }
            self.notice = nil
        }
    }

    // MARK: 语音（人设开关说了算）

    /// 人设关「主动语音」只出气泡不朗读，全局开关不能覆盖；
    /// 人设开才用人设音色 TTS，失败降级本地朗读（本地静音时不降级）。
    private func speak(_ text: String) {
        guard let persona, persona.proactiveVoiceEnabled else { return }
        let current = ContextLibraryStore.shared.library.personas
            .first { $0.id == persona.id }
        guard current?.proactiveVoiceEnabled == true else { return }

        voiceGeneration += 1
        let generation = voiceGeneration
        voiceTask?.cancel()
        VoicePlayer.shared.stop()
        VoiceClipPlayer.shared.stop()
        reader.stop()
        setSpeaking(false)

        let token = controller?.serverAccessToken
        let voice = persona.selectedVoice
        voiceTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let data = try await BackendExtrasClient.synthesizeSpeech(
                    text: text, voice: voice, token: token)
                guard !Task.isCancelled, generation == self.voiceGeneration,
                      !self.closed else { return }
                try VoicePlayer.shared.play(data: data)
                self.setSpeaking(true)
                await self.waitUntilVoiceEnds(generation: generation) {
                    VoicePlayer.shared.isPlaying
                }
            } catch {
                guard !Task.isCancelled, generation == self.voiceGeneration,
                      !self.closed else { return }
                let muted = UserDefaults.standard
                    .object(forKey: "standalone.reader.muted") as? Bool ?? true
                guard !muted else { return }
                let voiceID = UserDefaults.standard
                    .string(forKey: "standalone.speech.voiceID") ?? ""
                self.reader.read(text, voiceID: voiceID)
                try? await Task.sleep(for: .milliseconds(400))
                guard generation == self.voiceGeneration, !self.closed else { return }
                if self.reader.isSpeaking { self.setSpeaking(true) }
                await self.waitUntilVoiceEnds(generation: generation) {
                    self.reader.isSpeaking
                }
            }
        }
    }

    private func setSpeaking(_ value: Bool) {
        speaking = value
        enqueue { [bridge] in bridge.setTaSpeaking(value) }
    }

    private func waitUntilVoiceEnds(
        generation: Int, isPlaying: @MainActor @escaping () -> Bool
    ) async {
        for _ in 0..<300 {
            if Task.isCancelled || generation != voiceGeneration || closed { return }
            if !isPlaying() { break }
            try? await Task.sleep(for: .milliseconds(200))
        }
        if generation == voiceGeneration, !closed { setSpeaking(false) }
    }

    private func stopVoice() {
        voiceGeneration += 1
        voiceTask?.cancel(); voiceTask = nil
        VoicePlayer.shared.stop()
        reader.stop()
        speaking = false
        if started {
            enqueue { [bridge] in bridge.setTaSpeaking(false) }
        }
    }
}

// MARK: - 全屏游戏页（SwiftUI 薄壳）

@MainActor
struct PeachFarmView: View {
    @State private var session: PeachFarmSession
    @State private var draft = ""
    @State private var showHelp = false
    @FocusState private var inputFocused: Bool
    @State private var lastDrag: CGSize?
    @State private var farmVisible = false

    init(controller: ChatController, onExit: @escaping () -> Void) {
        _session = State(initialValue: PeachFarmSession(
            controller: controller, onExit: onExit))
    }

    var body: some View {
        GeometryReader { geometry in
            // geometry.size 是安全区尺寸；气泡层 ignoresSafeArea
            // 用全屏坐标，须把安全区边距加回（横屏刘海/灵动岛在
            // 侧边，不加回气泡会横向错位约一个安全区宽度）。
            let insets = geometry.safeAreaInsets
            let fullSize = CGSize(
                width: geometry.size.width + insets.leading + insets.trailing,
                height: geometry.size.height + insets.top + insets.bottom)
            let landscape = fullSize.width > fullSize.height
            ZStack {
                // 底色先给天空色：GL 首帧出来前也不是白屏。
                Color(red: 0.62, green: 0.83, blue: 0.92)
                    .ignoresSafeArea()
                PeachFarmGLView(session: session)
                    .ignoresSafeArea()
                // 手势/气泡层与 GL 视图同坐标系（全屏），投影点才对得上
                gestureLayer
                    .ignoresSafeArea()
                bubbleLayer(size: fullSize)
                    .ignoresSafeArea()
                hud(landscape: landscape)
            }
        }
        // 全屏游戏：隐藏状态栏与 Home 指示条；底部 tab 栏在本页
        // 的 fullScreenCover 之下，天然被盖住。
        .statusBarHidden(true)
        .persistentSystemOverlays(.hidden)
        .accessibilityIdentifier("phone.peachFarm")
        .onAppear {
            // 打开自动横屏，不等用户手动转；呈现动画期间请求可能
            // 被系统忽略，动画完成后再补一次（仍在本页时）。
            farmVisible = true
            OrientationLock.enterLandscape()
            session.start()
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(450))
                // 450ms 内已退出则不补请求，避免退出后又被转横屏。
                if farmVisible { OrientationLock.enterLandscape() }
            }
        }
        .onDisappear {
            farmVisible = false
            session.stop()
            OrientationLock.exitToPortrait()
        }
        .sheet(isPresented: $showHelp) {
            helpSheet
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
    }

    // 拖动转视角（斜45环绕 / 第一人称转头）
    private var gestureLayer: some View {
        Color.clear
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 14)
                    .onChanged { value in
                        session.lookDrag(delta: CGSize(
                            width: value.translation.width
                                - (lastDrag?.width ?? 0),
                            height: value.translation.height
                                - (lastDrag?.height ?? 0)))
                        lastDrag = value.translation
                    }
                    .onEnded { _ in lastDrag = nil }
            )
            .onTapGesture {
                if inputFocused { inputFocused = false }
            }
    }

    @ViewBuilder
    private func bubbleLayer(size: CGSize) -> some View {
        if session.bubbleVisible, !session.bubbleText.isEmpty {
            VStack(spacing: 0) {
                HStack(alignment: .top, spacing: 6) {
                    Text(session.bubbleText)
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(.primary)
                        .multilineTextAlignment(.leading)
                    if session.speaking {
                        Image(systemName: "waveform")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Color(hex: 0xFF7BAC))
                            .symbolEffect(.variableColor.iterative,
                                          options: .repeating)
                    }
                }
                .padding(.horizontal, 13)
                .padding(.vertical, 9)
                .background(.ultraThinMaterial,
                            in: RoundedRectangle(cornerRadius: 16,
                                                 style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.55), lineWidth: 1))
                .shadow(color: .black.opacity(0.16), radius: 8, y: 3)
                Image(systemName: "arrowtriangle.down.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(Color.white.opacity(0.9))
                    .offset(y: -3)
            }
            .frame(maxWidth: 250)
            .position(x: size.width * CGFloat(session.bubbleX),
                      y: max(64, size.height * CGFloat(session.bubbleY) - 52))
            .allowsHitTesting(false)
            .transition(.scale(scale: 0.85).combined(with: .opacity))
            .animation(.spring(response: 0.32, dampingFraction: 0.8),
                       value: session.bubbleText)
        }
    }

    private func hud(landscape: Bool) -> some View {
        VStack(spacing: 8) {
            topBar
            if let diagnostic = session.renderDiagnostic {
                Text(diagnostic)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white)
                    .lineLimit(2)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Color.black.opacity(0.55), in: Capsule())
                    .allowsHitTesting(false)
            }
            if let toast = session.toastText {
                Text(toast)
                    .font(.system(size: 13, weight: .semibold))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(.ultraThinMaterial, in: Capsule())
                    .shadow(color: .black.opacity(0.12), radius: 6, y: 2)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
            Spacer()
            if let notice = session.notice {
                Text(notice)
                    .font(.system(size: 13, weight: .medium))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .background(.ultraThinMaterial,
                                in: RoundedRectangle(cornerRadius: 14,
                                                     style: .continuous))
                    .padding(.horizontal, 24)
                    .allowsHitTesting(false)
            }
            bottomBar(landscape: landscape)
        }
        // HUD 本体在安全区内（GeometryReader 默认），横屏侧边
        // 刘海/灵动岛与底部 Home 条都不会压住控件；再留 12 边距。
        .padding(.horizontal, 12)
        .padding(.vertical, landscape ? 4 : 8)
        .animation(.easeInOut(duration: 0.25), value: session.toastText)
    }

    private var topBar: some View {
        HStack(spacing: 8) {
            Button { session.exitFarm() } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 14, weight: .bold))
                    .frame(width: 38, height: 38)
                    .background(.ultraThinMaterial, in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("退出蜜桃农场")
            .accessibilityIdentifier("phone.peachFarm.exit")

            chip(icon: "dollarsign.circle.fill", text: "\(session.coins)",
                 tint: Color(hex: 0xF59B3C))
            chip(icon: "sun.max.fill",
                 text: "第\(session.day)天 \(session.clockText)",
                 tint: Color(hex: 0x4A90D9))
            Spacer()
            Button { session.toggleCamera() } label: {
                Image(systemName: session.firstPerson
                      ? "rotate.3d" : "eye.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .frame(width: 38, height: 38)
                    .background(.ultraThinMaterial, in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(session.firstPerson
                                ? "切换斜45度视角" : "切换第一人称")
            .accessibilityIdentifier("phone.peachFarm.camera")
            Button { showHelp = true } label: {
                Image(systemName: "questionmark")
                    .font(.system(size: 15, weight: .bold))
                    .frame(width: 38, height: 38)
                    .background(.ultraThinMaterial, in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("农场说明")
        }
    }

    private func chip(icon: String, text: String, tint: Color) -> some View {
        HStack(spacing: 5) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(tint)
            Text(text)
                .font(.system(size: 13, weight: .bold))
        }
        .padding(.horizontal, 10)
        .frame(height: 38)
        .background(.ultraThinMaterial, in: Capsule())
    }

    private func bottomBar(landscape: Bool) -> some View {
        VStack(spacing: landscape ? 6 : 10) {
            chatInput
                .frame(maxWidth: landscape ? 560 : .infinity)
            // 打字时键盘占下半屏，摇杆/动作钮先收起不挤输入框。
            if !inputFocused {
            HStack(alignment: .bottom, spacing: 10) {
                FarmJoystick(size: landscape ? 104 : 124) { vector in
                    // 摇杆上为正 -> C++ 约定下为正（同安卓宿主）
                    session.joyX = Float(vector.x)
                    session.joyY = Float(-vector.y)
                }
                Spacer()
                VStack(spacing: 10) {
                    Button { session.cycleSeed() } label: {
                        Text("🌱 \(session.seedLabel)")
                            .font(.system(size: 14, weight: .semibold))
                            .padding(.horizontal, 14)
                            .frame(height: 38)
                            .background(.ultraThinMaterial, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("切换种子")
                    .accessibilityIdentifier("phone.peachFarm.seed")
                    if !session.actionLabel.isEmpty {
                        Button { session.performInteract() } label: {
                            Text(session.actionLabel)
                                .font(.system(size: 14, weight: .bold))
                                .multilineTextAlignment(.center)
                                .foregroundStyle(.white)
                                .frame(width: landscape ? 76 : 86,
                                       height: landscape ? 76 : 86)
                                .background(
                                    LinearGradient(
                                        colors: [Color(hex: 0xFF8FA3),
                                                 Color(hex: 0xFF7BAC)],
                                        startPoint: .topLeading,
                                        endPoint: .bottomTrailing),
                                    in: Circle())
                                .shadow(color: Color(hex: 0xFF7BAC)
                                            .opacity(0.45),
                                        radius: 10, y: 4)
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(session.actionLabel)
                        .accessibilityIdentifier("phone.peachFarm.action")
                        .transition(.scale.combined(with: .opacity))
                    } else {
                        Color.clear.frame(width: landscape ? 76 : 86,
                                          height: landscape ? 76 : 86)
                    }
                }
            }
            }
        }
        .animation(.spring(response: 0.3, dampingFraction: 0.8),
                   value: session.actionLabel)
    }

    private var chatInput: some View {
        HStack(spacing: 8) {
            TextField("跟\(session.taName)说点什么…", text: $draft)
                .font(.system(size: 15))
                .submitLabel(.send)
                .focused($inputFocused)
                .onSubmit { sendDraft() }
                .padding(.horizontal, 14)
                .frame(height: 44)
                .background(.ultraThinMaterial, in: Capsule())
            Button { sendDraft() } label: {
                Image(systemName: "paperplane.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 44, height: 44)
                    .background(Color(hex: 0xFF7BAC), in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("发送给 TA")
            .accessibilityIdentifier("phone.peachFarm.send")
        }
    }

    private func sendDraft() {
        let text = draft
        draft = ""
        session.sendPlayerMessage(text)
    }

    private var helpSheet: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("蜜桃农场 🍑")
                    .font(.system(size: 22, weight: .bold))
                helpRow("摇杆 / 拖动", "摇杆移动，拖动屏幕转视角（斜45环绕、第一人称转头）")
                helpRow("眼睛按钮", "斜45度视角 ⇄ 第一人称；进农场自动横屏全屏，退出恢复竖屏")
                helpRow("种田", "右下先点种子切换选种子，走到空田点动作按钮种下，再浇水，成熟收获卖金币；葡萄架地块自动种葡萄带架。收获/收集累计达标有金币任务奖金")
                helpRow("动物", "鸡下蛋、羊产羊毛、牛产牛奶，产物好了点收集；小狗小猫会跟着你")
                helpRow("小屋", "房子不透明，进屋只有床（睡觉到天亮）、沙发（坐）、衣柜（打开换衣服）、电视（开关）四件家具")
                helpRow("TA", "\(session.taName)由当前人设的模型真接管，会自己干活、跟你说话，头顶气泡跟随；下方输入框可以直接跟 TA 聊。存档按人设分开保存")
                helpRow("昼夜", "一天约8分钟，夜里路灯和窗户会亮，萤火虫和花瓣粒子随昼夜切换")
            }
            .padding(20)
        }
    }

    private func helpRow(_ title: String, _ body: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.system(size: 15, weight: .bold))
            Text(body)
                .font(.system(size: 14))
                .foregroundStyle(.secondary)
        }
    }
}

extension Color {
    init(hex: UInt32) {
        self.init(red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255)
    }
}

// MARK: - 摇杆

private struct FarmJoystick: View {
    var size: CGFloat = 124
    let onChange: (CGPoint) -> Void
    @State private var knob = CGSize.zero

    var body: some View {
        ZStack {
            Circle()
                .fill(.ultraThinMaterial)
                .overlay(Circle().strokeBorder(
                    Color.white.opacity(0.5), lineWidth: 1))
                .frame(width: size, height: size)
            Image(systemName: "arrow.up")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(.secondary)
                .offset(y: -(size / 2 - 14))
            Circle()
                .fill(LinearGradient(
                    colors: [Color(hex: 0xFFB3C6), Color(hex: 0xFF8FA3)],
                    startPoint: .topLeading, endPoint: .bottomTrailing))
                .overlay(Circle().strokeBorder(
                    Color.white.opacity(0.75), lineWidth: 1.5))
                .shadow(color: .black.opacity(0.18), radius: 6, y: 3)
                .frame(width: size * 0.45, height: size * 0.45)
                .offset(knob)
        }
        .frame(width: size, height: size)
        .contentShape(Circle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { value in
                    let maxRadius: CGFloat = size * 0.32
                    var offset = value.translation
                    let length = sqrt(offset.width * offset.width
                                      + offset.height * offset.height)
                    if length > maxRadius {
                        offset.width *= maxRadius / length
                        offset.height *= maxRadius / length
                    }
                    knob = offset
                    onChange(CGPoint(x: offset.width / maxRadius,
                                     y: -offset.height / maxRadius))
                }
                .onEnded { _ in
                    knob = .zero
                    onChange(.zero)
                }
        )
        .accessibilityLabel("方向摇杆")
        .accessibilityIdentifier("phone.peachFarm.joystick")
    }
}

// MARK: - GLKView 容器（C++ OpenGL ES 渲染接入）

/// GLKView + EAGLContext(OpenGLES3)：Retina 全分辨率
/// （contentScaleFactor=nativeScale）+ MSAA 4x。
/// fix53 白屏修复：enableSetNeedsDisplay=false 时 GLKView 自己
/// 不会持续重绘，必须由 GLKViewController 或 CADisplayLink
/// 逐帧调 display()；fix50-52 两者都没有，draw 回调不跑。
/// 现 Coordinator 持有 CADisplayLink（ProMotion 120Hz）驱动，
/// 后台/离屏自动暂停（EAGL 后台渲染会被系统杀）。
/// ES3 上下文建不出来才回退 ES2，核心走 GLSL ES 1.00 降级
/// 路径并在 HUD 诊断条明示，不再拿 ES2 上下文喂 300 es 着色器
/// 静默白屏。GLKit/OpenGLES 已被 Apple 弃用但仍可用（见文件头）。
private struct PeachFarmGLView: UIViewRepresentable {
    let session: PeachFarmSession

    func makeCoordinator() -> Coordinator {
        Coordinator(session: session)
    }

    func makeUIView(context: Context) -> UIView {
        let container = UIView()
        container.backgroundColor = UIColor(red: 0.62, green: 0.83,
                                            blue: 0.92, alpha: 1)
        container.isOpaque = true
        guard let glContext = EAGLContext(api: .openGLES3)
                ?? EAGLContext(api: .openGLES2) else {
            // 两档上下文都建不出来（理论不会）：明示原因不白屏。
            let label = UILabel()
            label.text = "这台设备建不出 OpenGL ES 上下文，农场 3D 无法显示"
            label.textAlignment = .center
            label.numberOfLines = 0
            label.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(label)
            NSLayoutConstraint.activate([
                label.centerXAnchor.constraint(
                    equalTo: container.centerXAnchor),
                label.centerYAnchor.constraint(
                    equalTo: container.centerYAnchor),
                label.leadingAnchor.constraint(
                    equalTo: container.leadingAnchor, constant: 24),
                label.trailingAnchor.constraint(
                    equalTo: container.trailingAnchor, constant: -24),
            ])
            session.noteRenderDiagnostic("OpenGL ES 上下文创建失败")
            return container
        }
        let view = GLKView(frame: .zero, context: glContext)
        view.delegate = context.coordinator
        view.drawableColorFormat = .RGBA8888
        view.drawableDepthFormat = .format24
        view.drawableMultisample = .multisample4X   // MSAA 抗锯齿
        view.contentScaleFactor = UIScreen.main.nativeScale // 全分辨率
        // 关掉 setNeedsDisplay 驱动，改由 Coordinator 的
        // CADisplayLink 逐帧 display()（见上，fix53 根因）。
        view.enableSetNeedsDisplay = false
        view.backgroundColor = UIColor(red: 0.62, green: 0.83,
                                       blue: 0.92, alpha: 1)
        view.isOpaque = true
        view.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(view)
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            view.topAnchor.constraint(equalTo: container.topAnchor),
            view.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
        context.coordinator.attach(view)
        return container
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        if let glView = uiView.subviews.first as? GLKView {
            context.coordinator.attach(glView)
        }
    }

    static func dismantleUIView(_ uiView: UIView,
                                coordinator: Coordinator) {
        coordinator.detach()
        (uiView.subviews.first as? GLKView)?.delegate = nil
    }

    @MainActor
    final class Coordinator: NSObject, GLKViewDelegate {
        private let session: PeachFarmSession
        private weak var glView: GLKView?
        private var displayLink: CADisplayLink?
        private var surfaceReady = false
        private var lastDrawableSize = CGSize.zero
        private var lastDrawAt: TimeInterval = 0
        private var attachedAt: TimeInterval = 0
        private var watchdogFired = false
        private var observers: [NSObjectProtocol] = []

        init(session: PeachFarmSession) {
            self.session = session
            super.init()
        }

        func attach(_ view: GLKView) {
            glView = view
            guard displayLink == nil else { return }
            attachedAt = CACurrentMediaTime()
            // 渲染循环驱动者（fix53）：没有它 draw 回调永不跑。
            let link = CADisplayLink(target: self,
                                     selector: #selector(tick))
            if #available(iOS 15.0, *) {
                link.preferredFrameRateRange = CAFrameRateRange(
                    minimum: 60, maximum: 120, preferred: 120)
            } else {
                link.preferredFramesPerSecond = 120
            }
            link.add(to: .main, forMode: .common)
            displayLink = link
            // 进后台立刻停渲染（EAGL 后台绘制会被系统终止），
            // 回前台恢复；旋转/呈现动画期间 .common 模式不停帧。
            let center = NotificationCenter.default
            observers = [
                center.addObserver(
                    forName: UIApplication.willResignActiveNotification,
                    object: nil, queue: .main) { [weak self] _ in
                    self?.displayLink?.isPaused = true
                },
                center.addObserver(
                    forName: UIApplication.didBecomeActiveNotification,
                    object: nil, queue: .main) { [weak self] _ in
                    self?.displayLink?.isPaused = false
                    self?.lastDrawAt = 0
                },
            ]
        }

        func detach() {
            displayLink?.invalidate()
            displayLink = nil
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            glView = nil
        }

        @objc private func tick() {
            guard let glView, glView.window != nil,
                  glView.bounds.width > 0, glView.bounds.height > 0
            else { return }
            // GLKView.display() 内部把 context 设为 current 后
            // 同步回调 glkView(_:drawIn:) 并呈现 drawable。
            glView.display()
            runWatchdog()
        }

        /// 渲染自检：挂载 2 秒后核对 C++ 真绘制帧数与诊断串，
        /// 循环没跑/着色器挂/降级在用都在 HUD 明示，不等报白屏。
        private func runWatchdog() {
            guard !watchdogFired,
                  CACurrentMediaTime() - attachedAt > 2 else { return }
            watchdogFired = true
            let frames = session.bridge.framesDrawn
            let error = session.bridge.renderError
            if frames == 0 {
                session.noteRenderDiagnostic(
                    "渲染循环未出帧（frames=0）"
                        + (error.isEmpty ? "" : "：\(error)"))
            } else if !error.isEmpty {
                session.noteRenderDiagnostic("渲染诊断：\(error)")
            } else {
                session.noteRenderDiagnostic(nil)
            }
        }

        // GLKView 在调用 delegate 前已把 EAGLContext 设为 current，
        // 且回调在主线程：与宿主命令队列同线程串行，无锁。
        func glkView(_ view: GLKView, drawIn rect: CGRect) {
            EAGLContext.setCurrent(view.context)
            if !surfaceReady {
                session.bridge.glSurfaceCreated()
                surfaceReady = true
                lastDrawableSize = .zero
                let error = session.bridge.renderError
                if !error.isEmpty {
                    session.noteRenderDiagnostic("渲染诊断：\(error)")
                }
            }
            // drawable 实际像素尺寸为准（含 contentScaleFactor 与
            // 横竖屏旋转后的重分配），不拿 bounds×scale 猜。
            let drawable = CGSize(width: CGFloat(view.drawableWidth),
                                  height: CGFloat(view.drawableHeight))
            guard drawable.width > 0, drawable.height > 0 else { return }
            if drawable != lastDrawableSize {
                lastDrawableSize = drawable
                session.bridge.glSurfaceChangedWidth(
                    Int(drawable.width), height: Int(drawable.height))
            }
            let now = CACurrentMediaTime()
            let dt = lastDrawAt == 0 ? Float(1.0 / 60.0)
                : Float(min(0.05, max(0.001, now - lastDrawAt)))
            lastDrawAt = now
            if let quality = session.drawFrame(dt: dt) {
                // C++ 自适应降档/恢复：调渲染分辨率（仍全屏显示）
                view.contentScaleFactor =
                    UIScreen.main.nativeScale * CGFloat(quality)
                view.setNeedsLayout()
            }
        }
    }
}
