import SwiftUI

/// File selection and validation do not mutate the chat store. Only confirmation commits.
struct DeepSeekImportView: View {
    var initialDocument: URL? = nil
    let onCommit: @MainActor (DeepSeekImportResult) async throws -> (added: Int, duplicates: Int)
    @Environment(\.dismiss) private var dismiss
    @State private var showingPicker = false
    @State private var showingImportFolder = false
    @State private var showingWebImport = false
    @State private var parsed: DeepSeekImportResult?
    @State private var isBusy = false
    @State private var notice: String?
    @State private var selectedDocument: PickedDocument?

    var body: some View {
        ScrollView {
        VStack(spacing: 16) {
            Text("导入聊天记录").font(.title3.bold())
            Text("可选择本 App 导出的 JSON、DeepSeek 官方 ZIP 或 UTF-8 的 .md / .markdown 文件。一个 Markdown 文件导入为一个会话；使用“## 用户”和“## 助手”等标记可区分发言，未标记时全文作为一条用户消息。所有文件先在本机预览，确认前不会保存或发送消息。")
                .font(.footnote).foregroundStyle(.secondary)
            Text("官方 ZIP 会校验文件头和 CRC；保留正文、思考和随包附件，工具片段与原始状态以本机元信息保存。缺少原件会提醒，不远程下载。请自行保留源文件备份。")
                .font(.footnote).foregroundStyle(.secondary)
            if let parsed {
                Text("已检查：\(parsed.sourceSessionCount) 个原始会话，\(parsed.sessions.count) 个线性会话（含 \(parsed.branchCount) 个分支副本），\(parsed.messageCount) 条消息。")
                    .font(.subheadline)
                Text("原件 \(parsed.attachmentCount) 个；缺少原件 \(parsed.missingAttachmentCount) 个；保留非文本片段 \(parsed.preservedFragmentCount) 个。")
                    .font(.footnote)
                ForEach(Array(parsed.warnings.enumerated()), id: \.offset) { _, warning in
                    Text(warning).font(.footnote).foregroundStyle(.secondary)
                }
                Button("取消预览") { discardPreview() }.disabled(isBusy)
                    .accessibilityIdentifier("history.import.discard")
                Button("确认导入") {
                    isBusy = true
                    Task { @MainActor in
                        defer { isBusy = false }
                        do {
                            let result = try await onCommit(parsed)
                            notice = "已导入 \(result.added) 个会话，跳过 \(result.duplicates) 个重复会话。"
                            discardPreview()
                        } catch { notice = "保存失败，未提交导入：\(error.localizedDescription)" }
                    }
                }
                .disabled(isBusy)
                .accessibilityIdentifier("history.import.confirm")
            }
            if initialDocument == nil {
            Button("登录 DeepSeek 网页，一键获取") {
                discardPreview(); notice = nil
                showingWebImport = true
            }
                .buttonStyle(.borderedProminent)
                .disabled(isBusy)
                .accessibilityIdentifier("history.import.web")
            Text("在官方网页交互登录后获取官方 ZIP；仅本次临时会话，仍需校验与确认。若官网限制直接下载，请使用原始 ZIP 手动导入。")
                .font(.caption).foregroundStyle(.secondary)
            Button("选择 ZIP、Markdown 或本 App 导出的 JSON") { showingPicker = true }
                .buttonStyle(.bordered)
                .disabled(isBusy)
                .accessibilityIdentifier("history.import.pick")
            Button("本机导入文件夹") { showingImportFolder = true }
                .disabled(isBusy)
                .accessibilityIdentifier("history.import.folder")
            }
            if isBusy { ProgressView("正在处理…") }
            if let notice {
                Text(notice).font(.footnote).foregroundStyle(.secondary).textSelection(.enabled)
                    .accessibilityIdentifier("history.import.result")
            }
        }
        .padding(22)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .background(ChatTheme.settingsBackground.ignoresSafeArea())
        .onAppear {
            if let url = initialDocument, !isBusy, parsed == nil, notice == nil { prepare(PickedDocument(url)) }
        }
        .navigationTitle("导入聊天记录")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("返回") { discardPreview(); dismiss() }.disabled(isBusy)
                    .accessibilityIdentifier("history.import.back")
            }
        }
        .sheet(isPresented: $showingImportFolder) {
            ImportFolderView(zipOnly: true) { url in prepare(PickedDocument(url)) }
        }
        .fullScreenCover(isPresented: $showingWebImport) {
            DeepSeekWebImportView { result in
                parsed = result
                notice = "已在本机校验官网 ZIP。请核对预览数量后确认导入；尚未保存任何聊天。"
            }
        }
        .background {
            NativeDocumentPicker(isPresented: $showingPicker) { document in
                if let document { prepare(document) }
            }
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
        }
    }

    private func discardPreview() {
        parsed?.staging?.discard()
        parsed = nil
    }

    private func prepare(_ document: PickedDocument) {
        discardPreview(); notice = nil; isBusy = true
        Task { @MainActor in
            defer { isBusy = false }
            do {
                parsed = try await Task.detached(priority: .userInitiated) {
                    try LocalDocumentImport.loadHistory(document.url)
                }.value
            } catch { notice = error.localizedDescription }
        }
    }
}
