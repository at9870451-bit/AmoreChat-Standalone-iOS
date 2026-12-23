import SwiftUI
import UIKit
import WebKit

/// The `window.PolarisRoom` bridge shared by every mini-app page. It is injected
/// at document start so `whenReady()` and the other helpers exist before the
/// page's own scripts run.
enum MiniAppBridgeScript {
    static let handlerName = "polarisRoom"
    static let source = #"""
    (function () {
      var bus = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.polarisRoom;
      if (!bus) { return; }
      var state = {};
      var readyPromise = null;
      function send(type, payload) {
        var message = payload || {};
        message.type = type;
        return bus.postMessage(message);
      }
      window.PolarisRoom = {
        whenReady: function () {
          if (!readyPromise) {
            readyPromise = Promise.resolve(send('ready', {})).then(function (reply) {
              state = (reply && reply.state && typeof reply.state === 'object') ? reply.state : {};
              return state;
            }).catch(function () { state = {}; return state; });
          }
          return readyPromise;
        },
        getState: function () { return state; },
        patchState: function (patch) {
          if (patch && typeof patch === 'object') {
            for (var key in patch) {
              if (Object.prototype.hasOwnProperty.call(patch, key)) { state[key] = patch[key]; }
            }
          }
          return state;
        },
        save: function () {
          return Promise.resolve(send('save', { state: state })).then(function (reply) {
            return (reply && reply.state) || state;
          });
        },
        chat: function (options) {
          var message = (options && options.message) || '';
          return Promise.resolve(send('chat', { message: String(message) }));
        },
        saveFile: function (blob, name) {
          return new Promise(function (resolve, reject) {
            var reader = new FileReader();
            reader.onerror = function () { reject(new Error('读取文件失败')); };
            reader.onload = function () {
              var bytes = new Uint8Array(reader.result);
              var binary = '';
              for (var i = 0; i < bytes.length; i += 0x8000) {
                binary += String.fromCharCode.apply(null, bytes.subarray(i, i + 0x8000));
              }
              Promise.resolve(send('saveFile', { name: String(name || 'file'), data: btoa(binary) })).then(resolve, reject);
            };
            reader.readAsArrayBuffer(blob);
          });
        },
        close: function () { return Promise.resolve(send('close', {})); }
      };
    })();
    """#
}

/// Full-screen host for a mini-app generated in chat. The page fills the screen,
/// and the top-trailing `>` button always returns to the chat page, whatever
/// page the HTML itself is showing.
struct MiniAppView: View {
    let launch: MiniAppLaunch
    let controller: ChatController
    @Environment(\.dismiss) private var dismiss
    @State private var prepared: MiniAppStore.Prepared?
    @State private var failure: String?

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Group {
                if let prepared {
                    MiniAppWebView(prepared: prepared, draft: launch.draft, appID: launch.id,
                                   controller: controller, onClose: { dismiss() })
                } else if let failure {
                    VStack(spacing: 12) {
                        Image(systemName: "exclamationmark.triangle")
                            .font(.system(size: 30, weight: .regular))
                            .foregroundStyle(ChatTheme.muted)
                        Text(failure)
                            .font(.subheadline)
                            .foregroundStyle(ChatTheme.muted)
                            .multilineTextAlignment(.center)
                    }
                    .padding(24)
                } else {
                    Color.clear
                }
            }
            .ignoresSafeArea()

            Button { dismiss() } label: {
                Image(systemName: "chevron.right")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.primary)
                    .frame(width: 44, height: 44)
                    .background(.ultraThinMaterial, in: Circle())
                    .overlay { Circle().strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.6) }
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("返回聊天页面")
            .accessibilityIdentifier("miniapp.back")
            .padding(.trailing, 12)
            .padding(.top, 6)
        }
        .background(Color.black)
        .task(id: launch.id) {
            do { prepared = try MiniAppStore.shared.prepare(launch.draft, id: launch.id) }
            catch { failure = "无法写入本机小手机文件。" }
        }
    }
}

private struct MiniAppWebView: UIViewRepresentable {
    let prepared: MiniAppStore.Prepared
    let draft: MiniAppDraft
    let appID: String
    let controller: ChatController
    let onClose: () -> Void

    func makeCoordinator() -> MiniAppWebCoordinator {
        MiniAppWebCoordinator(appID: appID, draft: draft, controller: controller, onClose: onClose)
    }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        configuration.allowsInlineMediaPlayback = true
        configuration.mediaTypesRequiringUserActionForPlayback = []
        let content = WKUserContentController()
        content.addUserScript(WKUserScript(source: MiniAppBridgeScript.source,
                                           injectionTime: .atDocumentStart,
                                           forMainFrameOnly: true))
        content.addScriptMessageHandler(MiniAppReplyProxy(owner: context.coordinator), contentWorld: .page, name: MiniAppBridgeScript.handlerName)
        configuration.userContentController = content
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = context.coordinator
        view.uiDelegate = context.coordinator
        view.allowsBackForwardNavigationGestures = false
        view.scrollView.contentInsetAdjustmentBehavior = .never
        view.isOpaque = true
        view.backgroundColor = .black
        context.coordinator.webView = view
        view.loadFileURL(prepared.htmlURL, allowingReadAccessTo: prepared.directory)
        return view
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    static func dismantleUIView(_ uiView: WKWebView, coordinator: MiniAppWebCoordinator) {
        coordinator.close()
    }
}

/// Weak proxy registered with `addScriptMessageHandler`: WKUserContentController
/// retains registered handlers, so the proxy must not strongly hold the coordinator.
private final class MiniAppReplyProxy: NSObject, WKScriptMessageHandlerWithReply {
    weak var owner: MiniAppWebCoordinator?
    init(owner: MiniAppWebCoordinator) { self.owner = owner }
    func userContentController(_ userContentController: WKUserContentController,
                               didReceive message: WKScriptMessage,
                               replyHandler: @escaping (Any?, String?) -> Void) {
        guard let owner else { replyHandler(nil, "已关闭"); return }
        // WebKit delivers script messages on the main thread.
        MainActor.assumeIsolated {
            owner.userContentController(userContentController, didReceive: message, replyHandler: replyHandler)
        }
    }
}

@MainActor
private final class MiniAppWebCoordinator: NSObject, WKScriptMessageHandlerWithReply, WKNavigationDelegate, WKUIDelegate {
    let appID: String
    let draft: MiniAppDraft
    let controller: ChatController
    let onClose: () -> Void
    weak var webView: WKWebView?
    private let store = MiniAppStore.shared
    private var history: [ChatMessage] = []
    private var isClosed = false

    init(appID: String, draft: MiniAppDraft, controller: ChatController, onClose: @escaping () -> Void) {
        self.appID = appID
        self.draft = draft
        self.controller = controller
        self.onClose = onClose
    }

    // MARK: PolarisRoom bridge

    func userContentController(_ userContentController: WKUserContentController,
                               didReceive message: WKScriptMessage,
                               replyHandler: @escaping (Any?, String?) -> Void) {
        guard !isClosed, message.name == MiniAppBridgeScript.handlerName,
              let body = message.body as? [String: Any],
              let type = body["type"] as? String else {
            replyHandler(nil, "无效的请求")
            return
        }
        switch type {
        case "ready":
            let state = store.loadState(id: appID) ?? draft.seedState()
            replyHandler(["state": state], nil)
        case "save":
            let state = body["state"] as? [String: Any] ?? [:]
            store.saveState(id: appID, state: state)
            replyHandler(["state": state], nil)
        case "chat":
            let prompt = (body["message"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !prompt.isEmpty else { replyHandler(["text": ""], nil); return }
            history.append(ChatMessage(role: .user, content: prompt))
            let outgoing = history
            Task { @MainActor [weak self] in
                guard let self else { replyHandler(nil, "已关闭"); return }
                do {
                    let reply = try await self.controller.miniAppReply(history: outgoing)
                    let clean = reply.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !self.isClosed else { replyHandler(nil, "已关闭"); return }
                    self.history.append(ChatMessage(role: .assistant, content: clean))
                    replyHandler(["text": clean], nil)
                } catch {
                    if let last = self.history.last, last.role == .user { self.history.removeLast() }
                    replyHandler(nil, error.localizedDescription)
                }
            }
        case "saveFile":
            let name = body["name"] as? String ?? "小手机文件"
            let data = body["data"] as? String ?? ""
            if let saved = store.saveExport(name: name, base64: data) {
                replyHandler(["saved": true, "name": saved], nil)
            } else {
                replyHandler(nil, "保存失败")
            }
        case "close":
            replyHandler(["ok": true], nil)
            onClose()
        default:
            replyHandler(nil, "未知请求")
        }
    }

    // MARK: Navigation

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = navigationAction.request.url else { decisionHandler(.cancel); return }
        if url.isFileURL {
            decisionHandler(.allow)
            return
        }
        if let scheme = url.scheme?.lowercased(), ["about", "data", "blob"].contains(scheme) {
            decisionHandler(.allow)
            return
        }
        if navigationAction.navigationType == .linkActivated,
           let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" {
            UIApplication.shared.open(url)
        }
        decisionHandler(.cancel)
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = navigationAction.request.url,
           let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" {
            UIApplication.shared.open(url)
        }
        return nil
    }

    func close() {
        guard !isClosed else { return }
        isClosed = true
        if let view = webView {
            view.stopLoading()
            view.configuration.userContentController.removeScriptMessageHandler(
                forName: MiniAppBridgeScript.handlerName, contentWorld: .page)
            view.navigationDelegate = nil
            view.uiDelegate = nil
            view.loadHTMLString("", baseURL: nil)
        }
        webView = nil
    }
}

/// Entry card under an assistant message that delivered a mini-app.
struct MiniAppCard: View {
    let draft: MiniAppDraft
    let onOpen: () -> Void
    @State private var showsJSON = false

    private var iconName: String {
        if let symbol = draft.iconSymbol, UIImage(systemName: symbol) != nil { return symbol }
        return "square.grid.2x2"
    }

    var body: some View {
        HStack(spacing: 10) {
            Button(action: onOpen) {
                HStack(spacing: 12) {
                    Image(systemName: iconName)
                        .font(.system(size: 20, weight: .regular))
                        .foregroundStyle(ChatTheme.accent)
                        .frame(width: 44, height: 44)
                        .background(ChatTheme.accentWash, in: RoundedRectangle(cornerRadius: 12))
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(draft.name)
                            .font(.system(size: 16, weight: .medium))
                            .foregroundStyle(ChatTheme.text)
                            .lineLimit(1)
                        Text("小手机 · 点按全屏打开")
                            .font(.caption)
                            .foregroundStyle(ChatTheme.muted)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(ChatTheme.muted)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("打开小手机：\(draft.name)")
            .accessibilityIdentifier("message.miniApp.open")

            if draft.manifestText != nil {
                Button { showsJSON = true } label: {
                    Text("JSON")
                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                        .foregroundStyle(ChatTheme.muted)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 6)
                        .background(ChatTheme.raised, in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("查看 JSON")
                .accessibilityIdentifier("message.miniApp.json")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(ChatTheme.surface, in: RoundedRectangle(cornerRadius: 16))
        .overlay { RoundedRectangle(cornerRadius: 16).strokeBorder(ChatTheme.line, lineWidth: 0.8) }
        .sheet(isPresented: $showsJSON) {
            MiniAppJSONView(title: draft.name, text: draft.manifestText ?? "")
        }
    }
}

/// Pretty-prints the JSON block that came with the mini-app.
struct MiniAppJSONView: View {
    let title: String
    let text: String
    @Environment(\.dismiss) private var dismiss

    private var pretty: String {
        guard let data = text.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data),
              let output = try? JSONSerialization.data(withJSONObject: object,
                                                       options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]),
              let string = String(data: output, encoding: .utf8)
        else { return text }
        return string
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                Text(pretty)
                    .font(.system(.footnote, design: .monospaced))
                    .foregroundStyle(ChatTheme.text)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
            }
            .navigationTitle("\(title) · JSON")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("复制") { UIPasteboard.general.string = text }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }
}
