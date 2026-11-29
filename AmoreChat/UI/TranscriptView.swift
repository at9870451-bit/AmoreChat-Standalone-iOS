import SwiftUI
import UIKit

/// Only a bounded visible suffix is laid out. Eager geometry is intentional: lazy
/// estimated heights plus async Markdown and scrollTo a one-point sentinel could
/// move the viewport beyond the real rows and leave an entirely blank transcript.
@MainActor
struct TranscriptView: View {
    @Bindable var controller: ChatController
    let onReadAloud: (String) -> Void
    var onBackgroundTap: () -> Void = {}
    var forceBottomSignal: Int = 0
    var jump: HistoryJump? = nil
    @Environment(\.scenePhase) private var scenePhase
    @State private var nearBottom = true
    @State private var followsLatest = true
    @State private var userInteracting = false
    @State private var visibleLimit = 80
    @State private var position = ScrollPosition(idType: UUID.self)
    @State private var scrollUpdate: Task<Void, Never>?
    @State private var scrollGeneration = 0
    private struct ScrollTarget: Equatable {
        let sessionID: UUID?
        let jump: HistoryJump?
    }
    private var visibleMessages: ArraySlice<ChatMessage> {
        controller.storedMessages.suffix(visibleLimit)
    }

    var body: some View {
        GeometryReader { viewport in
            ZStack {
                ScrollView {
                    VStack(alignment: .leading, spacing: 22) {
                        if controller.storedMessages.count > visibleLimit {
                            Button("加载更早的消息") {
                                followsLatest = false
                                visibleLimit += 80
                            }
                            .font(.footnote).foregroundStyle(ChatTheme.accent)
                            .frame(maxWidth: .infinity, minHeight: 44)
                        }
                        ForEach(visibleMessages) { message in
                            MessageHost(controller: controller, stored: message,
                                        isLast: controller.storedMessages.last?.id == message.id,
                                        onReadAloud: onReadAloud)
                                .id(message.id)
                        }
                    }
                    .scrollTargetLayout()
                    .frame(maxWidth: 780).frame(maxWidth: .infinity)
                    .padding(.leading, 23).padding(.trailing, 20)
                    .padding(.top, controller.storedMessages.isEmpty ? 0 : 28)
                    .padding(.bottom, controller.storedMessages.isEmpty ? 0 : 22)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { _ in
                        // Markdown swaps, reasoning fold and streaming text can change
                        // height independently of the network revision. Follow actual layout.
                        requestLatest()
                    }
                }
                .scrollPosition($position)
                .defaultScrollAnchor(.top)
                .scrollDismissesKeyboard(.interactively)
                .contentShape(Rectangle())
                .simultaneousGesture(TapGesture().onEnded(onBackgroundTap))
                .onScrollPhaseChange { previous, phase in
                    let wasUserInteraction = previous == .tracking || previous == .interacting || previous == .decelerating
                    userInteracting = phase == .tracking || phase == .interacting || phase == .decelerating
                    if userInteracting { followsLatest = nearBottom; cancelScroll() }
                    else if wasUserInteraction && followsLatest { requestLatest(replace: true) }
                }
                .onScrollGeometryChange(for: Bool.self) { geometry in
                    geometry.contentOffset.y + geometry.containerSize.height >= geometry.contentSize.height - 90
                } action: { _, isAtBottom in
                    nearBottom = isAtBottom
                    // Layout growth is not a user scroll. Do not turn off following
                    // just because the next streamed line moved the true bottom.
                    if userInteracting { followsLatest = isAtBottom }
                }

                if controller.storedMessages.isEmpty {
                    VStack(spacing: 22) {
                        WhaleMark(size: 34)
                        Text("你好，有什么我能帮你的吗？")
                            .font(.system(size: 19, weight: .semibold))
                            .foregroundStyle(ChatTheme.text)
                            .multilineTextAlignment(.center)
                            .accessibilityIdentifier("home.welcome")
                    }
                    .padding(.horizontal, 23)
                    .allowsHitTesting(false)
                    // The full-height welcome is an overlay, never a row whose old
                    // height can survive the first send in a lazy scroll estimate.
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if !nearBottom && !controller.storedMessages.isEmpty {
                    Button {
                        followsLatest = true
                        userInteracting = false
                        requestLatest(replace: true)
                    } label: {
                        Image(systemName: "arrow.down").font(.headline).padding(12)
                            .background(ChatTheme.surface, in: Circle())
                            .shadow(color: .black.opacity(0.12), radius: 8, y: 3)
                    }
                    .accessibilityLabel("跳转到最新消息")
                    .padding(18)
                }
            }
            .onChange(of: controller.sentTurnRevision) { _, _ in
                followsLatest = true
                userInteracting = false
                requestLatest(replace: true)
            }
            .onChange(of: controller.isGenerating) { _, active in
                if !active { requestLatest(replace: true) }
            }
            .onChange(of: viewport.size.height) { _, _ in requestLatest(replace: true) }
            .onChange(of: forceBottomSignal) { _, _ in
                followsLatest = true
                requestLatest(replace: true)
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { requestLatest(replace: true) }
            }
            .task(id: ScrollTarget(sessionID: controller.currentID, jump: jump)) {
                cancelScroll()
                if let jump, jump.sessionID == controller.currentID,
                   let index = controller.storedMessages.firstIndex(where: { $0.id == jump.messageID }) {
                    visibleLimit = max(80, controller.storedMessages.count - index)
                    followsLatest = false
                    await Task.yield()
                    guard !Task.isCancelled else { return }
                    position.scrollTo(id: jump.messageID, anchor: .center)
                } else {
                    visibleLimit = 80
                    followsLatest = true
                    userInteracting = false
                    requestLatest(replace: true)
                }
            }
            .onDisappear(perform: cancelScroll)
        }
    }

    private func cancelScroll() {
        scrollGeneration &+= 1
        scrollUpdate?.cancel()
        scrollUpdate = nil
    }

    private func requestLatest(replace: Bool = false) {
        guard followsLatest, !userInteracting, !controller.storedMessages.isEmpty else { return }
        if replace { cancelScroll() }
        guard scrollUpdate == nil else { return }
        scrollGeneration &+= 1
        let generation = scrollGeneration
        let sessionID = controller.currentID
        scrollUpdate = Task { @MainActor in
            defer { if generation == scrollGeneration { scrollUpdate = nil } }
            // Coalesce one layout transaction. Use the real scroll edge, not a
            // stale estimated sentinel rect, arbitrary sleep or animated row ID.
            await Task.yield()
            guard !Task.isCancelled, generation == scrollGeneration,
                  controller.currentID == sessionID, followsLatest, !userInteracting else { return }
            var transaction = Transaction()
            transaction.animation = nil
            transaction.disablesAnimations = true
            withTransaction(transaction) { position.scrollTo(edge: .bottom) }
        }
    }
}

/// Observe the live assistant at row scope, never by copying the whole conversation.
@MainActor
private struct MessageHost: View {
    @State private var speechText: SpeechRequest?
    private struct SpeechRequest: Identifiable {
        let id = UUID()
        let text: String
    }
    @Bindable var controller: ChatController
    let stored: ChatMessage
    let isLast: Bool
    let onReadAloud: (String) -> Void

    var body: some View {
        let message = isLast ? (controller.activeStreamedReply ?? stored) : stored
        MessageRow(message: message, onReadAloud: onReadAloud,
                   onAPISpeech: { speechText = SpeechRequest(text: message.content) },
                   onDeleteFrom: { controller.deleteFromMessage(message.id) },
                   onRegenerate: { controller.regenerate() },
                   onContinue: { controller.continueResponse(message.id) },
                   onReexecute: { controller.reexecuteMessage(message.id) },
                   canRegenerate: isLast && controller.backendReady && !controller.isGenerating
                       && message.role == .assistant,
                   showContinue: isLast && message.role == .assistant && message.status == .failed,
                   canContinue: controller.canContinueResponse(message.id),
                   canReexecute: controller.canReexecuteMessage(message.id))
            .equatable()
            .sheet(item: $speechText) { request in
                NavigationStack {
                    MediaToolsView(controller: controller, initialKind: .speech, initialText: request.text)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button("完成") { speechText = nil }
                            }
                        }
                }
            }
    }
}

private struct MessageRow: View, Equatable {
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.message == rhs.message && lhs.canRegenerate == rhs.canRegenerate
            && lhs.showContinue == rhs.showContinue && lhs.canContinue == rhs.canContinue
            && lhs.canReexecute == rhs.canReexecute
    }
    let message: ChatMessage
    let onReadAloud: (String) -> Void
    let onAPISpeech: () -> Void
    let onDeleteFrom: () -> Void
    let onRegenerate: () -> Void
    let onContinue: () -> Void
    let onReexecute: () -> Void
    let canRegenerate: Bool
    let showContinue: Bool
    let canContinue: Bool
    let canReexecute: Bool
    @State private var showDeleteConfirm = false
    @State private var selection: TextSelectionRequest?

    private struct TextSelectionRequest: Identifiable {
        let id = UUID()
        let text: String
        let title: String
    }
    @State private var reasoningOpen = false
    @ScaledMetric(relativeTo: .body) private var messageSize: CGFloat = 16.5
    @ScaledMetric(relativeTo: .subheadline) private var reasoningLabelSize: CGFloat = 15.5
    @AppStorage("standalone.reasoning.autoFold") private var autoFoldReasoning = true
    @AppStorage("standalone.chat.feedback.v1") private var feedbackBlob = "{}"
    private var isUser: Bool { message.role == .user }
    private var isThinking: Bool { message.status == .streaming && message.content.isEmpty }
    @State private var vote = 0

    private var thinkingTitle: Text {
        if message.status == .failed && message.content.isEmpty { return Text("思考已中断") }
        if let duration = message.reasoningDuration, duration.isFinite, duration > 0 {
            return Text("已思考（用时 \(Int(min(86_400, max(1, duration.rounded())))) 秒）")
        }
        return Text("已思考")
    }

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            if isUser { Spacer(minLength: 48) }
            VStack(alignment: isUser ? .trailing : .leading, spacing: 12) {
                if !isUser, message.thinkingRequested != false,
                   let reasoning = message.reasoning, !reasoning.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        Button { reasoningOpen.toggle() } label: {
                            HStack(spacing: 8) {
                                if message.thinkingRequested == true && !isThinking {
                                    DeepThinkingGlyph()
                                }
                                if isThinking {
                                    ThinkingDots()
                                } else {
                                    thinkingTitle
                                }
                                Image(systemName: reasoningOpen ? "chevron.down" : "chevron.right")
                                    .font(.caption.weight(.semibold))
                            }
                            .foregroundStyle(ChatTheme.muted)
                            .font(.system(size: reasoningLabelSize, weight: .regular))
                            .frame(minHeight: 37, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("message.reasoning")
                        .accessibilityValue(reasoningOpen ? "已展开" : "已折叠")
                        if reasoningOpen {
                            HStack(alignment: .top, spacing: 11) {
                                RichTextView(source: reasoning, isReasoning: true, isStreaming: isThinking)
                                    .equatable()
                                    .foregroundStyle(ChatTheme.muted)
                                    .padding(.leading, 14)
                                    .overlay(alignment: .leading) {
                                        ChatTheme.line.frame(width: 1)
                                    }
                            }
                            .accessibilityIdentifier("message.reasoning.content")
                            .padding(.bottom, 7)
                        }
                    }
                    .onAppear { reasoningOpen = isThinking || !autoFoldReasoning }
                    .onChange(of: isThinking) { wasThinking, active in
                        if active { reasoningOpen = true }
                        else if wasThinking && autoFoldReasoning { reasoningOpen = false }
                    }
                    .onChange(of: autoFoldReasoning) { _, fold in
                        if !isThinking { reasoningOpen = !fold }
                    }
                }
                if !message.content.isEmpty {
                    Group {
                        if isUser {
                            Text(message.content)
                                .font(.system(size: messageSize, weight: .regular))
                                // One long-press menu owns this bubble. Partial selection
                                // uses its native selection page instead of competing gestures.
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(.horizontal, 15)
                                .padding(.vertical, 11)
                                .background(ChatTheme.raised, in: UnevenRoundedRectangle(
                                    topLeadingRadius: 23, bottomLeadingRadius: 23,
                                    bottomTrailingRadius: 5, topTrailingRadius: 23))
                                .frame(maxWidth: 300, alignment: .trailing)
                                .accessibilityIdentifier("message.user.bubble")
                        } else {
                            RichTextView(source: message.content, isStreaming: message.status == .streaming)
                                .equatable()
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                } else if message.status == .streaming &&
                    (message.thinkingRequested == false || message.reasoning?.isEmpty != false) {
                    ThinkingDots()
                        .frame(minHeight: 37, alignment: .leading)
                }
                ForEach(message.attachments) { item in
                    ShareLink(item: item.localURL) { AttachmentCard(attachment: item) }
                        .buttonStyle(.plain)
                        .accessibilityLabel("分享附件：\(item.name)")
                        .accessibilityIdentifier("message.attachment")
                }
                if !isUser, let sources = message.sources, !sources.isEmpty {
                    WebSourcesChip(sources: sources)
                }
                if !isUser, message.status == .failed {
                    recoveryActions
                }
                if !isUser {
                    HStack(spacing: 19) {
                        if !message.content.isEmpty {
                            Menu {
                                Button("复制全文", systemImage: "doc.on.doc") { UIPasteboard.general.string = message.content }
                                Button("选择文本", systemImage: "selection.pin.in.out") {
                                    selection = TextSelectionRequest(text: message.content, title: "选择回复文本")
                                }
                            } label: { Image(systemName: "doc.on.doc") }
                            .accessibilityLabel("复制或选择消息文本")
                            .accessibilityIdentifier("message.copyMenu")
                        }
                        if message.status == .complete && !message.content.isEmpty {
                            feedbackButton(1, "赞同", "hand.thumbsup")
                            feedbackButton(-1, "不赞同", "hand.thumbsdown")
                            Button { onReadAloud(message.content) } label: {
                                Image(systemName: "speaker.wave.2")
                            }.accessibilityLabel("朗读回复")
                            ShareLink(item: message.content) { Image(systemName: "arrowshape.turn.up.right") }
                                .accessibilityLabel("分享消息")
                        }
                        Spacer(minLength: 0)
                        if canRegenerate && message.status == .complete {
                            Button(action: onRegenerate) { Image(systemName: "arrow.clockwise") }
                                .accessibilityLabel("重新生成")
                        }
                    }
                    .font(.system(size: 17))
                    .foregroundStyle(ChatTheme.muted)
                    .frame(minHeight: 44)
                    .buttonStyle(.plain)
                }
            }
            .frame(maxWidth: 590, alignment: isUser ? .trailing : .leading)
            .contextMenu { messageActions }
            if !isUser { Spacer(minLength: 12) }
        }
        .frame(maxWidth: .infinity)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .contain)
        .onAppear { vote = decodeFeedback()[message.id.uuidString] ?? 0 }
        .onChange(of: feedbackBlob) { _, _ in vote = decodeFeedback()[message.id.uuidString] ?? 0 }
        .sheet(item: $selection) { request in
            MessageTextSelectionView(text: request.text, title: request.title)
        }
        .confirmationDialog("删除这条及之后的消息？", isPresented: $showDeleteConfirm,
                            titleVisibility: .visible) {
            Button("删除后续消息", role: .destructive, action: onDeleteFrom)
            Button("取消", role: .cancel) {}
        } message: { Text("为了保持上下文一致，将从此处截断本机历史，无法撤销。") }
    }

    private var recoveryActions: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(message.failureReason?.label ?? "请求未成功",
                  systemImage: message.failureReason == .cancelled ? "stop.circle" : "exclamationmark.circle")
                .font(.footnote)
                .foregroundStyle(message.failureReason == .cancelled ? ChatTheme.muted : ChatTheme.danger)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("message.failureReason")
            if showContinue {
                Button(action: onContinue) {
                    Label("继续", systemImage: "play.fill")
                        .font(.subheadline.weight(.medium))
                        .padding(.horizontal, 16).frame(minHeight: 40)
                        .background(ChatTheme.accentWash, in: Capsule())
                        .overlay { Capsule().strokeBorder(ChatTheme.accent.opacity(0.45), lineWidth: 0.6) }
                }
                .buttonStyle(.plain)
                .foregroundStyle(ChatTheme.accent)
                .opacity(canContinue ? 1 : 0.42)
                .disabled(!canContinue)
                .accessibilityLabel("继续未完成的回复")
                .accessibilityIdentifier("message.continue")
                .accessibilityHint("保留已有回复并发起新的模型请求，可能产生用量")
            }
        }
    }

    @ViewBuilder private var messageActions: some View {
        if !message.content.isEmpty {
            Button("选择文本", systemImage: "selection.pin.in.out") {
                selection = TextSelectionRequest(text: message.content,
                                                title: isUser ? "选择发送内容" : "选择回复文本")
            }
            .accessibilityIdentifier("message.selectText")
            Button("复制文本", systemImage: "doc.on.doc") { UIPasteboard.general.string = message.content }
            ShareLink(item: message.content) { Label("分享文本", systemImage: "square.and.arrow.up") }
        }
        if isUser {
            Button("重新执行", systemImage: "arrow.clockwise", action: onReexecute)
                .disabled(!canReexecute)
                .accessibilityIdentifier("message.reexecute")
                .accessibilityHint("从这条消息创建新对话分支，原会话保留")
        } else {
            if !message.content.isEmpty {
                Button("用 API 生成语音", systemImage: "waveform", action: onAPISpeech)
                    .accessibilityHint("打开语音工具，确认费用后才会调用接口")
            }
            if showContinue {
                Button("继续", systemImage: "play.fill", action: onContinue).disabled(!canContinue)
            }
            if canRegenerate { Button("重新生成", systemImage: "arrow.clockwise", action: onRegenerate) }
            if message.thinkingRequested != false, let reasoning = message.reasoning, !reasoning.isEmpty {
                Button("选择思考文本", systemImage: "text.cursor") {
                    selection = TextSelectionRequest(text: reasoning, title: "选择思考文本")
                }
            }
        }
        Button("从此处删除", systemImage: "trash", role: .destructive) { showDeleteConfirm = true }
    }

    private func feedbackButton(_ value: Int, _ title: String, _ symbol: String) -> some View {
        Button { setFeedback(value) } label: {
            Image(systemName: vote == value ? "\(symbol).fill" : symbol)
                .foregroundStyle(vote == value ? ChatTheme.accent : ChatTheme.muted)
        }
        .accessibilityLabel(title)
        .accessibilityValue(vote == value ? "已选择" : "未选择")
        .accessibilityHint("仅保存在本机，不会发送给服务")
    }
    private func decodeFeedback() -> [String: Int] {
        guard let data = feedbackBlob.data(using: .utf8) else { return [:] }
        return (try? JSONDecoder().decode([String: Int].self, from: data)) ?? [:]
    }
    private func setFeedback(_ value: Int) {
        var data = decodeFeedback()
        let key = message.id.uuidString
        if data[key] == value { data.removeValue(forKey: key) } else { data[key] = value }
        if let encoded = try? JSONEncoder().encode(data), let text = String(data: encoded, encoding: .utf8) {
            feedbackBlob = text
        }
    }
}
