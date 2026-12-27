// Adapted from Operit ThemeSettingsContentEditor / ThemeEditorSession, LGPL-3.0-only.
// a3613c86176c555dce34e0274c997e3ffdc4ad3e; modified for native iOS 2026-12-12.
import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

@MainActor struct OperitThemeEditor: View {
    enum Tab: String, CaseIterable, Identifiable {
        case basic = "基础", background = "背景", chat = "聊天", input = "输入", interface = "界面"
        var id: String { rawValue }
        var key: String {
            switch self { case .basic: "basic"; case .background: "background"; case .chat: "chat"; case .input: "input"; case .interface: "interface" }
        }
    }
    enum Destination { case close, gallery, json, target(String) }
    struct ImportTicket: Equatable {
        let id = UUID()
        let session: UUID
        let scope: String
        let target: String
        let key: String
    }
    @Environment(\.dismiss) private var dismiss
    @State private var draft = OperitThemeDraft(.object([:]))
    @State private var session = UUID()
    @State private var scope = ""
    @State private var target = ""
    @State private var alive = false
    @State private var tab = Tab.basic
    @State private var pending: Destination?
    @State private var confirmExit = false
    @State private var gallery = false
    @State private var json = false
    @State private var licenses = false
    @State private var saving = false
    @State private var saveGeneration = 0
    @State private var message = ""
    @State private var staged = Set<String>()
    @State private var ticket: ImportTicket?
    @State private var picked: PhotosPickerItem?
    @State private var photos = false
    @State private var files = false
    @State private var cropRequest: OperitCropRequest?
    private var manager: ThemeManager { .shared }
    private var values: Binding<OperitThemeValues> { Binding(get: { draft.values }, set: { draft.values = $0 }) }
    private var targetID: String? { target.isEmpty ? nil : target }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                targetPicker.padding(.horizontal).padding(.top, 6)
                tabs
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(spacing: 16) {
                            Color.clear.frame(height: 1).id("start")
                            OperitThemePreview(document: draft.document)
                            OperitThemeFields(tab: tab, values: values, onResource: beginImport)
                        }.padding(16)
                    }
                    .accessibilityIdentifier("operit.theme.content")
                    .scrollDismissesKeyboard(.interactively)
                    .onChange(of: tab) { _, _ in proxy.scrollTo("start", anchor: .top) }
                }
                if !message.isEmpty { Text(message).font(.footnote).foregroundStyle(.secondary).padding(.horizontal) }
                HStack {
                    Button("重置草稿") { draft.reset(); message = "重置将在保存后生效" }.accessibilityIdentifier("operit.theme.reset")
                    Spacer()
                    Button("保存草稿") {
                        message = manager.saveTargetDraft(draft.document, target: targetID, scope: scope) ? "草稿已保存在本机，尚未应用" : (manager.lastError ?? "保存失败")
                    }.accessibilityIdentifier("operit.theme.draft")
                    Button("保存并应用") { Task { _ = await save() } }
                        .buttonStyle(.borderedProminent).accessibilityIdentifier("operit.theme.apply")
                        .accessibilityValue(saving ? "保存中" : "完成\(saveGeneration)")
                }.font(.subheadline).padding(12).background(.regularMaterial).disabled(saving || scope != manager.resourceScope)
            }
            .background(AmorePink.isActive ? AmorePink.sheetBackground : Color(uiColor: .systemGroupedBackground))
            .navigationTitle("主题中心").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("关闭") { navigate(.close) }.accessibilityIdentifier("operit.theme.close") }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button("云主题与收藏", systemImage: "cloud") { navigate(.gallery) }
                            .accessibilityIdentifier("operit.theme.menu.gallery")
                        Button("JSON 高级编辑", systemImage: "curlybraces") { json = true }
                            .accessibilityIdentifier("operit.theme.menu.json")
                        Button("开源许可与来源", systemImage: "doc.text") { licenses = true }
                            .accessibilityIdentifier("operit.theme.menu.license")
                    } label: { Image(systemName: "ellipsis.circle") }
                    .accessibilityIdentifier("operit.theme.menu")
                }
            }
            .interactiveDismissDisabled(draft.dirty || saving)
            .alert("有未保存的主题更改", isPresented: $confirmExit) {
                Button("保存并继续") { Task { if await save() { finishNavigation() } } }
                    .accessibilityIdentifier("operit.theme.leave.save")
                Button("放弃并继续", role: .destructive) { draft.discard(); finishNavigation() }
                    .accessibilityIdentifier("operit.theme.leave.discard")
                Button("取消", role: .cancel) { pending = nil }
                    .accessibilityIdentifier("operit.theme.leave.cancel")
            } message: { Text("草稿预览只影响本页。保存失败时将留在当前编辑器。") }
            .sheet(isPresented: $gallery, onDismiss: { load(target) }) { LegacyThemeStudioView() }
            .sheet(isPresented: $json) { OperitJSONEditor(document: $draft.document) }
            .sheet(isPresented: $licenses) { OperitLicenseView() }
            .sheet(item: $cropRequest) { request in
                OperitImageCropper(request: request) { data in
                    storeImport(data, filename: "crop.png", ticket: request.ticket)
                }
            }
            .photosPicker(isPresented: $photos, selection: $picked, matching: .images)
            .fileImporter(isPresented: $files, allowedContentTypes: [.item]) { result in
                guard let captured = ticket else { return }
                if case .success(let url) = result {
                    let access = url.startAccessingSecurityScopedResource(); defer { if access { url.stopAccessingSecurityScopedResource() } }
                    do {
                        let bytes = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                        guard bytes > 0, bytes <= 30 * 1024 * 1024 else { throw ThemeLocalError.tooLarge }
                        let data = try Data(contentsOf: url, options: .mappedIfSafe)
                        completeImport(data, filename: url.lastPathComponent, ticket: captured)
                    } catch { message = error.localizedDescription }
                }
            }
            .onChange(of: picked) { _, item in
                guard let item, let captured = ticket else { return }
                Task {
                    do {
                        if let data = try await item.loadTransferable(type: Data.self) {
                            completeImport(data, filename: "photo.png", ticket: captured)
                        }
                    } catch { if matches(captured) { message = error.localizedDescription } }
                    if matches(captured) { picked = nil }
                }
            }
            .onAppear { alive = true; if scope.isEmpty { load(ContextLibraryStore.shared.library.selectedPersonaID?.uuidString ?? "") } }
            .onDisappear {
                if !gallery && !json && !licenses && !photos && !files && cropRequest == nil {
                    alive = false; session = UUID(); manager.discardStaged(staged); staged = []
                }
            }
            .onChange(of: manager.resourceScope) { _, _ in session = UUID(); ticket = nil; dismiss() }
        }
    }
    private var targetPicker: some View {
        Picker("主题目标", selection: Binding(get: { target }, set: { navigate(.target($0)) })) {
            Text("默认主题（本账户）").tag("")
            ForEach(ContextLibraryStore.shared.library.personas) { Text("人设：" + $0.name).tag($0.id.uuidString) }
        }.disabled(saving).pickerStyle(.menu)
    }
    private var tabs: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) { ForEach(Tab.allCases) { item in
                Button { tab = item } label: {
                    Text(item.rawValue).font(.subheadline.weight(tab == item ? .semibold : .regular))
                        .padding(.horizontal, 18).padding(.vertical, 12)
                        .background(tab == item ? Color.accentColor.opacity(0.12) : .clear, in: Capsule())
                }.buttonStyle(.plain).foregroundStyle(tab == item ? Color.accentColor : .secondary)
                    .accessibilityIdentifier("operit.theme.tab." + item.key)
            } }.padding(.horizontal, 12)
        }
    }
    private func load(_ newTarget: String) {
        manager.discardStaged(staged); staged = []
        target = newTarget; scope = manager.resourceScope; session = UUID(); ticket = nil
        draft = OperitThemeDraft(manager.targetDocument(targetID))
        if let restored = manager.targetDraft(targetID) { draft.document = restored }
        message = ""
    }
    private func navigate(_ destination: Destination) {
        pending = destination
        if draft.dirty { confirmExit = true } else { finishNavigation() }
    }
    private func finishNavigation() {
        guard let destination = pending else { return }; pending = nil
        if case .json = destination { json = true; return }
        manager.discardStaged(staged); staged = []; session = UUID(); ticket = nil
        switch destination {
        case .close: dismiss()
        case .gallery: gallery = true
        case .json: json = true
        case .target(let id):
            var library = ContextLibraryStore.shared.library
            library.selectedPersonaID = UUID(uuidString: id)
            ContextLibraryStore.shared.replace(library)
            load(id)
        }
    }
    private func save() async -> Bool {
        guard !saving else { return false }
        saving = true; message = ""; defer { saving = false }
        let captured = session, original = draft.document
        let ok = await manager.applyTarget(original, target: targetID, scope: scope)
        guard session == captured else { return false }
        if ok { draft.saved(); manager.discardStaged(staged); staged = []; saveGeneration += 1; message = "主题已保存并应用" }
        else { message = manager.lastError ?? "保存失败，草稿仍在本页" }
        return ok
    }
    private func beginImport(_ key: String, _ photo: Bool) {
        let actualKey = key.hasPrefix("crop:") ? String(key.dropFirst(5)) : key
        ticket = ImportTicket(session: session, scope: scope, target: target, key: actualKey)
        if key.hasPrefix("crop:"), let captured = ticket,
           let url = manager.ownedURL(draft.values.string(actualKey)), let image = UIImage(contentsOfFile: url.path) {
            cropRequest = OperitCropRequest(image: image, ticket: captured, square: actualKey.contains("avatar"))
        } else if photo { photos = true } else { files = true }
    }
    private func matches(_ captured: ImportTicket) -> Bool {
        alive && captured == ticket && captured.session == session && captured.scope == scope
            && captured.scope == manager.resourceScope && captured.target == target
    }
    private func completeImport(_ data: Data, filename: String, ticket captured: ImportTicket) {
        guard matches(captured) else { return }
        if (captured.key == "background_image_uri" || captured.key.contains("avatar")),
           let image = UIImage(data: data) {
            cropRequest = OperitCropRequest(image: image, ticket: captured, square: captured.key.contains("avatar"))
            return
        }
        storeImport(data, filename: filename, ticket: captured)
    }
    private func storeImport(_ data: Data, filename: String, ticket captured: ImportTicket) {
        guard matches(captured) else { return }
        do {
            let result = try OperitResourceImporter.importData(data, filename: filename, key: captured.key)
            guard matches(captured) else { manager.discardStaged([result.reference]); return }
            staged.insert(result.reference)
            var next = draft.values; next.strings[captured.key] = result.reference
            if captured.key == "background_image_uri" {
                next.strings["background_media_type"] = ["mp4", "mov", "m4v"].contains(URL(fileURLWithPath: filename).pathExtension.lowercased()) ? "video" : "image"
                next.booleans["use_background_image"] = true
            }
            if captured.key.contains("font_path") { next.strings[captured.key.replacingOccurrences(of: "custom_font_path", with: "font_type")] = "file" }
            if captured.key.contains("_image_uri"), captured.key.hasPrefix("bubble_") {
                let side = captured.key.contains("_user_") ? "user" : "ai"
                next.setToggle("bubble_\(side)_use_image", true)
                if result.ninePatch { next.strings["bubble_image_render_mode"] = "nine_patch" }
                for (key, value) in result.numbers { next.floats["bubble_\(side)_image_" + key] = value }
            }
            draft.values = next; message = "资源已复制到本机，保存后生效"
        } catch { message = error.localizedDescription }
    }
}

private struct OperitJSONEditor: View {
    @Binding var document: ThemeJSONValue
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var error = ""
    var body: some View {
        NavigationStack {
            VStack {
                TextEditor(text: $text).font(.system(.footnote, design: .monospaced))
                    .accessibilityIdentifier("operit.theme.json.text")
                if !error.isEmpty { Text(error).foregroundStyle(.red).font(.footnote).accessibilityIdentifier("operit.theme.json.error") }
            }.padding().navigationTitle("JSON 高级编辑")
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("取消") { dismiss() }.accessibilityIdentifier("operit.theme.json.cancel")
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("更新草稿") {
                            guard let data = text.data(using: .utf8), data.count <= 262_144,
                                  let parsed = ThemeJSONValue.parse(data), ThemeProtocol.decode(parsed) != nil else { error = "请输入有效的主题 JSON 对象（≤256 KiB）"; return }
                            document = parsed; dismiss()
                        }.accessibilityIdentifier("operit.theme.json.update")
                    }
                }
                .onAppear {
                    if let data = document.encoded(), let object = try? JSONSerialization.jsonObject(with: data),
                       let pretty = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys]) {
                        text = String(decoding: pretty, as: UTF8.self)
                    }
                }
        }
    }
}
