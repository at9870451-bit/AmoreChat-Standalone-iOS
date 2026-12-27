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
                            } label: { Label("启用", systemImage: "checkmark") }.tint(AmorePink.isActive ? AmorePink.primary : .blue)
                        }
                    }
                }
            }
            .amorePinkSecondaryList()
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
            .amorePinkSecondaryList()
            .navigationTitle(value.name.isEmpty ? "新增人设" : "编辑人设")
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
            Stepper("世界书注入条数：\(value.worldBookCount)", value: $value.worldBookCount, in: 0...50)
            Text("只在本机已有会话中做有限关键词匹配，不请求服务器，也不上传记忆。")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}