import SwiftUI

/// Record → explicitly transcribe → review/edit → explicitly send → optionally synthesize.
/// No automatic upload, recording loop, chat cancellation, or realtime/WebRTC claim.
struct VoiceConversationView: View {
    let controller: ChatController
    @Environment(BackendAuthStore.self) private var backend
    @Environment(\.scenePhase) private var scenePhase
    @State private var store = MediaServiceStore.shared
    @State private var recorder = MediaAudioRecorder()
    @State private var player = MediaAudioPlayer()
    @State private var conversationEnabled = true
    @State private var servicesCategory: ModelManagementCategory?
    @State private var transcript = ""
    @State private var hasTranscript = false
    @State private var captureID: UUID?
    @State private var hasCapture = false
    @State private var trackedReplyID: UUID?
    @State private var trackedTurnRevision: Int?
    @State private var completedReply: String?
    @State private var replyAudio: GeneratedMedia?
    @State private var speechVoice = ""
    @State private var speechSpeed = 1.0
    @State private var approval: MediaCostApproval?
    @State private var pendingSend: MediaVoiceSendApproval?
    @State private var errorText: String?
    @State private var work: Task<Void, Never>?
    @State private var workID: UUID?
    @State private var recordingTask: Task<Void, Never>?

    private var busy: Bool { workID != nil }
    private var recordingBusy: Bool { recorder.isRecording || recorder.isRequestingPermission }
    private var sameConversation: Bool { hasCapture && captureID == controller.currentID }
    private var canSend: Bool {
        conversationEnabled && sameConversation && !transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !controller.isGenerating && !controller.isLoading && !controller.isImporting
            && !controller.isAttachingFile && controller.backendReady && !busy && !recordingBusy && scenePhase == .active
    }

    var body: some View {
        Form {
            Section {
                Toggle("启用分轮语音对话", isOn: $conversationEnabled)
                Text("不是实时通话：手动录音 → 识别并编辑 → 发送到当前会话 → 可选生成语音回复。关闭此开关仅保留识别能力。")
                    .font(.footnote).foregroundStyle(ChatTheme.muted)
                Text("识别、文字回复、语音合成是独立步骤，可能分别产生费用。不会自动发送或自动生成付费语音。")
                    .font(.footnote).foregroundStyle(ChatTheme.muted)
            }.listRowBackground(ChatTheme.surface)
            Section("识别接口") { MediaServiceSummary(kind: .transcription) { servicesCategory = .transcription }.disabled(busy || recordingBusy) }
                .listRowBackground(ChatTheme.surface)
            recordingSection
            if hasTranscript { transcriptSection }
            if conversationEnabled { replySection }
            if busy {
                Section {
                    HStack { ProgressView(); Text("正在调用媒体接口…") }
                    Button("取消本次媒体请求", role: .destructive) { cancelWork() }
                    Text("不会停止聊天模型的生成。已接受的上游请求仍可能计费。").font(.caption).foregroundStyle(ChatTheme.muted)
                }.listRowBackground(ChatTheme.surface)
            }
            if let errorText { Section { Text(errorText).foregroundStyle(ChatTheme.danger).textSelection(.enabled) }.listRowBackground(ChatTheme.surface) }
        }
        .scrollContentBackground(.hidden)
        .background(ChatTheme.settingsBackground)
        .tint(ChatTheme.accent)
        .sheet(item: $servicesCategory) { category in
            NavigationStack {
                ModelSettingsView(controller: controller, initialCategory: category, showsTools: false)
            }
        }
        .alert("确认调用与费用", isPresented: Binding(get: { approval != nil }, set: { if !$0 { approval = nil } })) {
            Button("取消", role: .cancel) { approval = nil }
            if let approved = approval { Button("确认并调用一次") { perform(approved); approval = nil } }
        } message: { Text(approval?.notice ?? "") }
        .confirmationDialog("发送到当前会话？", isPresented: Binding(get: { pendingSend != nil }, set: { if !$0 { pendingSend = nil } }), titleVisibility: .visible) {
            if let pending = pendingSend {
                if pending.draft.isEmpty {
                    Button("发送识别文字") { send(pending, append: false); pendingSend = nil }
                } else {
                    Button("追加到原草稿并发送") { send(pending, append: true); pendingSend = nil }
                    Button("替换原草稿并发送", role: .destructive) { send(pending, append: false); pendingSend = nil }
                }
                Button("取消", role: .cancel) { pendingSend = nil }
            }
        } message: {
            Text("将使用当前会话的真实文字模型、完整上下文和 Skills；可能扣除文字模型额度或产生供应商费用。\(pendingSend?.attachments.isEmpty == false ? "当前输入栏的附件也会一并发送。" : "")\(pendingSend?.draft.isEmpty == false ? "原输入栏已有草稿，请选择如何处理。" : "")")
        }
        .onChange(of: controller.currentID) { _, _ in
            if hasCapture && captureID != controller.currentID { invalidateConversation() }
        }
        .onChange(of: controller.isGenerating) { _, _ in updateCompletedReply() }
        .onChange(of: controller.completedReplyText) { _, _ in updateCompletedReply() }
        .onChange(of: controller.transcriptRevision) { _, _ in updateCompletedReply() }
        .onChange(of: controller.sentTurnRevision) { _, value in
            if let trackedTurnRevision, trackedTurnRevision != value { clearTrackedReply() }
        }
        .onChange(of: conversationEnabled) { _, enabled in
            pendingSend = nil
            if !enabled { approval = nil; cancelWork(); player.stop(); clearTrackedReply() }
        }
        .onChange(of: backend.currentAccessToken) { _, _ in cleanup(); clearTrackedReply(); hasCapture = false }
        .onChange(of: scenePhase) { _, phase in
            // The microphone permission alert temporarily makes the scene inactive.
            // Do not cancel that explicit permission request; actual background always cancels.
            if phase == .background || (phase == .inactive && !recorder.isRequestingPermission) {
                cleanup(); clearTrackedReply()
                if hasCapture { errorText = "已离开前台，录音和媒体任务已停止。不会自动发送；再次录音需要手动开始。" }
                hasCapture = false
            }
        }
        .onDisappear { cleanup(); clearTrackedReply() }
        .task(id: backend.currentAccessToken) { await store.refreshServerModels(token: backend.currentAccessToken) }
    }

    private var recordingSection: some View {
        Section("1 · 录音（最长 5 分钟）") {
            if recorder.isRecording {
                Label("正在录音，仅保存在本机临时文件", systemImage: "record.circle.fill").foregroundStyle(ChatTheme.danger)
                Button("停止录音") { recorder.stop(); recordingTask = nil }
                    .accessibilityIdentifier("media.voice.stopRecording")
                Button("取消并丢弃录音", role: .destructive) { recordingTask?.cancel(); recordingTask = nil; recorder.cancel() }
            } else if recorder.isRequestingPermission {
                HStack { ProgressView(); Text("等待麦克风权限…") }
                Button("取消", role: .cancel) { recordingTask?.cancel(); recordingTask = nil; recorder.cancel() }
            } else {
                Button { startRecording() } label: { Label(recorder.audioURL == nil ? "开始录音" : "重新录音（替换本机录音）", systemImage: "mic.fill") }
                    .disabled(busy || scenePhase != .active)
                    .accessibilityIdentifier("media.voice.record")
            }
            if let url = recorder.audioURL {
                Label("录音已就绪，尚未上传", systemImage: "checkmark.circle")
                Text(url.lastPathComponent).font(.caption2).foregroundStyle(ChatTheme.muted).lineLimit(1)
                Button("识别这段录音…") { prepare(.transcription) }
                    .disabled(busy || !sameConversation || store.selected(for: .transcription) == nil || scenePhase != .active)
                    .accessibilityIdentifier("media.voice.transcribe")
                Button("删除本机录音", role: .destructive) { recorder.cancel() }.disabled(busy)
            }
            if let error = recorder.errorText { Text(error).foregroundStyle(ChatTheme.danger) }
            Text("只有点击“识别这段录音”并确认费用，才会把这段录音上传给已选接口。临时录音会在退出工具、切换会话或离开前台时删除。")
                .font(.caption).foregroundStyle(ChatTheme.muted)
        }.listRowBackground(ChatTheme.surface)
    }

    private var transcriptSection: some View {
        Section("2 · 检查并编辑识别文字") {
            TextEditor(text: $transcript).frame(minHeight: 110).disabled(busy || recordingBusy)
                .accessibilityLabel("可编辑的语音识别结果").accessibilityIdentifier("media.voice.transcript")
            if conversationEnabled {
                Button("发送到当前会话…") { requestSend() }.disabled(!canSend)
                    .accessibilityIdentifier("media.voice.send")
                if controller.isGenerating { Text("当前回复尚未完成，请等待。此工具不会停止聊天生成。").font(.caption).foregroundStyle(ChatTheme.muted) }
                if !sameConversation { Text("录音来源会话已失效，请在当前会话重新录音后再发送。").font(.caption).foregroundStyle(ChatTheme.muted) }
            }
        }.listRowBackground(ChatTheme.surface)
    }

    private var replySection: some View {
        Section("3 · 可选的语音回复") {
            MediaServiceSummary(kind: .speech) { servicesCategory = .speech }.disabled(busy || recordingBusy)
            if let completedReply {
                Text(completedReply).lineLimit(8).textSelection(.enabled)
                if completedReply.count > 6_000 { Text("本轮回复超过语音接口 6000 字符限制。可通过单独的语音合成工具编辑文字后调用。").font(.caption).foregroundStyle(ChatTheme.muted) }
                TextField("音色（留空使用接口默认音色）", text: $speechVoice)
                    .textInputAutocapitalization(.never).autocorrectionDisabled().disabled(busy)
                LabeledContent("语速", value: String(format: "%.2f×", speechSpeed))
                Slider(value: $speechSpeed, in: 0.25...4, step: 0.05).disabled(busy).accessibilityLabel("回复语速")
                Button("生成本轮语音回复…") { prepare(.speech) }
                    .disabled(busy || recordingBusy || controller.isGenerating || completedReply.count > 6_000 || store.selected(for: .speech) == nil || scenePhase != .active)
                    .accessibilityIdentifier("media.voice.synthesizeReply")
            } else if trackedReplyID != nil && controller.isGenerating {
                HStack { ProgressView(); Text("正在等待本轮真实文字回复完成…") }
            } else {
                Text("仅在本页发送的本轮回复完整结束后，才可手动生成语音。失败、停止或其他会话的回复不会触发合成。")
                    .font(.caption).foregroundStyle(ChatTheme.muted)
            }
            if let replyAudio {
                Button {
                    if player.isPlaying { player.stop() } else { player.play(url: replyAudio.url) }
                } label: { Label(player.isPlaying ? "停止播放" : "播放本轮语音", systemImage: player.isPlaying ? "stop.fill" : "play.fill") }
                    .disabled(recordingBusy || busy)
                ShareLink(item: replyAudio.url) { Label("分享语音文件", systemImage: "square.and.arrow.up") }
            }
            if let error = player.errorText { Text(error).foregroundStyle(ChatTheme.danger) }
            Text("生成语音还需单独确认接口费用；不自动合成，不连续录音。").font(.caption).foregroundStyle(ChatTheme.muted)
        }.listRowBackground(ChatTheme.surface)
    }

    private func startRecording() {
        guard !busy, !recordingBusy, scenePhase == .active else { return }
        pendingSend = nil; approval = nil; errorText = nil
        player.stop(); clearTrackedReply()
        captureID = controller.currentID; hasCapture = true
        transcript = ""; hasTranscript = false
        recordingTask = Task { @MainActor in await recorder.start() }
    }
    private func prepare(_ kind: MediaKind) {
        guard !busy, !recordingBusy, sameConversation, scenePhase == .active else { return }
        if kind == .speech {
            updateCompletedReply()
            guard let completedReply, completedReply.count <= 6_000, !controller.isGenerating else { return }
        }
        do { approval = try MediaUI.approval(kind: kind, store: store, backend: backend) }
        catch { errorText = MediaUI.message(error) }
    }
    private func perform(_ approved: MediaCostApproval) {
        guard !busy, !recordingBusy, sameConversation, scenePhase == .active else { return }
        do {
            let credential = try MediaUI.credential(approved, store: store, backend: backend)
            let audioURL = recorder.audioURL
            let text = completedReply
            let replyID = trackedReplyID
            if approved.profile.kind == .transcription {
                guard audioURL != nil else { throw MediaUIError("本机录音已失效，请重新录音。") }
            } else {
                updateCompletedReply()
                guard approved.profile.kind == .speech, conversationEnabled, !controller.isGenerating,
                      let text, !text.isEmpty, text.count <= 6_000, text == completedReply, replyID == trackedReplyID else {
                    throw MediaUIError("本轮回复尚未完整结束或已失效。")
                }
            }
            let id = UUID()
            let requestedVoice = speechVoice.trimmingCharacters(in: .whitespacesAndNewlines)
            let voice = requestedVoice.isEmpty ? approved.profile.voice : requestedVoice
            let speed = speechSpeed
            workID = id; errorText = nil; player.stop()
            work = Task { @MainActor in
                defer { if workID == id { workID = nil; work = nil } }
                do {
                    let client = MediaServiceClient()
                    if approved.profile.kind == .transcription, let audioURL {
                        let value = try await client.transcribe(profile: approved.profile, credential: credential, audioURL: audioURL, expectedTokens: approved.fixedTokens)
                        try Task.checkCancellation()
                        guard workID == id, sameConversation, scenePhase == .active else { return }
                        guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw MediaUIError("接口未返回有效识别文字。") }
                        transcript = value; hasTranscript = true
                    } else if let text {
                        let value = try await client.synthesize(profile: approved.profile, credential: credential, text: text, voice: voice, speed: speed, expectedTokens: approved.fixedTokens)
                        try Task.checkCancellation()
                        guard workID == id, sameConversation, trackedReplyID == replyID, scenePhase == .active else { return }
                        replyAudio = value
                    }
                } catch is CancellationError {
                    // Deliberately no fallback and no automatic retry.
                } catch { if workID == id { errorText = MediaUI.message(error) } }
                if workID == id { workID = nil; work = nil }
            }
        } catch { errorText = MediaUI.message(error) }
    }

    private func requestSend() {
        guard canSend else { return }
        pendingSend = MediaVoiceSendApproval(sessionID: controller.currentID, text: transcript,
            draft: controller.draft, attachments: controller.attachments)
    }
    private func send(_ pending: MediaVoiceSendApproval, append: Bool) {
        guard canSend, pending.sessionID == controller.currentID, pending.text == transcript,
              pending.draft == controller.draft, pending.attachments == controller.attachments else {
            errorText = "当前会话、草稿或识别文字已改变，未发送。请重新确认。"; return
        }
        let text = pending.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let value = append && !pending.draft.isEmpty ? pending.draft + "\n" + text : text
        // No await between the conversation/draft checks and the real controller call.
        let revision = controller.sentTurnRevision
        controller.draft = value
        controller.send()
        guard controller.sentTurnRevision != revision,
              let reply = controller.messages.last, reply.role == .assistant else {
            errorText = "未能启动发送，文字已保留在输入栏。"; return
        }
        captureID = controller.currentID; hasCapture = true
        trackedReplyID = reply.id; trackedTurnRevision = controller.sentTurnRevision
        completedReply = nil; replyAudio = nil; player.stop()
    }
    private func updateCompletedReply() {
        guard conversationEnabled, sameConversation, !controller.isGenerating,
              let trackedReplyID, trackedTurnRevision == controller.sentTurnRevision,
              let reply = controller.messages.last, reply.id == trackedReplyID,
              reply.role == .assistant, reply.status == .complete,
              let text = controller.completedReplyText, text == reply.content,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            completedReply = nil
            return
        }
        completedReply = text
        // Deliberately require a new explicit tap + fee approval for TTS.
    }
    private func clearTrackedReply() {
        trackedReplyID = nil; trackedTurnRevision = nil; completedReply = nil; replyAudio = nil; player.stop()
    }
    private func invalidateConversation() {
        cleanup(); clearTrackedReply(); hasCapture = false
        errorText = "已切换会话。录音已丢弃，不会向新会话发送识别文字；请在当前会话重新录音。"
    }
    private func cancelWork() {
        let hadWork = busy
        workID = nil; work?.cancel(); work = nil
        if hadWork { errorText = "已取消媒体请求；供应商可能已处理并计费。" }
    }
    private func cleanup() {
        approval = nil; pendingSend = nil
        recordingTask?.cancel(); recordingTask = nil
        cancelWork(); recorder.cancel(); player.stop()
    }
}

private struct MediaVoiceSendApproval {
    let sessionID: UUID?
    let text: String
    let draft: String
    let attachments: [ChatAttachment]
}
