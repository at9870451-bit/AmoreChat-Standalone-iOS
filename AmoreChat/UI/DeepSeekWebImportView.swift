import SwiftUI
import WebKit

/// Presents only the official login page. Returning a parsed archive never commits chat storage.
@MainActor
struct DeepSeekWebImportView: View {
    let onPrepared: @MainActor (DeepSeekImportResult) -> Void
    @Environment(\.dismiss) private var dismiss
    @StateObject private var session = DeepSeekWebImportSession()

    var body: some View {
        NavigationStack {
            VStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 6) {
                    Label("chat.deepseek.com · 临时登录", systemImage: "lock.shield")
                        .font(.subheadline.bold())
                    Text("在官网用手机验证码或密码登录，然后点下方按钮。凭据仅留在本次手机 WebKit 会话，不发送给 AmoreChat 服务器；退出即清除。暂不支持 Apple 等弹窗登录。")
                        .font(.caption).foregroundStyle(.secondary)
                    Text("获取官方 ZIP（最多 64 MiB），仍须完整校验和预览确认；不会覆盖本机原文。官网可能耗时数分钟，失败可返回手动导入 ZIP。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .padding(.horizontal)
                DeepSeekOfficialWebView(session: session)
                    .accessibilityIdentifier("history.import.web.page")
                VStack(spacing: 8) {
                    if session.isBusy { ProgressView() }
                    Text(session.status).font(.footnote).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityIdentifier("history.import.web.status")
                    Button(session.isBusy ? "正在获取并校验…" : "已登录，一键获取并预览") {
                        session.startExport()
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(session.isBusy || !session.isPageReady)
                    .accessibilityIdentifier("history.import.web.fetch")
                    if !session.isBusy {
                        Button("重新加载官网") { session.reload() }
                            .font(.footnote)
                            .accessibilityIdentifier("history.import.web.reload")
                    }
                }
                .padding(.horizontal).padding(.bottom, 10)
            }
            .navigationTitle("DeepSeek 网页导入")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消 / 返回") { session.close(); dismiss() }
                        .accessibilityIdentifier("history.import.web.cancel")
                }
            }
        }
        .onReceive(session.$prepared) { result in
            guard let result else { return }
            onPrepared(result)
            session.close()
            dismiss()
        }
        .onDisappear { session.close() }
    }
}

@MainActor
private struct DeepSeekOfficialWebView: UIViewRepresentable {
    let session: DeepSeekWebImportSession
    func makeCoordinator() -> DeepSeekWebImportSession { session }
    func makeUIView(context: Context) -> WKWebView { session.makeWebView() }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
    static func dismantleUIView(_ uiView: WKWebView, coordinator: DeepSeekWebImportSession) { coordinator.close() }
}

@MainActor
private final class DeepSeekWebImportSession: NSObject, ObservableObject {
    @Published private(set) var isBusy = false
    @Published private(set) var isPageReady = false
    @Published private(set) var status = "正在载入 DeepSeek 官方登录页…"
    @Published private(set) var prepared: DeepSeekImportResult?
    private var webView: WKWebView?
    private var dataStore: WKWebsiteDataStore?
    private var contentController: WKUserContentController?
    private let channel = "amoreDeepSeek_" + UUID().uuidString.replacingOccurrences(of: "-", with: "")
    private var operationID: String?
    private var archive: DeepSeekWebArchive?
    private var deadline: Task<Void, Never>?
    private var validation: Task<Void, Never>?
    private var worker: Task<DeepSeekImportResult, Error>?
    private var isClosed = false

    func makeWebView() -> WKWebView {
        if let webView { return webView }
        let configuration = WKWebViewConfiguration()
        let store = WKWebsiteDataStore.nonPersistent()
        let content = WKUserContentController()
        content.addScriptMessageHandler(DeepSeekWebReplyProxy(owner: self), contentWorld: .page, name: channel)
        configuration.websiteDataStore = store
        configuration.userContentController = content
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        configuration.allowsInlineMediaPlayback = false
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = self
        view.uiDelegate = self
        view.allowsBackForwardNavigationGestures = false
        view.isInspectable = false
        dataStore = store
        contentController = content
        webView = view
        view.load(URLRequest(url: DeepSeekWebImportPolicy.pageURL))
        return view
    }

    func reload() {
        guard !isClosed, !isBusy, let webView else { return }
        isPageReady = false
        status = "正在重新载入官网；如遇安全验证，请在网页内完成。"
        webView.load(URLRequest(url: DeepSeekWebImportPolicy.pageURL))
    }

    func startExport() {
        guard !isClosed, !isBusy, isPageReady, let webView,
              DeepSeekWebImportPolicy.isOfficialPage(webView.url) else { return }
        do { archive = try DeepSeekWebArchive() }
        catch { status = "无法创建本机临时归档。尚未导入任何聊天，请改用手动 ZIP。"; return }
        let id = UUID().uuidString
        operationID = id
        isBusy = true
        webView.isUserInteractionEnabled = false
        status = "正在检查官方导出任务…"
        deadline = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(610)) } catch { return }
            guard let self, self.operationID == id else { return }
            self.fail(.timeout)
        }
        webView.evaluateJavaScript(DeepSeekWebScript.start(operationID: id, channel: channel)) { [weak self] value, error in
            guard let self, !self.isClosed, self.operationID == id else { return }
            if error != nil || value as? String != "started" { self.fail(.network) }
        }
    }

    func receive(_ message: WKScriptMessage, reply: @escaping (Any?, String?) -> Void) {
        let origin = message.frameInfo.securityOrigin
        guard !isClosed, isBusy, worker == nil, let id = operationID, let webView,
              message.name == channel, message.webView === webView,
              DeepSeekWebImportPolicy.acceptsBridge(pageURL: webView.url, frameURL: message.frameInfo.request.url,
                isMainFrame: message.frameInfo.isMainFrame, originScheme: origin.protocol,
                originHost: origin.host, originPort: origin.port) else {
            reply(nil, "Rejected"); return
        }
        do {
            switch try DeepSeekWebBridgeMessage.decode(message.body, operationID: id) {
            case .state(let value):
                guard archive?.isFinished == false else { throw DeepSeekWebImportFailure.invalidBridge }
                switch value {
                case "starting": status = "正在检查官网导出任务…"
                case "pending": status = "官网正在生成完整 ZIP（每 5 秒检查一次，最多等待 10 分钟）…"
                default: status = "正在从官方地址获取 ZIP，接收上限 64 MiB…"
                }
            case .begin(let expected):
                guard let archive else { throw DeepSeekWebImportFailure.invalidBridge }
                try archive.begin(expectedBytes: expected)
            case .chunk(let sequence, let base64):
                guard let archive else { throw DeepSeekWebImportFailure.invalidBridge }
                try archive.append(sequence: sequence, base64: base64)
            case .finish:
                guard let archive else { throw DeepSeekWebImportFailure.invalidBridge }
                try archive.finish()
                deadline?.cancel(); deadline = nil
                reply("ok", nil)
                validate(archive, operation: id)
                return
            case .failure(let failure):
                reply("ok", nil)
                fail(failure)
                return
            }
            reply("ok", nil)
        } catch {
            // Never forward raw bridge or server contents, including the signed download URL.
            reply(nil, "Rejected")
            fail((error as? DeepSeekWebImportFailure) ?? .invalidBridge)
        }
    }

    private func validate(_ archive: DeepSeekWebArchive, operation id: String) {
        status = "ZIP 已下载，正在本机严格校验全部条目、CRC、消息与分支…"
        let task = Task.detached(priority: .userInitiated) {
            defer { archive.discard() }
            try Task.checkCancellation()
            let result = try DeepSeekImport.parse(archive.url)
            try Task.checkCancellation()
            return result
        }
        worker = task
        // The worker exclusively owns archive cleanup while parsing; close() must not remove its input.
        self.archive = nil
        validation = Task { @MainActor [weak self] in
            do {
                let result = try await task.value
                guard let self, !Task.isCancelled, !self.isClosed, self.operationID == id else { return }
                self.worker = nil
                self.validation = nil
                self.prepared = result
                // Clear the official session before the parent displays preview/confirmation.
                self.close()
            } catch {
                guard let self, !Task.isCancelled, !self.isClosed, self.operationID == id else { return }
                self.worker = nil
                self.validation = nil
                self.fail(.unsupportedResponse)
                // Existing strict parser errors describe unsupported content, not web credentials.
                if let error = error as? DeepSeekImportError { self.status = error.localizedDescription }
            }
        }
    }

    private func fail(_ error: DeepSeekWebImportFailure) {
        guard !isClosed else { return }
        operationID = nil
        deadline?.cancel(); deadline = nil
        validation?.cancel(); validation = nil
        worker?.cancel(); worker = nil
        webView?.evaluateJavaScript(DeepSeekWebScript.cancel, completionHandler: nil)
        archive?.discard(); archive = nil
        isBusy = false
        webView?.isUserInteractionEnabled = true
        status = error.localizedDescription
    }

    func close() {
        guard !isClosed else { return }
        isClosed = true
        operationID = nil
        deadline?.cancel(); deadline = nil
        validation?.cancel(); validation = nil
        worker?.cancel(); worker = nil
        archive?.discard(); archive = nil
        isBusy = false
        isPageReady = false
        if let view = webView {
            view.stopLoading()
            view.isUserInteractionEnabled = false
            view.evaluateJavaScript(DeepSeekWebScript.cancel, completionHandler: nil)
            contentController?.removeScriptMessageHandler(forName: channel, contentWorld: .page)
            contentController?.removeAllUserScripts()
            view.navigationDelegate = nil
            view.uiDelegate = nil
            // Replace the live page to release its JS login state/timers, not just its cookies.
            // No bridge or navigation delegate remains for this local, empty teardown document.
            view.loadHTMLString("", baseURL: nil)
            view.removeFromSuperview()
        }
        webView = nil
        contentController = nil
        // Separate, non-persistent store only. Do not touch the user's Safari/default WebKit store.
        if let store = dataStore {
            store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast) {}
        }
        dataStore = nil
    }
}

/// WKUserContentController retains handlers; a weak proxy avoids keeping an abandoned session alive.
@MainActor
private final class DeepSeekWebReplyProxy: NSObject, WKScriptMessageHandlerWithReply {
    weak var owner: DeepSeekWebImportSession?
    init(owner: DeepSeekWebImportSession) { self.owner = owner }
    func userContentController(_ userContentController: WKUserContentController,
                              didReceive message: WKScriptMessage,
                              replyHandler: @escaping (Any?, String?) -> Void) {
        guard let owner else { replyHandler(nil, "Closed"); return }
        owner.receive(message, reply: replyHandler)
    }
}

extension DeepSeekWebImportSession: WKNavigationDelegate, WKUIDelegate {
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard !isClosed, let frame = action.targetFrame else {
            if !isClosed { status = "已拦截新窗口。请使用当前官网页面的手机验证码或密码登录。" }
            decisionHandler(.cancel); return
        }
        guard DeepSeekWebImportPolicy.allowsNavigation(action.request.url, isMainFrame: frame.isMainFrame),
              !action.shouldPerformDownload else {
            status = "已拦截非登录白名单页面或网页下载。请留在 chat.deepseek.com；导出请使用本页获取按钮。"
            decisionHandler(.cancel); return
        }
        if isBusy && frame.isMainFrame {
            fail(.pageChanged)
            decisionHandler(.cancel); return
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse,
                 decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        guard !isClosed, response.canShowMIMEType,
              DeepSeekWebImportPolicy.allowsNavigation(response.response.url, isMainFrame: response.isForMainFrame),
              response.response.mimeType != "application/zip",
              response.response.mimeType != "application/octet-stream" else {
            decisionHandler(.cancel); return
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        isPageReady = false
        if isBusy { fail(.pageChanged) }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard !isClosed, DeepSeekWebImportPolicy.isOfficialPage(webView.url) else { return }
        isPageReady = true
        if !isBusy { status = "请先在官网完成登录，再点「已登录，一键获取并预览」。不要在聊天里发送密码或验证码。" }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        navigationFailed(error)
    }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        navigationFailed(error)
    }
    private func navigationFailed(_ error: Error) {
        guard !isClosed, (error as NSError).code != NSURLErrorCancelled else { return }
        isPageReady = false
        if isBusy { fail(.network) }
        else { status = "官网登录页未能加载。请重新加载；仍不可用时，返回使用官方 ZIP 手动导入。" }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        isPageReady = false
        fail(.network)
    }

    func webView(_ webView: WKWebView, didReceive challenge: URLAuthenticationChallenge,
                 completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        // Standard system TLS validation only; never bypass certificate failures or supply credentials.
        completionHandler(challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust
                          ? .performDefaultHandling : .cancelAuthenticationChallenge, nil)
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        status = "本次临时登录不允许弹窗或外部授权页。请使用官网手机验证码或密码登录。"
        return nil
    }
    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void) { completionHandler() }
    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) { completionHandler(false) }
    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (String?) -> Void) { completionHandler(nil) }
    func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin,
                 initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType,
                 decisionHandler: @escaping (WKPermissionDecision) -> Void) { decisionHandler(.deny) }
}
