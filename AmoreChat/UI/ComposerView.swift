import SwiftUI
import PhotosUI
import UIKit

/// Rounded floating composer. Its card ends above the home-indicator region,
/// while the parent chat canvas remains full height and keyboard-aware.
@MainActor
struct ComposerView: View {
    @Bindable var controller: ChatController
    let onVoiceModeEntered: () -> Void
    var onInputFocus: () -> Void = {}
    let onSpeechStart: () -> Void
    let onSpeechStop: () -> Void
    var speechInputActive = false
    var speechPartial = ""
    var speechFinishing = false
    var speechPermissionPending = false
    var dismissKeyboardSignal: Int = 0
    var bottomSafeAreaInset: CGFloat = 0
    /// Presentation injection for isolated native-layout tests and previews.
    var themeConfig: ThemeConfig? = nil
    /// Reports actual rendered bounds; no layout formula is duplicated by tests.
    var onLayoutChange: ((String, CGRect) -> Void)? = nil
    private var config: ThemeConfig { themeConfig ?? ThemeManager.shared.config }
    private var presentation: ThemeComposerPresentation { ThemeComposerPresentation(values: config.operit) }

    @FocusState private var messageFocused: Bool
    @State private var attachmentsOpen = false
    @State private var keyboardVisible = false
    @State private var voiceMode = false
    @GestureState private var voiceTouchDown = false
    @State private var holdingToSpeak = false
    @State private var pickedPhoto: PhotosPickerItem?
    @State private var showingCamera = false
    @State private var showingFileImporter = false
    @State private var showingImportFolder = false
    @State private var showingModelSettings = false
    @State private var confirmPaidSearch = false
    @State private var acceptedSearchContext: SearchConsentContext?
    @State private var pendingSearchContext: SearchConsentContext?
    @State private var inputError: String?
    @State private var modeNotice: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(BackendAuthStore.self) private var account

    private struct SearchConsentContext: Equatable {
        let accountID: Int64?
        let configurationID: UUID
    }
    private var searchContext: SearchConsentContext {
        SearchConsentContext(accountID: account.user?.id, configurationID: controller.modeConfigurationID)
    }
    @ScaledMetric(relativeTo: .body) private var inputSize: CGFloat = 16.5
    @ScaledMetric(relativeTo: .subheadline) private var chipSize: CGFloat = 13.5

    private var hasText: Bool { !controller.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private var hasContent: Bool { hasText || !controller.attachments.isEmpty }
    private var appearance: ThemeComposerAppearance {
        var active: [String] = []
        if holdingToSpeak || speechInputActive || speechFinishing || speechPermissionPending { active.append("recording") }
        if controller.isGenerating { active.append("sending") }
        if attachmentsOpen || !controller.attachments.isEmpty || controller.draft.contains("\n") || controller.draft.count > 52 { active.append("expanded") }
        if hasText { active.append("typing") }
        if messageFocused { active.append("focus") }
        if keyboardVisible { active.append("keyboard") }
        return ThemeComposerAppearance(original: config.inputBar, navigation: config.navigation?.bottom, active: active)
    }
    private func control(_ kind: String) -> ThemeConfig.InputBar.Control? { appearance.original?.buttons?[kind] }
    private var inputText: Color { ThemeComposerAppearance.color(appearance.original?.fg, Color(uiColor: .label)) }
    private var inputFont: Font {
        if config.operit?.booleans["use_custom_font"] == true {
            return OperitRuntime.font(inputSize, values: config.operit)
        }
        return .system(size: CGFloat(ThemeProtocol.clamped(appearance.original?.fontSize, 10...36, fallback: Double(inputSize))),
                       weight: ThemeComposerAppearance.weight(appearance.original?.fontWeight))
    }
    private var modesLocked: Bool { controller.isLoading || controller.isImporting }
    private var showSend: Bool { hasContent && !voiceMode && !speechInputActive && !controller.isGenerating }
    private var showVoice: Bool { !controller.isGenerating && (!showSend || !controller.attachments.isEmpty) }

    private var canSend: Bool {
        controller.backendReady && !controller.isLoading && !controller.isImporting && !controller.isAttachingFile
            && !voiceMode && !speechInputActive && !controller.isGenerating && hasContent
    }

    private var visibleControllerError: String? {
        guard let error = controller.errorText, !error.isEmpty else { return nil }
        if error.hasPrefix("请求失败：上下文自动压缩失败：") {
            return String(error.dropFirst("请求失败：".count))
        }
        return error.hasPrefix("请求失败：") ? nil : error
    }

    private var messageEntry: some View {
            ZStack(alignment: .topTrailing) {
            TextField("发消息或按住说话", text: $controller.draft,
                      prompt: Text("发消息或按住说话").foregroundColor(
                        ThemeComposerAppearance.color(appearance.original?.placeholder, Color(uiColor: .placeholderText))),
                      axis: .vertical)
                .lineLimit(1...5)
                .textInputAutocapitalization(.sentences)
                .submitLabel(.send)
                .focused($messageFocused)
                .onChange(of: messageFocused) { _, focused in
                    if focused { onInputFocus() }
                }
                .onSubmit { sendMessage() }
                .font(inputFont)
                .lineSpacing(CGFloat(ThemeProtocol.clamped(appearance.original?.lineSpacing, 0...64, fallback: 0)))
                .multilineTextAlignment(appearance.alignment)
                .tint(ThemeComposerAppearance.color(appearance.original?.caret, ComposerColors.blue))
                .foregroundStyle(inputText)
                .padding(.leading, AmorePink.isActive ? 26 : 0)
                .padding(.top, AmorePink.isActive ? 8 : 0)
                .frame(minHeight: appearance.textHeight, alignment: .topLeading)
                // Text entry stays transparent unless the user explicitly chooses
                // a separate inner surface in the local theme editor.
                .background {
                    if let inner = appearance.original?.innerBg,
                       ThemeProtocol.clamped(appearance.original?.innerAlpha, 0...1, fallback: 0) > 0 {
                        ThemeComposerAppearance.color(inner, .clear)
                            .opacity(ThemeProtocol.clamped(appearance.original?.innerAlpha, 0...1, fallback: 0))
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                    }
                }
                .accessibilityLabel("消息")
                .accessibilityIdentifier(elementID("message"))
                .modifier(ComposerLayoutProbe(id: "message", onChange: onLayoutChange))
                .accessibilityHint(controller.backendReady
                    ? "输入消息，或添加附件后发送"
                    : "草稿会保存；接入后端前无法发送")
            HStack {
                appearance.widget(side: "leading")
                Spacer(minLength: 0)
                appearance.widget(side: "trailing")
            }
            .padding(.leading, appearance.widgetInset(for: "leading"))
            .padding(.trailing, appearance.widgetInset(for: "trailing"))
            .frame(minHeight: appearance.textHeight, alignment: .top)
            .allowsHitTesting(false).accessibilityHidden(true)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if controller.isCompactingContext && config.operit?.bool("show_input_processing_status") != false {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("正在压缩上下文…")
                        .font(.footnote).foregroundStyle(ChatTheme.muted)
                }
                .padding(.horizontal, 16).padding(.vertical, 8)
                .accessibilityIdentifier("composer.context.compacting")
            }
            if let error = visibleControllerError {
                errorRow(error)
            }
            if let inputError {
                errorRow(inputError)
            }
            if let modeNotice {
                Label(modeNotice, systemImage: "info.circle")
                    .font(.footnote).foregroundStyle(ChatTheme.muted)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 9).padding(.bottom, 8)
                    .accessibilityIdentifier("composer.mode.notice")
            }

            Group {
                switch presentation.layout {
                case .original:
                    originalLayout
                case .classic:
                    classicLayout
                case .agent:
                    agentLayout
                }
            }
            .padding(.horizontal, min(32, appearance.horizontal))
            .padding(.top, min(24, CGFloat(appearance.paddingY ?? 13)))
            .padding(.bottom, min(24, CGFloat(appearance.paddingY ?? 8)))

            if attachmentsOpen {
                VStack(alignment: .trailing, spacing: 4) {
                    attachmentTiles
                    Button {
                        showingImportFolder = true
                    } label: {
                        Label("本机导入文件夹", systemImage: "folder")
                            .font(.footnote).foregroundStyle(ChatTheme.muted)
                            .padding(.horizontal, 6).frame(minHeight: 38)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("composer.attach.folder")
                }
                .padding(.horizontal, 4)
                .padding(.top, 15)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .background {
            if presentation.waterGlass || presentation.liquidGlass {
                OperitGlass(water: presentation.waterGlass, radius: appearance.radius)
            } else { appearance.layer(defaultBackground: ComposerColors.baseCard, defaultBorder: ComposerColors.baseBorder) }
        }
        .overlay {
            if AmorePink.isActive {
                RoundedRectangle(cornerRadius: 28, style: .continuous)
                    .strokeBorder(AmorePink.dash,
                                  style: StrokeStyle(lineWidth: 1.5, dash: [7, 5]))
                    .allowsHitTesting(false)
            }
        }
        .overlay(alignment: .topLeading) {
            if AmorePink.isActive {
                AmoreSticker(name: "amore_bow_input", width: 52).offset(x: -4, y: -34)
            }
        }
        .overlay(alignment: .topTrailing) {
            if AmorePink.isActive {
                AmoreSticker(name: "amore_strawberry_input", width: 32).offset(x: 4, y: -30)
            }
        }
        .overlay(alignment: .bottomLeading) {
            if AmorePink.isActive {
                AmoreSticker(name: "amore_cat_input", width: 32).offset(x: -8, y: 14)
            }
        }
        .padding(.horizontal, presentation.horizontalInset)
        .padding(.bottom, presentation.bottomInset(appearance: appearance, safeArea: bottomSafeAreaInset))
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in keyboardVisible = true }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in keyboardVisible = false }
        .alert("联网搜索可能产生额外费用", isPresented: $confirmPaidSearch) {
            Button("开启联网搜索") {
                guard pendingSearchContext == searchContext, controller.setWebSearch(true) else { return }
                acceptedSearchContext = searchContext
                pendingSearchContext = nil
                modeNotice = nil
            }
            Button("取消", role: .cancel) { pendingSearchContext = nil }
        } message: {
            Text("会把网页搜索选项和聊天请求发送到当前配置的模型接口。搜索可能额外计费，后续发送也会使用，直到关闭或更改模型。兼容接口是否实际支持搜索，以服务商为准。")
        }
        .onChange(of: searchContext) { _, _ in
            acceptedSearchContext = nil
            pendingSearchContext = nil
            confirmPaidSearch = false
            modeNotice = nil
        }
        .onChange(of: controller.selectedModelName) { _, _ in modeNotice = nil }
        .onChange(of: controller.backendReady) { _, _ in modeNotice = nil }
        .onChange(of: speechInputActive) { old, active in
            if old && !active && hasContent { voiceMode = false }
        }
        .onChange(of: controller.currentID) { _, _ in
            holdingToSpeak = false
            voiceMode = false
        }
        .onChange(of: dismissKeyboardSignal) { _, _ in
            messageFocused = false
        }
        .onChange(of: messageFocused) { _, focused in
            if focused && attachmentsOpen {
                withAnimation(.easeInOut(duration: 0.22)) { attachmentsOpen = false }
            }
        }
        .fullScreenCover(isPresented: $showingCamera) {
            CameraPicker { data in
                showingCamera = false
                if let data {
                    inputError = nil
                    Task { await controller.attachImage(data) }
                }
            }
            .ignoresSafeArea()
        }
        .onChange(of: pickedPhoto) { _, item in
            guard let item else { return }
            Task { @MainActor in
                defer { pickedPhoto = nil }
                do {
                    guard let data = try await item.loadTransferable(type: Data.self) else {
                        inputError = "无法读取所选照片。"
                        return
                    }
                    inputError = nil
                    await controller.attachImage(data)
                } catch {
                    inputError = "无法读取照片：\(error.localizedDescription)"
                }
            }
        }
        .background {
            NativeDocumentPicker(isPresented: $showingFileImporter) { document in
                if let document { importDocument(document) }
            }
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
        }
        .sheet(isPresented: $showingImportFolder) {
            ImportFolderView(zipOnly: false) { url in importDocument(PickedDocument(url)) }
        }
        .sheet(isPresented: $showingModelSettings) {
            NavigationStack { ModelSettingsView(controller: controller) }.amorePinkSheet()
        }
        .modifier(ComposerLayoutProbe(id: "composer", onChange: onLayoutChange))
    }

    @ViewBuilder private var pendingAttachments: some View {
        if !controller.attachments.isEmpty {
            attachmentPreviews
            if !voiceMode && !speechInputActive && !hasText && !controller.isGenerating {
                attachmentPrompts
            }
        }
    }

    @ViewBuilder private var entry: some View {
        if voiceMode || speechInputActive {
            voicePad
        } else {
            messageEntry
                .padding(.horizontal, appearance.original?.decoration == nil ? 0 : 10)
        }
    }

    // Keep the native/default positions byte-for-byte equivalent in structure.
    private var originalLayout: some View {
        VStack(alignment: .leading, spacing: 4) {
            pendingAttachments
            HStack(alignment: .top, spacing: 4) { entry }
            HStack(spacing: 0) {
                modeButtons
                attachmentAction
                trailingActions
            }.frame(minHeight: 44)
        }
    }

    private var classicLayout: some View {
        VStack(alignment: .leading, spacing: 4) {
            pendingAttachments
            HStack(alignment: .center, spacing: 4) {
                entry.frame(maxWidth: .infinity)
                attachmentAction
                trailingActions
            }
            expandedModeButtons
        }
        .accessibilityIdentifier("composer.classic.layout")
    }

    // Upstream AgentChatInputSection: attachments, full-width editor, then a
    // model/settings + attachment + send toolbar. iOS exposes its two existing
    // mode actions on a separate full-width row so neither can collapse to zero.
    private var agentLayout: some View {
        ComposerAgentLayout {
            ViewThatFits(in: .vertical) {
                agentDraft
                ScrollView(.vertical) { agentDraft }
                    .scrollIndicators(.hidden)
                    .frame(minHeight: 44)
            }
            .modifier(ComposerLayoutProbe(id: "editor", onChange: onLayoutChange))
            expandedModeButtons
            HStack(spacing: 0) {
                modelSettingsAction
                Spacer(minLength: 0)
                attachmentAction
                trailingActions
            }
            .frame(minHeight: 44)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("composer.agent.toolbar")
            .modifier(ComposerLayoutProbe(id: "toolbar", onChange: onLayoutChange))
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("composer.agent.layout")
    }

    private var agentDraft: some View {
        VStack(alignment: .leading, spacing: 4) {
            pendingAttachments
            entry.frame(maxWidth: .infinity, alignment: .leading)
        }
        .modifier(ComposerLayoutProbe(id: "draft", onChange: onLayoutChange))
    }

    @ViewBuilder private var trailingActions: some View {
        if showVoice { voiceAction }
        if controller.isGenerating { stopAction }
        else if showSend { sendAction }
    }

    private var modelSettingsAction: some View {
        Button {
            messageFocused = false
            attachmentsOpen = false
            showingModelSettings = true
        } label: {
            HStack(spacing: 4) {
                Text(controller.selectedModelName ?? "选择模型")
                    .font(.subheadline).lineLimit(1).truncationMode(.tail)
                Image(systemName: "chevron.down").font(.caption)
            }
            .foregroundStyle(inputText)
            .padding(.horizontal, 8)
            .frame(minWidth: 72, maxWidth: 220, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(controller.isGenerating || controller.isLoading || controller.isImporting)
        .accessibilityLabel("模型设置：\(controller.selectedModelName ?? "尚未选择模型")")
        .accessibilityIdentifier("composer.agent.model")
        .modifier(ComposerLayoutProbe(id: "model", onChange: onLayoutChange))
    }

    private var expandedModeButtons: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 7) { modeChips }.fixedSize(horizontal: true, vertical: false)
            VStack(alignment: .leading, spacing: 0) { modeChips }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(elementID("modes"))
        .modifier(ComposerLayoutProbe(id: "modes", onChange: onLayoutChange))
    }

    private func elementID(_ name: String) -> String {
        presentation.layout == .agent ? "composer.agent.\(name)" : "composer.\(name)"
    }

    private var modeButtons: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 7) { modeChips }
        }
        .scrollIndicators(.hidden)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityIdentifier("composer.modes")
        .modifier(ComposerLayoutProbe(id: "modes", onChange: onLayoutChange))
    }

    @ViewBuilder private var modeChips: some View {
                            modeChip("深度思考", id: "thinking", symbol: "atom", isOn: controller.thinkingEnabled,
                                     supported: controller.supportsThinking) {
                                modeNotice = nil
                                if !controller.setThinking(!controller.thinkingEnabled) {
                                    modeNotice = controller.backendReady
                                        ? "当前模型没有可用的思考协议，请在模型设置中检查。"
                                        : "请先在设置中添加可用的 AI 模型。"
                                }
                            }
                            modeChip("智能搜索", id: "search", symbol: "globe", isOn: controller.webSearchEnabled,
                                     supported: controller.supportsWebSearch) {
                                modeNotice = nil
                                if controller.webSearchEnabled { controller.setWebSearch(false) }
                                else if !controller.backendReady {
                                    modeNotice = "请先在设置中添加可用的 AI 模型。"
                                } else if controller.supportsWebSearch {
                                    if acceptedSearchContext == searchContext {
                                        controller.setWebSearch(true)
                                    } else {
                                        pendingSearchContext = searchContext
                                        confirmPaidSearch = true
                                    }
                                } else {
                                    modeNotice = "此模型不支持网页搜索。请选择 OpenRouter 或已声明网页搜索协议的兼容接口。"
                                }
                            }
    }
    private var attachmentAction: some View {

                    Button {
                        messageFocused = false
                        withAnimation(.easeInOut(duration: 0.22)) {
                            attachmentsOpen.toggle()
                        }
                    } label: {
                        Image(systemName: ThemeComposerButtonStyle.symbol(control("attach")?.glyph,
                                                                          fallback: attachmentsOpen ? "xmark.circle" : "plus.circle"))
                    }
                    .buttonStyle(ThemeComposerButtonStyle(token: control("attach"), baseTint: inputText, baseIconSize: 27))
                    .disabled(controller.isGenerating || controller.isImporting || speechInputActive || controller.isAttachingFile)
                    .accessibilityLabel(attachmentsOpen ? "收起附件选项" : "添加附件")
                    .accessibilityIdentifier(elementID("attach.toggle"))
                    .modifier(ComposerLayoutProbe(id: "attach.toggle", onChange: onLayoutChange))

    }

    private func importDocument(_ document: PickedDocument) {
        attachmentsOpen = false
        voiceMode = false
        inputError = nil
        Task {
            await controller.attach(document.url)
            withExtendedLifetime(document) {}
        }
    }

    private var voicePad: some View {
        Text(speechPermissionPending ? "正在等待系统授权…" : (speechFinishing ? "正在整理最终文字…" :
             (speechPartial.isEmpty ? (holdingToSpeak || speechInputActive ? "正在聆听…" : "按住说话") : speechPartial)))
            .font(.body.weight(.semibold))
            .foregroundStyle(speechInputActive ? ComposerColors.blue : ComposerColors.text)
            .lineLimit(1...5)
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).updating($voiceTouchDown) { _, down, _ in down = true })
            .onChange(of: voiceTouchDown) { _, down in
                if down {
                    guard !controller.isGenerating, !controller.isImporting,
                          !speechInputActive, !speechPermissionPending else { return }
                    holdingToSpeak = true
                    onSpeechStart()
                } else if holdingToSpeak {
                    holdingToSpeak = false
                    onSpeechStop()
                }
            }
            .accessibilityIdentifier(elementID("speech.hold"))
            .modifier(ComposerLayoutProbe(id: "speech.hold", onChange: onLayoutChange))
            .accessibilityHint("按住实时听写，松开后填入草稿")
            .accessibilityAction(named: Text(speechInputActive ? "结束听写" : "开始听写")) {
                if speechInputActive { onSpeechStop() }
                else if !controller.isGenerating && !controller.isImporting { onSpeechStart() }
            }
    }

    private var stopAction: some View {
        Button { controller.stop() } label: {
            Image(systemName: "stop.fill")
        }
        .buttonStyle(sendStyle(size: 14))
        .accessibilityLabel("停止生成")
        .accessibilityIdentifier(elementID("stop"))
        .modifier(ComposerLayoutProbe(id: "stop", onChange: onLayoutChange))
    }

    private func sendMessage() {
        guard canSend else { return }
        var transaction = Transaction()
        transaction.animation = nil
        transaction.disablesAnimations = true
        withTransaction(transaction) { controller.send() }
        // End editing after the synchronous user/assistant rows have been published.
        messageFocused = false
        attachmentsOpen = false
    }

    private var sendAction: some View {
        Button(action: sendMessage) {
            Image(systemName: ThemeComposerButtonStyle.symbol(control("send")?.glyph, fallback: "arrow.up"))
        }
        .buttonStyle(sendStyle(size: 17))
        .disabled(!canSend)
        .accessibilityLabel("发送消息")
        .accessibilityIdentifier(elementID("send"))
        .modifier(ComposerLayoutProbe(id: "send", onChange: onLayoutChange))
        .accessibilityHint(!controller.backendReady ? "尚未配置模型，暂不能发送" : "发送消息和附件")
    }

    private var voiceAction: some View {
        let showsKeyboard = voiceMode && !speechInputActive
        return Button {
            if speechInputActive { onSpeechStop(); return }
            voiceMode.toggle()
            attachmentsOpen = false
            messageFocused = !voiceMode
            if voiceMode { onVoiceModeEntered() }
        } label: {
            if let token = control("voice") {
                Image(systemName: ThemeComposerButtonStyle.symbol(token.glyph, fallback: showsKeyboard ? "keyboard" : "mic"))
            } else {
                ComposerGlyph(kind: showsKeyboard ? .keyboard : .voice,
                              color: speechInputActive ? ChatTheme.accent : inputText)
            }
        }
        .buttonStyle(ThemeComposerButtonStyle(token: control("voice"),
            baseTint: ThemeComposerAppearance.color(appearance.original?.voiceFg, speechInputActive ? ChatTheme.accent : inputText),
            baseBackground: ThemeComposerAppearance.color(appearance.original?.voiceBg, .clear), baseIconSize: 25))
        .disabled(speechFinishing || controller.isLoading || controller.isGenerating || controller.isImporting)
        .accessibilityLabel(speechFinishing ? "正在整理语音" : (speechInputActive ? "结束语音输入" : (showsKeyboard ? "切换键盘" : "语音输入")))
        .accessibilityIdentifier(elementID(showsKeyboard ? "keyboard" : "speech"))
        .modifier(ComposerLayoutProbe(id: showsKeyboard ? "keyboard" : "speech", onChange: onLayoutChange))
    }

    private func sendStyle(size: CGFloat) -> ThemeComposerButtonStyle {
        ThemeComposerButtonStyle(token: control("send"),
            baseTint: ThemeComposerAppearance.color(appearance.original?.sendFg, .white),
            baseBackground: ThemeComposerAppearance.color(appearance.original?.sendBg, ComposerColors.actionBlue),
            baseIconSize: size)
    }

    private var attachmentPreviews: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(controller.attachments) { attachment in
                    AttachmentCard(attachment: attachment, compact: true) {
                        controller.removeAttachment(attachment.id)
                    }
                    .disabled(controller.isGenerating)
                    .accessibilityIdentifier(elementID("attachment.card"))
                    .modifier(ComposerLayoutProbe(id: "attachment.card", onChange: onLayoutChange))
                }
            }
        }
        .scrollIndicators(.hidden)
        .accessibilityLabel("待发送附件")
    }

    private var attachmentPrompts: some View {
        let isImage = controller.attachments.first?.type.hasPrefix("image/") == true
        let prompts = isImage ? ["这是什么", "分析一下", "怎么办", "解释一下"]
                              : ["分析一下", "答案是什么", "总结", "解释一下"]
        return ScrollView(.horizontal) {
            HStack(spacing: 7) {
                ForEach(prompts, id: \.self) { prompt in
                    Button { if !hasText { controller.draft = prompt } } label: {
                        HStack(spacing: 6) {
                            Text(prompt)
                            Image(systemName: "arrow.right").accessibilityHidden(true)
                        }
                        .font(.system(size: chipSize, weight: .regular)).foregroundStyle(ComposerColors.text)
                        .padding(.horizontal, 11).padding(.vertical, 8)
                        .background(ComposerColors.card, in: RoundedRectangle(cornerRadius: 10))
                        .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(ChatTheme.line, lineWidth: 0.5).allowsHitTesting(false) }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("填入输入框，不会自动发送")
                    .accessibilityIdentifier("composer.attachment.prompt")
                }
            }
        }
        .scrollIndicators(.hidden)
        .padding(.vertical, 5)
    }

    private var attachmentTiles: some View {
        HStack(spacing: 8) {
            Button {
                if UIImagePickerController.isSourceTypeAvailable(.camera) {
                    showingCamera = true
                } else {
                    inputError = "当前设备没有可用相机。"
                }
            } label: {
                tileLabel("拍照", symbol: "camera", kind: "image")
            }
            .buttonStyle(ThemeComposerButtonStyle(token: control("image"), baseTint: inputText,
                                                  baseBackground: ComposerColors.tile, baseIconSize: 22, surfaceSized: true))
            .disabled(controller.isGenerating)
            .accessibilityLabel("拍照添加附件")
            .accessibilityIdentifier("composer.attach.camera")
            .frame(maxWidth: .infinity)
            .frame(height: 86)

            PhotosPicker(selection: $pickedPhoto, matching: .images) {
                tileLabel("相册", symbol: "photo", kind: "image")
            }
            .buttonStyle(ThemeComposerButtonStyle(token: control("image"), baseTint: inputText,
                                                  baseBackground: ComposerColors.tile, baseIconSize: 22, surfaceSized: true))
            .disabled(controller.isGenerating)
            .accessibilityLabel("从相册选取照片")
            .accessibilityIdentifier("composer.attach.photos")
            .frame(maxWidth: .infinity)
            .frame(height: 86)

            Button { showingFileImporter = true } label: {
                tileLabel("文件", symbol: "paperclip", kind: "file")
            }
            .buttonStyle(ThemeComposerButtonStyle(token: control("file"), baseTint: inputText,
                                                  baseBackground: ComposerColors.tile, baseIconSize: 22, surfaceSized: true))
            .disabled(controller.isGenerating)
            .accessibilityLabel("从文件选取附件")
            .accessibilityIdentifier("composer.attach.file")
            .frame(maxWidth: .infinity)
            .frame(height: 86)
        }
    }

    private func tileLabel(_ title: String, symbol: String, kind: String) -> some View {
        VStack(spacing: 7) {
            Image(systemName: ThemeComposerButtonStyle.symbol(control(kind)?.glyph, fallback: symbol))
            Text(title).font(.system(size: 16, weight: .medium))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
    }

    private func modeChip(_ title: String, id: String, symbol: String, isOn: Bool,
                          supported: Bool, action: @escaping () -> Void) -> some View {
        let label = appearance.original?.labels?[id]
        let token = control(id)
        let fg = ThemeComposerAppearance.color((isOn ? label?.onFg : label?.fg) ?? label?.fg, isOn ? ComposerColors.blue : inputText)
        let icon = ThemeComposerAppearance.color((isOn ? label?.onIcon : label?.icon) ?? token?.icon, fg)
        let bg = ThemeComposerAppearance.color((isOn ? label?.onBg : label?.bg) ?? token?.bg,
                                              isOn ? ComposerColors.selectedChip : .clear)
        let shape = RoundedRectangle(cornerRadius: CGFloat(ThemeProtocol.clamped(label?.radius ?? token?.radius, 0...64, fallback: 24)), style: .continuous)
        let buttonAlpha = ThemeProtocol.clamped(token?.alpha, 0...1, fallback: 1) * ThemeProtocol.clamped(label?.alpha, 0...1, fallback: 1)
        return Button(action: action) {
            HStack(spacing: CGFloat(ThemeProtocol.clamped(label?.gap, 0...64, fallback: 5))) {
                Image(systemName: ThemeComposerButtonStyle.symbol(token?.glyph, fallback: symbol))
                    .font(.system(size: CGFloat(ThemeProtocol.clamped(token?.iconSize ?? token?.size, 10...32, fallback: 16))))
                    .foregroundStyle(icon).accessibilityHidden(true)
                Text(title).font(.system(size: chipSize, weight: .regular)).foregroundStyle(fg).fixedSize()
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            .frame(minHeight: 32)
            .background(bg, in: shape)
            .overlay { shape.strokeBorder(ThemeComposerAppearance.color(label?.borderColor ?? token?.borderColor,
                isOn ? ComposerColors.chipBorder : ComposerColors.baseBorder),
                lineWidth: CGFloat(ThemeProtocol.clamped(token?.borderWidth, 0...8, fallback: 0.8))).allowsHitTesting(false) }
            .opacity(buttonAlpha)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.16), value: isOn)
            .frame(minHeight: max(44, CGFloat(ThemeProtocol.clamped(token?.minSize, 36...64, fallback: 44))))
            .contentShape(Rectangle())
        }
        .buttonStyle(ModePressStyle(pressedAlpha: ThemeProtocol.clamped(token?.pressed?.alpha ?? token?.pressedAlpha, 0...1, fallback: 0.70)))
        .opacity(supported ? 1 : ThemeProtocol.clamped(token?.disabled?.alpha, 0...1, fallback: 0.42))
        .disabled(modesLocked || !supported)
        .accessibilityLabel(title)
        .accessibilityIdentifier(elementID("mode.\(id)"))
        .modifier(ComposerLayoutProbe(id: "mode.\(id)", onChange: onLayoutChange))
        .accessibilityAddTraits(isOn ? [.isSelected] : [])
        .accessibilityValue(isOn ? "已开启" : "已关闭")
        .accessibilityHint(!supported ? "当前模型不支持此模式" :
            (controller.isGenerating ? "切换只应用于下一条消息" : "双击\(isOn ? "关闭" : "开启")\(title)"))
    }

    private func errorRow(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.circle")
                .accessibilityHidden(true)
            Text(message)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 2)
            Button("关闭") {
                if inputError == message { inputError = nil }
                else { controller.errorText = nil }
            }.fontWeight(.medium)
        }
        .font(.footnote)
        .foregroundStyle(ChatTheme.danger)
        .padding(.horizontal, 8)
        .padding(.bottom, 8)
    }
}

/// A zero-size observation layer, only installed by native layout tests.
private struct ComposerLayoutProbe: ViewModifier {
    let id: String
    let onChange: ((String, CGRect) -> Void)?
    @ViewBuilder func body(content: Content) -> some View {
        if let onChange {
            content.onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { onChange(id, $0) }
        } else { content }
    }
}

/// The action rows keep their intrinsic 44pt targets. Only the draft region
/// yields height to the keyboard; ViewThatFits scrolls its actual contents.
private struct ComposerAgentLayout: Layout {
    private let spacing: CGFloat = 8
    private func sizes(_ proposal: ProposedViewSize, _ subviews: Subviews) -> [CGSize] {
        let width = proposal.width ?? 320
        var result = subviews.map { $0.sizeThatFits(ProposedViewSize(width: width, height: nil)) }
        if let height = proposal.height, height.isFinite, result.count == 3 {
            result[0].height = min(result[0].height, max(44, height - result[1].height - result[2].height - spacing * 2))
        }
        return result
    }
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let items = sizes(proposal, subviews)
        return CGSize(width: proposal.width ?? items.map(\.width).max() ?? 0,
                      height: items.reduce(0) { $0 + $1.height } + spacing * CGFloat(max(0, items.count - 1)))
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let items = sizes(ProposedViewSize(width: bounds.width, height: bounds.height), subviews)
        var y = bounds.minY
        for (view, size) in zip(subviews, items) {
            view.place(at: CGPoint(x: bounds.minX, y: y), anchor: .topLeading,
                       proposal: ProposedViewSize(width: bounds.width, height: size.height))
            y += size.height + spacing
        }
    }
}

private struct ModePressStyle: ButtonStyle {
    var pressedAlpha: Double = 0.70
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.94 : 1)
            .opacity(configuration.isPressed ? pressedAlpha : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// Dynamic colors keep the dark reference while remaining readable in light mode.
@MainActor private enum ComposerColors {
    private static var manager: ThemeManager { ThemeManager.shared }

    static var actionBlue: Color { manager.inputCaretColor ?? Color(red: 0.23, green: 0.39, blue: 0.84) }
    static var text: Color { manager.inputColor(manager.input?.fg, fallback: Color(uiColor: .label)) }
    static var secondary = Color(uiColor: .secondaryLabel)
    static var baseCard: Color {
        Color(uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor(red: 0.155, green: 0.155, blue: 0.16, alpha: 1)
                : UIColor(red: 0.95, green: 0.95, blue: 0.96, alpha: 1)
        })
    }
    static var card: Color { manager.inputBackgroundColor?.opacity(manager.inputAlpha) ?? baseCard }
    static var baseBorder: Color {
        Color(uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor(white: 0.30, alpha: 1)
                : UIColor(white: 0.80, alpha: 1)
        })
    }
    static let tile = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(white: 0.20, alpha: 1)
            : UIColor(white: 0.92, alpha: 1)
    })
    static var blue: Color { ChatTheme.thinkingBlue }
    static let chip = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.16, green: 0.19, blue: 0.26, alpha: 1)
            : UIColor(red: 0.89, green: 0.93, blue: 1, alpha: 1)
    })
    static let selectedChip = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.19, green: 0.25, blue: 0.37, alpha: 1)
            : UIColor(red: 0.82, green: 0.89, blue: 1, alpha: 1)
    })
    static let chipBorder = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.20, green: 0.32, blue: 0.54, alpha: 1)
            : UIColor(red: 0.55, green: 0.67, blue: 0.93, alpha: 1)
    })
}
