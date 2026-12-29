import SwiftUI
import UIKit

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
                                syncAppReturn()
                            } label: { Label("删除", systemImage: "trash") }
                            Button {
                                var library = store.library
                                library.selectedPersonaID = library.selectedPersonaID == persona.id ? nil : persona.id
                                store.replace(library)
                                syncAppReturn()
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
            library.personas[index] = persona
        } else {
            library.personas.append(persona)
            library.selectedPersonaID = persona.id
        }
        store.replace(library)
        syncAppReturn()
    }

    private func syncAppReturn() {
        let persona = store.library.selectedPersona
        AppReturnService.shared.syncWithPersonaLock(enabled: persona?.appLockEnabled ?? false,
                                                    whitelist: persona?.appLockWhitelist ?? [])
        AppReturnNotifyService.shared.syncWithPersonaLock(
            enabled: persona?.appLockEnabled ?? false,
            whitelist: persona?.appLockWhitelist ?? [],
            personaName: persona?.name ?? "TA",
            privateBounceAvailable: AppReturnService.shared.running
                && !AppReturnService.shared.permissionProbeFailed)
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
    @State private var appLockStepsCopied = false
    @State private var customWhitelistID = ""
    @ObservedObject private var appReturn = AppReturnService.shared
    @ObservedObject private var appReturnNotify = AppReturnNotifyService.shared

    /// 锁其他 App 的快捷指令自动化步骤（显示与复制共用一份）。
    static let appLockShortcutSteps = """
    1. 打开「快捷指令」→ 底部「自动化」→ 右上角 + →「App」
    2. 选「已打开」，点「选取」勾选要锁的其他 App（不要勾 AmoreChat），完成
    3. 选「立即运行」，关掉「运行时通知」，下一步
    4. 点「新建空白自动化」→「添加操作」→ 搜索「回到 AmoreChat」选它（或搜「打开 App」选 AmoreChat）
    5. 完成。之后打开被勾选的 App 会自动回到 AmoreChat
    """
    static let whitelistApps: [(name: String, id: String)] = [
        ("微信", "com.tencent.xin"), ("QQ", "com.tencent.mqq"), ("支付宝", "com.alipay.iphoneclient"),
        ("淘宝", "com.taobao.taobao4iphone"), ("抖音", "com.ss.iphone.ugc.Aweme"),
        ("小红书", "com.xingin.discover"), ("哔哩哔哩", "tv.danmaku.bilianime"),
        ("微博", "com.sina.weibo"), ("知乎", "com.zhihu.ios"), ("拼多多", "com.xunmeng.pinduoduo"),
        ("京东", "com.360buy.jdmobile"), ("美团", "com.meituan.imeituan"), ("饿了么", "me.ele.ios.eleme"),
        ("高德地图", "com.autonavi.amap"), ("百度地图", "com.baidu.map"), ("滴滴", "com.xiaojukeji.didi"),
        ("QQ音乐", "com.tencent.QQMusic"), ("网易云音乐", "com.netease.cloudmusic"),
        ("Telegram", "ph.telegra.Telegraph"), ("WhatsApp", "net.whatsapp.WhatsApp"),
        ("X", "com.atebits.Tweetie2"), ("YouTube", "com.google.ios.youtube"),
        ("Chrome", "com.google.chrome.ios"), ("Gmail", "com.google.Gmail"),
        ("Safari", "com.apple.mobilesafari"), ("照片", "com.apple.mobileslideshow"),
        ("相机", "com.apple.camera"), ("设置", "com.apple.Preferences"),
        ("电话", "com.apple.mobilephone"), ("信息", "com.apple.MobileSMS"),
        ("邮件", "com.apple.mobilemail"), ("地图", "com.apple.Maps"), ("音乐", "com.apple.Music"),
        ("时钟", "com.apple.mobiletimer"), ("备忘录", "com.apple.mobilenotes"),
        ("快捷指令", "com.apple.shortcuts"), ("App Store", "com.apple.AppStore"),
        ("文件", "com.apple.DocumentsApp"), ("日历", "com.apple.mobilecal"),
        ("天气", "com.apple.weather"), ("钱包", "com.apple.Passbook"), ("健康", "com.apple.Health"),
    ]
    let sessions: [ChatSession]
    let onSave: (PersonaProfile) -> Void

    init(initial: PersonaProfile, sessions: [ChatSession] = [],
         onSave: @escaping (PersonaProfile) -> Void) {
        _value = State(initialValue: initial)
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
            }
            Text("会话自主聊天开启后，TA 会按频率在当前会话主动发一条消息（真调当前模型，可能消耗额度；你正在聊天生成时不打断，App 打开时检查，错过不补刷）。")
                .font(.caption).foregroundStyle(.secondary)
            Text("开启后主人离线没对话时，人设也会按间隔循环调用当前模型，真写笔记 / 日记 / 假微信消息 / 动态存进小手机（带人设上下文与最近聊天记忆，不重复）。App 打开时定时循环并补跑错过的轮次（最多补 3 轮防刷额度）；iOS 后台由系统调度不保证准时：已加后台刷新+后台处理双任务尽力真调当前模型（服务器模型/自有 API 都可），请在设置 → 后台 App 刷新确认开启；错过的轮次打开 App 时补跑。生成失败会中文提示可重试，不会用模板冒充。")
                .font(.caption).foregroundStyle(.secondary)
        }
        appLockSection
    }

    @ViewBuilder private var appLockSection: some View {
        Section("锁其他 App") {
            Toggle("锁其他 App", isOn: $value.appLockEnabled)
                .accessibilityIdentifier("persona.appLock.toggle")
            if value.appLockEnabled {
                Text("能打开的 App（勾选白名单，不勾的打开就弹回 AmoreChat；一个都不勾=除 AmoreChat 外全锁）：")
                    .font(.caption).foregroundStyle(.secondary)
                ForEach(Self.whitelistApps, id: \.id) { app in
                    Toggle(app.name, isOn: Binding(
                        get: { value.appLockWhitelist.contains(app.id) },
                        set: { on in
                            if on { if !value.appLockWhitelist.contains(app.id) { value.appLockWhitelist.append(app.id) } }
                            else { value.appLockWhitelist.removeAll { $0 == app.id } }
                        }))
                }
                ForEach(value.appLockWhitelist.filter { id in !Self.whitelistApps.contains { $0.id == id } }, id: \.self) { id in
                    HStack { Text(id).font(.caption); Spacer()
                        Button("移除") { value.appLockWhitelist.removeAll { $0 == id } } }
                }
                HStack {
                    TextField("自定义 Bundle ID，如 com.tencent.xin", text: $customWhitelistID)
                        .autocorrectionDisabled().textInputAutocapitalization(.never)
                    Button("添加") {
                        let id = customWhitelistID.trimmingCharacters(in: .whitespaces)
                        if !id.isEmpty && !value.appLockWhitelist.contains(id) { value.appLockWhitelist.append(id) }
                        customWhitelistID = ""
                    }
                }
                Text("白名单靠私有 API 识别前台 App 才生效（需全能签注入权限）；没注入时 B 方案通知弹回兜底（免权限，切到其他 App 约 1 秒弹通知点横幅回来，但通知分不清打开了哪个 App，打开白名单 App 也会弹），快捷指令兜底只能按你建自动化时勾选的 App 锁，白名单不自动同步过去。私有弹回可用且勾了白名单时 B 方案自动关，避免误报。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if value.appLockEnabled {
                Text("保存并启用该人设后生效：打开其他 App 约 1 秒自动弹回 AmoreChat（回主屏幕不弹，息屏不弹）。")
                    .font(.caption).foregroundStyle(.secondary)
                if appReturnNotify.isEnabled {
                    Text("B 方案通知弹回已启用（免权限，无需导入 entitlements）：切到其他 App 约 1 秒弹通知，点横幅回到 AmoreChat；签名勾「时间敏感通知」可穿透专注模式。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if appReturn.running && !appReturn.permissionProbeFailed {
                    Text("弹回服务运行中。")
                        .font(.caption).foregroundStyle(.secondary)
                } else if appReturn.running && appReturn.permissionProbeFailed {
                    Text("私有权限可能未生效：请用全能签签名时导入 docs/app-return-signing/app-return-entitlements.plist（三个 launchapplications 键）后重装；或用下面快捷指令兜底。")
                        .font(.caption).foregroundStyle(.orange)
                } else {
                    Text("尚未运行：保存并启用该人设后启动。签名需全能签注入私有权限（见 docs/app-return-signing/README.md），普通签名不弹回，可用下面快捷指令兜底。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Text("快捷指令兜底（没注入权限时）：按下面步骤建一次自动化（只能你手动建，App 不能代建）：")
                    .font(.caption).foregroundStyle(.secondary)
                Text(Self.appLockShortcutSteps)
                    .font(.caption).foregroundStyle(.secondary)
                Button("打开快捷指令") {
                    // 建自动化期间临时放行，别被弹回打断。
                    AppReturnService.shared.allowExit(for: 300)
                    if let url = URL(string: "shortcuts://") {
                        UIApplication.shared.open(url) { ok in
                            if !ok, let settings = URL(string: UIApplication.openSettingsURLString) {
                                UIApplication.shared.open(settings)
                            }
                        }
                    }
                }
                .accessibilityIdentifier("persona.appLock.openShortcuts")
                Button(appLockStepsCopied ? "已复制步骤" : "复制步骤") {
                    UIPasteboard.general.string = Self.appLockShortcutSteps
                    appLockStepsCopied = true
                }
                .accessibilityIdentifier("persona.appLock.copySteps")
                Text("不想锁了：关掉上面开关并保存即停弹回（B 方案通知一并停）；快捷指令自动化在快捷指令 → 自动化里删掉或关「立即运行」。B 方案通知需已授权通知。")
                    .font(.caption).foregroundStyle(.secondary)
            }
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
        Section("记忆网") {
            NavigationLink {
                MemoryGraphView(personaName: value.name, sessions: sessions)
            } label: {
                Label("打开记忆网图", systemImage: "point.3.connected.trianglepath.dotted")
            }
            .accessibilityIdentifier("persona.memoryGraph.open")
            Text("关键记忆与高频主题织成节点关系图（HTML 实现，可拖动、搜索、导出图片、分享发出去）。聊天时与当前话题相关的子图会随内置提示词发送给模型按图回忆。")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}