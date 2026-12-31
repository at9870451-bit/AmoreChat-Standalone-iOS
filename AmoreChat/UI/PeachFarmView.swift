import Foundation
import GLKit
import Observation
import SwiftUI
import UIKit

// MARK: - 存档落盘（宿主只管位置，序列化在 C++）

enum PeachFarmSaveStore {
    private static let keyPrefix = "amore.peachFarm.native.v2."
    private static let legacyDataKey = "amore.peachFarm.save.v1"

    static func key(personaID: UUID?) -> String {
        keyPrefix + (personaID?.uuidString ?? "default")
    }

    // 同一个人设键贯穿 fix49 至今；键名的 v2 不是档内版本。
    // 原生 v2/v3（包括 Data 形式的备份）一律保留原文和未知字段。
    static func loadJSON(personaID: UUID?,
                         defaults: UserDefaults = .standard) -> String? {
        let id = key(personaID: personaID)
        if let raw = defaults.object(forKey: id) as? String, !raw.isEmpty {
            return raw
        }
        if let data = defaults.data(forKey: id),
           let object = (try? JSONSerialization.jsonObject(with: data))
               as? [String: Any] {
            if object["v"] != nil || (object["version"] as? Int ?? 0) >= 3 {
                return String(data: data, encoding: .utf8)
            }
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
            case "wheat": kind = "WHEAT"
            case "carrot": kind = "CARROT"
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
            "wheat": "小麦", "carrot": "胡萝卜",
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
    // 存档归属在进场时钉死。人设就地修改仍可读到最新音色、开关和记忆；
    // 若切成另一个人设，旧会话退出，绝不把游戏状态写到新人的档里。
    @ObservationIgnored private let owner: PersonaProfile?
    @ObservationIgnored private var suspended = false
    @ObservationIgnored private var decisionTask: Task<Void, Never>?
    @ObservationIgnored private var controls = FarmControls()
    @ObservationIgnored lazy var bridge: PeachFarmBridge = {
        let bridge = PeachFarmBridge(
            seed: UInt64(Date().timeIntervalSince1970 * 1000),
            taColorARGB: Self.taColorARGB(for: owner))
        bridge.loadSaveJSON(PeachFarmSaveStore.loadJSON(
            personaID: owner?.id))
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
    @ObservationIgnored private let reader = SpeechReader()
    @ObservationIgnored private var voiceTask: Task<Void, Never>?
    @ObservationIgnored private var voiceGeneration = 0

    private static let allowedActions: Set<String> = [
        "farm", "feed", "home", "sit", "sleep", "follow", "idle",
    ]

    init(controller: ChatController, onExit: @escaping () -> Void) {
        self.controller = controller
        self.owner = ContextLibraryStore.shared.library.selectedPersona
        self.onExit = onExit
        super.init()
    }

    private var persona: PersonaProfile? {
        ContextLibraryStore.shared.library.selectedPersona
    }

    var canSpeak: Bool {
        guard let current = persona else { return false }
        return current.id == owner?.id && current.proactiveVoiceEnabled && !suspended && !closed
    }

    func recheckPersona() {
        if persona?.id != owner?.id { exitFarm() }
        else if !canSpeak, voiceTask != nil { stopVoice() }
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

    private func save() {
        PeachFarmSaveStore.storeJSON(bridge.saveJSON(), personaID: owner?.id)
        bridge.clearSaveDirty()
    }

    func setSuspended(_ value: Bool) {
        guard !closed, suspended != value else { return }
        suspended = value
        if value {
            releaseStick()
            stopVoice()
            if started { drainCommands(); save() }
        } else if !decisionInFlight, let next = queuedPlayerMessage {
            queuedPlayerMessage = nil
            decide(trigger: .playerMessage(next))
        }
    }

    func stop() {
        guard !closed else { return }
        closed = true
        decisionTask?.cancel(); decisionTask = nil
        periodicTask?.cancel(); periodicTask = nil
        enteredTask?.cancel(); enteredTask = nil
        noticeTask?.cancel(); noticeTask = nil
        toastTask?.cancel(); toastTask = nil
        stopVoice()
        // 离开兜底落盘：排空命令后取 C++ 存档快照按人设存。
        if started {
            drainCommands()
            save()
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
        enqueue { [bridge] in bridge.taAction("listen") }
        let clipped = String(text.prefix(500))
        appendDialogue("主人：\(clipped)")
        decide(trigger: .playerMessage(clipped))
    }

    // MARK: 触摸转发（只排队/改宿主状态，逻辑在 C++）

    func lookDrag(delta: CGSize) {
        controls.look(delta: delta, firstPerson: firstPerson)
    }

    func moveStick(_ vector: CGPoint) {
        controls.joyX = Float(vector.x)
        controls.joyY = Float(vector.y)
    }

    func releaseStick() { moveStick(.zero) }

    func toggleCamera() {
        firstPerson.toggle()
        controls.limitPitch(firstPerson: firstPerson)
    }

    func toggleVista() {
        // 第一人称下核心已经退出全景。切回斜视并且只切一次景别，
        // 不在 Swift 复制一份可能与移动、交互失步的全景状态。
        firstPerson = false
        controls.limitPitch(firstPerson: false)
        enqueue { [bridge] in bridge.taAction("vista") }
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

    func drawFrame(dt: Float) {
        guard started, !suspended, !closed else { return }
        drainCommands()
        let enteredNear = bridge.drawFrame(
            withDt: dt, joyX: controls.joyX, joyY: controls.joyY,
            camYaw: controls.camYaw, camPitch: controls.camPitch,
            firstPerson: firstPerson)
        publish(bridge.hudSnapshot())
        if enteredNear { decide(trigger: .nearTA) }
        if bridge.saveDirty { save() }
    }

    private func publish(_ snap: PeachFarmHudSnapshot) {
        // 只在变化时写 Observable，避免 120Hz 无谓刷新 SwiftUI；
        // 气泡坐标跟随头部需逐帧（气泡可见时）。
        if coins != Int(snap.coins) { coins = Int(snap.coins) }
        if day != Int(snap.day) { day = Int(snap.day) }
        if abs(hour - snap.hour) > 0.01 { hour = snap.hour }
        if actionLabel != snap.actionLabel { actionLabel = snap.actionLabel }
        if seedLabel != snap.seedLabel { seedLabel = snap.seedLabel }
        // 只在真正轮到本条气泡时启动语音，避免上一条仍显示却抢读下一条。
        // 取原生队列的文字而非投影可见性：背对 TA 仍能听到。
        if bubbleText != snap.bubble {
            bubbleText = snap.bubble
            if !bubbleText.isEmpty { speak(bubbleText) }
        }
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

    private func decide(trigger: Trigger) {
        guard !closed, !suspended, persona?.id == owner?.id, let controller else { return }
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
        {"say":"一句直接对主人说的口语，24字内，不要写旁白、动作、神态；不想说话就留空","action":"farm|feed|home|sit|sleep|follow|idle 之一"}
        action 含义：farm=照料后排田，别动主人种的庄稼，feed=喂动物收集蛋奶毛，home=回蜜桃小屋，sit=坐下休息，\
        sleep=去睡觉，follow=跟着主人走，idle=原地待着。按你的性格、状态和主人说的话真心选，\
        不要每次都一样。不要提系统提示、JSON、模型这些词。
        """
        let prompt = AICustomize.personaSystemPrompt(
            extra: extra, query: triggerText, sessions: controller.sessions,
            currentSessionID: controller.currentID)
        decisionTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.finishDecision() }
            do {
                try Task.checkCancellation()
                let reply = try await controller.structuredReply(
                    systemPrompt: prompt, userPrompt: triggerText, maxTokens: 300)
                guard !self.closed, !Task.isCancelled,
                      self.persona?.id == askedPersonaID else { return }
                self.applyDecision(reply)
            } catch {
                // 由 OpenAICompatibleBackend 按 !emitted.value 切候选域名。
                // 宿主看不到流的中断点，不得再次调用 structuredReply。
                if !self.closed, !Task.isCancelled, trigger.isPlayerMessage,
                   self.persona?.id == askedPersonaID {
                    self.showNotice("\(self.taName) 这次没回上，请稍后再试。")
                }
            }
        }
    }

    private func finishDecision() {
        decisionTask = nil
        decisionInFlight = false
        if !closed, !suspended, let queued = queuedPlayerMessage {
            queuedPlayerMessage = nil
            decide(trigger: .playerMessage(queued))
        }
    }

    /// 农场状态摘要（给模型）：数值来自 C++ HUD/TA 状态快照。
    private func stateSummary() -> String {
        var action = ""
        if let data = bridge.taStateJSON().data(using: .utf8),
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
    /// 纯文本和 JSON 均由 C++ 提取口语短句。空输出什么都不发，不拿模板充数。
    static func parseDecision(
        _ reply: String
    ) -> (say: String, action: String?, x: Double?, z: Double?, source: String) {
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
        // pf_ta_say 接受未裁剪的原文，内部使用同一个 speech()。
        // 不把短句再作为输入，避免二次截断、末尾省略号被吃掉。
        return (PeachFarmBridge.shortSpeech(say), action, moveX, moveZ, say)
    }

    private func applyDecision(_ reply: String) {
        let decision = Self.parseDecision(reply)
        if !decision.say.isEmpty {
            appendDialogue("\(taName)：\(decision.say)")
            let source = decision.source
            enqueue { [bridge] in bridge.taSay(source) }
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
        guard canSpeak, let persona else { return }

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
                      self.canSpeak else { return }
                try VoicePlayer.shared.play(data: data)
                self.setSpeaking(true)
                await self.waitUntilVoiceEnds(generation: generation) {
                    VoicePlayer.shared.isPlaying
                }
            } catch {
                guard !Task.isCancelled, generation == self.voiceGeneration,
                      self.canSpeak else { return }
                let muted = UserDefaults.standard
                    .object(forKey: "standalone.reader.muted") as? Bool ?? true
                guard !muted else { return }
                let voiceID = UserDefaults.standard
                    .string(forKey: "standalone.speech.voiceID") ?? ""
                self.reader.read(text, voiceID: voiceID)
                try? await Task.sleep(for: .milliseconds(400))
                guard generation == self.voiceGeneration, self.canSpeak else { return }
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
            guard canSpeak else { stopVoice(); return }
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

extension Color {
    init(hex: UInt32) {
        self.init(red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255)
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
        private var pacer = FarmFramePacer()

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
            displayLink = link
            link.isPaused = UIApplication.shared.applicationState != .active
            pace(screen: view.window?.windowScene?.screen ?? UIScreen.main,
                 interval: 0, cost: 0)
            link.add(to: .main, forMode: .common)
            let center = NotificationCenter.default
            center.addObserver(self, selector: #selector(pauseForSystem(_:)),
                               name: UIApplication.willResignActiveNotification, object: nil)
            center.addObserver(self, selector: #selector(resumeFromSystem(_:)),
                               name: UIApplication.didBecomeActiveNotification, object: nil)
        }

        private func pace(screen: UIScreen, interval: TimeInterval, cost: TimeInterval) {
            let process = ProcessInfo.processInfo
            let thermal = process.thermalState
            let limited = process.isLowPowerModeEnabled || thermal == .serious || thermal == .critical
            if let fps = pacer.sample(interval: interval, cost: cost,
                                       maximum: screen.maximumFramesPerSecond,
                                       constrained: limited) {
                displayLink?.preferredFrameRateRange = CAFrameRateRange(
                    minimum: 60, maximum: Float(fps), preferred: Float(fps))
            }
        }

        @objc private func pauseForSystem(_ note: Notification) {
            displayLink?.isPaused = true
            session.setSuspended(true)
        }

        @objc private func resumeFromSystem(_ note: Notification) {
            lastDrawAt = 0
            pacer = FarmFramePacer()
            attachedAt = CACurrentMediaTime()
            session.setSuspended(false)
            displayLink?.isPaused = false
        }

        func detach() {
            displayLink?.invalidate()
            displayLink = nil
            NotificationCenter.default.removeObserver(self)
            glView = nil
        }

        @objc private func tick() {
            guard UIApplication.shared.applicationState == .active,
                  let glView, let scene = glView.window?.windowScene,
                  scene.activationState == .foregroundActive,
                  glView.bounds.width > 0, glView.bounds.height > 0
            else { return }
            let screen = scene.screen
            if glView.contentScaleFactor != screen.nativeScale {
                glView.contentScaleFactor = screen.nativeScale
                glView.setNeedsLayout()
            }
            let begin = CACurrentMediaTime()
            let interval = lastDrawAt == 0 ? 0 : max(0, begin - lastDrawAt)
            glView.display()
            pace(screen: screen, interval: interval, cost: CACurrentMediaTime() - begin)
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
            session.drawFrame(dt: dt)
        }
    }
}

// MARK: - Avenue • 手势、刷新节奏（点坐标，不涉及世界坐标变换）

struct FarmControls {
    var joyX: Float = 0
    var joyY: Float = 0
    private(set) var camYaw: Float = 0
    private(set) var camPitch: Float = 0

    mutating func look(delta: CGSize, firstPerson: Bool) {
        guard delta.width.isFinite, delta.height.isFinite else { return }
        // 两镜头正前均为 -Z，yaw 向右为正，仰角向上为正。
        // SwiftUI/UIKit 已经是点。不要再乘 Retina 倍率、帧间隔或插值。
        camYaw += Float(delta.width) * 0.0042
        camYaw = camYaw.remainder(dividingBy: 2 * Float.pi)
        camPitch -= Float(delta.height) * 0.0038
        limitPitch(firstPerson: firstPerson)
    }

    mutating func limitPitch(firstPerson: Bool) {
        // 同步限制累计量，防止撞限后反向拖动要先走一段空行程。
        let limit: Float = firstPerson ? 1.1 : 0.42
        camPitch = max(-limit, min(limit, camPitch))
    }

    static func stick(at point: CGPoint, diameter: CGFloat) -> CGPoint {
        let radius = diameter / 2
        let dx = point.x - radius, dy = point.y - radius
        let length = hypot(dx, dy)
        guard length.isFinite, length > 5, radius > 5 else { return .zero }
        let gain = min(1, (length - 5) / (radius - 5)) / length
        return CGPoint(x: dx * gain, y: dy * gain) // 右、下为正
    }
}

/// 提交慢/系统限帧时退至 60；稳定后再试高刷。绝不调低渲染像素数。
struct FarmFramePacer {
    private var elapsed: TimeInterval = 0
    private var work: TimeInterval = 0
    private var frames = 0
    private(set) var target = 0

    mutating func sample(interval: TimeInterval, cost: TimeInterval,
                         maximum: Int, constrained: Bool) -> Int? {
        let ceiling = constrained ? 60 : min(120, max(60, maximum))
        var next = target
        if target == 0 || target > ceiling {
            next = ceiling
        } else {
            elapsed += interval
            work += cost
            frames += 1
            guard elapsed >= (target > 60 ? 1.5 : 6) else { return nil }
            let measured = Double(frames) / elapsed
            if target > 60, measured < 0.77 * Double(target) {
                next = 60
            } else if target == 60, measured >= 56, work / Double(frames) < 0.008 {
                next = ceiling
            }
        }
        elapsed = 0; work = 0; frames = 0
        guard next != target else { return nil }
        target = next
        return next
    }
}

/// 两个独立 UIKit 触摸面，分别锁定起手的那根手指。
/// 无 DragGesture 起步阈值；左手推杆时另一根手指可同时转头。
private struct FarmTouchPlane: UIViewRepresentable {
    let changed: (CGPoint, CGSize) -> Void
    var released: () -> Void = {}

    func makeUIView(context: Context) -> Surface { Surface(frame: .zero) }

    func updateUIView(_ view: Surface, context: Context) {
        view.changed = changed
        view.released = released
    }

    final class Surface: UIView {
        var changed: ((CGPoint, CGSize) -> Void)?
        var released: (() -> Void)?
        private weak var finger: UITouch?
        private var last = CGPoint.zero

        // 只在起手时检查右半区；已捕获的手指跨过中线继续跟手。
        override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
            point.x >= bounds.midX && super.point(inside: point, with: event)
        }

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
            guard finger == nil, let touch = touches.first else { return }
            finger = touch
            last = touch.location(in: self)
            changed?(last, .zero)
        }

        override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
            guard let touch = finger, touches.contains(touch) else { return }
            for sample in event?.coalescedTouches(for: touch) ?? [touch] {
                record(sample)
            }
        }

        private func record(_ touch: UITouch) {
            let point = touch.location(in: self)
            guard point != last else { return }
            changed?(point, CGSize(width: point.x - last.x, height: point.y - last.y))
            last = point
        }

        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
            guard let touch = finger, touches.contains(touch) else { return }
            record(touch)
            finger = nil
            released?()
        }

        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
            finger = nil
            released?()
        }
    }
}

// MARK: - 横屏 HUD

/// 传入的是安全区内的可用尺寸，不累加刘海/键盘高度。所有数值单位为点。
struct FarmHUDMetrics {
    let size: CGSize
    var narrow: Bool { size.width < 520 }
    var compact: Bool { size.width < 640 || size.height < 364 }
    var edge: CGFloat { compact ? 8 : 12 }
    var top: CGFloat { compact ? 4 : 8 }
    var button: CGFloat { compact ? 38 : 44 }
    var pad: CGFloat { narrow ? 84 : compact ? 98 : 112 }
    var action: CGFloat { narrow ? 70 : compact ? 80 : 92 }
    var side: CGFloat { max(pad, narrow ? 84 : 104) }
    var inputWidth: CGFloat {
        max(0, min(304, size.width / 2, size.width - 2 * (edge + side + 8)))
    }

    /// 在头顶上方放三行以内；穿过视线中心时改靠左/右，保留短指针。
    func bubbleRect(head: CGPoint, textWidth: CGFloat) -> CGRect? {
        let gap: CGFloat = 6
        let w = min(216, size.width * 0.38, textWidth)
        let h: CGFloat = 64
        let topY = top + button + gap
        let bottomY = size.height - 52
        guard head.x.isFinite, head.y.isFinite, w > 0,
              bottomY - topY >= h, head.y > topY, head.y <= size.height,
              head.x >= -edge, head.x <= size.width + edge else { return nil }
        let x = min(size.width - edge - w, max(edge, head.x - w / 2))
        let y = min(bottomY - h, max(topY, head.y - h - gap))
        var box = CGRect(x: x, y: y, width: w, height: h)
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        let eye = CGRect(x: center.x - 20, y: center.y - 20, width: 40, height: 40)
        if box.intersects(eye) {
            let sideX = head.x < center.x ? eye.minX - w : eye.maxX
            if sideX >= edge, sideX + w <= size.width - edge {
                box.origin.x = sideX
            } else { return nil }
        }
        let controls = CGRect(x: 0, y: size.height - action - button - 20,
                              width: side + edge + 4, height: action + button + 20)
        if box.intersects(controls) || box.intersects(controls.offsetBy(dx: size.width - controls.width, dy: 0)) {
            box.origin.y = min(y, controls.minY - h)
        }
        guard box.minY >= topY, !box.intersects(eye), head.y - box.maxY < 88 else { return nil }
        return box
    }
}

private enum PeachUI {
    static let ink = Color(hex: 0x703F32)
    static let rim = Color(hex: 0xFFFEF8)
    static let rose = Color(hex: 0xFA5B79)
    static let apricot = Color(hex: 0xFFDBAC)
    static let gold = Color(hex: 0xF5A623)
}

private extension View {
    func farmPill(selected: Bool = false) -> some View {
        let gradient = LinearGradient(
            colors: [PeachUI.rim, selected ? PeachUI.apricot : Color(hex: 0xFFF1D9)],
            startPoint: .top, endPoint: .bottom)
        return foregroundStyle(PeachUI.ink)
            .background(gradient, in: Capsule())
            .overlay(Capsule().strokeBorder(PeachUI.rim, lineWidth: 2.5))
            .shadow(color: Color(hex: 0xAD725B).opacity(0.42), radius: 0, y: 2.5)
            .shadow(color: Color(hex: 0x5A2B25).opacity(0.16), radius: 5, y: 4)
            .contentShape(Capsule())
    }
}

private struct FarmJoystick: View {
    let size: CGFloat
    let onChange: (CGPoint) -> Void
    @State private var stick = CGPoint.zero

    private func set(_ value: CGPoint) {
        stick = value
        onChange(value)
    }

    var body: some View {
        ZStack {
            Circle().fill(Color(hex: 0x664536).opacity(0.38))
                .overlay(Circle().strokeBorder(PeachUI.rim.opacity(0.86), lineWidth: 3))
                .shadow(color: .black.opacity(0.16), radius: 6, y: 3)
            ForEach(0..<4, id: \.self) { i in
                Image(systemName: "chevron.up")
                    .font(.system(size: 13, weight: .heavy))
                    .foregroundStyle(PeachUI.rim)
                    .offset(y: -size * 0.36)
                    .rotationEffect(.degrees(Double(i) * 90))
            }
            Circle().fill(LinearGradient(
                colors: [PeachUI.rim, Color(hex: 0xFFE4C4)],
                startPoint: .top, endPoint: .bottom))
                .overlay(Circle().strokeBorder(PeachUI.rim, lineWidth: 3))
                .shadow(color: PeachUI.ink.opacity(0.32), radius: 3, y: 3)
                .frame(width: size * 0.42, height: size * 0.42)
                .offset(x: stick.x * size * 0.29, y: stick.y * size * 0.29)
            FarmTouchPlane(changed: { point, _ in
                set(FarmControls.stick(at: point, diameter: size))
            }, released: { set(.zero) })
        }
        .frame(width: size, height: size)
        .onDisappear { onChange(.zero) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("方向摇杆")
        .accessibilityIdentifier("phone.peachFarm.joystick")
    }
}

struct PeachFarmView: View {
    @State private var session: PeachFarmSession
    @State private var draft = ""
    @State private var showHelp = false
    @FocusState private var inputFocused: Bool
    @Environment(\.scenePhase) private var phase
    @State private var visible = false

    init(controller: ChatController, onExit: @escaping () -> Void) {
        _session = State(initialValue: PeachFarmSession(controller: controller, onExit: onExit))
    }

    var body: some View {
        // 仅画面和转头层延伸到物理边缘；键盘安全区只压缩 HUD，
        // 不改 drawable 宽高。两个 GeometryReader 都用实际布局坐标。
        ZStack {
            PeachFarmGLView(session: session)
                .ignoresSafeArea()
            if !inputFocused && !showHelp && phase == .active {
                FarmTouchPlane(changed: { _, delta in session.lookDrag(delta: delta) })
                    .ignoresSafeArea()
                    .accessibilityHidden(true)
            } else {
                Color.clear.contentShape(Rectangle()).onTapGesture { inputFocused = false }
            }
            GeometryReader { safe in
                let metrics = FarmHUDMetrics(size: safe.size)
                ZStack {
                    if !inputFocused {
                        FarmBubble(session: session, metrics: metrics, safe: safe.frame(in: .global))
                            .ignoresSafeArea()
                            .allowsHitTesting(false)
                        if session.firstPerson {
                            Image(systemName: "plus")
                                .font(.system(size: 20, weight: .bold))
                                .foregroundStyle(PeachUI.rim)
                                .shadow(color: PeachUI.ink, radius: 2)
                                .allowsHitTesting(false)
                        }
                    }
                    if !inputFocused || safe.size.height >= 110 {
                        topBar(metrics)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    }
                    if phase == .active && !showHelp && !inputFocused {
                        cornerControls(metrics)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    }
                    chatInput
                        .frame(width: metrics.inputWidth, height: 40)
                        .padding(.bottom, metrics.top)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                }
                .frame(width: safe.size.width, height: safe.size.height)
            }
        }
        .environment(\.layoutDirection, .leftToRight)
        .statusBarHidden(true)
        .persistentSystemOverlays(.hidden)
        .accessibilityIdentifier("phone.peachFarm")
        .onAppear {
            visible = true
            OrientationLock.enterLandscape()
            session.start()
        }
        .task {
            // 全屏呈现结束后补一次；退出过程中不重新锁横屏。
            try? await Task.sleep(for: .milliseconds(450))
            if !Task.isCancelled, visible, OrientationLock.shared.mask == .landscape {
                OrientationLock.enterLandscape()
            }
        }
        .onChange(of: phase) { _, next in
            if next != .active { inputFocused = false }
            session.setSuspended(next != .active)
            if next == .active, visible, OrientationLock.shared.mask == .landscape {
                OrientationLock.enterLandscape()
            }
        }
        .onChange(of: inputFocused) { _, focused in
            if focused { session.releaseStick() }
        }
        .onChange(of: ContextLibraryStore.shared.library.selectedPersona) { _, _ in
            session.recheckPersona()
        }
        .onDisappear {
            visible = false
            session.stop()
            OrientationLock.exitToPortrait()
        }
        .sheet(isPresented: $showHelp) {
            helpSheet.presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
    }

    private func topBar(_ m: FarmHUDMetrics) -> some View {
        VStack(spacing: 6) {
            HStack(spacing: m.compact ? 5 : 9) {
                Button {
                    visible = false
                    inputFocused = false
                    session.exitFarm()
                } label: {
                    Image(systemName: "xmark").foregroundStyle(PeachUI.rose)
                        .frame(width: m.button, height: m.button).farmPill()
                }
                .accessibilityLabel("退出蜜桃农场")
                .accessibilityIdentifier("phone.peachFarm.exit")
                HStack(spacing: 4) {
                    Image(systemName: "dollarsign.circle.fill").foregroundStyle(PeachUI.gold)
                    Text("\(session.coins)").monospacedDigit()
                }
                .padding(.horizontal, 9).frame(height: m.button).farmPill()
                if !m.narrow {
                    HStack(spacing: 5) {
                        let night = session.hour < 6 || session.hour >= 19
                        Image(systemName: night ? "moon.stars.fill" : "sun.max.fill")
                            .foregroundStyle(night ? Color(hex: 0x7A63D8) : PeachUI.gold)
                        Text("第\(session.day)天 \(session.clockText)").monospacedDigit()
                    }
                    .padding(.horizontal, 10).frame(height: m.button).farmPill()
                }
                Spacer(minLength: 4)
                Button { session.toggleVista() } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "viewfinder")
                        if !m.narrow { Text("全景/近景") }
                    }
                    .padding(.horizontal, m.narrow ? 0 : 9)
                    .frame(minWidth: m.button, minHeight: m.button).farmPill()
                }
                .accessibilityLabel("切换全景和近景")
                .accessibilityIdentifier("phone.peachFarm.vista")
                Button { session.toggleCamera() } label: {
                    Image(systemName: session.firstPerson ? "rotate.3d" : "eye.fill")
                        .frame(width: m.button, height: m.button)
                        .farmPill(selected: session.firstPerson)
                }
                .accessibilityLabel(session.firstPerson ? "切换斜45度视角" : "切换第一人称")
                .accessibilityIdentifier("phone.peachFarm.camera")
                Button {
                    session.releaseStick()
                    inputFocused = false
                    showHelp = true
                } label: {
                    Image(systemName: "questionmark")
                        .frame(width: m.button, height: m.button).farmPill()
                }
                .accessibilityLabel("农场说明")
            }
            .buttonStyle(.plain)
            .font(.system(size: m.compact ? 13 : 15, weight: .heavy, design: .rounded))
            .lineLimit(1).minimumScaleFactor(0.7)
            if let text = session.renderDiagnostic ?? session.notice ?? session.toastText,
               !inputFocused {
                Text(text)
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(2).multilineTextAlignment(.center)
                    .foregroundStyle(PeachUI.rim)
                    .padding(.horizontal, 13).padding(.vertical, 5)
                    .background(Color(hex: 0x5F3B32).opacity(0.88), in: Capsule())
                    .frame(maxWidth: min(340, m.size.width * 0.56))
                    .allowsHitTesting(false)
            }
        }
        .padding(.horizontal, m.edge).padding(.top, m.top)
    }

    private func cornerControls(_ m: FarmHUDMetrics) -> some View {
        HStack(alignment: .bottom, spacing: 0) {
            FarmJoystick(size: m.pad) { vector in session.moveStick(vector) }
                .id(m.size.width)
            Spacer(minLength: 0)
            VStack(spacing: 7) {
                Button { session.cycleSeed() } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "leaf.fill").foregroundStyle(Color(hex: 0x35AB83))
                        Text(session.seedLabel)
                        Image(systemName: "chevron.up").font(.system(size: 10, weight: .heavy))
                    }
                    .font(.system(size: m.compact ? 13 : 15, weight: .bold))
                    .lineLimit(1).minimumScaleFactor(0.7)
                    .padding(.horizontal, 6).frame(width: m.side, height: m.button)
                    .farmPill()
                }
                .accessibilityLabel("切换种子：\(session.seedLabel)")
                .accessibilityIdentifier("phone.peachFarm.seed")
                FarmActionButton(label: session.actionLabel, diameter: m.action) {
                    session.performInteract()
                }
            }
        }
        .buttonStyle(.plain)
        .padding(.horizontal, m.edge).padding(.bottom, m.top)
    }

    private var chatInput: some View {
        HStack(spacing: 2) {
            TextField("", text: $draft,
                      prompt: Text("跟\(session.taName)说点什么…").foregroundColor(PeachUI.ink.opacity(0.63)))
                .font(.system(size: 15))
                .foregroundStyle(PeachUI.ink).tint(PeachUI.rose)
                .textFieldStyle(.plain)
                .lineLimit(1)
                .focused($inputFocused).submitLabel(.send)
                .onSubmit { sendDraft() }
                .padding(.leading, 13)
                .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityLabel("跟 TA 说话")
                .accessibilityIdentifier("phone.peachFarm.input")
            Button { sendDraft() } label: {
                Image(systemName: "paperplane.fill")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(Color.white)
                    .frame(width: 32, height: 32)
                    .background(PeachUI.rose, in: Circle())
                    .frame(width: 40, height: 40)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("发送给 TA")
            .accessibilityIdentifier("phone.peachFarm.send")
        }
        .farmPill()
    }

    private func sendDraft() {
        inputFocused = false
        session.sendPlayerMessage(draft)
        draft = ""
    }

    private var helpSheet: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("🍑 蜜桃云屿 · 花田长街").font(.title3.bold())
                    Spacer()
                    Button("关闭") { showHelp = false }.tint(PeachUI.rose)
                }
                help("走动与转头", "左下摇杆控制移动，另一只手在空白处滑动，右滑向右看、上滑向上看。")
                help("全景 / 近景", "进场先看全景，推摇杆跟随人物。点取景框切换景别，点眼睛切换斜视和第一人称。")
                help("种田", "右下切换小麦、葡萄、玉米、向日葵、草莓、胡萝卜、番茄、南瓜。靠近空地播种，浇水后等待成熟再收获。葡萄会搭架。")
                help("动物", "靠近喂食，留心收集鸡蛋、牛奶和羊毛。狗和猫会跟着你。")
                help("回家", "从长街正面进门。只有蜜桃小屋里有床、沙发、衣柜和电视。到床边睡觉可以过夜。")
                help("和 TA 一起", "\(session.taName) 会照料后排的田，不会动你种的庄稼。下方发消息聊天；人设关闭主动语音时只显示气泡。农场按人设分别保存。")
            }
            .foregroundStyle(PeachUI.ink).padding(20)
        }
        .background(Color(hex: 0xFFF7E7).ignoresSafeArea())
    }

    private func help(_ name: String, _ body: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(name).font(.headline)
            Text(body).font(.subheadline)
        }
    }
}

private struct FarmActionButton: View {
    let label: String
    let diameter: CGFloat
    let perform: () -> Void

    private var palette: (icon: String, bright: UInt32, base: UInt32) {
        if label.contains("水") || label.contains("秒") { return ("drop.fill", 0x8AE9F6, 0x28ACDC) }
        if label.contains("收") { return ("basket.fill", 0xFFCF56, 0xFC8C32) }
        if label.contains("睡") || label.contains("坐") || label.contains("站") {
            return ("moon.stars.fill", 0xB9A7FF, 0x7A63D8)
        }
        if label.contains("喂") { return ("pawprint.fill", 0x8DE197, 0x35B49D) }
        return (label.hasPrefix("种") ? "leaf.fill" : "hand.tap.fill", 0xFFAF90, 0xFA5B79)
    }

    var body: some View {
        let style = palette
        Button(action: perform) {
            VStack(spacing: 4) {
                Image(systemName: style.icon).font(.system(size: diameter * 0.29))
                Text(label)
                    .font(.system(size: diameter * 0.17, weight: .heavy))
                    .lineLimit(1).minimumScaleFactor(0.62)
                    .frame(width: diameter * 0.79)
            }
            .foregroundStyle(Color.white)
            .shadow(color: PeachUI.ink.opacity(0.46), radius: 1, y: 1.5)
            .padding(.bottom, 4)
            .frame(width: diameter, height: diameter)
            .background(LinearGradient(colors: [Color(hex: style.bright), Color(hex: style.base)],
                                       startPoint: .top, endPoint: .bottom), in: Circle())
            .overlay(Circle().strokeBorder(PeachUI.rim, lineWidth: 3.5))
            .shadow(color: PeachUI.ink.opacity(0.4), radius: 0, y: 3)
            .shadow(color: PeachUI.ink.opacity(0.28), radius: 6, y: 5)
            .contentShape(Circle())
        }
        .disabled(label.isEmpty)
        .opacity(label.isEmpty ? 0 : 1)
        .allowsHitTesting(!label.isEmpty)
        .accessibilityHidden(label.isEmpty)
        .accessibilityLabel(label)
        .accessibilityIdentifier("phone.peachFarm.action")
    }
}

/// 气泡单独观察投影：坐标逐帧改变不刷新顶栏、输入框或重建 GL 容器。
private struct FarmBubble: View {
    let session: PeachFarmSession
    let metrics: FarmHUDMetrics
    let safe: CGRect

    var body: some View {
        GeometryReader { surface in
            if session.bubbleVisible, !session.bubbleText.isEmpty {
                let rect = surface.frame(in: .global)
                let origin = CGPoint(x: safe.minX - rect.minX, y: safe.minY - rect.minY)
                let head = CGPoint(x: rect.width * CGFloat(session.bubbleX) - origin.x,
                                   y: rect.height * CGFloat(session.bubbleY) - origin.y)
                let width = max(60, 40 + CGFloat(session.bubbleText.count) * 14)
                if let box = metrics.bubbleRect(head: head, textWidth: width) {
                    VStack(spacing: 0) {
                        HStack(spacing: 4) {
                            Text(session.bubbleText)
                                .font(.system(size: 13, weight: .semibold))
                                .lineLimit(3).minimumScaleFactor(0.83)
                            if session.speaking {
                                Image(systemName: "waveform")
                                    .font(.system(size: 11, weight: .bold))
                                    .foregroundStyle(PeachUI.rose)
                            }
                        }
                        .padding(.horizontal, 9).padding(.vertical, 5)
                        .frame(width: box.width)
                        .foregroundStyle(PeachUI.ink)
                        .background(PeachUI.rim, in: RoundedRectangle(cornerRadius: 14))
                        Image(systemName: "arrowtriangle.down.fill")
                            .font(.system(size: 9)).foregroundStyle(PeachUI.rim)
                            .offset(x: min(box.width / 2 - 12, max(12 - box.width / 2, head.x - box.midX)), y: -2)
                    }
                    .frame(width: box.width, height: box.height, alignment: .bottom)
                    .shadow(color: PeachUI.ink.opacity(0.26), radius: 4, y: 2)
                    .position(x: origin.x + box.midX, y: origin.y + box.midY)
                    .accessibilityIdentifier("phone.peachFarm.bubble")
                }
            }
        }
    }
}
