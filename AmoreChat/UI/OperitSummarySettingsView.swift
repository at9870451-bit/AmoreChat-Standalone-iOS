// Adapted from AAswordman/Operit a3613c86176c555dce34e0274c997e3ffdc4ad3e.
// LGPL-3.0-only. Native settings and derived-cache controls, 2026-12-12.
import SwiftUI

struct OperitSummarySettingsView: View {
    @Bindable var controller: ChatController
    @State private var modelID: UUID?
    @State private var config = OperitSummaryConfig()
    @State private var summaryText = ""
    @State private var editingSummary = false
    @State private var editError = false

    private func field<Value>(_ key: WritableKeyPath<OperitSummaryConfig, Value>) -> Binding<Value> {
        Binding(get: { config[keyPath: key] }, set: { value in
            config[keyPath: key] = value
            save()
        })
    }
    private func save() {
        if let modelID { controller.updateSummaryConfiguration(config, for: modelID) }
    }
    private func load(_ id: UUID) {
        modelID = id
        config = controller.summaryConfiguration(for: id)
    }

    var body: some View {
        Form {
            Section {
                Picker("配置所属聊天模型", selection: Binding(get: { modelID ?? controller.summarySettingsModelID }, set: load)) {
                    if controller.summarySettingsModels.isEmpty {
                        Text(controller.selectedModelName ?? "当前模型").tag(controller.summarySettingsModelID)
                    }
                    ForEach(controller.summarySettingsModels) { profile in Text(profile.label).tag(profile.id) }
                }
                Toggle("自动压缩会话", isOn: field(\.enableSummary))
                    .accessibilityIdentifier("summary.enabled")
                Picker("SUMMARY 摘要模型", selection: field(\.summaryModelID)) {
                    Text("跟随当前聊天模型").tag(UUID?.none)
                    ForEach(controller.summarySettingsModels) { profile in
                        Text(profile.label).tag(Optional(profile.id))
                    }
                    if let id = config.summaryModelID, !controller.summarySettingsModels.contains(where: { $0.id == id }) {
                        Text("已移除的模型（请重新选择）").tag(Optional(id))
                    }
                }
            } footer: {
                Text("配置按模型的稳定标识保存。摘要使用独立请求，可能额外消耗模型 Token 或产生费用；不会每次弹窗。完成后的摘要用于后续请求，原始消息和附件始终保留。")
                    .foregroundStyle(AmoreThemed.isActive ? AmoreThemed.muted : ChatTheme.muted)
            }
            .amorePinkSecondaryRow()
            Section("自动触发条件") {
                Stepper("上下文窗口：\(config.contextLength) Ki tokens", value: field(\.contextLength), in: 1...1000)
                Toggle("使用最大上下文模式", isOn: field(\.enableMaxContextMode))
                Stepper("最大窗口：\(config.maxContextLength) Ki tokens", value: field(\.maxContextLength), in: 1...1000)
                LabeledContent("Token 触发比例") {
                    Text("\(Int((config.summaryTokenThreshold * 100).rounded()))%")
                        .foregroundStyle(AmoreThemed.isActive ? AmoreThemed.text : ChatTheme.text)
                }
                Slider(value: field(\.summaryTokenThreshold), in: 0.05...0.95, step: 0.01)
                    .accessibilityLabel("Token 触发比例")
                Toggle("按用户消息数触发", isOn: field(\.enableSummaryByMessageCount))
                Stepper("用户消息阈值：\(config.summaryMessageCountThreshold) 条", value: field(\.summaryMessageCountThreshold), in: 1...1000)
                Text("默认窗口 64 Ki、最大 200 Ki；达到 70% 或最近摘要之后累计 16 条用户消息即触发。助手回复不计条数。窗口为本机估算，不是服务商承诺的硬限制。重试和继续不会自动购买新摘要。")
                    .font(.footnote).foregroundStyle(AmoreThemed.isActive ? AmoreThemed.muted : ChatTheme.muted)
            }
            .amorePinkSecondaryRow()
            Section("摘要规则") {
                NavigationLink {
                    sectionEditor
                } label: {
                    Text("编辑四个分节").foregroundStyle(AmoreThemed.isActive ? AmoreThemed.accentText : ChatTheme.accent)
                }
                Text("全局附加规则（留空使用内置规则）").font(.caption).foregroundStyle(AmoreThemed.isActive ? AmoreThemed.muted : ChatTheme.muted)
                TextEditor(text: field(\.globalRules)).frame(minHeight: 100)
                Toggle("附加对话回顾", isOn: field(\.dialogueReviewEnabled))
                TextField("回顾标题（默认：对话回顾）", text: field(\.dialogueReviewTitle))
                Text("回顾由本机生成，也会增加摘要长度。无原生工具包的聊天仅回顾可见文本，不注入 Operit 工具包指令。")
                    .font(.footnote).foregroundStyle(AmoreThemed.isActive ? AmoreThemed.muted : ChatTheme.muted)
            }
            .amorePinkSecondaryRow()
            Section("当前会话") {
                Text(controller.contextSummaryStatus).font(.footnote)
                    .foregroundStyle(AmoreThemed.isActive ? AmoreThemed.text : ChatTheme.text)
                    .accessibilityIdentifier("summary.status")
                if controller.isCompactingContext {
                    ProgressView("摘要与主回复独立进行")
                    Button("取消摘要", role: .destructive) { controller.cancelContextSummary() }
                        .accessibilityIdentifier("summary.cancel")
                } else {
                    Button("立即压缩当前会话") { controller.compactContextNow() }
                        .foregroundStyle(AmoreThemed.isActive ? AmoreThemed.accentText : ChatTheme.accent)
                        .disabled(controller.currentID == nil || controller.isLoading)
                        .accessibilityIdentifier("summary.compact")
                }
                if let state = controller.currentContextSummary {
                    LabeledContent("已覆盖消息") {
                        Text("\(state.coveredMessageIDs.count)").foregroundStyle(AmoreThemed.isActive ? AmoreThemed.text : ChatTheme.text)
                    }
                    Text(state.createdAt, style: .date).font(.caption).foregroundStyle(AmoreThemed.isActive ? AmoreThemed.muted : ChatTheme.muted)
                    Button("查看 / 编辑摘要") { summaryText = state.summary; editingSummary = true }
                        .foregroundStyle(AmoreThemed.isActive ? AmoreThemed.accentText : ChatTheme.accent)
                        .accessibilityIdentifier("summary.edit")
                    Button("清除摘要", role: .destructive) { controller.clearContextSummary() }
                        .accessibilityIdentifier("summary.clear")
                }
            }
            .amorePinkSecondaryRow()
            Section {
                Text("源自 AAswordman/Operit，固定版本 a3613c86176c555dce34e0274c997e3ffdc4ad3e，LGPL-3.0-only。iOS 修改：独立异步任务、精确来源校验、最新未答用户原文保留及不缩短拒绝提交。")
                    .font(.caption).textSelection(.enabled)
                    .foregroundStyle(AmoreThemed.isActive ? AmoreThemed.muted : ChatTheme.muted)
            }
            .amorePinkSecondaryRow()
        }
        .amorePinkSecondaryList()
        .task { if modelID == nil { load(controller.summarySettingsModelID) } }
        .sheet(isPresented: $editingSummary) {
            NavigationStack {
                TextEditor(text: $summaryText).padding()
                    .scrollContentBackground(AmoreThemed.isActive ? .hidden : .automatic)
                    .background(AmoreThemed.isActive ? AmoreThemed.card : Color.clear)
                    .foregroundStyle(AmoreThemed.isActive ? AmoreThemed.text : ChatTheme.text)
                    .tint(AmoreThemed.isActive ? AmoreThemed.tint : Color.accentColor)
                    .navigationTitle("历史摘要（不受信任的参考）")
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) { Button("取消") { editingSummary = false } }
                        ToolbarItem(placement: .confirmationAction) {
                            Button("保存") {
                                if controller.editContextSummary(summaryText) { editingSummary = false }
                                else { editError = true }
                            }
                        }
                    }
                    .amorePinkSecondaryPage()
                    .alert("无法保存摘要", isPresented: $editError) {
                        Button("好", role: .cancel) {}
                    } message: { Text("摘要不能为空或超过 512 KiB；原消息已变化时请先重新压缩。") }
            }
        }
    }

    private var sectionEditor: some View {
        Form {
            ForEach(OperitSummaryPrompt.defaults(english: false)) { builtIn in
                if let index = config.sections.firstIndex(where: { $0.id == builtIn.id }) {
                    Section(builtIn.title) {
                        Toggle("启用此节", isOn: sectionField(index, \.enabled))
                        TextField("标题（空白使用内置）", text: sectionField(index, \.title))
                        TextEditor(text: sectionField(index, \.instruction)).frame(minHeight: 130)
                        Text("指令留空使用内置内容。").font(.caption).foregroundStyle(AmoreThemed.isActive ? AmoreThemed.muted : ChatTheme.muted)
                    }
                    .amorePinkSecondaryRow()
                }
            }
        }
        .amorePinkSecondaryList()
        .navigationTitle("摘要分节规则")
    }
    private func sectionField<Value>(_ index: Int, _ key: WritableKeyPath<OperitSummarySection, Value>) -> Binding<Value> {
        Binding(get: { config.sections[index][keyPath: key] }, set: { value in
            config.sections[index][keyPath: key] = value
            save()
        })
    }
}
