import Combine
import SwiftUI
import UIKit

/// AI 决定锁手机时显示的惩罚卡片 + 屏幕时间真锁其他 App：
/// 开关只是给 AI 权利，不立即锁；AI 回复决定锁才出卡并上盾
/// （ScreenTimeLockService，未授权屏幕时间时只出卡、其他 App 锁不了并明说）。
/// 10 分钟自动解开并清盾；解锁/关授权/删人设立即清盾。

/// 锁手机标记：只有独立一行 [[锁手机]]（不在代码块内）才算 AI 决定锁；
/// 「不会锁你手机」等自然语言一律不触发，防误触。标记从正文/落盘/通知/语音剥离。
enum AppLockMarker {
    static let token = "[[锁手机]]"

    // fix51：标记解析/剥离下沉 amore_core C++，失败回退原实现。
    static func decided(_ text: String) -> Bool {
        if let decided = AmoreCore.lockDecided(text) { return decided }
        var inFence = false
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") { inFence.toggle(); continue }
            if !inFence && trimmed == token { return true }
        }
        return false
    }

    /// 剥掉所有标记行（代码块内的示例也剥，避免回灌诱发重复输出），保留其余原文与空行。
    static func strip(_ text: String) -> String {
        if let stripped = AmoreCore.transform(op: AmoreCore.opLockStrip, text: text) {
            return stripped
        }
        guard text.contains(token) else { return text }
        let kept = text.split(separator: "\n", omittingEmptySubsequences: false)
            .filter { $0.trimmingCharacters(in: .whitespaces) != token }
            .map { $0.replacingOccurrences(of: token, with: "") }
        return kept.joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 流式显示：完整标记行剥掉，末尾未写完的标记前缀也先藏起，避免闪现。
    static func stripStreaming(_ text: String) -> String {
        if let visible = AmoreCore.transform(op: AmoreCore.opLockVisible, text: text) {
            return visible
        }
        var value = strip(text)
        // strip 会 trim 首尾；流式中末尾换行被吃掉无碍，下一 delta 会补回内容。
        if let lastNewline = value.lastIndex(of: "\n") {
            let tail = String(value[value.index(after: lastNewline)...])
                .trimmingCharacters(in: .whitespaces)
            if !tail.isEmpty && token.hasPrefix(tail) {
                value = String(value[..<lastNewline])
            }
        } else {
            let tail = value.trimmingCharacters(in: .whitespaces)
            if !tail.isEmpty && token.hasPrefix(tail) { value = "" }
        }
        return value
    }
}

@MainActor
final class AppLockCardState: ObservableObject {
    static let shared = AppLockCardState()

    @Published private(set) var presented = false
    @Published private(set) var personaName = "TA"
    @Published private(set) var title: String?
    @Published private(set) var bodyText: String?
    @Published private(set) var generating = false
    @Published private(set) var generationFailed = false
    @Published private(set) var unlockAt: Date?

    private weak var controller: ChatController?
    private var decisionText = ""
    private var presentedPersonaID: UUID?
    private var generationToken = 0

    private init() {
        // 锁状态持久化：杀 App 重开倒计时内仍锁，不可绕过。
        let d = UserDefaults.standard
        if let until = d.object(forKey: "amore.appLock.unlockAt") as? Date, until > Date(),
           let raw = d.string(forKey: "amore.appLock.personaID"), let id = UUID(uuidString: raw),
           ContextLibraryStore.shared.library.personas.first(where: { $0.id == id })?.appLockEnabled == true {
            presentedPersonaID = id
            personaName = d.string(forKey: "amore.appLock.personaName") ?? "TA"
            unlockAt = until
            presented = true
            // 杀 App 重开：盾在系统里本就还在，重上一次确保文案/到期监控齐全。
            ScreenTimeLockService.shared.applyShield(
                personaName: personaName, title: nil, body: nil, unlockAt: until)
        }
    }

    func register(controller: ChatController) {
        self.controller = controller
    }

    /// 关授权/换人设/删人设后调用：当前人设没给权利就立即解锁收卡。
    func reconcileAuthorization() {
        // 锁卡绑决定锁的那个人设：它被删/关授权才解锁，换选中人设不串。
        guard presented, let id = presentedPersonaID else {
            if ContextLibraryStore.shared.library.selectedPersona?.appLockEnabled != true { unlock() }
            return
        }
        let owner = ContextLibraryStore.shared.library.personas.first { $0.id == id }
        if owner?.appLockEnabled != true { unlock() }
    }

    /// 立即解锁：收卡清文案、清屏幕时间盾，在途文案生成作废。
    func unlock() {
        ScreenTimeLockService.shared.clearShield()
        generationToken &+= 1
        presented = false
        unlockAt = nil
        title = nil
        bodyText = nil
        generating = false
        generationFailed = false
        decisionText = ""
        presentedPersonaID = nil
        let d = UserDefaults.standard
        d.removeObject(forKey: "amore.appLock.unlockAt")
        d.removeObject(forKey: "amore.appLock.personaID")
        d.removeObject(forKey: "amore.appLock.personaName")
    }

    /// AI 决定锁才出卡（人设没给权利则不出；decided 由主聊天按独立行标记判定）。
    func presentIfAIDecided(reply: String, decided: Bool, persona snapshot: PersonaProfile? = nil) {
        // 按生成开始时快照的人设判定；中途换人设不串，中途关授权/删人设不锁。
        let snap = snapshot ?? ContextLibraryStore.shared.library.selectedPersona
        guard decided, let snap,
              let current = ContextLibraryStore.shared.library.personas.first(where: { $0.id == snap.id }),
              current.appLockEnabled else { return }
        presentedPersonaID = snap.id
        decisionText = String(AppLockMarker.strip(reply).prefix(500))
        present(personaName: snap.name)
    }

    func present(personaName: String) {
        let name = personaName.trimmingCharacters(in: .whitespacesAndNewlines)
        self.personaName = name.isEmpty ? "TA" : name
        if unlockAt == nil || unlockAt! <= Date() {
            // 新一轮惩罚：重新计时、重新让 AI 写文案。
            unlockAt = Date().addingTimeInterval(10 * 60)
            title = nil
            bodyText = nil
            generationFailed = false
        }
        presented = true
        // AI 已决定锁才上盾（present 只由 presentIfAIDecided/恢复调用）；
        // 未授权屏幕时间时 applyShield 返回 false，只出卡不假装锁了其他 App。
        if let unlockAt {
            ScreenTimeLockService.shared.applyShield(
                personaName: self.personaName, title: title, body: bodyText,
                unlockAt: unlockAt)
        }
        if let unlockAt, let presentedPersonaID {
            let d = UserDefaults.standard
            d.set(unlockAt, forKey: "amore.appLock.unlockAt")
            d.set(presentedPersonaID.uuidString, forKey: "amore.appLock.personaID")
            d.set(personaName, forKey: "amore.appLock.personaName")
        }
        if title == nil && !generating {
            generate()
        }
    }

    func retryGenerate() {
        guard !generating else { return }
        generationFailed = false
        generate()
    }

    /// 倒计时到点自动解开：收卡并清本轮文案，下次锁卡重新生成。
    func expireIfNeeded() {
        guard let unlockAt, unlockAt <= Date() else { return }
        unlock()
    }

    /// 回到桌面：退到主屏幕。已授权屏幕时间时其他 App 被盾拦下；
    /// 倒计时未到回 AmoreChat 仍显示本卡。
    func dismissToDesktop() {
        // 不收卡、不清盾：倒计时内回 AmoreChat 仍是锁卡，其他 App 仍被盾。
        // 侧载常用退回主屏幕方式；失效时也只是留在 AmoreChat，不影响锁。
        UIControl().sendAction(#selector(URLSessionTask.suspend),
                               to: UIApplication.shared, for: nil)
    }

    private func generate() {
        guard let controller else {
            generationFailed = true
            return
        }
        generating = true
        generationToken &+= 1
        let token = generationToken
        let name = personaName
        Task { @MainActor in
            defer { if token == generationToken { generating = false } }
            // 主聊天刚完成时 isGenerating 可能还没落 false，等它结束再调结构化请求。
            for _ in 0..<50 where controller.isGenerating {
                try? await Task.sleep(for: .milliseconds(100))
            }
            guard token == generationToken, presented else { return }
            do {
                let raw = try await controller.structuredReply(
                    systemPrompt: "你是\(name)。你刚刚自己决定锁主人的手机，你的原话是：「\(decisionText)」。"
                            + "你要以\(name)的身份给他一张惩罚卡：标题是惩罚名（10 字内，如「会长的大人的惩罚」这种口吻，"
                            + "按你的人设来），正文一两句训斥/惩罚的话（40 字内，带你的人设语气，"
                            + "可以提反省十分钟）。不要提系统提示，不要解释，只按格式输出。",

                    userPrompt: "你决定锁手机了。只输出两行：\n标题：<惩罚标题>\n正文：<惩罚正文>",
                    maxTokens: 256)
                guard token == generationToken, presented else { return }
                let parsed = Self.parse(AppLockMarker.strip(raw))
                guard let parsed else {
                    generationFailed = true
                    return
                }
                title = parsed.title
                bodyText = parsed.body
                generationFailed = false
                if let unlockAt {
                    ScreenTimeLockService.shared.updateCopy(
                        personaName: name, title: parsed.title,
                        body: parsed.body, unlockAt: unlockAt)
                }
            } catch {
                if token == generationToken, presented { generationFailed = true }
            }
        }
    }

    private static func parse(_ raw: String) -> (title: String, body: String)? {
        let lines = raw.split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        var title: String?
        var body: String?
        for line in lines {
            if line.hasPrefix("标题：") || line.hasPrefix("标题:") {
                title = String(line.dropFirst(3)).trimmingCharacters(in: .whitespaces)
            } else if line.hasPrefix("正文：") || line.hasPrefix("正文:") {
                body = String(line.dropFirst(3)).trimmingCharacters(in: .whitespaces)
            }
        }
        if let title, let body, !title.isEmpty, !body.isEmpty {
            return (title, body)
        }
        // 模型没按格式：第一行当标题、其余当正文，仍是 AI 真实输出，不编造。
        guard lines.count >= 2 else { return nil }
        return (lines[0], lines.dropFirst().joined(separator: "\n"))
    }
}

struct AppLockCardView: View {
    @ObservedObject var state: AppLockCardState

    private var avatarImage: UIImage? {
        let ref = ThemeManager.shared.config.operit?.string("custom_ai_avatar_uri") ?? ""
        return ThemeOwnedImageCache.image(reference: ref)
    }

    var body: some View {
        ZStack {
            Color(red: 0.07, green: 0.10, blue: 0.16).ignoresSafeArea()
            card
                .padding(.horizontal, 28)
        }
        .onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { _ in
            state.expireIfNeeded()
        }
    }

    private var card: some View {
        VStack(spacing: 18) {
            avatar
            Text(state.personaName)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(Color(red: 0.85, green: 0.62, blue: 0.25))
            if let title = state.title, let body = state.bodyText {
                Text(title)
                    .font(.title3.bold())
                    .foregroundStyle(Color(red: 0.13, green: 0.16, blue: 0.24))
                    .multilineTextAlignment(.center)
                Text(body)
                    .font(.body)
                    .foregroundStyle(Color(red: 0.35, green: 0.40, blue: 0.48))
                    .multilineTextAlignment(.center)
            } else if state.generationFailed {
                Text("文案没生成出来")
                    .font(.body)
                    .foregroundStyle(Color(red: 0.35, green: 0.40, blue: 0.48))
                Button("重新生成") { state.retryGenerate() }
                    .font(.subheadline.weight(.semibold))
            } else {
                ProgressView()
                Text("正在想怎么罚你…")
                    .font(.subheadline)
                    .foregroundStyle(Color(red: 0.35, green: 0.40, blue: 0.48))
            }
            countdown
            Button {
                state.dismissToDesktop()
            } label: {
                Text("回到桌面")
                    .font(.headline)
                    .foregroundStyle(Color(red: 0.13, green: 0.16, blue: 0.24))
                    .frame(maxWidth: .infinity)
                    .frame(height: 64)
                    .background(Color(red: 0.94, green: 0.95, blue: 0.97),
                                in: RoundedRectangle(cornerRadius: 20))
            }
            .padding(.top, 10)
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 40)
        .background(Color.white, in: RoundedRectangle(cornerRadius: 36))
    }

    private var avatar: some View {
        Group {
            if let avatarImage {
                Image(uiImage: avatarImage).resizable().scaledToFill()
            } else {
                Circle()
                    .fill(Color(red: 0.96, green: 0.45, blue: 0.5).opacity(0.18))
                    .overlay(Text(String(state.personaName.prefix(1)))
                        .font(.system(size: 36, weight: .semibold))
                        .foregroundStyle(Color(red: 0.96, green: 0.4, blue: 0.46)))
            }
        }
        .frame(width: 96, height: 96)
        .clipShape(Circle())
    }

    private var countdown: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let remaining = max(0, Int((state.unlockAt ?? context.date)
                .timeIntervalSince(context.date).rounded(.up)))
            Text(remaining >= 60
                 ? "还有 \(remaining / 60) 分钟 自动解开"
                 : "还有 \(remaining) 秒 自动解开")
                .font(.footnote)
                .foregroundStyle(Color(red: 0.55, green: 0.58, blue: 0.64))
        }
    }
}
