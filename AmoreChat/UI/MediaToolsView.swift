import SwiftUI
import UIKit

struct MediaToolsView: View {
    let controller: ChatController
    @Environment(BackendAuthStore.self) private var backend
    @Environment(\.scenePhase) private var scenePhase
    @State private var store = MediaServiceStore.shared
    @State private var kind: MediaKind
    @State private var input: String
    @State private var voice = ""
    @State private var speed = 1.0
    @State private var imageResult: GeneratedMedia?
    @State private var image: UIImage?
    @State private var audioResult: GeneratedMedia?
    @State private var player = MediaAudioPlayer()
    @State private var showServices = false
    @State private var approval: MediaCostApproval?
    @State private var errorText: String?
    @State private var work: Task<Void, Never>?
    @State private var workID: UUID?

    init(controller: ChatController, initialKind: MediaKind = .image, initialText: String = "") {
        self.controller = controller
        _kind = State(initialValue: initialKind)
        _input = State(initialValue: initialText)
    }
    private var busy: Bool { workID != nil }
    private var cleanInput: String { input.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var inputLimit: Int { kind == .image ? 12_000 : 6_000 }

    var body: some View {
        VStack(spacing: 0) {
            Picker("媒体能力", selection: $kind) {
                ForEach(MediaKind.allCases) { value in Text(MediaUI.title(value)).tag(value) }
            }
            .pickerStyle(.segmented).padding()
            .accessibilityIdentifier("media.tools.kind")
            if kind == .transcription {
                VoiceConversationView(controller: controller)
            } else {
                generationForm
            }
        }
        .background(ChatTheme.settingsBackground)
        .tint(ChatTheme.accent)
        .navigationTitle(kind == .transcription ? "分轮语音对话" : MediaUI.title(kind))
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showServices) {
            NavigationStack {
                MediaServicesView().toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("完成") { showServices = false } }
                }
            }
        }
        .alert("确认调用与费用", isPresented: Binding(get: { approval != nil }, set: { if !$0 { approval = nil } })) {
            Button("取消", role: .cancel) { approval = nil }
            if let approved = approval { Button("确认并调用一次") { generate(approved); approval = nil } }
        } message: { Text(approval?.notice ?? "") }
        .onChange(of: kind) { _, _ in cancelWork(); player.stop(); approval = nil; errorText = nil }
        .onChange(of: backend.currentAccessToken) { _, _ in cancelWork(); player.stop(); approval = nil }
        .onChange(of: scenePhase) { _, phase in if phase != .active { cleanup() } }
        .onDisappear { cleanup() }
        .task(id: backend.currentAccessToken) { await store.refreshServerModels(token: backend.currentAccessToken) }
    }

    private var generationForm: some View {
        Form {
            Section("当前接口") {
                MediaServiceSummary(kind: kind) { showServices = true }.disabled(busy)
            }.listRowBackground(ChatTheme.surface)
            Section(kind == .image ? "描述想生成的图片" : "要合成的文字") {
                TextEditor(text: $input).frame(minHeight: 140)
                    .accessibilityLabel(kind == .image ? "图片提示词" : "语音合成文本")
                    .accessibilityIdentifier("media.tools.input").disabled(busy)
                Text("\(input.count) / \(inputLimit) 字符")
                    .font(.caption).foregroundStyle(input.count > inputLimit ? ChatTheme.danger : ChatTheme.muted)
                if kind == .image {
                    LabeledContent("尺寸", value: "1024 × 1024")
                    Text("一次仅生成一张。不会自动保存到相册。").font(.caption).foregroundStyle(ChatTheme.muted)
                } else {
                    TextField("音色（留空使用接口默认音色）", text: $voice)
                        .textInputAutocapitalization(.never).autocorrectionDisabled().disabled(busy)
                    LabeledContent("语速", value: String(format: "%.2f×", speed))
                    Slider(value: $speed, in: 0.25...4, step: 0.05).disabled(busy).accessibilityLabel("语速")
                }
            }.listRowBackground(ChatTheme.surface)
            Section {
                if busy {
                    HStack { ProgressView(); Text("正在请求真实接口…") }
                    Button("取消本次媒体请求", role: .destructive) { cancelWork() }
                } else {
                    Button { prepareApproval() } label: { Label(kind == .image ? "生成图片…" : "生成语音…", systemImage: MediaUI.symbol(kind)) }
                        .disabled(cleanInput.isEmpty || input.count > inputLimit || store.selected(for: kind) == nil || scenePhase != .active)
                        .accessibilityIdentifier("media.tools.generate")
                }
                Text("每次调用前都需要确认。取消不会停止聊天模型生成，也不保证撤销供应商已产生的费用。")
                    .font(.caption).foregroundStyle(ChatTheme.muted)
                if let errorText { Text(errorText).foregroundStyle(ChatTheme.danger).textSelection(.enabled) }
            }.listRowBackground(ChatTheme.surface)
            if kind == .image, let image, let imageResult {
                Section("生成结果") {
                    Image(uiImage: image).resizable().scaledToFit().accessibilityLabel("接口生成的图片")
                    ShareLink(item: imageResult.url) { Label("分享图片文件", systemImage: "square.and.arrow.up") }
                    Text("仅保存在本机生成文件目录。出错时保留上一次成功结果。").font(.caption).foregroundStyle(ChatTheme.muted)
                }.listRowBackground(ChatTheme.surface)
            }
            if kind == .speech, let audioResult {
                Section("生成结果") {
                    Button {
                        if player.isPlaying { player.stop() } else { player.play(url: audioResult.url) }
                    } label: { Label(player.isPlaying ? "停止播放" : "播放生成的语音", systemImage: player.isPlaying ? "stop.fill" : "play.fill") }
                    .disabled(busy)
                    ShareLink(item: audioResult.url) { Label("分享音频文件", systemImage: "square.and.arrow.up") }
                    if let error = player.errorText { Text(error).foregroundStyle(ChatTheme.danger) }
                    Text("播放仅使用接口返回的本地文件，不会使用系统朗读替代。").font(.caption).foregroundStyle(ChatTheme.muted)
                }.listRowBackground(ChatTheme.surface)
            }
        }
        .scrollContentBackground(.hidden)
    }

    private func prepareApproval() {
        guard !busy, scenePhase == .active else { return }
        do { approval = try MediaUI.approval(kind: kind, store: store, backend: backend) }
        catch { errorText = MediaUI.message(error) }
    }
    private func generate(_ approved: MediaCostApproval) {
        guard !busy, scenePhase == .active, approved.profile.kind == kind,
              !cleanInput.isEmpty, input.count <= inputLimit else { return }
        do {
            let credential = try MediaUI.credential(approved, store: store, backend: backend)
            let requestKind = kind
            let text = cleanInput
            let requestedVoice = voice.trimmingCharacters(in: .whitespacesAndNewlines)
            let requestVoice = requestedVoice.isEmpty ? approved.profile.voice : requestedVoice
            let requestSpeed = speed
            let id = UUID()
            workID = id; errorText = nil; player.stop()
            work = Task { @MainActor in
                defer { if workID == id { workID = nil; work = nil } }
                do {
                    let client = MediaServiceClient()
                    let result: GeneratedMedia
                    if requestKind == .image {
                        result = try await client.generateImage(profile: approved.profile, credential: credential, prompt: text, size: "1024x1024", expectedTokens: approved.fixedTokens)
                    } else {
                        result = try await client.synthesize(profile: approved.profile, credential: credential, text: text, voice: requestVoice, speed: requestSpeed, expectedTokens: approved.fixedTokens)
                    }
                    try Task.checkCancellation()
                    guard workID == id, scenePhase == .active else { return }
                    if requestKind == .image {
                        guard let decoded = UIImage(contentsOfFile: result.url.path) else { throw MediaUIError("返回的图片无法显示，已保留上次结果。") }
                        image = decoded; imageResult = result
                    } else { audioResult = result }
                } catch is CancellationError {
                    // No synthetic success and no retry.
                } catch {
                    if workID == id { errorText = MediaUI.message(error) }
                }
                if workID == id { workID = nil; work = nil }
            }
        } catch { errorText = MediaUI.message(error) }
    }
    private func cancelWork() {
        let hadWork = busy
        workID = nil; work?.cancel(); work = nil
        if hadWork { errorText = "已取消媒体请求；供应商可能已处理并计费。" }
    }
    private func cleanup() { approval = nil; cancelWork(); player.stop() }
}
