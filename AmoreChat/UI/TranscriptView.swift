import SwiftUI
import UIKit
import Observation

/// Only a bounded visible suffix is laid out. Eager geometry is intentional: lazy
/// estimated heights plus async Markdown and scrollTo a one-point sentinel could
/// move the viewport beyond the real rows and leave an entirely blank transcript.
@MainActor
struct TranscriptView: View {
    @Bindable var controller: ChatController
    let onReadAloud: (String) -> Void
    var onRetryVoice: (UUID, String) -> Void = { _, _ in }
    var onBackgroundTap: () -> Void = {}
    var forceBottomSignal: Int = 0
    var jump: HistoryJump? = nil
    var isInteractionSuspended = false
    @Environment(\.scenePhase) private var scenePhase
    @State private var feedback = MessageFeedbackStore()
    /// 滚动状态隔离：scrollState.nearBottom/scrollState.followsLatest/scrollState.userInteracting 变化不再失效
    /// 整个 TranscriptView body（ForEach 全部行重建+逐行 equatable 比较），
    /// 只有读 scrollState.nearBottom 的跳转按钮叶子随之刷新。
    @State private var scrollState = TranscriptScrollState()
    // nil follows a bounded latest page; history uses one explicit local page.
    @State private var historyWindow: Range<Int>?
    @State private var position = ScrollPosition(idType: UUID.self)
    @State private var scrollUpdate: Task<Void, Never>?
    @State private var scrollGeneration = 0
    @State private var openedMiniApp: MiniAppLaunch?
    private struct ScrollTarget: Equatable {
        let sessionID: UUID?
        let jump: HistoryJump?
    }

    var body: some View {
        let storedMessages = controller.storedMessages
        let latestID = storedMessages.last?.id
        let window = visibleWindow(in: storedMessages)
        GeometryReader { viewport in
            ZStack {
                ScrollView {
                    VStack(alignment: .leading, spacing: 22) {
                        if window.lowerBound > 0 {
                            Button("加载更早的消息") {
                                cancelScroll()
                                scrollState.followsLatest = false
                                let earlier = VisibleMessageWindow.ending(at: window.lowerBound,
                                    count: storedMessages.count, cost: { visibleCost(storedMessages[$0]) })
                                historyWindow = earlier
                                if let first = storedMessages[earlier].first {
                                    position.scrollTo(id: first.id, anchor: .top)
                                }
                            }
                            .font(.footnote).foregroundStyle(ChatTheme.accent)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .accessibilityIdentifier("transcript.earlier")
                        }
                        ForEach(storedMessages[window]) { message in
                            MessageHost(controller: controller, stored: message,
                                        isLast: latestID == message.id,
                                        onReadAloud: onReadAloud, onRetryVoice: onRetryVoice,
                                        transcriptWidth: max(180, min(780, viewport.size.width - 43)),
                                        onOpenMiniApp: { openedMiniApp = $0 })
                                .id(message.id)
                        }
                        if window.upperBound < storedMessages.count {
                            Button("查看后面的消息") {
                                cancelScroll()
                                scrollState.followsLatest = false
                                historyWindow = VisibleMessageWindow.around(window.upperBound,
                                    count: storedMessages.count, cost: { visibleCost(storedMessages[$0]) })
                                position.scrollTo(id: storedMessages[window.upperBound].id, anchor: .top)
                            }
                            .font(.footnote).foregroundStyle(ChatTheme.accent)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .accessibilityIdentifier("transcript.later")
                        }
                    }
                    .scrollTargetLayout()
                    .frame(maxWidth: 780).frame(maxWidth: .infinity)
                    .padding(.leading, 23).padding(.trailing, 20)
                    .padding(.top, storedMessages.isEmpty ? 0 : 28)
                    .padding(.bottom, storedMessages.isEmpty ? 0 : 22)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { _ in
                        // Markdown swaps, reasoning fold and streaming text can change
                        // height independently of the network revision. Follow actual layout.
                        requestLatest()
                    }
                }
                .accessibilityIdentifier("transcript.scroll")
                .scrollPosition($position)
                .defaultScrollAnchor(.top)
                .scrollDismissesKeyboard(.interactively)
                .contentShape(Rectangle())
                .simultaneousGesture(TapGesture().onEnded(onBackgroundTap))
                .onScrollPhaseChange { previous, phase in
                    let wasUserInteraction = previous == .tracking || previous == .interacting || previous == .decelerating
                    scrollState.userInteracting = phase == .tracking || phase == .interacting || phase == .decelerating
                    if scrollState.userInteracting { scrollState.followsLatest = scrollState.nearBottom; cancelScroll() }
                    else if wasUserInteraction && scrollState.followsLatest { requestLatest(replace: true) }
                }
                .onScrollGeometryChange(for: Bool.self) { geometry in
                    geometry.contentOffset.y + geometry.containerSize.height >= geometry.contentSize.height - 90
                } action: { _, isAtBottom in
                    scrollState.nearBottom = isAtBottom
                    // Layout growth is not a user scroll. Do not turn off following
                    // just because the next streamed line moved the true bottom.
                    if scrollState.userInteracting { scrollState.followsLatest = isAtBottom }
                }

                if storedMessages.isEmpty {
                    // 空状态可滚动且按可用宽高缩放：键盘弹起/横屏时主图与问候
                    // 不再溢出压住顶栏、输入栏或彼此重叠。
                    ScrollView(.vertical, showsIndicators: false) {
                        VStack(spacing: 18) {
                            emptyHero
                            Text("你好，有什么我能帮你的吗？")
                                .font(.system(size: 19, weight: .semibold))
                                .foregroundStyle(AmoreThemed.isActive ? AmoreThemed.text : ChatTheme.text)
                                .multilineTextAlignment(.center)
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(.horizontal, 24)
                                .accessibilityIdentifier("home.welcome")
                        }
                        .frame(maxWidth: .infinity, minHeight: max(0, viewport.size.height - 24))
                        .padding(.vertical, 12)
                    }
                    .scrollDismissesKeyboard(.interactively)
                    .simultaneousGesture(TapGesture().onEnded(onBackgroundTap))
                }
            }
            .overlay(alignment: .bottomTrailing) {
                LatestJumpButton(scrollState: scrollState,
                                 hasLater: window.upperBound < storedMessages.count,
                                 isEmpty: storedMessages.isEmpty) {
                    historyWindow = nil
                    scrollState.followsLatest = true
                    scrollState.userInteracting = false
                    requestLatest(replace: true)
                }
            }
            .onChange(of: controller.sentTurnRevision) { _, _ in
                historyWindow = nil
                scrollState.followsLatest = true
                scrollState.userInteracting = false
                requestLatest(replace: true)
            }
            .onChange(of: controller.isGenerating) { _, active in
                if !active { requestLatest(replace: true) }
            }
            .onChange(of: viewport.size.height) { _, _ in requestLatest(replace: true) }
            .onChange(of: forceBottomSignal) { _, _ in
                historyWindow = nil
                scrollState.followsLatest = true
                requestLatest(replace: true)
            }
            .onChange(of: isInteractionSuspended) { _, suspended in
                if suspended { cancelScroll() }
                else { requestLatest(replace: true) }
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { feedback.reload(); requestLatest(replace: true) }
                else { cancelScroll() }
            }
            .task(id: ScrollTarget(sessionID: controller.currentID, jump: jump)) {
                cancelScroll()
                if let jump, jump.sessionID == controller.currentID,
                   let index = controller.storedMessages.firstIndex(where: { $0.id == jump.messageID }) {
                    let messages = controller.storedMessages
                    historyWindow = VisibleMessageWindow.around(index, count: messages.count,
                        cost: { visibleCost(messages[$0]) })
                    scrollState.followsLatest = false
                    await Task.yield()
                    guard !Task.isCancelled else { return }
                    position.scrollTo(id: jump.messageID, anchor: .center)
                } else {
                    historyWindow = nil
                    scrollState.followsLatest = true
                    scrollState.userInteracting = false
                    requestLatest(replace: true)
                }
            }
            .onDisappear(perform: cancelScroll)
        }
        .environment(feedback)
        .fullScreenCover(item: $openedMiniApp) { launch in
            MiniAppView(launch: launch, controller: controller)
        }
    }

    /// 空状态主图区：主图只出现在这里（中央）与设置横幅；小贴纸少量环绕、
    /// 全部收进固定容器并按视口缩放，不挡问候文字。
    @ViewBuilder private var emptyHero: some View {
        if ThemeManager.shared.activeCategory == "amore-deepseek" {
            WhaleMark(size: 150)
                .frame(width: 320, height: 170)
                .modifier(EmptyHeroScale(height: 170))
        } else if AmorePink.isActive {
            ZStack {
                AmoreSticker(name: "amore_girl_cloud", width: 220, maxHeight: 170).equatable()
                    .offset(y: 14)
                AmoreSticker(name: "amore_bow_big", width: 56).equatable()
                    .offset(x: -104, y: -66)
                AmoreSticker(name: "amore_cat_face", width: 40).equatable()
                    .offset(x: 108, y: -60)
                AmoreSticker(name: "amore_strawberry", width: 32).equatable()
                    .offset(x: -120, y: 16)
                AmoreSticker(name: "amore_heart_blue", width: 22).equatable()
                    .offset(x: 62, y: -86)
                AmoreSticker(name: "amore_butterfly_pink", width: 28).equatable()
                    .offset(x: 122, y: 28)
                AmoreSticker(name: "amore_bow_blue", width: 28).equatable()
                    .offset(x: 116, y: -20)
                AmoreSticker(name: "amore_paw_chat", width: 24).equatable()
                    .offset(x: -116, y: -48)
            }
            .frame(width: 320, height: 224)
            .modifier(EmptyHeroScale(height: 224))
        } else if AmoreYujie.isActive {
            ZStack {
                AmoreSticker(name: "yujie_woman", width: 180, maxHeight: 216).equatable()
                    .offset(y: 10)
                AmoreSticker(name: "yujie_crown", width: 48).equatable()
                    .offset(x: -100, y: -76)
                AmoreSticker(name: "yujie_rose", width: 40).equatable()
                    .offset(x: 108, y: -62)
                AmoreSticker(name: "yujie_cat", width: 38).equatable()
                    .offset(x: -118, y: 24)
                AmoreSticker(name: "yujie_lipstick", width: 30).equatable()
                    .offset(x: 120, y: 30)
                AmoreSticker(name: "yujie_pearl", width: 28).equatable()
                    .offset(x: 72, y: -92)
                AmoreSticker(name: "yujie_bow", width: 36).equatable()
                    .offset(x: -72, y: -94)
            }
            .frame(width: 320, height: 244)
            .modifier(EmptyHeroScale(height: 244))
        } else if let hero = AmoreThemed.heroImage {
            // 主图限高 236：高宽比最高 1.61 的主题也不溢出压问候。
            AmoreSticker(name: hero, width: 200, maxHeight: 236).equatable()
                .frame(width: 320, height: 248)
                .modifier(EmptyHeroScale(height: 248))
        } else {
            WhaleMark(size: 34)
        }
    }

    private func visibleCost(_ message: ChatMessage) -> Int {
        256 + min(VisibleTextWindow.byteLimit, message.content.utf8.count)
            + min(VisibleTextWindow.byteLimit, message.reasoning?.utf8.count ?? 0)
    }

    private func visibleWindow(in messages: [ChatMessage]) -> Range<Int> {
        if let historyWindow {
            let end = min(historyWindow.upperBound, messages.count)
            let start = min(historyWindow.lowerBound, end)
            if start < end { return start..<end }
        }
        return VisibleMessageWindow.ending(at: messages.count, count: messages.count,
            cost: { visibleCost(messages[$0]) })
    }

    private func cancelScroll() {
        scrollGeneration &+= 1
        scrollUpdate?.cancel()
        scrollUpdate = nil
    }

    private func requestLatest(replace: Bool = false) {
        guard scrollState.followsLatest, !scrollState.userInteracting, !isInteractionSuspended, scenePhase == .active,
              !controller.storedMessages.isEmpty else { return }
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
                  controller.currentID == sessionID, scrollState.followsLatest, !scrollState.userInteracting,
                  !isInteractionSuspended, scenePhase == .active else { return }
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
    @Bindable var controller: ChatController
    let stored: ChatMessage
    let isLast: Bool
    let onReadAloud: (String) -> Void
    var onRetryVoice: (UUID, String) -> Void = { _, _ in }
    let transcriptWidth: CGFloat
    let onOpenMiniApp: (MiniAppLaunch) -> Void

    var body: some View {
        let message = isLast ? (controller.activeStreamedReply ?? stored) : stored
        MessageRow(message: message, onReadAloud: onReadAloud,
                   onDeleteFrom: { controller.deleteFromMessage(message.id) },
                   onRegenerate: { controller.regenerate() },
                   onContinue: { controller.continueResponse(message.id) },
                   onReexecute: { controller.reexecuteMessage(message.id) },
                   onEdit: { controller.editUserMessage(message.id, content: $0) },
                   onEditAndRegenerate: { controller.editAndRegenerate(message.id, content: $0) },
                   onSelectVersion: { controller.selectMessageVersion(message.id, index: $0) },
                   canRegenerate: isLast && controller.backendReady && !controller.isGenerating
                       && message.role == .assistant && controller.canRegenerateLastTurn,
                   showContinue: isLast && message.role == .assistant && message.status == .failed,
                   canContinue: isLast && message.role == .assistant && message.status == .failed
                       && controller.canContinueResponse(message.id),
                   canEdit: message.role == .user && controller.messageActionsAvailable,
                   canReexecute: message.role == .user && controller.messageActionsAvailable
                       && (message.content.unicodeScalars.contains(where: { !CharacterSet.whitespacesAndNewlines.contains($0) })
                           || !message.attachments.isEmpty), transcriptWidth: transcriptWidth,
                   themeVersion: ThemeManager.shared.configVersion,
                   operit: ThemeManager.shared.config.operit,
                   onOpenMiniApp: onOpenMiniApp,
                   onVoiceTranscript: { controller.setVoiceTranscript(messageID: message.id, transcript: $0) },
                   onRetryVoice: { onRetryVoice(message.id, message.content) })
            .equatable()
    }
}

private struct MessageRow: View, Equatable {
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.message.id == rhs.message.id
            && lhs.message == rhs.message && lhs.canRegenerate == rhs.canRegenerate
            && lhs.showContinue == rhs.showContinue && lhs.canContinue == rhs.canContinue
            && lhs.canReexecute == rhs.canReexecute && lhs.canEdit == rhs.canEdit
            && lhs.transcriptWidth == rhs.transcriptWidth && lhs.operit == rhs.operit
            && lhs.themeVersion == rhs.themeVersion
    }
    let message: ChatMessage
    let onReadAloud: (String) -> Void
    let onDeleteFrom: () -> Void
    let onRegenerate: () -> Void
    let onContinue: () -> Void
    let onReexecute: () -> Void
    let onEdit: (String) -> Void
    let onEditAndRegenerate: (String) -> Void
    let onSelectVersion: (Int) -> Void
    let canRegenerate: Bool
    let showContinue: Bool
    let canContinue: Bool
    let canEdit: Bool
    let canReexecute: Bool
    let transcriptWidth: CGFloat
    /// 切主题必须刷新气泡色/形状/挂件：旧 equatable 不含主题，旧气泡会串到新主题。
    var themeVersion: Int = 0
    var operit: OperitThemeValues? = nil
    let onOpenMiniApp: (MiniAppLaunch) -> Void
    var onVoiceTranscript: (String) -> Void = { _ in }
    var onRetryVoice: () -> Void = {}
    @State private var showDeleteConfirm = false
    @State private var showEdit = false
    @State private var editDraft = ""
    @State private var selection: TextSelectionRequest?

    private struct TextSelectionRequest: Identifiable {
        let id = UUID()
        let text: String
        let title: String
    }
    @Environment(MessageFeedbackStore.self) private var feedback
    private var isUser: Bool { message.role == .user }
    private var userBubble: ThemeConfig.Bubble? { ThemeManager.shared.config.userBubble }
    private var assistantBubble: ThemeConfig.Bubble? { ThemeManager.shared.config.assistantBubble }
    private var avatarLayout: MessageAvatarLayout {
        MessageAvatarLayout(user: isUser, showAvatar: operit?.messageShowsAvatar(user: isUser) == true,
                            wide: operit?.bool("bubble_wide_layout_enabled") == true)
    }
    private var bodyColumnWidth: CGFloat { avatarLayout.bodyMaximumWidth(in: transcriptWidth) }
    private var vote: Int { feedback.value(for: message.id) }

    /// The assistant delivered an HTML document (+ JSON manifest) via the 小手机 protocol.
    private var miniAppDraft: MiniAppDraft? {
        // 无围栏标记直接跳过：extract 会把全文按行切分扫描，每行 body 都付一遍。
        guard !isUser, message.status == .complete,
              message.content.contains("```") || message.content.contains("~~~") else { return nil }
        return MiniAppExtractor.extract(from: message.content)
    }


    var body: some View {
        // miniAppDraft 只算一次（此前 shownContent 与卡片各 extract 一遍全文）。
        let draft = miniAppDraft
        return Group {
        if message.role == .system {
            systemNotice
        } else {
        VStack(alignment: isUser ? .trailing : .leading, spacing: 4) {
            // 名称关掉时不进 VStack，否则零高子视图仍占 spacing 留空位。
            if let operit, operit.messageShowsName(user: isUser) {
                OperitMessageHeading(values: operit, user: isUser)
                    .padding(isUser ? .trailing : .leading, avatarLayout.avatarGutter)
            }
            MessageAvatarRow(layout: avatarLayout, columnWidth: transcriptWidth) {
            VStack(alignment: isUser ? .trailing : .leading, spacing: 12) {
                // 思考过程：自定义/显示选项可开关，默认关。
                if MessageThinkingPresentation(message: message, showProcess: operit?.bool("show_thinking_process") == true).visible {
                    MessageThinkingView(message: message, showProcess: true)
                }
                // 形态生成开始定死：语音形态等 TTS 生成好再一次性显示语音条，期间只显示输入中点点，
                // 文本形态只显示文本，不中途互转。旧存档 nil 按有无语音判断。
                let voiceForm = !isUser && draft == nil && message.status != .failed
                    && (message.voiceReplyPlanned == true
                        || (message.voiceReplyPlanned == nil && message.voice != nil))
                if let voice = message.voice {
                    VoiceBubbleView(messageID: message.id, clip: voice, isUser: isUser,
                                    fallbackText: message.content, operit: operit,
                                    onTranscript: onVoiceTranscript)
                }
                let shownContent = draft != nil
                    ? MiniAppExtractor.visibleChatText(message.content) : message.content
                // 可见正文为空（如小手机草稿剥离后无文本）时整块不进 VStack，不留空位。
                if message.voice == nil && !voiceForm && !shownContent.isEmpty {
                    Group {
                        if isUser {
                            UserMessageBubble(source: message.content,
                                maximumWidth: min(bodyColumnWidth, transcriptWidth * CGFloat(ThemeProtocol.clamped(userBubble?.maxWidthRatio, 0.35...1, fallback: 0.78))),
                                bubble: userBubble, operit: operit, themeVersion: themeVersion)
                                .equatable()
                        } else {
                            RichTextView(source: shownContent, isStreaming: message.status == .streaming,
                                         assistantBubble: assistantBubble, operit: operit, themeVersion: themeVersion)
                                .equatable()
                                .overlay(alignment: .topLeading) {
                                    // 主题气泡挂件：贴在左上角外侧，不挡文字和按钮。
                                    if AmoreThemed.isActive { AmoreThemeMotif(size: 16).offset(x: -10, y: -10) }
                                }
                        }
                    }
                } else if (message.status == .streaming || (voiceForm && message.voice == nil))
                    && message.voiceSynthesisFailed != true
                    && !MessageThinkingPresentation(message: message, showProcess: operit?.bool("show_thinking_process") == true).visible {
                    if operit?.bool("show_chat_floating_dots_animation") != false { ThinkingDots().frame(minHeight: 37, alignment: .leading) }
                    else { Text("正在生成…").font(.footnote).foregroundStyle(ChatTheme.muted).frame(minHeight: 37) }
                }
                if voiceForm && message.voice == nil && message.voiceSynthesisFailed == true {
                    Button(action: onRetryVoice) {
                        Label("语音没发出来，重新生成", systemImage: "arrow.clockwise")
                            .font(.system(size: 13))
                    }
                    .buttonStyle(.plain).foregroundStyle(ChatTheme.muted)
                    .accessibilityIdentifier("message.voice.retry")
                }
                // 统计类显示选项全关时不进 VStack，布局直接收缩不留空位。
                if let operit, OperitMessageStatistics(message: message, values: operit).isVisible {
                    OperitMessageStatistics(message: message, values: operit)
                }
                if let draft {
                    MiniAppCard(draft: draft) {
                        onOpenMiniApp(MiniAppLaunch(id: message.id.uuidString + "-" + draft.fingerprint,
                                                    draft: draft))
                    }
                }
                ForEach(message.attachments) { item in
                    ShareLink(item: item.localURL) { AttachmentCard(attachment: item) }
                        .buttonStyle(.plain)
                        .accessibilityLabel("分享附件：\(item.name)")
                        .accessibilityIdentifier("message.attachment")
                }
                if !isUser, operit?.bool("show_web_sources") != false, let sources = message.sources, !sources.isEmpty {
                    WebSourcesChip(sources: sources)
                }
                if !isUser, message.versionCount > 1, message.status != .streaming {
                    versionPager
                }
                if !isUser, message.status == .failed {
                    recoveryActions
                }
                // Empty failed replies already have their real error/recovery row.
                // Do not reserve a second 44-point toolbar containing only a Spacer.
                if !isUser && ((!message.content.isEmpty && message.voiceReplyPlanned != true) ||
                    (canRegenerate && message.status == .complete)) {
                    HStack(spacing: 19) {
                        if !message.content.isEmpty && message.voiceReplyPlanned != true {
                            Menu {
                                Button("复制全文", systemImage: "doc.on.doc") { UIPasteboard.general.string = message.content }
                                Button("选择文本", systemImage: "selection.pin.in.out") {
                                    selection = TextSelectionRequest(text: message.content, title: "选择回复文本")
                                }
                            } label: { Image(systemName: "doc.on.doc") }
                            .accessibilityLabel("复制或选择消息文本")
                            .accessibilityIdentifier("message.copyMenu")
                        }
                        if message.status == .complete && !message.content.isEmpty && message.voiceReplyPlanned != true {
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
            .frame(maxWidth: min(bodyColumnWidth, isUser ? 590 : bodyColumnWidth), alignment: isUser ? .trailing : .leading)
            .contextMenu { messageActions }
            } avatar: {
                if let operit { OperitAvatar(values: operit, user: isUser) }
            }
        }
        .frame(maxWidth: .infinity)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .contain)
        .sheet(item: $selection) { request in
            MessageTextSelectionView(text: request.text, title: request.title)
        }
        .sheet(isPresented: $showEdit) {
            NavigationStack {
                VStack(spacing: 0) {
                    TextEditor(text: $editDraft)
                        .font(.body)
                        .padding(12)
                    Button {
                        let value = editDraft
                        showEdit = false
                        onEditAndRegenerate(value)
                    } label: {
                        Label("保存并重新生成", systemImage: "arrow.clockwise")
                            .frame(maxWidth: .infinity, minHeight: 46)
                    }
                    .buttonStyle(.borderedProminent)
                    .padding(12)
                    .disabled(editDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityIdentifier("message.editRegenerate")
                }
                    .navigationTitle("编辑消息")
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) { Button("取消") { showEdit = false } }
                        ToolbarItem(placement: .confirmationAction) {
                            Button("保存") {
                                let value = editDraft
                                showEdit = false
                                onEdit(value)
                            }.disabled(editDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                    }
            }
        }
        .confirmationDialog("删除这条及之后的消息？", isPresented: $showDeleteConfirm,
                            titleVisibility: .visible) {
            Button("删除后续消息", role: .destructive, action: onDeleteFrom)
            Button("取消", role: .cancel) {}
        } message: { Text("为了保持上下文一致，将从此处截断本机历史，无法撤销。") }
        }
        }
    }

    /// 本地系统小条（如像素小人互动）：居中胶囊，只展示不进模型历史。
    private var systemNotice: some View {
        HStack(spacing: 6) {
            Image(systemName: "hand.tap.fill")
                .font(.system(size: 11, weight: .semibold))
                .accessibilityHidden(true)
            Text(message.content)
                .font(.system(size: 12, weight: .medium))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(AmoreThemed.isActive ? AmoreThemed.muted : ChatTheme.muted)
        .padding(.horizontal, 14).padding(.vertical, 7)
        .background(
            (AmoreThemed.isActive ? AmoreThemed.card : ChatTheme.surface).opacity(0.92),
            in: Capsule(style: .continuous))
        .overlay {
            Capsule(style: .continuous)
                .strokeBorder((AmoreThemed.isActive ? AmoreThemed.dash : ChatTheme.line).opacity(0.7),
                              lineWidth: 0.8)
                .allowsHitTesting(false)
        }
        .frame(maxWidth: .infinity)
        .accessibilityIdentifier("message.systemNotice")
    }

    private var versionPager: some View {
        HStack(spacing: 10) {
            Button { onSelectVersion(message.currentVersionIndex - 1) } label: {
                Image(systemName: "chevron.left")
            }
            .disabled(message.currentVersionIndex <= 0)
            .accessibilityLabel("上一个版本")
            Text("版本 \(message.currentVersionIndex + 1)/\(message.versionCount)")
                .font(.caption).monospacedDigit()
            Button { onSelectVersion(message.currentVersionIndex + 1) } label: {
                Image(systemName: "chevron.right")
            }
            .disabled(message.currentVersionIndex >= message.versionCount - 1)
            .accessibilityLabel("下一个版本")
        }
        .foregroundStyle(ChatTheme.muted)
        .buttonStyle(.plain)
        .accessibilityIdentifier("message.versionPager")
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
            if canEdit {
                Button("编辑内容", systemImage: "pencil") {
                    editDraft = message.content
                    showEdit = true
                }
                .accessibilityIdentifier("message.edit")
            }
            Button("重新执行", systemImage: "arrow.clockwise", action: onReexecute)
                .disabled(!canReexecute)
                .accessibilityIdentifier("message.reexecute")
                .accessibilityHint("从这条消息创建新对话分支，原会话保留")
        } else {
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
    private func setFeedback(_ value: Int) {
        feedback.toggle(value, for: message.id)
    }
}


@MainActor @Observable
private final class TranscriptScrollState {
    var nearBottom = true
    var followsLatest = true
    var userInteracting = false
}

private struct LatestJumpButton: View {
    let scrollState: TranscriptScrollState
    let hasLater: Bool
    let isEmpty: Bool
    let action: () -> Void
    var body: some View {
        if (!scrollState.nearBottom || hasLater) && !isEmpty {
            Button(action: action) {
                Image(systemName: "arrow.down").font(.headline).padding(12)
                    .background(ChatTheme.surface, in: Circle())
                    .shadow(color: .black.opacity(0.10), radius: 5, y: 2)
            }
            .accessibilityLabel("跳转到最新消息")
            .accessibilityIdentifier("transcript.latest")
            .padding(18)
        }
    }
}

/// 空状态主图容器按可用宽度等比缩放（窄屏不切边）；布局高度同步缩放，
/// 避免 scaleEffect 只缩视觉、布局仍占原高造成空白或与问候重叠。
private struct EmptyHeroScale: ViewModifier {
    let height: CGFloat
    func body(content: Content) -> some View {
        Color.clear
            .aspectRatio(320 / height, contentMode: .fit)
            .frame(maxWidth: 320)
            .overlay {
                GeometryReader { proxy in
                    let scale = min(1, max(0.6, proxy.size.width / 320))
                    content
                        .scaleEffect(scale)
                        .frame(width: proxy.size.width, height: proxy.size.height)
                }
            }
    }
}

/// 语音条气泡（微信式）：喇叭波形 + 秒数，点播放/暂停，波形随进度点亮；
/// 下方「转文字」按钮/长按转文字，转好常驻显示在气泡下方，失败中文提示。
@MainActor
private struct VoiceBubbleView: View {
    let messageID: UUID
    let clip: VoiceClip
    let isUser: Bool
    let fallbackText: String
    var operit: OperitThemeValues? = nil
    var onTranscript: (String) -> Void = { _ in }
    @State private var player = VoiceClipPlayer.shared
    @State private var transcript: String?
    @State private var showTranscript = false
    @State private var transcribing = false
    @State private var errorText: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isThis: Bool { player.playingID == messageID }
    private var shownTranscript: String? {
        guard showTranscript else { return nil }
        if let transcript, !transcript.isEmpty { return transcript }
        if let done = clip.transcript, !done.isEmpty { return done }
        if !fallbackText.isEmpty { return fallbackText }
        return nil
    }
    private var side: String { isUser ? "user" : "ai" }
    private var bubbleColor: Color {
        ThemeColor.parse(operit?.hex("voice_\(side)_bubble_color"),
                         fallback: isUser ? ChatTheme.accent : ChatTheme.surface)
    }
    private var bubbleTextColor: Color {
        ThemeColor.parse(operit?.hex("voice_\(side)_text_color"),
                         fallback: isUser ? Color.white : ChatTheme.text)
    }
    private var cornerRadius: CGFloat { CGFloat(operit?.bounded("voice_bubble_corner_radius", 0...24) ?? 12) }
    private var bubbleWidth: CGFloat {
        min(260, max(110, 90 + CGFloat(clip.duration) * 6 + CGFloat((clip.transcript ?? fallbackText).count) * 1.2))
    }

    var body: some View {
        VStack(alignment: isUser ? .trailing : .leading, spacing: 6) {
            Button { togglePlay() } label: {
                HStack(spacing: 10) {
                    if isUser { Spacer(minLength: 0) }
                    waveform
                    Text(clip.secondsLabel)
                        .font(.system(size: 16, weight: .medium))
                        .monospacedDigit()
                    if !isUser { Spacer(minLength: 0) }
                }
                .foregroundStyle(bubbleTextColor)
                .padding(.horizontal, 14)
                .frame(width: bubbleWidth, height: 44)
                .background(bubbleColor,
                            in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                .contentShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("语音消息 \(clip.secondsLabel)，\(isThis && player.isPlaying ? "暂停" : "播放")")
            .accessibilityIdentifier("message.voice")
            .contextMenu {
                Button("转文字", systemImage: "text.bubble") { transcribe() }
            }

            if let shownTranscript {
                Text(shownTranscript)
                    .font(.system(size: 15))
                    .foregroundStyle(ChatTheme.text)
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .background(bubbleColor.opacity(0.85),
                                in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                    .frame(maxWidth: 300, alignment: isUser ? .trailing : .leading)
                    .textSelection(.enabled)
            } else if transcribing {
                HStack(spacing: 5) { ProgressView().controlSize(.small); Text("转文字中…").font(.system(size: 13)) }
                    .foregroundStyle(ChatTheme.muted)
            }
            if let errorText {
                Text(errorText)
                    .font(.system(size: 12))
                    .foregroundStyle(ChatTheme.danger)
                    .frame(maxWidth: 300, alignment: isUser ? .trailing : .leading)
            }
        }
    }

    private var barCount: Int { max(5, min(28, Int(bubbleWidth / 9))) }
    private var waveform: some View {
        HStack(spacing: 3) {
            Image(systemName: isThis && player.isPlaying ? "pause.fill" : "speaker.wave.2.fill")
                .font(.system(size: 15, weight: .semibold))
            ForEach(0..<barCount, id: \.self) { i in
                let lit = isThis && player.isPlaying && player.progress * Double(barCount) > Double(i)
                Capsule()
                    .frame(width: 3, height: [8,14,20,14,8,12,18,10][i % 8])
                    .opacity(lit || (isThis && player.isPlaying) ? 1 : 0.45)
                    .scaleEffect(y: lit && !reduceMotion ? 1.15 : 1)
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.18),
                               value: lit)
            }
        }
    }

    private func togglePlay() {
        errorText = nil
        do { try player.toggle(messageID: messageID, clip: clip) }
        catch { errorText = error.localizedDescription }
    }

    private func transcribe() {
        showTranscript = true
        guard !transcribing else { return }
        transcribing = true
        errorText = nil
        Task { @MainActor in
            defer { transcribing = false }
            do {
                let text = try await VoiceTranscriber.transcribe(clip: clip)
                transcript = text
                onTranscript(text)
            } catch {
                errorText = error.localizedDescription
            }
        }
    }
}
