import Foundation
import UIKit
import Observation
import SwiftUI
import WebKit

/// 蜜桃农场（PeachFarm）：小手机全屏 WKWebView 游戏页，离线加载打包的
/// `AmoreChat/Resources/PeachFarm.html`，TA 由当前人设 + 当前线路模型真接管。
///
/// 桥协议（与游戏侧严格一致，勿改字符串）：
/// - JS -> Native：WKScriptMessageHandler 名 `amoreFarm`，事件 obj：
///   `{type:'ready'}`、`{type:'playerMessage',text}`、
///   `{type:'playerNearTA',near}`、`{type:'taState',state:{x,z,action,coins,day}}`、
///   `{type:'save',data}`、`{type:'exit'}`。
/// - Native -> JS：`window.AmoreFarm.receive(obj)`，命令：
///   `{type:'init',taName,taColor,save}`、`{type:'say',text}`、
///   `{type:'moveTo',x,z}`、
///   `{type:'action',action:'farm'|'feed'|'home'|'sit'|'sleep'|'follow'|'idle'}`、
///   `{type:'voiceState',speaking}`。
///
/// AI 决策只在事件（玩家发消息 / 走近 TA / 进农场）与 45–90 秒定时触发，
/// 不每帧调模型；模型失败不发假台词，TA 在游戏内保持自主。
/// 语音：say 气泡必发；朗读只在当前人设「主动语音」开时才走人设音色 TTS
/// （失败降级本地朗读，受本地朗读静音开关约束），人设关语音时全局开关
/// 也不能覆盖、只出气泡。同时只播一条，新 say 打断旧的，播放状态回 voiceState。

// MARK: - 存档持久化

/// save 事件落 UserDefaults，init 时原样下发。data 为对象/数组走 JSON；
/// 字符串/数字单独标记类型存，保证下发类型与 JS 发来的一致。
enum PeachFarmSaveStore {
    private static let dataKey = "amore.peachFarm.save.v1"
    private static let kindKey = "amore.peachFarm.saveKind.v1"
    private static let maxBytes = 2 * 1024 * 1024

    static func store(_ data: Any, defaults: UserDefaults = .standard) {
        if JSONSerialization.isValidJSONObject(data),
           let encoded = try? JSONSerialization.data(withJSONObject: data),
           encoded.count <= maxBytes {
            defaults.set(encoded, forKey: dataKey)
            defaults.set("json", forKey: kindKey)
        } else if let text = data as? String, text.utf8.count <= maxBytes {
            defaults.set(Data(text.utf8), forKey: dataKey)
            defaults.set("string", forKey: kindKey)
        } else if let number = data as? NSNumber {
            defaults.set(Data(number.stringValue.utf8), forKey: dataKey)
            defaults.set("number", forKey: kindKey)
        }
        // 其他类型（null/超大）不覆盖旧存档。
    }

    /// 无存档返回 nil，init 时下发 save: null。
    static func load(defaults: UserDefaults = .standard) -> Any? {
        guard let data = defaults.data(forKey: dataKey) else { return nil }
        switch defaults.string(forKey: kindKey) {
        case "string":
            return String(data: data, encoding: .utf8)
        case "number":
            return String(data: data, encoding: .utf8).flatMap(Double.init)
                .map { NSNumber(value: $0) }
        default:
            return try? JSONSerialization.jsonObject(with: data)
        }
    }
}

// MARK: - 农场会话（桥 + AI 决策 + 语音）

@MainActor
@Observable
final class PeachFarmSession: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
    /// 游戏文件缺失/加载失败的中文提示（界面 overlay 显示，不假装进游戏）。
    private(set) var loadError: String?
    /// 玩家消息真回复失败时的小提示（原生提示，不是 TA 台词）。
    private(set) var notice: String?

    @ObservationIgnored private weak var controller: ChatController?
    @ObservationIgnored private let onExit: () -> Void
    @ObservationIgnored private weak var webView: WKWebView?
    @ObservationIgnored private var ready = false
    @ObservationIgnored private var closed = false
    @ObservationIgnored private var pendingCommands: [[String: Any]] = []
    @ObservationIgnored private var taState: [String: Any] = [:]
    @ObservationIgnored private var playerNearTA = false
    @ObservationIgnored private var recentDialogue: [String] = []
    @ObservationIgnored private var decisionInFlight = false
    @ObservationIgnored private var queuedPlayerMessage: String?
    @ObservationIgnored private var lastDecisionAt: Date?
    @ObservationIgnored private var periodicTask: Task<Void, Never>?
    @ObservationIgnored private var noticeTask: Task<Void, Never>?
    @ObservationIgnored private let reader = SpeechReader()
    @ObservationIgnored private var voiceTask: Task<Void, Never>?
    @ObservationIgnored private var voiceGeneration = 0
    @ObservationIgnored private var speaking = false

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

    private var taName: String {
        let name = persona?.name.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return name.isEmpty ? "TA" : name
    }

    /// 人设没有颜色字段：按人设 id 稳定取一个蜜桃系颜色，换人设颜色跟着换。
    private var taColor: String {
        let palette = ["#FF8FA3", "#FFB26B", "#FF7BAC", "#F6A5C0",
                       "#FFA07A", "#E88CA0", "#F2B880", "#D98CB3"]
        let seed = persona?.id.uuidString ?? taName
        let hash = seed.unicodeScalars.reduce(0) { $0 &+ Int($1.value) }
        return palette[abs(hash) % palette.count]
    }

    // MARK: WebView 创建 / 销毁

    func makeWebView() -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.allowsInlineMediaPlayback = true
        configuration.mediaTypesRequiringUserActionForPlayback = []
        configuration.userContentController.add(self, name: "amoreFarm")
        let web = WKWebView(frame: .zero, configuration: configuration)
        web.navigationDelegate = self
        web.isOpaque = false
        web.backgroundColor = UIColor(red: 1.0, green: 0.94, blue: 0.90, alpha: 1)
        web.scrollView.bounces = false
        web.scrollView.contentInsetAdjustmentBehavior = .never
        webView = web

        let url = Bundle.main.url(forResource: "PeachFarm", withExtension: "html",
                                  subdirectory: "Resources")
            ?? Bundle.main.url(forResource: "PeachFarm", withExtension: "html")
        if let url {
            web.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        } else {
            loadError = "蜜桃农场游戏文件还没打包进来（缺 PeachFarm.html），先返回小手机。"
        }
        return web
    }

    /// 页面销毁：停定时/决策/语音，摘掉消息 handler 防 WKWebView 强引用环。
    func teardown(_ web: WKWebView) {
        stopActivity()
        web.configuration.userContentController
            .removeScriptMessageHandler(forName: "amoreFarm")
        web.navigationDelegate = nil
        web.stopLoading()
        if webView === web { webView = nil }
    }

    private func stopActivity() {
        closed = true
        periodicTask?.cancel(); periodicTask = nil
        noticeTask?.cancel(); noticeTask = nil
        stopVoice()
    }

    /// JS exit 或原生关闭按钮：停一切并返回小手机。
    func exitFarm() {
        guard !closed else { return }
        stopActivity()
        onExit()
    }

    // MARK: JS -> Native

    nonisolated func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage
    ) {
        guard message.name == "amoreFarm" else { return }
        let body = message.body
        Task { @MainActor [weak self] in self?.handle(body) }
    }

    private func handle(_ body: Any) {
        guard !closed else { return }
        var event: [String: Any]?
        if let dict = body as? [String: Any] {
            event = dict
        } else if let text = body as? String,
                  let data = text.data(using: .utf8),
                  let dict = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
            event = dict
        }
        guard let event, let type = event["type"] as? String else { return }
        switch type {
        case "ready":
            let firstReady = !ready
            ready = true
            sendInit()
            let queued = pendingCommands
            pendingCommands = []
            queued.forEach { send($0) }
            if firstReady {
                startPeriodicDecisions()
                // 进农场先让 TA 真决策一次（打招呼/干活），不发预设台词。
                Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .seconds(6))
                    guard let self, !self.closed else { return }
                    self.decide(trigger: .entered)
                }
            }
        case "playerMessage":
            let text = ((event["text"] as? String) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return }
            let clipped = String(text.prefix(500))
            appendDialogue("主人：\(clipped)")
            decide(trigger: .playerMessage(clipped))
        case "playerNearTA":
            let near = (event["near"] as? Bool)
                ?? ((event["near"] as? NSNumber)?.boolValue ?? false)
            let entered = near && !playerNearTA
            playerNearTA = near
            if entered { decide(trigger: .nearTA) }
        case "taState":
            if let state = event["state"] as? [String: Any] { taState = state }
        case "save":
            if let data = event["data"], !(data is NSNull) {
                PeachFarmSaveStore.store(data)
            }
        case "exit":
            exitFarm()
        default:
            break
        }
    }

    // MARK: Native -> JS

    private func sendInit() {
        send(["type": "init", "taName": taName, "taColor": taColor,
              "save": PeachFarmSaveStore.load() ?? NSNull()])
    }

    private func sendSay(_ text: String) { send(["type": "say", "text": text]) }

    private func sendAction(_ action: String) {
        guard Self.allowedActions.contains(action) else { return }
        send(["type": "action", "action": action])
    }

    private func sendMoveTo(x: Double, z: Double) {
        send(["type": "moveTo", "x": x, "z": z])
    }

    private func sendVoiceState(_ speaking: Bool) {
        guard speaking != self.speaking else { return }
        self.speaking = speaking
        send(["type": "voiceState", "speaking": speaking])
    }

    private func send(_ command: [String: Any]) {
        guard !closed else { return }
        // ready 前的命令排队，init 下发后再按序补发，不丢。
        guard ready || (command["type"] as? String) == "init" else {
            pendingCommands.append(command)
            return
        }
        guard let webView,
              JSONSerialization.isValidJSONObject(command),
              let data = try? JSONSerialization.data(withJSONObject: command),
              let json = String(data: data, encoding: .utf8) else { return }
        let safe = json
            .replacingOccurrences(of: "\u{2028}", with: "\\u2028")
            .replacingOccurrences(of: "\u{2029}", with: "\\u2029")
        webView.evaluateJavaScript(
            "window.AmoreFarm && window.AmoreFarm.receive(\(safe));",
            completionHandler: nil)
    }

    // MARK: 导航（离线：只放行本地文件）

    nonisolated func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
        let scheme = navigationAction.request.url?.scheme?.lowercased()
        decisionHandler(["file", "about", "data", "blob"].contains(scheme ?? "")
                        ? .allow : .cancel)
    }

    nonisolated func webView(
        _ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error
    ) {
        Task { @MainActor [weak self] in
            self?.loadError = "蜜桃农场加载失败：\(error.localizedDescription)"
        }
    }

    nonisolated func webView(
        _ webView: WKWebView,
        didFailProvisionalNavigation navigation: WKNavigation!,
        withError error: Error
    ) {
        Task { @MainActor [weak self] in
            self?.loadError = "蜜桃农场加载失败：\(error.localizedDescription)"
        }
    }

    // MARK: AI 决策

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
        guard !closed, ready, let controller else { return }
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
        let stateText = farmStateText()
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
        不是旁白。当前农场状态：\(stateText)。主人现在\(playerNearTA ? "就在你身边" : "不在你身边")。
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
                    // 转交重试（重试自会 finishDecision，排队的新消息不丢）。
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

    /// 解析模型输出：优先 JSON {say,action}（可带 x/z 时下发 moveTo），
    /// 纯文本则整段当 say。空输出 say 为空、action 为 nil，什么都不发，
    /// 不拿模板充数。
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
            sendSay(decision.say)
            speak(decision.say)
        }
        if let x = decision.x, let z = decision.z { sendMoveTo(x: x, z: z) }
        if let action = decision.action { sendAction(action) }
    }

    private func farmStateText() -> String {
        guard !taState.isEmpty else { return "游戏还没上报状态" }
        var parts: [String] = []
        if let day = taState["day"] { parts.append("第\(day)天") }
        if let coins = taState["coins"] { parts.append("金币\(coins)") }
        if let action = taState["action"] as? String, !action.isEmpty {
            parts.append("你正在\(action)")
        }
        if let x = taState["x"], let z = taState["z"] {
            parts.append("位置(\(x),\(z))")
        }
        return parts.isEmpty ? "游戏还没上报状态" : parts.joined(separator: "，")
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
        // 生成/播放前再核当前人设：中途关语音或切人设都不朗读本条。
        let current = ContextLibraryStore.shared.library.personas
            .first { $0.id == persona.id }
        guard current?.proactiveVoiceEnabled == true else { return }

        voiceGeneration += 1
        let generation = voiceGeneration
        voiceTask?.cancel()
        VoicePlayer.shared.stop()
        VoiceClipPlayer.shared.stop()
        reader.stop()
        sendVoiceState(false)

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
                self.sendVoiceState(true)
                await self.waitUntilVoiceEnds(generation: generation) {
                    VoicePlayer.shared.isPlaying
                }
            } catch {
                guard !Task.isCancelled, generation == self.voiceGeneration,
                      !self.closed else { return }
                // TTS 不可用降级本地朗读；本地朗读静音（默认）则只留气泡。
                let muted = UserDefaults.standard
                    .object(forKey: "standalone.reader.muted") as? Bool ?? true
                guard !muted else { return }
                let voiceID = UserDefaults.standard
                    .string(forKey: "standalone.speech.voiceID") ?? ""
                self.reader.read(text, voiceID: voiceID)
                // 本地朗读起播有延迟，稍等再判状态。
                try? await Task.sleep(for: .milliseconds(400))
                guard generation == self.voiceGeneration, !self.closed else { return }
                if self.reader.isSpeaking { self.sendVoiceState(true) }
                await self.waitUntilVoiceEnds(generation: generation) {
                    self.reader.isSpeaking
                }
            }
        }
    }

    /// 轮询播放状态，播完/被打断回 voiceState false；新 say 抢占时旧轮询退出。
    private func waitUntilVoiceEnds(
        generation: Int, isPlaying: @MainActor @escaping () -> Bool
    ) async {
        for _ in 0..<300 {
            if Task.isCancelled || generation != voiceGeneration || closed { return }
            if !isPlaying() { break }
            try? await Task.sleep(for: .milliseconds(200))
        }
        if generation == voiceGeneration, !closed { sendVoiceState(false) }
    }

    private func stopVoice() {
        voiceGeneration += 1
        voiceTask?.cancel(); voiceTask = nil
        VoicePlayer.shared.stop()
        reader.stop()
        speaking = false
    }
}

// MARK: - 全屏游戏页

/// 全屏农场页：WebView 铺满（横竖屏都支持，方向由 Info.plist 现有配置决定），
/// 左上角原生关闭按钮兜底退出；JS exit 同样返回小手机。
@MainActor
struct PeachFarmView: View {
    @State private var session: PeachFarmSession

    init(controller: ChatController, onExit: @escaping () -> Void) {
        _session = State(initialValue: PeachFarmSession(
            controller: controller, onExit: onExit))
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            PeachFarmWebView(session: session)
                .ignoresSafeArea()
            Button { session.exitFarm() } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(.primary)
                    .frame(width: 38, height: 38)
                    .background(.ultraThinMaterial, in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .padding(.leading, 14)
            .padding(.top, 8)
            .accessibilityLabel("退出蜜桃农场")
            .accessibilityIdentifier("phone.peachFarm.exit")

            if let loadError = session.loadError {
                VStack(spacing: 12) {
                    Text(loadError)
                        .font(.system(size: 15, weight: .medium))
                        .multilineTextAlignment(.center)
                    Button("返回小手机") { session.exitFarm() }
                        .buttonStyle(.borderedProminent)
                }
                .padding(24)
                .background(.ultraThinMaterial,
                            in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                .padding(.horizontal, 32)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let notice = session.notice {
                Text(notice)
                    .font(.system(size: 13, weight: .medium))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .background(.ultraThinMaterial, in: Capsule(style: .continuous))
                    .padding(.horizontal, 24)
                    .frame(maxWidth: .infinity, maxHeight: .infinity,
                           alignment: .bottom)
                    .padding(.bottom, 28)
                    .allowsHitTesting(false)
            }
        }
        .statusBarHidden(false)
        .accessibilityIdentifier("phone.peachFarm")
    }
}

private struct PeachFarmWebView: UIViewRepresentable {
    let session: PeachFarmSession

    func makeCoordinator() -> PeachFarmSession { session }
    func makeUIView(context: Context) -> WKWebView { session.makeWebView() }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
    static func dismantleUIView(_ uiView: WKWebView, coordinator: PeachFarmSession) {
        coordinator.teardown(uiView)
    }
}
