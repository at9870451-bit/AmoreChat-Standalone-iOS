import PDFKit
import SwiftUI
import UniformTypeIdentifiers

struct WorldBookView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var store = ContextLibraryStore.shared
    @State private var editing: WorldBook?
    @State private var creating = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text("启用的世界书会作为独立系统上下文注入每次请求，不显示在聊天正文。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if store.library.worldBooks.isEmpty {
                    ContentUnavailableView("还没有世界书", systemImage: "book.closed",
                                           description: Text("添加名称、简介，并从 docx、md、txt 或 pdf 导入正文。"))
                } else {
                    ForEach(store.library.worldBooks) { book in
                        HStack(alignment: .top, spacing: 12) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(book.name.isEmpty ? "未命名世界书" : book.name).font(.headline)
                                if !book.description.isEmpty {
                                    Text(book.description).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                                }
                                Text(book.content.isEmpty ? "暂无正文" : "\(book.content.count) 字")
                                    .font(.caption2).foregroundStyle(.tertiary)
                            }
                            Spacer()
                            Toggle("", isOn: Binding(
                                get: { book.enabled },
                                set: { on in update(book.id) { $0.enabled = on } }
                            )).labelsHidden()
                        }
                        .contentShape(Rectangle())
                        .onTapGesture { editing = book }
                        .swipeActions {
                            Button(role: .destructive) {
                                var library = store.library
                                library.worldBooks.removeAll { $0.id == book.id }
                                store.replace(library)
                            } label: { Label("删除", systemImage: "trash") }
                        }
                    }
                }
            }
            .amorePinkSecondaryList()
            .navigationTitle("世界书")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("完成") { dismiss() } }
                ToolbarItem(placement: .primaryAction) {
                    Button { creating = true } label: { Image(systemName: "plus") }
                        .accessibilityLabel("新增世界书")
                }
            }
            .sheet(item: $editing) { book in
                WorldBookEditor(book: book) { saved in upsert(saved); editing = nil }
            }
            .sheet(isPresented: $creating) {
                WorldBookEditor(book: WorldBook()) { saved in upsert(saved); creating = false }
            }
        }
    }

    private func update(_ id: UUID, _ change: (inout WorldBook) -> Void) {
        var library = store.library
        guard let index = library.worldBooks.firstIndex(where: { $0.id == id }) else { return }
        change(&library.worldBooks[index])
        store.replace(library)
    }

    private func upsert(_ book: WorldBook) {
        var library = store.library
        if let index = library.worldBooks.firstIndex(where: { $0.id == book.id }) {
            library.worldBooks[index] = book
        } else {
            library.worldBooks.append(book)
        }
        store.replace(library)
    }
}

private struct WorldBookEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State private var book: WorldBook
    @State private var importing = false
    @State private var showingPicker = false
    @State private var error = ""
    let onSave: (WorldBook) -> Void

    init(book: WorldBook, onSave: @escaping (WorldBook) -> Void) {
        _book = State(initialValue: book)
        self.onSave = onSave
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("名称与简介") {
                    TextField("名称", text: $book.name)
                    TextField("简介", text: $book.description, axis: .vertical).lineLimit(2...5)
                }
                Section("正文") {
                    Button {
                        showingPicker = true
                    } label: {
                        Label(importing ? "正在导入…" : "导入 docx / md / txt / pdf", systemImage: "square.and.arrow.down")
                    }
                    .disabled(importing)
                    TextEditor(text: $book.content)
                        .frame(minHeight: 180)
                        .font(.body)
                    if !error.isEmpty { Text(error).foregroundStyle(.red).font(.caption) }
                }
                Section {
                    Toggle("启用", isOn: $book.enabled)
                }
            }
            .amorePinkSecondaryList()
            .navigationTitle(book.name.isEmpty ? "新增世界书" : "编辑世界书")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        guard !book.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                || !book.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                            error = "请填写名称或正文。"; return
                        }
                        if book.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { book.name = "世界书" }
                        onSave(book)
                    }
                }
            }
            .sheet(isPresented: $showingPicker) {
                AnyDocumentPicker(onPick: { url in
                showingPicker = false; importing = true; error = ""
                do {
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    let text = try ContextFileReader.text(from: url)
                    let fallback = url.deletingPathExtension().lastPathComponent
                    let parsed = url.pathExtension.lowercased() == "json"
                        ? ContextJSON.world(text, fallback: fallback)
                        : (fallback, text)
                    if book.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        book.name = parsed.0
                    }
                    book.content = parsed.1
                    importing = false
                } catch {
                    importing = false
                    self.error = error.localizedDescription
                }
                }, onCancel: { showingPicker = false })
            }
            .onChange(of: showingPicker) { _, open in if !open { importing = false } }
        }
    }
}

enum ContextFileReader {
    static func text(from url: URL) throws -> String {
        let ext = url.pathExtension.lowercased()
        let temp = FileManager.default.temporaryDirectory
            .appendingPathComponent("context-" + UUID().uuidString).appendingPathExtension(ext)
        defer { try? FileManager.default.removeItem(at: temp) }
        _ = try LocalDocumentImport.copy(url, to: temp, maxBytes: .max)
        switch ext {
        case "docx":
            return try OfficeDocumentText.docx(temp)
        case "pdf":
            guard let document = PDFDocument(url: temp), let value = document.string,
                  !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw CocoaError(.fileReadCorruptFile)
            }
            return value
        case "txt", "text", "md", "markdown", "json", "yaml", "yml", "csv":
            let data = try Data(contentsOf: temp, options: .mappedIfSafe)
            guard let value = String(data: data, encoding: .utf8), !value.contains("\0") else {
                throw CocoaError(.fileReadInapplicableStringEncoding)
            }
            return value
        default:
            throw CocoaError(.fileReadUnsupportedScheme)
        }
    }
}