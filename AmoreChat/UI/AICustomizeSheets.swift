import SwiftUI

/// 「让AI改」小手机：输入需求 → 当前模型按内置提示词只输出 JSON →
/// 解析后桌面新增假 app（本地持久化）。解析/请求失败中文提示，可直接重试。
@MainActor
struct AIMiniPhoneSheet: View {
    @Bindable var controller: ChatController
    /// 生成成功回调（新增 app 数），由小手机页弹提示。
    var onGenerated: (Int) -> Void = { _ in }

    @Environment(\.dismiss) private var dismiss
    @State private var prompt = ""
    @State private var generating = false
    @State private var errorText: String?

    private let examples = ["添加微信app", "添加天气", "添加日期和日程", "添加笔记", "桌面加个音乐小组件"]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("描述你想在小手机桌面上加什么，AI 会生成假 app 图标和本地页面（微信是仿聊天列表，不是真微信）。长按桌面图标可删除。")
                        .font(.system(size: 14))
                        .foregroundStyle(AmoreThemed.isActive ? AmoreThemed.muted : ChatTheme.muted)
                        .fixedSize(horizontal: false, vertical: true)

                    TextField("比如：添加微信app，再加个天气小组件", text: $prompt, axis: .vertical)
                        .lineLimit(3...6)
                        .font(.system(size: 16))
                        .padding(14)
                        .amoreGlass(radius: 18, thin: true)
                        .accessibilityIdentifier("miniPhone.ai.input")

                    FlowChips(items: examples) { prompt = $0 }

                    if let errorText {
                        Label(errorText, systemImage: "exclamationmark.triangle.fill")
                            .font(.system(size: 14))
                            .foregroundStyle(ChatTheme.danger)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("miniPhone.ai.error")
                    }

                    Button { generate() } label: {
                        HStack(spacing: 8) {
                            if generating { ProgressView().controlSize(.small) }
                            Image(systemName: "wand.and.stars")
                                .accessibilityHidden(true)
                            Text(generating ? "AI 正在生成…" : "让AI改小手机")
                                .font(.system(size: 16, weight: .semibold))
                        }
                        .frame(maxWidth: .infinity, minHeight: 50)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(generating
                              || prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityIdentifier("miniPhone.ai.generate")

                    Text("使用当前模型：\(controller.selectedModelName ?? "未配置模型")")
                        .font(.system(size: 12))
                        .foregroundStyle(AmoreThemed.isActive ? AmoreThemed.muted : ChatTheme.muted)
                }
                .padding(18)
            }
            .navigationTitle("让AI改小手机")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }.disabled(generating)
                }
            }
        }
    }

    private func generate() {
        let request = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !request.isEmpty, !generating else { return }
        generating = true
        errorText = nil
        Task { @MainActor in
            defer { generating = false }
            do {
                let reply = try await controller.structuredReply(
                    systemPrompt: AICustomize.miniPhoneSystemPrompt,
                    userPrompt: request)
                let apps = try AICustomize.parseMiniPhoneApps(reply)
                MiniPhoneAppStore.shared.add(apps)
                onGenerated(apps.count)
                dismiss()
            } catch {
                errorText = error.localizedDescription
            }
        }
    }
}

/// 「让AI改主题」：描述风格 → 当前模型生成主题 JSON → 解析后存入自定义区并立即应用，
/// 之后可在主题中心自定义区点选/删除。失败中文提示，可重试。
@MainActor
struct AIThemeSheet: View {
    @Bindable var controller: ChatController
    var onGenerated: (String) -> Void = { _ in }

    @Environment(\.dismiss) private var dismiss
    @State private var prompt = ""
    @State private var generating = false
    @State private var errorText: String?

    private let examples = ["雪夜玻璃，深蓝毛玻璃加雪花", "奶油草莓粉，圆气泡", "赛博霓虹紫，虚线边框", "森系精灵绿，叶子粒子"]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("描述你想要的主题风格，AI 会生成配色、气泡圆角、边框、粒子和像素小人挂件，存到自定义主题区并立即应用。")
                        .font(.system(size: 14))
                        .foregroundStyle(AmoreThemed.isActive ? AmoreThemed.muted : ChatTheme.muted)
                        .fixedSize(horizontal: false, vertical: true)

                    TextField("比如：雪夜玻璃，深蓝毛玻璃，雪花粒子", text: $prompt, axis: .vertical)
                        .lineLimit(3...6)
                        .font(.system(size: 16))
                        .padding(14)
                        .amoreGlass(radius: 18, thin: true)
                        .accessibilityIdentifier("theme.ai.input")

                    FlowChips(items: examples) { prompt = $0 }

                    if let errorText {
                        Label(errorText, systemImage: "exclamationmark.triangle.fill")
                            .font(.system(size: 14))
                            .foregroundStyle(ChatTheme.danger)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("theme.ai.error")
                    }

                    Button { generate() } label: {
                        HStack(spacing: 8) {
                            if generating { ProgressView().controlSize(.small) }
                            Image(systemName: "wand.and.stars")
                                .accessibilityHidden(true)
                            Text(generating ? "AI 正在生成…" : "让AI改主题")
                                .font(.system(size: 16, weight: .semibold))
                        }
                        .frame(maxWidth: .infinity, minHeight: 50)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(generating
                              || prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityIdentifier("theme.ai.generate")

                    Text("使用当前模型：\(controller.selectedModelName ?? "未配置模型")")
                        .font(.system(size: 12))
                        .foregroundStyle(AmoreThemed.isActive ? AmoreThemed.muted : ChatTheme.muted)
                }
                .padding(18)
            }
            .navigationTitle("让AI改主题")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }.disabled(generating)
                }
            }
        }
    }

    private func generate() {
        let request = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !request.isEmpty, !generating else { return }
        generating = true
        errorText = nil
        Task { @MainActor in
            defer { generating = false }
            do {
                let reply = try await controller.structuredReply(
                    systemPrompt: AICustomize.themeSystemPrompt,
                    userPrompt: request)
                let spec = try AICustomize.parseThemeSpec(reply)
                AIThemeStore.shared.save(spec)
                let applied = await ThemeManager.shared.applyDocument(
                    AICustomize.themeDocument(from: spec))
                guard applied else {
                    errorText = "主题已生成但应用失败，请在自定义主题区点它重试。"
                    return
                }
                onGenerated(spec.name)
                dismiss()
            } catch {
                errorText = error.localizedDescription
            }
        }
    }
}

/// 示例 chips：简单换行排布（两列网格够用，不引入流式布局复杂度）。
private struct FlowChips: View {
    let items: [String]
    var onTap: (String) -> Void

    var body: some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 8),
                            GridItem(.flexible(), spacing: 8)], spacing: 8) {
            ForEach(items, id: \.self) { item in
                Button { onTap(item) } label: {
                    Text(item)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(AmoreThemed.isActive ? AmoreThemed.text : ChatTheme.text)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, minHeight: 36)
                        .padding(.horizontal, 8)
                        .amoreGlass(radius: 999, thin: true, shadowRadius: 4)
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
    }
}
