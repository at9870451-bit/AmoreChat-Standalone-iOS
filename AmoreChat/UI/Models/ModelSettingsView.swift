import SwiftUI

/// BYOK model configuration for the standalone app. All stored data and credentials
/// go through ModelCatalog; this view never persists an API key itself.
@MainActor
struct ModelSettingsView: View {
    let controller: ChatController
    @Environment(\.dismiss) private var dismiss

    @State private var catalog = ModelCatalog.shared
    @Environment(BackendAuthStore.self) private var backend
    @State private var editor: EditorRequest?
    @State private var removalID: UUID?
    @State private var showsRemovalConfirmation = false

    private struct EditorRequest: Identifiable {
        let id = UUID()
        let profile: ModelProfile?
    }

    var body: some View {
        Group {
            if catalog.profiles.isEmpty && backend.serverModels.isEmpty {
                ContentUnavailableView {
                    Label("尚未配置模型", systemImage: "cpu")
                } description: {
                    Text("添加自己的服务商、HTTPS 地址和 API 密钥后，即可使用兼容 Chat Completions 的模型。")
                        .foregroundStyle(AmoreThemed.isActive ? AmoreThemed.muted : ChatTheme.muted)
                } actions: {
                    Button {
                        editor = EditorRequest(profile: nil)
                    } label: {
                        Label("添加模型", systemImage: "plus")
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(controller.isGenerating)
                    .accessibilityIdentifier("model.add.empty")
                }
            } else {
                List {
                    if backend.isSignedIn {
                        Section {
                            if backend.isTestMode {
                                Text("界面测试模式不连接真实服务器模型。")
                                    .font(.footnote).foregroundStyle(AmoreThemed.isActive ? AmoreThemed.muted : ChatTheme.muted)
                            } else if let message = backend.serverModelsError {
                                Text(message).font(.footnote).foregroundStyle(.red)
                            } else if backend.serverModels.isEmpty {
                                Text("管理员尚未在服务器添加可用模型。你也可以继续使用下方自己的 API。")
                                    .font(.footnote).foregroundStyle(AmoreThemed.isActive ? AmoreThemed.muted : ChatTheme.muted)
                            } else {
                                ForEach(backend.serverModels) { model in
                                    serverRow(model)
                                }
                            }
                        } header: {
                            Text("服务器 API")
                        } footer: {
                            Text("使用账户 token 额度，无需填写 API Key。聊天记录仍保存在本机。")
                                .foregroundStyle(AmoreThemed.isActive ? AmoreThemed.muted : ChatTheme.muted)
                        }
                        .amorePinkSecondaryRow()
                    }
                    Section("当前使用") {
                        if let current = catalog.active {
                            Label {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(current.label).font(.body.weight(.semibold))
                                        .foregroundStyle(AmoreThemed.isActive ? AmoreThemed.text : ChatTheme.text)
                                    Text(current.provider == .amoreServer ? "AmoreChat 模型" : current.modelID)
                                        .font(.subheadline).foregroundStyle(AmoreThemed.isActive ? AmoreThemed.muted : ChatTheme.muted)
                                    ModelCapabilityTags(tags: (current.provider == .amoreServer
                                        ? backend.serverModels.first { String($0.id) == current.modelID }?.capabilityTags
                                        : nil) ?? ModelCapabilities.tags(
                                            modelName: current.serverModelName ?? current.modelID,
                                            label: current.label,
                                            supportsSearch: current.allowsWebSearch ? true : nil,
                                            supportsThinking: current.allowsThinking))
                                }
                            } icon: {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(ChatTheme.accent)
                            }
                            .accessibilityElement(children: .combine)
                            .accessibilityLabel("当前模型：\(current.label)，\(current.modelID)")
                        } else {
                            Text("尚未选择模型，请在下方选择一个已保存的配置。")
                                .foregroundStyle(AmoreThemed.isActive ? AmoreThemed.muted : ChatTheme.muted)
                        }
                    }
                    .amorePinkSecondaryRow()

                    Section {
                        if catalog.profiles.isEmpty {
                            Text("尚未添加自己的模型配置。")
                                .font(.footnote).foregroundStyle(AmoreThemed.isActive ? AmoreThemed.muted : ChatTheme.muted)
                        } else {
                            ForEach(catalog.profiles.filter { $0.provider != .amoreServer }) { profile in
                                profileRow(profile)
                            }
                        }
                    } header: {
                        Text("以自己的 API 连接")
                    } footer: {
                        Text("自己的 API 密钥由本机 Keychain 保存，请求直接发送到所填的 HTTPS 地址，不经过 AmoreChat 服务器；这类请求不扣服务器 token。")
                            .foregroundStyle(AmoreThemed.isActive ? AmoreThemed.muted : ChatTheme.muted)
                    }
                    .amorePinkSecondaryRow()

                    if controller.isGenerating {
                        Section {
                            Text("回复生成期间不可切换或删除模型。")
                                .font(.footnote)
                                .foregroundStyle(AmoreThemed.isActive ? AmoreThemed.muted : ChatTheme.muted)
                        }
                        .amorePinkSecondaryRow()
                    }
                }
                .listStyle(.insetGrouped)
                .amorePinkSecondaryList()
            }
        }
        .background {
            if AmoreThemed.isActive { AmoreThemedBackground() }
            else { ChatTheme.canvas.ignoresSafeArea() }
        }
        .amorePinkSecondaryPage()
        .navigationTitle("模型与服务商")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button("关闭") { dismiss() }
                    .accessibilityIdentifier("model.close")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    editor = EditorRequest(profile: nil)
                } label: {
                    Image(systemName: "plus")
                        .frame(minWidth: 44, minHeight: 44)
                }
                .disabled(controller.isGenerating)
                .accessibilityLabel("添加模型")
                .accessibilityHint("添加自己的服务商配置")
                .accessibilityIdentifier("model.add")
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { adInset }
        .task {
            await backend.loadPublicConfig()
            await backend.loadServerModels()
            if backend.isSignedIn, backend.serverModelsError == nil, !backend.isTestMode {
                controller.updateServerModels(backend.serverModels)
            }
        }
        .sheet(item: $editor) { request in
            NavigationStack {
                ModelEditorView(controller: controller, catalog: catalog, existing: request.profile)
            }.amoreThemedSheet()
        }
        .confirmationDialog("删除模型配置？", isPresented: $showsRemovalConfirmation,
                            titleVisibility: .visible) {
            Button("删除配置", role: .destructive) {
                guard !controller.isGenerating, let id = removalID else { return }
                catalog.remove(id)
                controller.refreshBackend()
                removalID = nil
            }
            Button("取消", role: .cancel) { removalID = nil }
        } message: {
            Text("删除后无法恢复此配置。需要继续聊天时，请选择一个可用模型。")
        }
    }

    private var activeAd: BackendPublicConfig? {
        guard let config = backend.publicConfig, config.adEnabled,
              !config.adTitle.isEmpty || !config.adImageUrl.isEmpty else { return nil }
        return config
    }

    private var adInset: some View {
        Group {
            if let ad = activeAd {
                BackendAdBanner(config: ad)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background {
                        if AmoreThemed.isActive { AmoreThemed.card.opacity(0.96) }
                        else { Rectangle().fill(.ultraThinMaterial) }
                    }
                    .overlay {
                        if AmoreThemed.isActive {
                            Rectangle().strokeBorder(AmoreThemed.dash,
                                style: AmoreThemed.strokeStyle(lineWidth: 1.2))
                        }
                    }
            }
        }
    }

    private func serverRow(_ model: BackendServerModel) -> some View {
        let active = catalog.active?.provider == .amoreServer && catalog.active?.modelID == String(model.id)
        return Button {
            guard !controller.isGenerating else { return }
            controller.activateServerModel(model)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "server.rack")
                    .foregroundStyle(AmoreThemed.isActive ? AmoreThemed.accentText : ChatTheme.accent)
                    .frame(width: 28)
                VStack(alignment: .leading, spacing: 4) {
                    Text(model.label).font(.body.weight(.medium)).foregroundStyle(AmoreThemed.isActive ? AmoreThemed.text : ChatTheme.text)
                    Text(model.model).font(.subheadline)
                        .foregroundStyle(AmoreThemed.isActive ? AmoreThemed.muted : ChatTheme.muted).lineLimit(2)
                    ModelCapabilityTags(tags: ["服务器额度"] + model.capabilityTags)
                }
                Spacer(minLength: 0)
                if active {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(AmoreThemed.isActive ? AmoreThemed.primary : ChatTheme.accent)
                        .accessibilityHidden(true)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(controller.isGenerating)
        .accessibilityLabel("选择服务器模型 \(model.label)，使用服务器 token 额度")
        .accessibilityValue(active ? "当前使用" : "未选择")
        .accessibilityIdentifier("model.server.\(model.id)")
    }

    private func profileRow(_ profile: ModelProfile) -> some View {
        HStack(spacing: 12) {
            Button {
                guard !controller.isGenerating else { return }
                if catalog.activeID != profile.id {
                    controller.selectModel(profile.id)
                }
            } label: {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(profile.label)
                            .font(.body.weight(.medium))
                            .foregroundStyle(AmoreThemed.isActive ? AmoreThemed.text : ChatTheme.text)
                        Text("\(profile.provider.displayName) · \(profile.modelID)")
                            .font(.subheadline)
                            .foregroundStyle(AmoreThemed.isActive ? AmoreThemed.muted : ChatTheme.muted)
                            .lineLimit(2)
                        ModelCapabilityTags(tags: ModelCapabilities.tags(
                            modelName: profile.modelID, label: profile.label,
                            supportsSearch: profile.allowsWebSearch ? true : nil,
                            supportsThinking: profile.allowsThinking))
                    }
                    Spacer(minLength: 0)
                    if catalog.activeID == profile.id {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(ChatTheme.accent)
                            .accessibilityHidden(true)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(controller.isGenerating)
            .accessibilityLabel("选择\(profile.label)，模型\(profile.modelID)")
            .accessibilityValue(catalog.activeID == profile.id ? "当前使用" : "未选择")
            .accessibilityIdentifier("model.select.\(profile.id.uuidString)")

            Menu {
                if profile.provider != .amoreServer {
                    Button {
                        editor = EditorRequest(profile: profile)
                    } label: {
                        Label("编辑配置", systemImage: "pencil")
                    }
                }
                Button(role: .destructive) {
                    removalID = profile.id
                    showsRemovalConfirmation = true
                } label: {
                    Label("删除配置", systemImage: "trash")
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.title3)
                    .foregroundStyle(AmoreThemed.isActive ? AmoreThemed.muted : ChatTheme.muted)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .disabled(controller.isGenerating)
            .accessibilityLabel("管理\(profile.label)")
            .accessibilityIdentifier("model.manage.\(profile.id.uuidString)")
        }
    }
}

/// 模型能力标签行：支持图片 / 支持音色 / 支持搜索 / 支持推理等。
struct ModelCapabilityTags: View {
    let tags: [String]
    var body: some View {
        if !tags.isEmpty {
            HStack(spacing: 5) {
                ForEach(tags, id: \.self) { tag in
                    Text(tag)
                        .font(.caption2)
                        .foregroundStyle(AmoreThemed.isActive ? AmoreThemed.accentText : ChatTheme.accent)
                        .padding(.horizontal, 7).padding(.vertical, 2)
                        .background(Capsule(style: .continuous)
                            .fill((AmoreThemed.isActive ? AmoreThemed.primary : ChatTheme.accent).opacity(0.12)))
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(tags.joined(separator: "、"))
        }
    }
}
