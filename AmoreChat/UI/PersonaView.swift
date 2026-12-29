import SwiftUI

struct PersonaView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var store = ContextLibraryStore.shared
    @State private var editing: PersonaProfile?
    @State private var creating = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text("同时只启用一个人设；基础设置、提示词和记忆会作为独立系统上下文注入，不显示在聊天正文。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if store.library.personas.isEmpty {
                    ContentUnavailableView("还没有人设", systemImage: "person.crop.circle",
                                           description: Text("添加人设后，可分别设置基础信息、提示词与长期记忆。"))
                } else {
                    ForEach(store.library.personas) { persona in
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(persona.name.isEmpty ? "未命名人设" : persona.name).font(.headline)
                                if !persona.description.isEmpty {
                                    Text(persona.description).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                                }
                                Text("注入类型：\(persona.globalInjectionType.title)")
                                    .font(.caption2).foregroundStyle(.tertiary)
                            }
                            Spacer()
                            if store.library.selectedPersonaID == persona.id {
                                Image(systemName: "checkmark.circle.fill").foregroundStyle(.tint)
                            }
                        }
                        .contentShape(Rectangle())
                        .onTapGesture { editing = persona }
                        .swipeActions {
                            Button {
                                var library = store.library
                                if library.selectedPersonaID == persona.id { library.selectedPersonaID = nil }
                                library.personas.removeAll { $0.id == persona.id }
                                store.replace(library)
                            } label: { Label("删除", systemImage: "trash") }
                            Button {
                                var library = store.library
                                library.selectedPersonaID = library.selectedPersonaID == persona.id ? nil : persona.id
                                store.replace(library)
                            } label: { Label("启用", systemImage: "checkmark") }.tint(AmoreThemed.isActive ? AmoreThemed.primary : .blue)
                        }
                    }
                }
            }
            .navigationTitle("人设")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("完成") { dismiss() } }
                ToolbarItem(placement: .primaryAction) {
                    Button { creating = true } label: { Image(systemName: "plus") }
                        .accessibilityLabel("新增人设")
                }
            }
            .sheet(item: $editing) { persona in
                PersonaEditor(initial: persona) { saved in upsert(saved); editing = nil }
            }
            .sheet(isPresented: $creating) {
                PersonaEditor(initial: PersonaProfile()) { saved in upsert(saved); creating = false }
            }
        }
    }

    private func upsert(_ persona: PersonaProfile) {
        var library = store.library
        if let index = library.personas.firstIndex(where: { $0.id == persona.id }) {
            library.personas[index] = persona
        } else {
            library.personas.append(persona)
            library.selectedPersonaID = persona.id
        }
        store.replace(library)
    }
}

private struct PersonaEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State private var value: PersonaProfile
    @State private var tab = 0
    @State private var showingJSON = false
    @State private var importError = ""
    @State private var voices: [VoiceOption] = VoiceOption.localDefaults
    @State private var voiceNotice = ""
    @State private var voiceLoading = false
    let onSave: (PersonaProfile) -> Void

    init(initial: PersonaProfile, onSave: @escaping (PersonaProfile) -> Void) {
        _value = State(initialValue: initial)
        self.onSave = onSave
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("页面", selection: $tab) {
                    Text("基础设置").tag(0)
                    Text("提示词").tag(1)
                    Text("记忆").tag(2)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal).padding(.vertical, 8)
                Form {
                    if tab == 0 { basicTab } else if tab == 1 { promptTab } else { memoryTab }
                }
            }
            .navigationTitle(value.name.isEmpty ? "新增人设" : "编辑人设")
            .task { await loadVoices() }
            .sheet(isPresented: $showingJSON) {
                AnyDocumentPicker(onPick: { url in
                    showingJSON = false
                    do {
                        let scoped = url.startAccessingSecurityScopedResource()
                        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                        let text = try ContextFileReader.text(from: url)
                        guard let parsed = ContextJSON.persona(text) else {
                            importError = "不是可识别的角色卡 JSON。"; return
                        }
                        if !parsed.name.isEmpty { value.name = parsed.name }
                        if !parsed.description.isEmpty { value.description = parsed.description }
                        if !parsed.basic.isEmpty { value.basic = parsed.basic }
                        if !parsed.systemPrompt.isEmpty { value.systemPrompt = parsed.systemPrompt }
                        if !parsed.instruction.isEmpty { value.instruction = parsed.instruction }
                        importError = ""
                    } catch { importError = error.localizedDescription }
                }, onCancel: { showingJSON = false })
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        if value.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            value.name = "未命名人设"
                        }
                        onSave(value)
                    }
                }
            }
        }
    }

    @ViewBuilder private var basicTab: some View {
        Section("基础设置") {
            Button { showingJSON = true } label: {
                Label("导入角色卡 JSON", systemImage: "square.and.arrow.down")
            }
            if !importError.isEmpty { Text(importError).foregroundStyle(.red).font(.caption) }
            TextField("人设名称", text: $value.name)
            TextField("简介", text: $value.description, axis: .vertical).lineLimit(2...6)
            TextField("基础设定", text: $value.basic, axis: .vertical)
                .lineLimit(6...16)
        }
        Section("全局注入类型") {
            Picker("类型", selection: $value.globalInjectionType) {
                ForEach(GlobalInjectionType.allCases) { type in Text(type.title).tag(type) }
            }.pickerStyle(.segmented)
            Text(value.globalInjectionType == .auto ? "自动：不添加类型标签。" : "注入时标注为\(value.globalInjectionType.title)。")
                .font(.caption).foregroundStyle(.secondary)
        }
        Section("音色") {
            if voiceLoading {
                HStack(spacing: 8) { ProgressView().controlSize(.small); Text("正在加载音色…") }
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            Picker("人设音色", selection: Binding(
                get: { value.voiceId ?? "" },
                set: { id in
                    value.voiceId = id.isEmpty ? nil : id
                    value.voiceName = voices.first { $0.id == id }?.name
                })) {
                Text("未设置（用默认朗读）").tag("")
                ForEach(voices) { voice in
                    Text(voice.subtitle.isEmpty ? voice.name : "\(voice.name) · \(voice.subtitle)")
                        .tag(voice.id)
                }
                if let current = value.voiceId, !current.isEmpty,
                   !voices.contains(where: { $0.id == current }) {
                    Text(value.voiceName ?? current).tag(current)
                }
            }
            if let selected = voices.first(where: { $0.id == value.voiceId }),
               let preview = selected.previewUrl, !preview.isEmpty {
                Button {
                    Task {
                        do { try await VoicePlayer.shared.playPreview(url: preview) }
                        catch { voiceNotice = error.localizedDescription }
                    }
                } label: { Label("试听音色", systemImage: "play.circle") }
            }
            if !voiceNotice.isEmpty {
                Text(voiceNotice).font(.caption).foregroundStyle(.secondary)
            }
            Text("回复朗读与主动语音将按此音色合成；接口未上线时使用本地默认音色。")
                .font(.caption).foregroundStyle(.secondary)
        }
        Section("主动输出") {
            Toggle("主动语音", isOn: $value.proactiveVoiceEnabled)
            if value.proactiveVoiceEnabled {
                Picker("语音频率", selection: $value.voiceFrequency) {
                    ForEach(ProactiveFrequency.allCases) { Text($0.title).tag($0) }
                }.pickerStyle(.segmented)
            }
            Toggle("主动图片", isOn: $value.proactiveImageEnabled)
            if value.proactiveImageEnabled {
                Picker("图片频率", selection: $value.imageFrequency) {
                    ForEach(ProactiveFrequency.allCases) { Text($0.title).tag($0) }
                }.pickerStyle(.segmented)
            }
            Text("开启后聊天回复会按频率自动播放语音 / 附带图片；模型或接口不支持时中文提示并保留文字回复。")
                .font(.caption).foregroundStyle(.secondary)
        }
        Section("人设引擎") {
            Toggle("活人感 + 记忆引擎", isOn: Binding(
                get: { PersonaEngine.isEnabled },
                set: { PersonaEngine.isEnabled = $0 }))
                .accessibilityIdentifier("persona.engine.toggle")
            Text("默认开启。开启后用压缩短版核心（口语半截话、句长不均、具体动作、记仇记恩翻旧账）替换旧内置人设提示词，每轮只带关键记忆条（本地提取承诺/欠债/恩怨/称呼/选择，上限 20 条）+ 最近 12 条历史，省 token、响应更快，流式不变；世界书启用条目不丢弃、按相关性排序注入。假微信、笔记与自主模式共用同一引擎。关闭后恢复旧内置提示词与全历史。")
                .font(.caption).foregroundStyle(.secondary)
        }
        Section("自主模式") {
            Toggle("自主模式", isOn: $value.autonomousEnabled)
                .accessibilityIdentifier("persona.autonomous.toggle")
            if value.autonomousEnabled {
                Picker("生成间隔", selection: $value.autonomousInterval) {
                    Text("每 1 小时").tag(1.0)
                    Text("每 3 小时").tag(3.0)
                    Text("每 6 小时").tag(6.0)
                    Text("每 12 小时").tag(12.0)
                    Text("每天").tag(24.0)
                }
                .accessibilityIdentifier("persona.autonomous.interval")
            }
            Text("开启后主人离线没对话时，人设也会按间隔循环调用当前模型，真写笔记 / 日记 / 假微信消息 / 动态存进小手机（带人设上下文与最近聊天记忆，不重复）。App 打开时定时循环并补跑错过的轮次（最多补 3 轮防刷额度）；iOS 后台由系统调度不保证准时：已加后台刷新+后台处理双任务尽力真调当前模型（服务器模型/自有 API 都可），请在设置 → 后台 App 刷新确认开启；错过的轮次打开 App 时补跑。生成失败会中文提示可重试，不会用模板冒充。")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func loadVoices() async {
        voiceLoading = true
        let result = await BackendExtrasClient.fetchVoices(token: nil)
        voices = result.voices
        voiceNotice = result.notice ?? ""
        voiceLoading = false
    }

    @ViewBuilder private var promptTab: some View {
        Section("系统提示词") {
            TextField("系统提示词", text: $value.systemPrompt, axis: .vertical)
                .lineLimit(5...18)
        }
        Section("独立对话") {
            Toggle("独立对话系统提示", isOn: $value.independentEnabled)
            TextField("独立对话系统提示词", text: $value.independentPrompt, axis: .vertical)
                .lineLimit(4...14).disabled(!value.independentEnabled)
            Toggle("独立对话指令注入", isOn: $value.instructionEnabled)
            TextField("指令", text: $value.instruction, axis: .vertical)
                .lineLimit(4...14).disabled(!value.instructionEnabled)
        }
        Section {
            Toggle("追加当前时间", isOn: $value.appendTime)
        }
    }

    @ViewBuilder private var memoryTab: some View {
        Section("长期记忆") {
            Toggle("使用长期记忆", isOn: $value.memoryEnabled)
            Toggle("允许回忆过去对话", isOn: $value.recallPast)
                .disabled(!value.memoryEnabled)
            Stepper("记忆注入条数：\(value.memoryCount)", value: $value.memoryCount, in: 0...50)
            Text("世界书：启用的全部注入（常驻条目每轮必进，关键词条目命中即进），不按条数截断。")
                .font(.caption).foregroundStyle(.secondary)
            Text("只在本机已有会话中做有限关键词匹配，不请求服务器，也不上传记忆。")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}