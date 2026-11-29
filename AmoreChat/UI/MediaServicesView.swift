import SwiftUI

/// Presentation-only helpers; secrets are obtained only immediately before a confirmed call.
enum MediaUI {
    static func title(_ kind: MediaKind) -> String {
        switch kind { case .image: return "图片生成"; case .speech: return "语音合成"; case .transcription: return "语音识别" }
    }
    static func symbol(_ kind: MediaKind) -> String {
        switch kind { case .image: return "photo.badge.plus"; case .speech: return "speaker.wave.2"; case .transcription: return "waveform" }
    }
    static func message(_ error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? "操作未成功，请检查接口配置后重试。"
    }
    @MainActor static func approval(kind: MediaKind, store: MediaServiceStore, backend: BackendAuthStore) throws -> MediaCostApproval {
        guard let profile = store.selected(for: kind) else { throw MediaUIError("尚未配置\(title(kind))接口。") }
        var tokens: Int64?
        if profile.connection == .server {
            guard backend.currentAccessToken?.isEmpty == false,
                  let model = store.serverModels.first(where: { String($0.id) == profile.model && $0.kind == kind }) else {
                throw MediaUIError("服务器接口已失效或尚未登录，请刷新接口目录。")
            }
            guard let user = backend.user, user.tokenBalance >= model.fixedTokens else {
                throw MediaUIError("服务器可用额度不足，请先检查账户额度。")
            }
            tokens = model.fixedTokens
        }
        return MediaCostApproval(profile: profile, accountID: backend.user?.id, fixedTokens: tokens)
    }
    @MainActor static func credential(_ approval: MediaCostApproval, store: MediaServiceStore, backend: BackendAuthStore) throws -> String {
        let profile = approval.profile
        guard store.selected(for: profile.kind) == profile else { throw MediaUIError("接口配置已改变，请重新确认费用。") }
        if profile.connection == .server {
            guard backend.user?.id == approval.accountID,
                  let token = backend.currentAccessToken, !token.isEmpty,
                  let model = store.serverModels.first(where: { String($0.id) == profile.model && $0.kind == profile.kind }),
                  model.fixedTokens == approval.fixedTokens else {
                throw MediaUIError("账户或服务器报价已改变，请重新确认。")
            }
            guard let user = backend.user, user.tokenBalance >= model.fixedTokens else {
                throw MediaUIError("服务器可用额度不足，请先检查账户额度。")
            }
            return token
        }
        guard let key = store.credential(for: profile.id), !key.isEmpty else {
            throw MediaUIError("自有接口尚未设置 API Key，请前往接口配置。")
        }
        return key
    }
}

struct MediaUIError: LocalizedError {
    let text: String
    init(_ text: String) { self.text = text }
    var errorDescription: String? { text }
}

struct MediaCostApproval: Identifiable {
    let id = UUID()
    let profile: MediaServiceProfile
    let accountID: Int64?
    let fixedTokens: Int64?
    var notice: String {
        let cost = fixedTokens.map { "本次成功后固定扣除 \($0) Token 额度。" }
            ?? "使用自有 API，不扣服务器额度，但供应商可能收费。"
        return "\(profile.label) · \(MediaUI.title(profile.kind))\n\(cost)\n只调用一次，不自动重试。请求开始后取消不保证免除供应商费用。"
    }
}

struct MediaServiceSummary: View {
    let kind: MediaKind
    let configure: () -> Void
    @State private var store = MediaServiceStore.shared
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let profile = store.selected(for: kind) {
                Label(profile.label, systemImage: MediaUI.symbol(kind)).font(.headline)
                Text(profile.connection == .server ? "服务器接口" : "自有 API · \(profile.model)")
                    .font(.caption).foregroundStyle(ChatTheme.muted)
                if profile.connection == .server,
                   let model = store.serverModels.first(where: { String($0.id) == profile.model && $0.kind == kind }) {
                    Text("成功调用固定扣除 \(model.fixedTokens) Token 额度").font(.caption)
                }
            } else {
                Label("尚未配置\(MediaUI.title(kind))接口", systemImage: "exclamationmark.circle")
                    .foregroundStyle(ChatTheme.muted)
            }
            Button("选择 / 配置接口", action: configure)
                .accessibilityIdentifier("media.configure.\(kind.rawValue)")
        }
        .foregroundStyle(ChatTheme.text)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

@MainActor
struct MediaServicesView: View {
    let controller: ChatController
    let kind: MediaKind
    var showsTools = true
    @Environment(BackendAuthStore.self) private var backend
    @State private var store = MediaServiceStore.shared
    @State private var editor: MediaProfileEditorItem?
    @State private var deleting: MediaServiceProfile?

    var body: some View {
        List {
            Section("当前选择与工具") {
                if let profile = store.selected(for: kind) {
                    Label {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(profile.label).font(.body.weight(.semibold))
                            Text(profile.connection == .server ? "服务器 API" : "自有 API")
                                .font(.caption).foregroundStyle(ChatTheme.muted)
                        }
                    } icon: {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(ChatTheme.accent)
                    }
                } else {
                    Text("尚未选择\(MediaUI.title(kind))模型，请在下方添加或选择。")
                        .font(.footnote).foregroundStyle(ChatTheme.muted)
                }
                if showsTools {
                    NavigationLink {
                        AnyView(MediaToolsView(controller: controller, initialKind: kind))
                    } label: {
                        Label(toolTitle, systemImage: MediaUI.symbol(kind))
                            .frame(minHeight: 44)
                    }
                    .accessibilityIdentifier("model.tool.\(kind.rawValue)")
                }
                Text("先选择模型，再进入工具确认调用。进入本页、刷新目录或保存配置都不会自动生成或扣费。")
                    .font(.caption).foregroundStyle(ChatTheme.muted)
            }
            .listRowBackground(ChatTheme.surface)
            Section {
                Text("为\(MediaUI.title(kind))选择服务器接口或自有 API。服务器接口使用当前登录身份，无需填写上游密钥；自有密钥仅存本机钥匙串。")
                    .font(.footnote).foregroundStyle(ChatTheme.muted)
                Button { Task { await store.refreshServerModels(token: backend.currentAccessToken) } } label: {
                    HStack { Label("刷新服务器接口", systemImage: "arrow.clockwise"); Spacer(); if store.isLoading { ProgressView() } }
                }.disabled(store.isLoading)
                if !backend.isSignedIn { Text("登录后可查看服务器媒体接口；自有 API 可独立配置。").font(.caption) }
                if let error = store.errorText { Text(error).font(.footnote).foregroundStyle(ChatTheme.danger) }
            }
            Group {
                Section("模型与接口") {
                    let servers = store.serverModels.filter { $0.kind == kind }
                    let customs = store.profiles.filter { $0.kind == kind && $0.connection == .custom }
                    if servers.isEmpty && customs.isEmpty { Text("尚未配置").foregroundStyle(ChatTheme.muted) }
                    ForEach(servers) { model in
                        Button { store.activateServer(model) } label: { serverRow(model) }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("media.server.\(model.id)")
                    }
                    ForEach(customs) { profile in
                        Button { store.select(profile.id) } label: { customRow(profile) }
                            .buttonStyle(.plain)
                            .contextMenu {
                                Button("编辑", systemImage: "pencil") { editor = MediaProfileEditorItem(profile: profile) }
                                Button("删除", systemImage: "trash", role: .destructive) { deleting = profile }
                            }
                            .swipeActions {
                                Button("删除", role: .destructive) { deleting = profile }
                                Button("编辑") { editor = MediaProfileEditorItem(profile: profile) }.tint(ChatTheme.accent)
                            }
                    }
                    Button { editor = MediaProfileEditorItem(kind: kind) } label: {
                        Label("添加\(MediaUI.title(kind))模型", systemImage: "plus.circle")
                    }
                    .accessibilityIdentifier("model.media.add.\(kind.rawValue)")
                }
                .listRowBackground(ChatTheme.surface)
            }
        }
        .scrollContentBackground(.hidden)
        .background(ChatTheme.settingsBackground)
        .tint(ChatTheme.accent)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    editor = MediaProfileEditorItem(kind: kind)
                } label: {
                    Image(systemName: "plus").frame(minWidth: 44, minHeight: 44)
                }
                .accessibilityLabel("添加\(MediaUI.title(kind))模型")
                .accessibilityIdentifier("model.add.\(kind.rawValue)")
            }
        }
        .confirmationDialog("删除自有接口？", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
            if let profile = deleting { Button("删除接口与本机密钥", role: .destructive) { store.remove(profile.id); deleting = nil } }
        } message: { Text("不会删除服务器配置，也不会发起媒体调用。") }
        .sheet(item: $editor) { item in NavigationStack { MediaCustomProfileEditor(item: item) } }
        .task(id: backend.currentAccessToken) { await store.refreshServerModels(token: backend.currentAccessToken) }
        .refreshable { await store.refreshServerModels(token: backend.currentAccessToken) }
    }

    private var toolTitle: String {
        switch kind {
        case .image: return "打开图片生成"
        case .speech: return "打开文字配音工具"
        case .transcription: return "打开语音识别 / 分轮对话"
        }
    }

    private func serverRow(_ model: ServerMediaModel) -> some View {
        let selected = store.selected(for: model.kind)
        return HStack {
            VStack(alignment: .leading, spacing: 5) {
                Text(model.label).foregroundStyle(ChatTheme.text)
                Text("服务器 · \(model.model) · \(model.fixedTokens) Token / 次").font(.caption).foregroundStyle(ChatTheme.muted)
            }
            Spacer()
            if selected?.connection == .server && selected?.model == String(model.id) {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(ChatTheme.accent).accessibilityLabel("已选中")
            }
        }.padding(.vertical, 4).contentShape(Rectangle())
    }
    private func customRow(_ profile: MediaServiceProfile) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 5) {
                Text(profile.label).foregroundStyle(ChatTheme.text)
                Text("自有 API · \(profile.model)").font(.caption).foregroundStyle(ChatTheme.muted)
            }
            Spacer()
            if store.selected(for: profile.kind)?.id == profile.id {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(ChatTheme.accent).accessibilityLabel("已选中")
            }
        }.padding(.vertical, 4).contentShape(Rectangle())
    }
}

private struct MediaProfileEditorItem: Identifiable {
    let id = UUID()
    let profile: MediaServiceProfile?
    let kind: MediaKind
    init(profile: MediaServiceProfile) { self.profile = profile; kind = profile.kind }
    init(kind: MediaKind) { profile = nil; self.kind = kind }
}

private struct MediaCustomProfileEditor: View {
    @Environment(\.dismiss) private var dismiss
    let item: MediaProfileEditorItem
    @State private var label: String
    @State private var root: String
    @State private var model: String
    @State private var voice: String
    @State private var key = ""
    @State private var errorText: String?
    init(item: MediaProfileEditorItem) {
        self.item = item
        _label = State(initialValue: item.profile?.label ?? "")
        _root = State(initialValue: item.profile?.baseURL ?? "")
        _model = State(initialValue: item.profile?.model ?? "")
        _voice = State(initialValue: item.profile?.voice ?? "alloy")
    }
    var body: some View {
        Form {
            Section(MediaUI.title(item.kind)) {
                TextField("显示名称", text: $label)
                TextField("HTTPS API 根地址", text: $root).keyboardType(.URL).textContentType(.URL)
                TextField("模型 ID", text: $model)
                if item.kind == .speech { TextField("音色，例如 alloy", text: $voice) }
                SecureField(item.profile == nil ? "API Key" : "API Key（留空保留原密钥）", text: $key)
                    .privacySensitive().textContentType(.password)
            }
            Section {
                Text("仅支持 HTTPS 的 OpenAI 兼容接口。填写 API 根地址或 /v1 地址，不要填写完整生成路径。保存配置不会测试或发起收费请求。")
                if item.profile != nil { Text("密钥不会回显；密钥输入留空时保留已存密钥。") }
            }.font(.footnote).foregroundStyle(ChatTheme.muted)
            if let errorText { Section { Text(errorText).foregroundStyle(ChatTheme.danger) } }
        }
        .textInputAutocapitalization(.never).autocorrectionDisabled()
        .scrollContentBackground(.hidden).background(ChatTheme.settingsBackground)
        .navigationTitle(item.profile == nil ? "添加\(MediaUI.title(item.kind))模型" : "编辑\(MediaUI.title(item.kind))模型")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("取消") { key = ""; dismiss() } }
            ToolbarItem(placement: .confirmationAction) { Button("保存", action: save).disabled(model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || root.isEmpty) }
        }
        .onDisappear { key = "" }
    }
    private func save() {
        let cleanRoot = root.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URLComponents(string: cleanRoot), url.scheme?.lowercased() == "https", url.host?.isEmpty == false,
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil else {
            errorText = "请填写不含账号、参数或片段的 HTTPS API 根地址。"; return
        }
        let cleanModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanLabel = label.trimmingCharacters(in: .whitespacesAndNewlines)
        let profile = MediaServiceProfile(id: item.profile?.id ?? UUID(), kind: item.kind,
            label: cleanLabel.isEmpty ? cleanModel : cleanLabel, connection: .custom,
            baseURL: cleanRoot, model: cleanModel, voice: voice.trimmingCharacters(in: .whitespacesAndNewlines))
        do { try MediaServiceStore.shared.save(profile, apiKey: key); key = ""; dismiss() }
        catch { errorText = MediaUI.message(error) }
    }
}
