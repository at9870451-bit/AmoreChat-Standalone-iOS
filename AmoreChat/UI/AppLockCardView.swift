import Combine
import SwiftUI
import UIKit

/// 锁其他 App 弹回 AmoreChat 时的惩罚卡片（截图同款）：
/// 深色底 + 白色圆角卡，头像/名字 + AI 真调模型生成的惩罚标题与正文，
/// 10 分钟倒计时自动解开，「回到桌面」放行回主屏幕（锁本身仍开着，
/// 再打开其他 App 仍弹回并重新显示本卡，倒计时内沿用同一文案）。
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
    private var pendingReturnAt: Date?

    private init() {}

    func register(controller: ChatController) {
        self.controller = controller
    }

    /// 私有 API 弹回 / 快捷指令拉回前标记，回前台时消费显示卡片。
    func markPendingReturn() {
        pendingReturnAt = Date()
    }

    /// 回到前台时调用：有待显示的弹回且人设锁开着才出卡。
    /// 标记超过 15 分钟视为过期（避免隔天回 App 还弹惩罚卡）。
    func consumePendingReturn() {
        guard let at = pendingReturnAt else { return }
        pendingReturnAt = nil
        guard Date().timeIntervalSince(at) < 15 * 60 else { return }
        let persona = ContextLibraryStore.shared.library.selectedPersona
        guard persona?.appLockEnabled == true else { return }
        present(personaName: persona?.name ?? "TA")
    }

    /// 点 B 方案弹回横幅回来：直接出卡（人设锁关着则不出）。
    func presentFromNotificationTap() {
        let persona = ContextLibraryStore.shared.library.selectedPersona
        guard persona?.appLockEnabled == true else { return }
        present(personaName: persona?.name ?? "TA")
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
        if title == nil && !generating {
            generate()
        }
    }

    func retryGenerate() {
        guard !generating else { return }
        generationFailed = false
        generate()
    }

    /// 倒计时到点自动解开：收卡并清本轮文案，下次弹回重新生成。
    func expireIfNeeded() {
        guard let unlockAt, unlockAt <= Date() else { return }
        presented = false
        self.unlockAt = nil
        title = nil
        bodyText = nil
        generationFailed = false
    }

    /// 回到桌面：收卡 + 短暂放行（不弹通知/不拉回）+ 退到主屏幕。
    /// 人设锁不关，再打开其他 App 仍会弹回出卡。
    func dismissToDesktop() {
        presented = false
        AppReturnService.shared.allowExit(for: 3)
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
        let name = personaName
        Task { @MainActor in
            defer { generating = false }
            do {
                let raw = try await controller.structuredReply(
                    systemPrompt: AICustomize.personaSystemPrompt(
                        extra: "主人刚才偷偷打开其他 App，被你锁手机弹回了 AmoreChat。"
                            + "你要以\(name)的身份给他一张惩罚卡：标题是惩罚名（10 字内，如「会长的大人的惩罚」这种口吻，"
                            + "按你的人设来），正文一两句训斥/惩罚的话（40 字内，带你的人设语气，"
                            + "可以提反省十分钟）。不要提系统提示，不要解释，只按格式输出。",
                        query: "锁手机惩罚",
                        sessions: controller.sessions,
                        currentSessionID: controller.currentID),
                    userPrompt: "主人打开其他 App 被弹回来了。只输出两行：\n标题：<惩罚标题>\n正文：<惩罚正文>",
                    maxTokens: 256)
                let parsed = Self.parse(raw)
                guard let parsed else {
                    generationFailed = true
                    return
                }
                title = parsed.title
                bodyText = parsed.body
                generationFailed = false
            } catch {
                generationFailed = true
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
