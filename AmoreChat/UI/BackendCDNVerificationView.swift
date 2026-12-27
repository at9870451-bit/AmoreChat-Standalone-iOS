import SwiftUI
import WebKit

/// A real human challenge, not an automated CAPTCHA solver or a login proxy.
/// Only guard/guarddata from this origin are copied into the native request jar.
struct BackendCDNVerificationView: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var verifier = CDNVerificationSession()
    let onVerified: @MainActor () -> Void

    var body: some View {
        NavigationStack {
            VStack(spacing: 10) {
                Text("如网页出现安全验证，请你手动完成。这里只保存本站 CDN 验证状态，不读取账号、密码或登录令牌。")
                    .font(.footnote).foregroundStyle(AmoreThemed.isActive ? AmoreThemed.muted : Color.secondary).padding(.horizontal)
                CDNVerificationWebView(session: verifier)
                Text(verifier.status).font(.footnote).foregroundStyle(AmoreThemed.isActive ? AmoreThemed.muted : Color.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal)
                Button {
                    Task { if await verifier.verify() { onVerified(); dismiss() } }
                } label: {
                    Group {
                        if verifier.busy { ProgressView("正在检查验证状态…") }
                        else { Text("验证完成，返回 App") }
                    }
                    .padding(.horizontal, AmoreThemed.isActive ? 20 : 0)
                    .padding(.vertical, AmoreThemed.isActive ? 12 : 0)
                    .foregroundStyle(verifyForeground)
                    .tint(verifyForeground)
                    .background(verifyBackground,
                                in: RoundedRectangle(cornerRadius: AmoreThemed.isActive ? 20 : 0,
                                                     style: .continuous))
                }
                .cdnVerificationButtonStyle().disabled(verifier.busy)
                .padding(.bottom)
            }
            .navigationTitle("网络安全验证")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { verifier.close(); dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("重新加载") { verifier.reload() }.disabled(verifier.busy)
                }
            }
        }
        .amoreThemedSheet()
        .onDisappear { verifier.close() }
    }

    /// 粉时主粉底白字、忙碌禁用态粉灰底强调字；非粉交回 borderedProminent 配色。
    private var verifyForeground: Color {
        guard AmoreThemed.isActive else { return .white }
        return verifier.busy ? AmoreThemed.accentText : .white
    }

    private var verifyBackground: Color {
        guard AmoreThemed.isActive else { return .clear }
        return verifier.busy ? AmoreThemed.dash.opacity(0.4) : AmoreThemed.primary
    }
}

/// 粉主题验证按钮自绘粉底；非粉原样 borderedProminent。
private extension View {
    @ViewBuilder
    func cdnVerificationButtonStyle() -> some View {
        if AmoreThemed.isActive { buttonStyle(.plain) } else { buttonStyle(.borderedProminent) }
    }
}

private struct CDNVerificationWebView: UIViewRepresentable {
    let session: CDNVerificationSession
    func makeCoordinator() -> CDNVerificationSession { session }
    func makeUIView(context: Context) -> WKWebView { session.makeView() }
    func updateUIView(_ view: WKWebView, context: Context) {}
    static func dismantleUIView(_ view: WKWebView, coordinator: CDNVerificationSession) { coordinator.close() }
}

@MainActor private final class CDNVerificationSession: NSObject, ObservableObject, WKNavigationDelegate {
    @Published var status = "正在载入本站验证页面…"
    @Published var busy = false
    private var view: WKWebView?
    private var closed = false

    func makeView() -> WKWebView {
        if let view { return view }
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        let web = WKWebView(frame: .zero, configuration: configuration)
        web.navigationDelegate = self
        web.isInspectable = false
        view = web
        reload()
        return web
    }

    func reload() {
        guard !closed else { return }
        view?.load(URLRequest(url: BackendConfig.apiURL("/api/v1/public/health")))
    }

    func verify() async -> Bool {
        guard !closed, !busy, let view, BackendCDNVerification.isSameOrigin(view.url) else { return false }
        busy = true
        defer { busy = false }
        let cookies: [HTTPCookie] = await withCheckedContinuation { continuation in
            view.configuration.websiteDataStore.httpCookieStore.getAllCookies { continuation.resume(returning: $0) }
        }
        let userAgent = try? await view.evaluateJavaScript("navigator.userAgent") as? String
        guard !closed else { return false }
        _ = await BackendCDNVerification.shared.replace(cookies: cookies, userAgent: userAgent)
        var request = URLRequest(url: BackendConfig.apiURL("/api/v1/public/health"))
        request.timeoutInterval = 15
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request = await BackendCDNVerification.shared.apply(to: request)
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil; config.httpCookieStorage = nil
        let session = URLSession(configuration: config, delegate: ModelNoRedirect.shared, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        do {
            let (bytes, response) = try await session.bytes(for: request)
            defer { bytes.task.cancel() }
            guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                  response.mimeType?.lowercased() == "application/json" else {
                status = "本站仍返回验证页，请先完成网页验证后再试。"
                return false
            }
            var data = Data()
            for try await byte in bytes {
                try Task.checkCancellation()
                guard data.count < 16 * 1024 else { status = "验证响应无效，请重新加载。"; return false }
                data.append(byte)
            }
            guard !closed, let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  json["status"] as? String == "ok" else { return false }
            return true
        } catch {
            if !closed { status = "暂时无法确认验证状态，请检查网络后重试。" }
            return false
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard !closed, action.targetFrame != nil, BackendCDNVerification.isSameOrigin(action.request.url),
              !action.shouldPerformDownload else { decisionHandler(.cancel); return }
        decisionHandler(.allow)
    }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if !closed { status = "请手动完成网页验证；若已显示 status: ok，可返回 App。" }
    }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if !closed { status = "验证页暂时无法打开，请稍后重新加载。" }
    }
    func close() {
        guard !closed else { return }
        closed = true
        view?.stopLoading(); view?.navigationDelegate = nil
        view?.configuration.websiteDataStore.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast) {}
        view = nil
    }
}
