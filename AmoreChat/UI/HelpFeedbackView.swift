import SwiftUI
import UIKit
import ImageIO

struct HelpFeedbackView: View {
    @Environment(BackendAuthStore.self) private var account
    @State private var document: RemoteHelpDocument?
    @State private var errorText: String?
    @State private var isLoading = false
    @State private var refresh = 0

    var body: some View {
        List {
            Section {
                NavigationLink {
                    SubmitFeedbackView().id(account.user?.id)
                } label: {
                    Label("提交问题与建议", systemImage: "square.and.pencil")
                        .foregroundStyle(AmoreThemed.isActive ? AmoreThemed.accentText : ChatTheme.accent)
                }
                .accessibilityIdentifier("support.feedback.open")
                Text("仅上传你主动填写的反馈与联系方式，不会附带聊天记录、模型密钥或设备标识。")
                    .font(.footnote).foregroundStyle(AmoreThemed.isActive ? AmoreThemed.muted : ChatTheme.muted)
            }
            .amorePinkSecondaryRow()
            if isLoading && document == nil {
                Section { ProgressView("正在读取帮助…") }
                    .amorePinkSecondaryRow()
            }
            if let document {
                Section(document.title.isEmpty ? "使用帮助" : document.title) {
                    if document.body.isEmpty && document.images.isEmpty {
                        Text("管理员尚未发布帮助内容。").foregroundStyle(AmoreThemed.isActive ? AmoreThemed.muted : ChatTheme.muted)
                    } else if !document.body.isEmpty {
                        // Plain text only: remote content cannot execute HTML or scripts.
                        Text(verbatim: document.body).textSelection(.enabled)
                            .foregroundStyle(AmoreThemed.isActive ? AmoreThemed.text : ChatTheme.text)
                    }
                    ForEach(Array(document.images.enumerated()), id: \.offset) { _, path in
                        RemoteHelpImage(path: path)
                    }
                }
                .amorePinkSecondaryRow()
                if !document.qqGroup.isEmpty || SupportClient.qqURL(document.qqLink) != nil {
                    Section("交流群") {
                        if !document.qqGroup.isEmpty {
                            LabeledContent("QQ 群") {
                                Text(document.qqGroup).foregroundStyle(AmoreThemed.isActive ? AmoreThemed.text : ChatTheme.text)
                            }
                            .textSelection(.enabled)
                        }
                        if let url = SupportClient.qqURL(document.qqLink) {
                            Link(destination: url) {
                                Label("打开 QQ 群链接", systemImage: "person.3")
                                    .foregroundStyle(AmoreThemed.isActive ? AmoreThemed.accentText : ChatTheme.accent)
                            }
                        }
                    }
                    .amorePinkSecondaryRow()
                }
            }
            if let errorText {
                Section {
                    Text(errorText).font(.footnote).foregroundStyle(AmoreThemed.isActive ? AmoreThemed.muted : ChatTheme.muted)
                    Button("重新读取") { refresh &+= 1 }
                        .foregroundStyle(AmoreThemed.isActive ? AmoreThemed.accentText : ChatTheme.accent)
                }
                .amorePinkSecondaryRow()
            }
            Section {
                Button { refresh &+= 1 } label: {
                    Label("刷新帮助", systemImage: "arrow.clockwise")
                        .foregroundStyle(AmoreThemed.isActive ? AmoreThemed.accentText : ChatTheme.accent)
                }
                    .disabled(isLoading)
                Text("帮助内容由管理员远程发布；图片仅从本应用服务器加载。请勿在反馈中填写密码、API Key 或私人聊天。")
                    .font(.footnote).foregroundStyle(AmoreThemed.isActive ? AmoreThemed.muted : ChatTheme.muted)
            }
            .amorePinkSecondaryRow()
        }
        .amorePinkSecondaryList()
        .task(id: refresh) {
            guard !account.isTestMode else { return }
            isLoading = true
            defer { isLoading = false }
            do {
                let value = try await SupportClient.shared.help()
                try Task.checkCancellation()
                document = value
                errorText = nil
            } catch is CancellationError { return }
            catch { errorText = error.localizedDescription }
        }
    }
}

private struct RemoteHelpImage: View {
    let path: String
    @State private var image: UIImage?
    @State private var failed = false

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().scaledToFit().accessibilityLabel("帮助图片")
            } else if failed {
                Label("帮助图片暂不可用", systemImage: "photo").foregroundStyle(AmoreThemed.isActive ? AmoreThemed.muted : ChatTheme.muted)
            } else { ProgressView("正在加载图片…") }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task(id: path) {
            image = nil; failed = false
            do {
                let data = try await SupportClient.shared.image(path: path)
                let prepared = await Task.detached(priority: .utility) {
                    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                          CGImageSourceGetCount(source) == 1,
                          let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                            kCGImageSourceCreateThumbnailFromImageAlways: true,
                            kCGImageSourceCreateThumbnailWithTransform: true,
                            kCGImageSourceThumbnailMaxPixelSize: 1600,
                            kCGImageSourceShouldCacheImmediately: true
                          ] as CFDictionary) else { return Optional<UIImage>.none }
                    return UIImage(cgImage: cgImage)
                }.value
                try Task.checkCancellation()
                image = prepared
                failed = prepared == nil
            } catch is CancellationError { return }
            catch { failed = true }
        }
    }
}

private struct SubmitFeedbackView: View {
    @Environment(BackendAuthStore.self) private var account
    @State private var content = ""
    @State private var contact = ""
    @State private var accepted = false
    @State private var sending = false
    @State private var errorText: String?
    @State private var receipt: FeedbackReceipt?
    @State private var pendingSubmission: FeedbackSubmission?
    @State private var submissionTask: Task<Void, Never>?
    @State private var submissionIdentity: UUID?
    @State private var confirmSend = false

    private var bodyText: String { content.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var contactText: String { contact.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var valid: Bool {
        !bodyText.isEmpty && bodyText.utf16.count <= 5000 && contactText.utf16.count <= 160
            && accepted && account.currentAccessToken != nil && !account.isTestMode
    }
    private var version: String {
        let info = Bundle.main.infoDictionary ?? [:]
        return "\(info["CFBundleShortVersionString"] as? String ?? "") (\(info["CFBundleVersion"] as? String ?? ""))"
    }

    var body: some View {
        Form {
            if let receipt {
                Section {
                    Label("反馈已保存，编号 #\(receipt.id)", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(AmoreThemed.isActive ? AmoreThemed.accentText : .green)
                    Text("管理员可以在服务器后台查看你的问题。")
                    Button("再写一条") {
                        self.receipt = nil; pendingSubmission = nil
                        content = ""; contact = ""; accepted = false
                    }
                    .foregroundStyle(AmoreThemed.isActive ? AmoreThemed.accentText : ChatTheme.accent)
                }
                .amorePinkSecondaryRow()
            } else {
                Section("问题与建议") {
                    TextEditor(text: $content).frame(minHeight: 160)
                        .accessibilityLabel("反馈内容").accessibilityIdentifier("support.feedback.content")
                    Text("\(content.utf16.count) / 5000 字符").font(.caption).foregroundStyle(AmoreThemed.isActive ? AmoreThemed.muted : ChatTheme.muted)
                }
                .amorePinkSecondaryRow()
                Section("联系方式（选填）") {
                    TextField("QQ、邮箱等，最多 160 字符", text: $contact)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .accessibilityIdentifier("support.feedback.contact")
                }
                .amorePinkSecondaryRow()
                Section {
                    Toggle("同意将以上反馈提交给管理员", isOn: $accepted)
                    Text("会提交：你填写的内容、联系方式、应用版本及当前登录账户。不会自动提交聊天、附件或模型密钥；请先删除敏感信息。")
                        .font(.footnote).foregroundStyle(AmoreThemed.isActive ? AmoreThemed.muted : ChatTheme.muted)
                    if let errorText { Text(errorText).foregroundStyle(.red).font(.footnote) }
                    Button { confirmSend = true } label: {
                        if sending { ProgressView("正在提交…") }
                        else { Label("提交反馈", systemImage: "paperplane") }
                    }
                    .foregroundStyle(AmoreThemed.isActive ? AmoreThemed.accentText : ChatTheme.accent)
                    .disabled(!valid || sending)
                    .accessibilityIdentifier("support.feedback.submit")
                }
                .amorePinkSecondaryRow()
                .disabled(sending)
            }
        }
        .amorePinkSecondaryList()
        .navigationTitle("提交反馈")
        .disabled(sending)
        .alert("提交给管理员？", isPresented: $confirmSend) {
            Button("提交") { submit() }
            Button("取消", role: .cancel) {}
        } message: { Text("仅提交本页填写的反馈，不会附带聊天记录。") }
        .onDisappear {
            submissionIdentity = nil; submissionTask?.cancel(); submissionTask = nil; sending = false
        }
        .onChange(of: account.currentAccessToken) { _, _ in
            submissionIdentity = nil; submissionTask?.cancel(); submissionTask = nil; sending = false
            pendingSubmission = nil; errorText = nil; receipt = nil
        }
    }

    private func submit() {
        guard valid, !sending, let token = account.currentAccessToken else { return }
        let userID = account.user?.id
        let submission: FeedbackSubmission
        if let pendingSubmission, pendingSubmission.content == bodyText, pendingSubmission.contact == contactText {
            submission = pendingSubmission
        } else {
            submission = FeedbackSubmission(requestId: UUID(), content: bodyText, contact: contactText, appVersion: version)
            pendingSubmission = submission
        }
        sending = true; errorText = nil
        let identity = UUID()
        submissionIdentity = identity
        submissionTask = Task { @MainActor in
            defer {
                if submissionIdentity == identity {
                    submissionIdentity = nil; submissionTask = nil; sending = false
                }
            }
            do {
                let result = try await SupportClient.shared.submit(submission, token: token)
                try Task.checkCancellation()
                guard submissionIdentity == identity,
                      account.currentAccessToken == token, account.user?.id == userID else { return }
                receipt = result
            } catch is CancellationError { return }
            catch {
                guard submissionIdentity == identity,
                      account.currentAccessToken == token, account.user?.id == userID else { return }
                errorText = error.localizedDescription
            }
        }
    }
}
