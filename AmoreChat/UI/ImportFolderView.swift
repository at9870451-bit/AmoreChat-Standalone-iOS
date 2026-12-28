import SwiftUI

/// A fallback for a provider that lists a file but does not return its URL to the picker.
struct ImportFolderView: View {
    private let historyOnly: Bool
    private let onSelection: (URL) -> Void
    @Environment(ChatController.self) private var controller
    @State private var markdownURL: URL?

    init(historyOnly: Bool, onSelection: @escaping (URL) -> Void) {
        self.historyOnly = historyOnly
        self.onSelection = onSelection
    }

    // Keep the existing generic attachment-folder call site source-compatible.
    init(zipOnly: Bool, onSelection: @escaping (URL) -> Void) {
        self.init(historyOnly: zipOnly, onSelection: onSelection)
    }
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var files: [URL] = []
    @State private var error: String?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text("在系统「文件」中，将文件复制到「我的 iPhone → AmoreChat → Imports」。返回此页后，点右上角刷新并选择文件。")
                        .font(.subheadline).foregroundStyle(AmoreThemed.isActive ? AmoreThemed.muted : ChatTheme.muted)
                }
                .amorePinkSecondaryRow()
                Section(historyOnly ? "聊天记录（ZIP / Markdown）" : "可导入文件") {
                    if files.isEmpty && error == nil {
                        Text("导入文件夹为空").foregroundStyle(AmoreThemed.isActive ? AmoreThemed.muted : ChatTheme.muted)
                    }
                    ForEach(files, id: \.self) { url in
                        Button {
                            if !historyOnly && MarkdownHistoryImport.accepts(url) {
                                markdownURL = url // Preview first; do not attach to the draft or send.
                            } else {
                                dismiss()
                                onSelection(url)
                            }
                        } label: {
                            Label(url.lastPathComponent, systemImage: url.pathExtension.lowercased() == "zip" ? "archivebox" : "doc")
                                .foregroundStyle(AmoreThemed.isActive ? AmoreThemed.text : ChatTheme.text)
                        }
                        .accessibilityIdentifier("import.folder.file.\(url.lastPathComponent)")
                    }
                    if let error { Text(error).foregroundStyle(.red) }
                }
                .amorePinkSecondaryRow()
            }
            .amorePinkSecondaryList()
            .navigationTitle("本机导入文件夹")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("刷新", action: reload).accessibilityIdentifier("import.folder.refresh")
                }
            }
            .navigationDestination(item: $markdownURL) { url in
                DeepSeekImportView(initialDocument: url) { result in
                    try await controller.importDeepSeek(result)
                }
            }
            .task { reload() }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { reload() }
            }
        }
    }

    private func reload() {
        do {
            files = try ImportFolder.files(historyOnly: historyOnly)
            error = nil
        } catch {
            files = []
            self.error = "暂时无法读取本机导入文件夹，请重试。"
        }
    }
}
