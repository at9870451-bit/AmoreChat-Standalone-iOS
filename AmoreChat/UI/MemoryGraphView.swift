import SwiftUI
import WebKit

/// 记忆网图（HTML 实现）：节点/关系力导向图，WebView 渲染自包含 HTML，
/// 可分享 HTML 文件发出去，页面内可导出 PNG 图片。
struct MemoryGraphView: View {
    let personaName: String
    let sessions: [ChatSession]
    var personaID: UUID? = nil
    var memoryEnabled = false
    @State private var shareURL: URL?
    @State private var graph = MemoryGraph()
    @State private var html = ""
    @State private var loaded = false

    var body: some View {
        Group {
            if !loaded {
                ProgressView("正在织记忆网…")
            } else if graph.isEmpty {
                ContentUnavailableView("记忆网还空着", systemImage: "point.3.connected.trianglepath.dotted",
                                       description: Text(memoryEnabled ? "多聊几句，承诺、喜好、称呼这些会被记成节点织进网里。" : "该人设未开启长期记忆，记忆网不读取任何会话。"))
            } else {
                MemoryGraphWebView(html: html)
                    .ignoresSafeArea(edges: .bottom)
            }
        }
        .navigationTitle("记忆网")
        .navigationBarTitleDisplayMode(.inline)
        // 关系图深色底：导航栏同色，避免顶部一条浅色。
        .toolbarBackground(Color(red: 0.137, green: 0.169, blue: 0.212), for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbarColorScheme(.dark, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                if let shareURL {
                    ShareLink(item: shareURL) {
                        Label("分享记忆网图", systemImage: "square.and.arrow.up")
                    }
                }
            }
        }
        .task {
            // 只建一次图；写临时 HTML 供分享，用户主动点分享才发出去。
            if memoryEnabled, let personaID {
                let own = sessions.filter { $0.personaID == personaID }
                graph = MemoryGraphBuilder.build(
                    personaName: personaName, sessions: own,
                    ledger: PersonaEngine.refreshLedger(sessions: own, personaID: personaID))
            } else { graph = MemoryGraph() }
            html = MemoryGraphBuilder.html(
                graph: graph, title: personaName.isEmpty ? "TA" : personaName)
            loaded = true
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("AmoreChat-记忆网.html")
            if (try? html.write(to: url, atomically: true, encoding: .utf8)) != nil {
                shareURL = url
            }
        }
    }
}

private struct MemoryGraphWebView: UIViewRepresentable {
    let html: String

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.isOpaque = false
        view.backgroundColor = UIColor(red: 0.137, green: 0.169, blue: 0.212, alpha: 1)
        view.scrollView.backgroundColor = view.backgroundColor
        view.loadHTMLString(html, baseURL: nil)
        return view
    }

    func updateUIView(_ view: WKWebView, context: Context) {}
}
