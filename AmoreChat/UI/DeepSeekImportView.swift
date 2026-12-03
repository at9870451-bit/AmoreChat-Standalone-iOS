import SwiftUI

/// File selection and validation do not mutate the chat store. Only confirmation commits.
struct DeepSeekImportView: View {
    let onCommit: @MainActor (DeepSeekImportResult) async throws -> (added: Int, duplicates: Int)
    @Environment(\.dismiss) private var dismiss
    @State private var showingPicker = false
    @State private var showingImportFolder = false
    @State private var showingWebImport = false
    @State private var parsed: DeepSeekImportResult?
    @State private var isBusy = false
    @State private var notice: String?

    var body: some View {
        ScrollView {
        VStack(spacing: 16) {
            Text("导入 DeepSeek 历史记录").font(.title3.bold())
            Text("支持官方 ZIP v3，手动导入不设 1 GiB 以下的总大小门槛。先在本机校验全部条目与 CRC，再预览，不覆盖本机聊天。文字与思考正常保留；文件原件安全暂存，网页工具、模板、风险提示及原始消息状态完整保存在 JSON 元信息附件中，不作为正常回答发送。缺少原件会明确提醒，不远程下载。应用不会另存完整源 ZIP，请自行保留原始 ZIP 备份。")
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
            Button("登录 DeepSeek 网页，一键获取") {
                discardPreview(); notice = nil
                showingWebImport = true
            }
                .buttonStyle(.borderedProminent)
                .disabled(isBusy)
                .accessibilityIdentifier("history.import.web")
            Text("在官方网页交互登录后获取官方 ZIP；仅本次临时会话，仍需校验与确认。若官网限制直接下载，请使用原始 ZIP 手动导入。")
                .font(.caption).foregroundStyle(.secondary)
            Button("选择 DeepSeek ZIP") { showingPicker = true }
                .buttonStyle(.bordered)
                .disabled(isBusy)
                .accessibilityIdentifier("history.import.pick")
            Button("本机导入文件夹") { showingImportFolder = true }
                .disabled(isBusy)
                .accessibilityIdentifier("history.import.folder")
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
                    try LocalDocumentImport.loadDeepSeek(document.url)
                }.value
            } catch { notice = error.localizedDescription }
        }
    }
}
