import FamilyControls
import SwiftUI

struct PersonaView: View {
    /// 本机会话（记忆网建图用）；默认空兼容旧调用。
    var sessions: [ChatSession] = []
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
                                AppLockCardState.shared.reconcileAuthorization()
                            } label: { Label("删除", systemImage: "trash") }
                            Button {
                                var library = store.library
                                library.selectedPersonaID = library.selectedPersonaID == persona.id ? nil : persona.id
                                store.replace(library)
                                AppLockCardState.shared.reconcileAuthorization()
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
                PersonaEditor(initial: persona, sessions: sessions) { saved in upsert(saved); editing = nil }
            }
            .sheet(isPresented: $creating) {
                PersonaEditor(initial: PersonaProfile(), sessions: sessions) { saved in upsert(saved); creating = false }
            }
        }
    }

    private func upsert(_ persona: PersonaProfile) {
        var library = store.library
        if let index = library.personas.firstIndex(where: { $0.id == persona.id }) {
            var merged = persona
            // 编辑期间自主/朋友圈新写的日记动态不能被打开时的旧快照冲掉：按 id 并集、新者胜。
            var byID: [UUID: PhoneDiaryEntry] = [:]
            for e in (persona.phoneEntries ?? []) + (library.personas[index].phoneEntries ?? []) {
                if let old = byID[e.id], old.updatedAt >= e.updatedAt { continue }
                byID[e.id] = e
            }
            merged.phoneEntries = byID.values.sorted { $0.createdAt > $1.createdAt }.prefix(60).map { $0 }
            library.personas[index] = merged
        } else {
            library.personas.append(persona)
            library.selectedPersonaID = persona.id
        }
        store.replace(library)
        AppLockCardState.shared.reconcileAuthorization()
    }

}

private struct PersonaEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State private var value: PersonaProfile
    @State private var engineEnabled = PersonaEngine.isEnabled
    @State private var tab = 0
    @State private var showingJSON = false
    @State private var importError = ""
    @State private var voices: [VoiceOption] = VoiceOption.localDefaults
    @State private var voiceNotice = ""
    @State private var voiceLoading = false
    @ObservedObject private var screenTime = ScreenTimeLockService.shared
    @State private var showingWhitelistPicker = false
    let sessions: [ChatSession]
    let onSave: (PersonaProfile) -> Void

    init(initial: PersonaProfile, sessions: [ChatSession] = [],
         onSave: @escaping (PersonaProfile) -> Void) {
        _value = State(initialValue: initial)
        _engineEnabled = State(initialValue: PersonaEngine.isEnabled)
        self.sessions = sessions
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
                        PersonaEngine.isEnabled = engineEnabled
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
            Text("主动语音关闭后，该人设只回文字：不回语音条、也不自动朗读（手动点朗读仍可用），不受设置里「AI 每条回复回语音条」影响。开启后按频率自动播放语音；主动图片同理。模型或接口不支持时中文提示并保留文字回复。")
                .font(.caption).foregroundStyle(.secondary)
        }
        Section("人设引擎") {
            Toggle("活人感 + 记忆引擎", isOn: $engineEnabled)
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
                Stepper(value: Binding(
                    get: { value.autonomousInterval * 60 },
                    set: { value.autonomousInterval = $0 / 60 }),
                        in: 5...(60 * 24 * 7), step: 5) {
                    Text("自定义生成间隔：\(Self.intervalText(minutes: value.autonomousInterval * 60))")
                }
                .accessibilityIdentifier("persona.autonomous.interval.custom")
            }
            Toggle("会话自主聊天", isOn: $value.chatAutonomousEnabled)
                .accessibilityIdentifier("persona.autonomous.chat.toggle")
            if value.chatAutonomousEnabled {
                Picker("聊天频率", selection: $value.chatAutonomousInterval) {
                    Text("每 15 分钟").tag(15.0)
                    Text("每 30 分钟").tag(30.0)
                    Text("每 1 小时").tag(60.0)
                    Text("每 3 小时").tag(180.0)
                    Text("每 6 小时").tag(360.0)
                }
                .accessibilityIdentifier("persona.autonomous.chat.interval")
                Stepper(value: Binding(
                    get: { value.chatAutonomousInterval },
                    set: { value.chatAutonomousInterval = $0 }),
                        in: 1...(60 * 24 * 7), step: 1) {
                    Text("自定义聊天频率：\(Self.intervalText(minutes: value.chatAutonomousInterval))")
                }
                .accessibilityIdentifier("persona.autonomous.chat.interval.custom")
            }
            Text("会话自主聊天开启后，TA 会按频率在当前会话主动发一条消息（真调当前模型，可能消耗额度；你正在聊天生成时不打断，错过不补刷）。只有当前选中人设会运行；会话自主聊天只在 App 打开时检查，后台只跑小手机自主。")
                .font(.caption).foregroundStyle(.secondary)
            Text("开启后主人离线没对话时，人设也会按间隔循环调用当前模型，真写笔记 / 日记 / 假微信消息 / 动态存进小手机（带人设上下文与最近聊天记忆，不重复）。App 打开时定时循环并补跑错过的轮次（最多补 3 轮防刷额度）；iOS 后台由系统调度不保证准时：已加后台刷新+后台处理双任务尽力真调当前模型（服务器模型/自有 API 都可），请在设置 → 后台 App 刷新确认开启；错过的轮次打开 App 时补跑。生成失败会中文提示可重试，不会用模板冒充。")
                .font(.caption).foregroundStyle(.secondary)
        }
        appLockSection
    }

    static func intervalText(minutes: Double) -> String {
        let total = Int(minutes.rounded())
        if total < 60 { return "每 \(total) 分钟" }
        if total % (60 * 24) == 0 { return "每 \(total / (60 * 24)) 天" }
        if total % 60 == 0 { return "每 \(total / 60) 小时" }
        return "每 \(total / 60) 小时 \(total % 60) 分钟"
    }

    @ViewBuilder private var appLockSection: some View {
        Section("锁手机") {
            Toggle("给 AI 锁手机权利", isOn: $value.appLockEnabled)
                .accessibilityIdentifier("persona.appLock.toggle")
                .onChange(of: value.appLockEnabled) { _, on in
                    // 打开权利即请求屏幕时间授权：系统弹窗确认后，
                    // 设置 → AmoreChat 才出现「屏幕时间访问限制」开关；
                    // 没点授权/签名没带 family-controls 时设置里不会有这一行。
                    if on && !screenTime.isAuthorized {
                        Task { await screenTime.requestAuthorization() }
                    }
                }
            Text("打开只是把权利给 AI，不会马上锁。锁不锁由 AI 按人设和当下情况自己决定，"
                + "AI 决定锁时才出锁卡并盾住其他应用（10 分钟自动解开并清盾）。")
                .font(.caption).foregroundStyle(.secondary)
            Text(screenTime.statusText)
                .font(.caption).foregroundStyle(.secondary)
                .accessibilityIdentifier("persona.screenTime.status")
            if let error = screenTime.lastError {
                Text(error).font(.caption).foregroundStyle(.red)
            }
            if !screenTime.isAuthorized {
                Button {
                    Task { await screenTime.requestAuthorization() }
                } label: {
                    Label("授权屏幕时间（真锁其他应用）", systemImage: "hourglass")
                }
                .accessibilityIdentifier("persona.screenTime.authorize")
                Text("设置里没这一行是还没授权成功：点后系统弹窗确认（Face ID/密码），成功后设置里才出现「屏幕时间访问限制」开关。"
                    + "前提是签名带 family-controls 权限，没带会授权失败并显示原因。")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                Button {
                    showingWhitelistPicker = true
                } label: {
                    Label("锁定期白名单（仍可用的应用）", systemImage: "checkmark.shield")
                }
                .accessibilityIdentifier("persona.screenTime.whitelist")
                Text("默认盾住全部其他应用；在这里勾的应用锁定期仍可用"
                    + "（电话、设置等系统应用本就盾不了）。勾选只给系统令牌，AmoreChat 读不到应用名。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if value.appLockEnabled && screenTime.isAuthorized {
                Text("已授权。保存并启用该人设后，AI 想锁时会在回复里决定并出卡上盾；不想锁就不会锁。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            NavigationLink {
                OtherAppPresenceView()
            } label: {
                Label("检测其他应用", systemImage: "app.badge.checkmark")
            }
            .accessibilityIdentifier("persona.otherApps.open")
            Text("读不到其他应用的后台进程/是否在线。点进去可看已安装检测，并用快捷指令自动化回传打开了哪个应用。")
                .font(.caption).foregroundStyle(.secondary)
        }
        .familyActivityPicker(isPresented: $showingWhitelistPicker,
                              selection: $screenTime.whitelist)
        .onAppear { screenTime.refreshStatus() }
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
        Section("记忆网") {
            NavigationLink {
                MemoryGraphView(personaName: value.name, sessions: sessions, personaID: value.id, memoryEnabled: value.memoryEnabled)
            } label: {
                Label("打开记忆网图", systemImage: "point.3.connected.trianglepath.dotted")
            }
            .accessibilityIdentifier("persona.memoryGraph.open")
            Text("关键记忆与高频主题织成节点关系图（HTML 实现，可拖动、搜索、导出图片、分享发出去）。聊天时与当前话题相关的子图会随内置提示词发送给模型按图回忆。")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}