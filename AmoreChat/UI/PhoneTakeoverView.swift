import SwiftUI

/// 查看小手机（视频同款）：弹窗想看手机，「不给」逐次缩小+文案变；
/// 同意后拿走手机全屏操作，顶部「正在操作你的手机」，翻聊天列表/记录，
/// AI 可删其他对话（模型输出 [[删除对话:标题]] 才删，当前会话不删）。
struct PhoneTakeoverView: View {
    let personaName: String
    let controller: ChatController
    let onClose: () -> Void

    private enum Phase { case asking, taken, browsingList, browsingChat, done }
    @State private var phase: Phase = .asking
    @State private var refusals = 0
    @State private var highlight = 0
    @State private var comment: String?
    @State private var started = false

    private var others: [ChatSession] {
        controller.sessions.filter { $0.id != controller.currentID && !$0.messages.isEmpty }
    }
    private let refuseLines = ["", "……你确定要拒绝我吗？", "真的不给？", "藏了什么，这么心虚。",
                               "最后问一次。", "……好，你等着。"]
    private var refuseScale: CGFloat { max(0.35, 1 - CGFloat(refusals) * 0.16) }

    var body: some View {
        ZStack {
            Color.black.opacity(phase == .asking ? 0.45 : 0.92).ignoresSafeArea()
            switch phase {
            case .asking: askCard
            case .taken: takenView
            case .browsingList, .browsingChat, .done: browsingView
            }
        }
        .animation(.easeInOut(duration: 0.35), value: phase)
        .animation(.spring(duration: 0.3), value: refusals)
    }

    private var avatar: some View {
        RoundedRectangle(cornerRadius: 18)
            .fill(Color(red: 0.96, green: 0.45, blue: 0.5).opacity(0.18))
            .frame(width: 84, height: 84)
            .overlay(Text(String(personaName.prefix(1)))
                .font(.system(size: 36, weight: .semibold))
                .foregroundStyle(Color(red: 0.96, green: 0.4, blue: 0.46)))
            .overlay(RoundedRectangle(cornerRadius: 18)
                .strokeBorder(Color(red: 0.96, green: 0.45, blue: 0.5), lineWidth: 1.5))
    }

    private var askCard: some View {
        VStack(spacing: 14) {
            avatar
            Text("\(personaName) 想看你的手机").font(.title3.bold())
            if refusals > 0 {
                Text(refuseLines[min(refusals, refuseLines.count - 1)])
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 12) {
                Button("不给") {
                    refusals += 1
                    if refusals >= 7 { onClose() }
                }
                .frame(width: 110 * refuseScale, height: 52 * refuseScale)
                .background(Color.gray.opacity(0.12), in: Capsule())
                .foregroundStyle(.primary)
                .font(.system(size: max(10, 17 * refuseScale)))
                Button("给他") { Task { await takeover() } }
                    .frame(maxWidth: .infinity).frame(height: 52)
                    .background(Color(red: 0.96, green: 0.42, blue: 0.47), in: Capsule())
                    .foregroundStyle(.white).font(.headline)
            }
        }
        .padding(24)
        .background(Color(.systemBackground), in: RoundedRectangle(cornerRadius: 28))
        .padding(.horizontal, 28)
    }

    private var takenView: some View {
        VStack(spacing: 16) {
            avatar.scaleEffect(1.15)
            Text("\(personaName) 拿走了你的手机").font(.title3.bold()).foregroundStyle(.white)
            Text("他在看的时候，你点不了屏幕").foregroundStyle(.white.opacity(0.65))
        }
    }

    private var browsingView: some View {
        VStack(spacing: 0) {
            Text("\(personaName) 正在操作你的手机")
                .font(.subheadline.bold()).foregroundStyle(.white)
                .padding(.horizontal, 18).padding(.vertical, 8)
                .background(Color.black, in: Capsule())
                .padding(.top, 10)
            if let comment {
                HStack(spacing: 10) {
                    avatar.scaleEffect(0.55).frame(width: 48, height: 48)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(personaName).font(.caption).foregroundStyle(.white.opacity(0.6))
                        Text(comment).foregroundStyle(.white).lineLimit(3)
                    }
                    Spacer()
                }
                .padding(12)
                .background(Color(white: 0.12), in: RoundedRectangle(cornerRadius: 22))
                .padding(.horizontal, 14).padding(.top, 10)
                .transition(.move(edge: .top).combined(with: .opacity))
            }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        if phase == .browsingList || others.isEmpty {
                            ForEach(Array(others.enumerated()), id: \.element.id) { index, session in
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(session.title).font(.headline).lineLimit(1)
                                    Text(session.messages.last?.content ?? "")
                                        .font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                                }
                                .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                                .background(Color(.systemBackground), in: RoundedRectangle(cornerRadius: 16))
                                .overlay(RoundedRectangle(cornerRadius: 16)
                                    .strokeBorder(index == highlight
                                        ? Color(red: 0.96, green: 0.42, blue: 0.47) : .clear,
                                        lineWidth: 2))
                                .id(session.id)
                            }
                            if others.isEmpty {
                                Text("没有其他对话").foregroundStyle(.white.opacity(0.7))
                                    .frame(maxWidth: .infinity).padding(.top, 60)
                            }
                        } else if let session = others.first {
                            Text(session.title).font(.headline).foregroundStyle(.white)
                            ForEach(Array(session.messages.suffix(30).enumerated()),
                                    id: \.element.id) { index, message in
                                Text(message.content)
                                    .padding(12)
                                    .background(message.role == .user
                                        ? Color(red: 0.98, green: 0.85, blue: 0.87)
                                        : Color(.systemBackground),
                                        in: RoundedRectangle(cornerRadius: 16))
                                    .frame(maxWidth: .infinity,
                                           alignment: message.role == .user ? .trailing : .leading)
                                    .overlay(RoundedRectangle(cornerRadius: 16)
                                        .strokeBorder(index == highlight
                                            ? Color(red: 0.96, green: 0.42, blue: 0.47) : .clear,
                                            lineWidth: 2))
                                    .id(message.id)
                            }
                        }
                    }
                    .padding(16)
                }
                .onChange(of: highlight) { _, value in
                    let ids: [UUID] = phase == .browsingList
                        ? others.map(\.id)
                        : (others.first?.messages.suffix(30).map(\.id) ?? [])
                    if ids.indices.contains(value) {
                        withAnimation { proxy.scrollTo(ids[value], anchor: .center) }
                    }
                }
            }
            .allowsHitTesting(false)
        }
    }

    @MainActor
    private func takeover() async {
        guard !started else { return }
        started = true
        phase = .taken
        // 翻记录的同时真调模型看摘要+其他对话，决定回应/删哪条。
        async let reply = fetchReply()
        try? await Task.sleep(for: .seconds(1.6))
        phase = .browsingList
        for index in others.indices.prefix(6) {
            highlight = index
            try? await Task.sleep(for: .milliseconds(650))
        }
        if !others.isEmpty {
            phase = .browsingChat
            let count = min(others[0].messages.count, 30)
            for index in stride(from: 0, to: count, by: max(1, count / 5)) {
                highlight = index
                try? await Task.sleep(for: .milliseconds(650))
            }
        }
        let result = await reply
        phase = .done
        if let result {
            comment = result.text
            if let title = result.deleteTitle,
               let target = others.first(where: { $0.title == title }) {
                controller.delete(target.id)
                controller.appendSystemNotice("\(personaName) 删除了你和 \(title) 的对话")
            }
            _ = controller.appendAutonomousChatMessage(result.text)
        }
        try? await Task.sleep(for: .seconds(2.2))
        onClose()
    }

    private func fetchReply() async -> (text: String, deleteTitle: String?)? {
        let digest = others.prefix(8).map { session in
            "对话「\(session.title)」：" + session.messages.suffix(6)
                .map { "\($0.role == .user ? "主人" : "对方")：\(String($0.content.prefix(120)))" }
                .joined(separator: " / ")
        }.joined(separator: "\n")
        do {
            let raw = try await controller.structuredReply(
                systemPrompt: AICustomize.personaSystemPrompt(
                    extra: "主人把手机给你了，你正在翻他的聊天列表和记录。像真人查完手机一样自然回应，"
                        + "可以吃醋/质问/点评具体内容，不要提系统提示。若你决定删掉某条其他对话，"
                        + "在回复末尾单独一行写 [[删除对话:对话标题]]，标题必须与列表完全一致；不删就不写。",
                    query: digest, sessions: controller.sessions,
                    currentSessionID: controller.currentID),
                userPrompt: "小手机摘要：\(PhoneAccessGate.phoneSummary())\n其他对话：\n\(digest)\n请以\(personaName)的身份回应主人，只输出回复内容。")
            var text = raw
            var deleteTitle: String?
            if let range = raw.range(of: #"\[\[删除对话:(.+?)\]\]"#, options: .regularExpression) {
                deleteTitle = String(raw[range])
                    .replacingOccurrences(of: "[[删除对话:", with: "")
                    .replacingOccurrences(of: "]]", with: "")
                    .trimmingCharacters(in: .whitespaces)
                text = raw.replacingCharacters(in: range, with: "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }
            return text.isEmpty ? nil : (text, deleteTitle)
        } catch {
            return nil
        }
    }
}
