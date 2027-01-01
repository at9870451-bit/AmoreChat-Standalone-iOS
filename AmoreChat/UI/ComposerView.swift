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
    private var presentation: ThemeComposerPresentation {
        guard themeConfig == nil else { return ThemeComposerPresentation(values: config.operit) }
        let version = ThemeManager.shared.configVersion
        if appearanceCache.presentationVersion == version, let cached = appearanceCache.presentation {
            return cached
        }
        let value = ThemeComposerPresentation(values: config.operit)
        appearanceCache.presentationVersion = version
        appearanceCache.presentation = value
        return value
    }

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
    @State private var inputError: String?
    @State private var voiceRecorder = VoiceRecorder.shared
    @State private var sendingVoice = false
    @ScaledMetric(relativeTo: .body) private var inputSize: CGFloat = 16.5
    @ScaledMetric(relativeTo: .subheadline) private var chipSize: CGFloat = 13.5

    /// 短路扫描：trimmingCharacters 会整串拷贝，长草稿每字都付一遍。
    private var hasText: Bool { controller.draft.contains { !$0.isWhitespace } }
    private var hasContent: Bool { hasText || !controller.attachments.isEmpty }
    /// appearance 在一次 body 里被读十余次：按 (主题版本, 状态位) 缓存，
    /// 每字输入只重算一次状态位，不再反复扫草稿/重建外观结构。
    /// themeConfig 注入（测试/预览）时绕过缓存，保证注入值即时生效。
    private final class AppearanceCache {
        var key = ""
        var value: ThemeComposerAppearance?
        var presentationVersion = -1
        var presentation: ThemeComposerPresentation?
    }
    @State private var appearanceCache = AppearanceCache()

    private var appearance: ThemeComposerAppearance {
        var active: [String] = []
        if holdingToSpeak || speechInputActive || speechFinishing || speechPermissionPending { active.append("recording") }
        if controller.isGenerating { active.append("sending") }
        // draft.count 是字素级 O(n)：先用 utf8 长度挡掉短草稿。
        let longDraft = controller.draft.utf8.count > 52 && controller.draft.count > 52
        if attachmentsOpen || !controller.attachments.isEmpty || controller.draft.contains("\n") || longDraft { active.append("expanded") }
        if hasText { active.append("typing") }
        if messageFocused { active.append("focus") }
        if keyboardVisible { active.append("keyboard") }
        guard themeConfig == nil else {
            return ThemeComposerAppearance(original: config.inputBar, navigation: config.navigation?.bottom, active: active)
        }
        let key = "\(ThemeManager.shared.configVersion)|\(active.joined(separator: ","))"
        if appearanceCache.key == key, let cached = appearanceCache.value { return cached }
        let value = ThemeComposerAppearance(original: config.inputBar, navigation: config.navigation?.bottom, active: active)
        appearanceCache.key = key
        appearanceCache.value = value
        return value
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
    private var showSend: Bool { hasContent && !voiceMode && !speechInputActive && !controller.isGenerating }
    /// 右侧单按钮：无内容显示麦克风，有字/附件变发送，生成中变停止。
    private var showVoice: Bool { !controller.isGenerating && !showSend }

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
                .frame(minHeight: appearance.textHeight, alignment: .leading)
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
            .frame(minHeight: appearance.textHeight, alignment: .center)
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
            // 单行胶囊：左 +、中间输入、右麦克风/发送；深度思考与智能搜索已内置默认开，
            // 不再有胶囊开关行。多行输入时输入框按 lineLimit 长高，默认单行高约 44pt
            // （行内命中区 40 + 上下各 2）。
            singleLineLayout
            .padding(.horizontal, 8)
            .padding(.top, 2)
            .padding(.bottom, 2)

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
                .padding(.horizontal, 12)
                .padding(.top, 10)
                .padding(.bottom, 8)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .background {
            if presentation.waterGlass || presentation.liquidGlass {
                OperitGlass(water: presentation.waterGlass, radius: 24)
            } else { appearance.layer(defaultBackground: ComposerColors.baseCard, defaultBorder: ComposerColors.baseBorder, expanded: attachmentsOpen) }
        }
        .overlay {
            // 玻璃高光描边：上亮下淡的白边，输入栏带毛玻璃反光感。
            (attachmentsOpen ? AnyShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
                             : AnyShape(Capsule(style: .continuous)))
                .stroke(
                    LinearGradient(colors: [.white.opacity(0.75), .white.opacity(0.18)],
                                   startPoint: .top, endPoint: .bottom),
                    lineWidth: 0.9)
                .allowsHitTesting(false)
            // 输入栏形状与主题解耦：任何主题都是完整胶囊，不斜切/切角溢出，
            // 图标与点击区始终在框内；主题特色只保留边框颜色/虚线/发光。
            if let visual = AmoreThemed.style, visual.borderWidth > 0 {
                (attachmentsOpen ? AnyShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
                                 : AnyShape(Capsule(style: .continuous)))
                    .stroke(AmoreThemed.dash,
                                  style: visual.strokeStyle(lineWidth: 1.5))
                    .shadow(color: visual.glow ? AmoreThemed.dash.opacity(0.5) : .clear,
                            radius: visual.glow ? 8 : 0)
                    .allowsHitTesting(false)
            }
        }
        .overlay(alignment: .topTrailing) {
            // 像素小人趴在输入栏上沿（偏右、避开发送键正上方），连点三下戳一戳。
            if !attachmentsOpen {
                PixelPokeCompanion(controller: controller)
                    .offset(x: -58, y: -26)
            }
        }
        .padding(.horizontal, presentation.horizontalInset)
        .padding(.bottom, presentation.bottomInset(appearance: appearance, safeArea: bottomSafeAreaInset))
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in keyboardVisible = true }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in keyboardVisible = false }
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

    /// 单行布局（所有主题统一）：附件在输入行上方预览，行内左 +、中输入、右麦克风/发送/停止。
    private var singleLineLayout: some View {
        VStack(alignment: .leading, spacing: 4) {
            pendingAttachments
            HStack(alignment: .bottom, spacing: 2) {
                attachmentAction
                entry.frame(maxWidth: .infinity)
                trailingActions
            }
            .frame(minHeight: 40)
        }
        .accessibilityIdentifier("composer.singleline.layout")
    }

    @ViewBuilder private var trailingActions: some View {
        if showVoice { voiceAction }
        if controller.isGenerating { stopAction }
        else if showSend { sendAction }
    }

    private func elementID(_ name: String) -> String { "composer.\(name)" }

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
                    .buttonStyle(ThemeComposerButtonStyle(token: control("attach"), baseTint: inputText, baseIconSize: 24))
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

    /// 按住说话发语音条（微信式）：按住录音，松手自动转文字并发送语音条，
    /// AI 按转文字内容回复；转文字失败仍发语音条，气泡下可重试转文字。
    private var voicePad: some View {
        Text(sendingVoice ? "正在转文字发送…"
             : (voiceRecorder.isRecording
                ? "松开发送 \(Int(voiceRecorder.elapsed.rounded()))\""
                : "按住说话"))
            .font(.body.weight(.semibold))
            .foregroundStyle(voiceRecorder.isRecording ? ComposerColors.blue : ComposerColors.text)
            .lineLimit(1)
            .frame(maxWidth: .infinity, minHeight: 40)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).updating($voiceTouchDown) { _, down, _ in down = true })
            .onChange(of: voiceTouchDown) { _, down in
                if down {
                    guard !controller.isGenerating, !controller.isImporting,
                          !sendingVoice, !voiceRecorder.isRecording else { return }
                    holdingToSpeak = true
                    Task { @MainActor in
                        do { try await voiceRecorder.start() }
                        catch { inputError = error.localizedDescription; holdingToSpeak = false }
                    }
                } else if holdingToSpeak {
                    holdingToSpeak = false
                    finishVoiceMessage()
                }
            }
            .accessibilityIdentifier(elementID("speech.hold"))
            .modifier(ComposerLayoutProbe(id: "speech.hold", onChange: onLayoutChange))
            .accessibilityHint("按住录音，松开发送语音条并自动转文字")
    }

    private func finishVoiceMessage() {
        guard voiceRecorder.isRecording else { return }
        sendingVoice = true
        Task { @MainActor in
            defer { sendingVoice = false }
            do {
                let clip = try voiceRecorder.stop()
                let transcript = try? await VoiceTranscriber.transcribe(clip: clip)
                controller.sendVoice(clip: clip, transcript: transcript)
            } catch {
                inputError = error.localizedDescription
            }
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
        .buttonStyle(sendStyle(size: 16))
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
            baseBackground: ThemeComposerAppearance.color(appearance.original?.voiceBg, .clear), baseIconSize: 22))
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
                        .overlay { RoundedRectangle(cornerRadius: 10).stroke(ChatTheme.line, lineWidth: 0.5).allowsHitTesting(false) }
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
            .frame(height: 76)

            PhotosPicker(selection: $pickedPhoto, matching: .images) {
                tileLabel("相册", symbol: "photo", kind: "image")
            }
            .buttonStyle(ThemeComposerButtonStyle(token: control("image"), baseTint: inputText,
                                                  baseBackground: ComposerColors.tile, baseIconSize: 22, surfaceSized: true))
            .disabled(controller.isGenerating)
            .accessibilityLabel("从相册选取照片")
            .accessibilityIdentifier("composer.attach.photos")
            .frame(maxWidth: .infinity)
            .frame(height: 76)

            Button { showingFileImporter = true } label: {
                tileLabel("文件", symbol: "paperclip", kind: "file")
            }
            .buttonStyle(ThemeComposerButtonStyle(token: control("file"), baseTint: inputText,
                                                  baseBackground: ComposerColors.tile, baseIconSize: 22, surfaceSized: true))
            .disabled(controller.isGenerating)
            .accessibilityLabel("从文件选取附件")
            .accessibilityIdentifier("composer.attach.file")
            .frame(maxWidth: .infinity)
            .frame(height: 76)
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
    static let blue = ChatTheme.thinkingBlue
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
