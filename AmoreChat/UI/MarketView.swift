import SwiftUI
import UniformTypeIdentifiers

/// Public persona/worldbook market. List/download is anonymous; upload requires the
/// existing account. Market context is separate from administrator Skills.
@MainActor
struct MarketView: View {
    @Bindable var controller: ChatController
    /// 底部 tab 内嵌时隐藏「关闭」；sheet 入口保持原样。
    var embedded = false
    /// 内嵌时注入新会话后切回会话 tab（sheet 时走 dismiss）。
    var onOpenChat: (() -> Void)? = nil
    @Environment(BackendAuthStore.self) private var backend
    @Environment(\.dismiss) private var dismiss
    @State private var kind: MarketKind? = nil
    @State private var query = ""
    @State private var items: [MarketItem] = []
    @State private var loading = true
    @State private var error: String?
    @State private var showingPicker = false
    @State private var pending: PendingUpload?
    @State private var detail: MarketItem?
    @State private var notice: String?
    @State private var task: Task<Void, Never>?
    @State private var limit: Int64 = 25 * 1024 * 1024
    private let client = MarketClient()

    private var maxUpload: Int64 { min(limit, 1_073_741_824) }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if AmoreThemed.isActive {
                        pinkKindChips
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                            .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 4, trailing: 16))
                        pinkSearchField
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                            .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 8, trailing: 16))
                    } else {
                        Picker("类型", selection: $kind) {
                            Text("全部").tag(MarketKind?.none)
                            ForEach(MarketKind.allCases, id: \.self) { value in
                                Text(value.title).tag(Optional(value))
                            }
                        }
                        .pickerStyle(.segmented)
                        .onChange(of: kind) { reload() }
                    }
                }
                if let error {
                    Section { Text(error).font(.footnote).foregroundStyle(.red) }
                        .listRowBackground(AmoreThemed.isActive ? Color.clear : nil)
                }
                if loading && items.isEmpty {
                    ProgressView().frame(maxWidth: .infinity).padding()
                        .listRowBackground(AmoreThemed.isActive ? Color.clear : nil)
                        .listRowSeparator(.hidden)
                } else if items.isEmpty {
                    ContentUnavailableView("暂无公开内容", systemImage: "books.vertical",
                        description: Text("可以上传自己的人设或世界书分享给其他人。"))
                        .listRowBackground(AmoreThemed.isActive ? Color.clear : nil)
                        .listRowSeparator(.hidden)
                } else {
                    ForEach(items) { item in
                        Button { detail = item } label: { card(item) }
                            .buttonStyle(.plain)
                            .listRowBackground(AmoreThemed.isActive ? Color.clear : nil)
                            .listRowSeparator(AmoreThemed.isActive ? .hidden : .automatic)
                            .listRowInsets(AmoreThemed.isActive
                                ? EdgeInsets(top: 5, leading: 16, bottom: 5, trailing: 16)
                                : EdgeInsets())
                    }
                }
            }
            .listStyle(.plain)
            .modifier(MarketSearchable(enabled: !AmoreThemed.isActive, query: $query))
            .onSubmit(of: .search) { reload() }
            .refreshable { await load() }
            .navigationTitle("人设与世界书市场")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if !embedded {
                    ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button { showingPicker = true } label: { Image(systemName: "square.and.arrow.up") }
                        .accessibilityLabel("上传人设或世界书")
                }
            }
            .amoreThemedSheet()
            .task {
                if let config = try? await client.config(), config.maxUploadBytes >= 1_048_576 {
                    limit = config.maxUploadBytes
                }
                await load()
            }
            .onDisappear { task?.cancel() }
            .sheet(isPresented: $showingPicker) {
                AnyDocumentPicker(onPick: { url in
                    showingPicker = false
                    picked(.success([url]))
                }, onCancel: { showingPicker = false })
            }
            .sheet(item: $pending) { value in
                MarketUploadForm(file: value.file, maxBytes: maxUpload, busy: false) { kind, title, desc in
                    try await upload(value.file, kind: kind, title: title, description: desc)
                }
            }
            .sheet(item: $detail) { item in
                MarketDetailView(item: item, controller: controller, client: client,
                                 onDismissAll: { dismiss() }, onOpenChat: onOpenChat)
            }
            .alert("市场", isPresented: Binding(get: { notice != nil },
                                                set: { if !$0 { notice = nil } })) {
                Button("好", role: .cancel) {}
            } message: { Text(notice ?? "") }
        }
    }

    /// 粉主题分类胶囊：选中主粉底白字，未选白粉底粉虚线边。
    private var pinkKindChips: some View {
        HStack(spacing: 8) {
            pinkChip("全部", selected: kind == nil) { kind = nil; reload() }
            ForEach(MarketKind.allCases, id: \.self) { value in
                pinkChip(value.title, selected: kind == value) { kind = value; reload() }
            }
            Spacer(minLength: 0)
        }
    }

    private func pinkChip(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 15, weight: selected ? .semibold : .regular))
                .foregroundStyle(selected ? .white : AmoreThemed.accentText)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(selected ? AmoreThemed.primary : AmoreThemed.card.opacity(0.96), in: Capsule())
                .overlay {
                    if !selected {
                        Capsule().strokeBorder(AmoreThemed.dash,
                                               style: StrokeStyle(lineWidth: 1.2, dash: [5, 4]))
                    }
                }
        }
        .buttonStyle(.plain)
    }

    /// 粉主题顶部搜索框（替代系统底部悬浮 searchable，不遮挡列表）。
    private var pinkSearchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(AmoreThemed.accentText)
            TextField("搜索人设、世界书", text: $query)
                .foregroundStyle(AmoreThemed.text)
                .submitLabel(.search)
                .onSubmit { reload() }
            if !query.isEmpty {
                Button { query = ""; reload() } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(AmoreThemed.muted)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清除搜索")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 11)
        .background(AmoreYujie.isActive ? AmoreYujie.fieldBackground.opacity(0.96) : Color.white.opacity(0.96), in: Capsule())
        .overlay {
            Capsule().strokeBorder(AmoreThemed.dash,
                                   style: StrokeStyle(lineWidth: 1.5, dash: [7, 5]))
        }
    }

    @ViewBuilder
    private func card(_ item: MarketItem) -> some View {
        if AmoreThemed.isActive {
            HStack(alignment: .top, spacing: 12) {
                Group {
                        if AmoreYujie.isActive {
                            AmoreYujieIconCircle(symbol: pinkSymbol(item.kind), index: pinkIndex(item.kind))
                        } else {
                            AmorePinkIconCircle(symbol: pinkSymbol(item.kind), index: pinkIndex(item.kind))
                        }
                    }
                VStack(alignment: .leading, spacing: 5) {
                    HStack(alignment: .top, spacing: 8) {
                        Text(item.title)
                            .font(.system(size: 17, weight: .bold))
                            .foregroundStyle(AmoreThemed.text).lineLimit(2)
                        Spacer(minLength: 4)
                        Text(ByteCountFormatter.string(fromByteCount: item.sizeBytes, countStyle: .file))
                            .font(.caption).foregroundStyle(AmoreThemed.muted)
                    }
                    if !item.description.isEmpty {
                        Text(item.description).font(.subheadline)
                            .foregroundStyle(AmoreThemed.muted).lineLimit(2)
                    }
                    HStack(spacing: 8) {
                        Text(item.kind.title)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(AmoreThemed.accentText)
                            .padding(.horizontal, 8).padding(.vertical, 3)
                            .background(AmoreThemed.primary.opacity(0.14), in: Capsule())
                        Text(item.owner).font(.caption2)
                        Text("·").font(.caption2)
                        Text(item.createdAt, style: .date).font(.caption2)
                    }
                    .foregroundStyle(AmoreThemed.muted)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .amoreThemedCard(radius: 24)
            .contentShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        } else {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(item.kind.title).font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Text(ByteCountFormatter.string(fromByteCount: item.sizeBytes, countStyle: .file))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Text(item.title).font(.headline).foregroundStyle(ChatTheme.text).lineLimit(2)
                if !item.description.isEmpty {
                    Text(item.description).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                }
                HStack(spacing: 6) {
                    Text(item.owner).font(.caption2)
                    Text("·").font(.caption2)
                    Text(item.createdAt, style: .date).font(.caption2)
                }.foregroundStyle(.tertiary)
            }
            .padding(.vertical, 4)
        }
    }

    private func pinkSymbol(_ kind: MarketKind) -> String {
        switch kind {
        case .persona: return "person.crop.circle"
        case .worldbook: return "books.vertical"
        case .other: return "folder"
        }
    }

    private func pinkIndex(_ kind: MarketKind) -> Int {
        switch kind {
        case .persona: return 0
        case .worldbook: return 1
        case .other: return 2
        }
    }

    private func picked(_ result: Result<[URL], Error>) {
        do {
            guard let source = try result.get().first else { return }
            let scoped = source.startAccessingSecurityScopedResource()
            defer { if scoped { source.stopAccessingSecurityScopedResource() } }
            let extensionName = source.pathExtension.lowercased()
            let allowed = ["txt", "text", "md", "markdown", "json", "docx", "doc", "pdf"]
            guard allowed.contains(extensionName) else {
                notice = "只支持 txt、md、text、json、docx、doc、pdf 文件。"; return
            }
            let temp = FileManager.default.temporaryDirectory
                .appendingPathComponent("market-pick-" + UUID().uuidString)
                .appendingPathExtension(extensionName)
            let bytes = try LocalDocumentImport.copy(source, to: temp, maxBytes: Int(maxUpload))
            guard bytes > 0 else { return }
            pending = PendingUpload(file: temp)
        } catch {
            notice = error.localizedDescription
        }
    }

    private func reload() {
        task?.cancel()
        task = Task { await load() }
    }

    private func load() async {
        loading = true
        error = nil
        do { items = try await client.list(kind: kind, query: query) }
        catch is CancellationError { return }
        catch { self.error = error.localizedDescription }
        loading = false
    }

    private func upload(_ file: URL, kind: MarketKind, title: String, description: String) async throws {
        guard let token = backend.currentAccessToken else { throw MarketError.unauthorized }
        _ = try await client.upload(file: file, kind: kind, title: title, description: description, token: token)
        try? FileManager.default.removeItem(at: file)
        await load()
        notice = "已上传并公开。"
    }
}

private struct PendingUpload: Identifiable {
    let id = UUID()
    let file: URL
}

private struct MarketUploadForm: View {
    let file: URL
    let maxBytes: Int64
    let busy: Bool
    let submit: (MarketKind, String, String) async throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var kind: MarketKind = .persona
    @State private var title: String
    @State private var description = ""
    @State private var saving = false
    @State private var error: String?

    init(file: URL, maxBytes: Int64, busy: Bool,
         submit: @escaping (MarketKind, String, String) async throws -> Void) {
        self.file = file; self.maxBytes = maxBytes; self.busy = busy; self.submit = submit
        _title = State(initialValue: file.deletingPathExtension().lastPathComponent)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section { Picker("类型", selection: $kind) {
                    ForEach(MarketKind.allCases, id: \.self) { Text($0.title).tag($0) }
                }.pickerStyle(.segmented) }
                Section("标题") { TextField("标题", text: $title) }
                Section("说明") {
                    TextField("可选，最多 1000 字", text: $description, axis: .vertical).lineLimit(3...8)
                }
                Section {
                    LabeledContent("文件", value: file.lastPathComponent)
                    LabeledContent("大小", value: ByteCountFormatter.string(fromByteCount: Int64((try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0), countStyle: .file))
                    LabeledContent("上限", value: ByteCountFormatter.string(fromByteCount: maxBytes, countStyle: .file))
                }
                if let error { Section { Text(error).foregroundStyle(.red) } }
            }
            .navigationTitle("上传到市场")
            .navigationBarTitleDisplayMode(.inline)
            .amoreThemedSheet()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("上传") { save() }.disabled(saving || title.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
    }

    private func save() {
        saving = true; error = nil
        Task {
            do {
                try await submit(kind, title, description)
                dismiss()
            } catch { self.error = error.localizedDescription }
            saving = false
        }
    }
}

@MainActor
private struct MarketDetailView: View {
    let item: MarketItem
    @Bindable var controller: ChatController
    let client: MarketClient
    let onDismissAll: () -> Void
    var onOpenChat: (() -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @Environment(BackendAuthStore.self) private var backend
    @State private var busy = false
    @State private var error: String?
    @State private var notice: String?
    @State private var historyOpen = false
    @State private var downloaded: URL?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    LabeledContent("类型", value: item.kind.title)
                    LabeledContent("上传者", value: item.owner)
                    LabeledContent("大小", value: ByteCountFormatter.string(fromByteCount: item.sizeBytes, countStyle: .file))
                    LabeledContent("SHA-256", value: String(item.sha256.prefix(16)) + "…")
                    LabeledContent("文件", value: item.fileName)
                }
                if !item.description.isEmpty { Section("说明") { Text(item.description) } }
                Section {
                    Button("保存到本地") { run { try await saveLocal() } }
                    Button(controller.currentID == nil ? "注入当前会话（暂无会话）" : "注入当前会话") {
                        run { try await injectCurrent() }
                    }.disabled(controller.currentID == nil)
                    Button("选择历史会话注入…") { historyOpen = true }
                    Button("一键注入新会话") { run { try await injectNew() } }
                }
                if let error { Section { Text(error).foregroundStyle(.red) } }
                if busy { Section { ProgressView() } }
            }
            .navigationTitle(item.title)
            .navigationBarTitleDisplayMode(.inline)
            .amoreThemedSheet()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } }
                if backend.currentAccessToken != nil {
                    ToolbarItem(placement: .primaryAction) {
                        Button(role: .destructive) { run { try await deleteOwn() } } label: {
                            Image(systemName: "trash")
                        }.accessibilityLabel("删除自己上传的内容")
                    }
                }
            }
            .sheet(isPresented: $historyOpen) {
                MarketSessionPicker(sessions: controller.sessions) { id in
                    run { try await injectHistory(id) }
                }
            }
            .alert("市场", isPresented: Binding(get: { notice != nil }, set: { if !$0 { notice = nil } })) {
                Button("好", role: .cancel) {}
            } message: { Text(notice ?? "") }
        }
    }

    private func run(_ work: @escaping () async throws -> Void) {
        guard !busy else { return }
        busy = true; error = nil
        Task {
            do { try await work() }
            catch { self.error = error.localizedDescription }
            busy = false
        }
    }

    private func download() async throws -> URL {
        let temp = FileManager.default.temporaryDirectory
            .appendingPathComponent("market-" + UUID().uuidString)
            .appendingPathExtension((item.fileName as NSString).pathExtension.lowercased())
        try await client.download(item, to: temp)
        return temp
    }

    private func saveLocal() async throws {
        let file = try await download()
        defer { try? FileManager.default.removeItem(at: file) }
        let base = try ImportFolder.directory().appendingPathComponent("Market", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let extensionName = file.pathExtension
        let stem = item.title.replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-").prefix(60)
        var target = base.appendingPathComponent("\(stem).\(extensionName)")
        var n = 2
        while FileManager.default.fileExists(atPath: target.path) {
            target = base.appendingPathComponent("\(stem)-\(n).\(extensionName)"); n += 1
        }
        try FileManager.default.copyItem(at: file, to: target)
        notice = "已保存到「文件 → 我的 iPhone → AmoreChat → Imports → Market」。"
    }

    private func contextText() async throws -> String {
        let file = try await download()
        defer { try? FileManager.default.removeItem(at: file) }
        return try MarketDocument.text(at: file)
    }

    private func injectCurrent() async throws {
        let text = try await contextText()
        guard controller.injectMarketContext(text, title: item.title) else {
            throw MarketError.server(controller.errorText ?? "注入失败。")
        }
        notice = "已注入当前会话；后续消息会携带该背景。"
    }

    private func injectHistory(_ id: UUID) async throws {
        let text = try await contextText()
        guard controller.injectMarketContext(text, title: item.title, into: id) else {
            throw MarketError.server(controller.errorText ?? "注入失败。")
        }
        controller.open(id)
        notice = "已注入所选会话。"
    }

    private func injectNew() async throws {
        let text = try await contextText()
        controller.newChat(marketPrompt: "【\(item.title)】\n\(text)", title: String(item.title.prefix(40)))
        // tab 内嵌时切回会话页；sheet 时关闭市场。
        if let onOpenChat { dismiss(); onOpenChat() } else { onDismissAll() }
    }

    private func deleteOwn() async throws {
        guard let token = backend.currentAccessToken else { throw MarketError.unauthorized }
        try await client.delete(item, token: token)
        onDismissAll()
    }
}

private struct MarketSessionPicker: View {
    let sessions: [ChatSession]
    let pick: (UUID) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List(sessions) { session in
                Button {
                    dismiss(); pick(session.id)
                } label: {
                    VStack(alignment: .leading) {
                        Text(session.title).lineLimit(1)
                        Text(session.updatedAt, style: .date).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle("选择会话")
            .navigationBarTitleDisplayMode(.inline)
            .amoreThemedSheet()
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
        }
    }
}

/// 非粉主题保留系统 searchable；粉主题改顶部自绘搜索框，避免底部悬浮遮挡列表。
private struct MarketSearchable: ViewModifier {
    let enabled: Bool
    @Binding var query: String
    func body(content: Content) -> some View {
        if enabled {
            content.searchable(text: $query, prompt: "搜索人设、世界书")
        } else {
            content
        }
    }
}
