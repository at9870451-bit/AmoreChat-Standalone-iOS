import SwiftUI

/// Displays provider metadata only; never fetches remote favicons or synthesizes search counts.
struct WebSourcesChip: View {
    let sources: [WebSource]
    @State private var showsSources = false
    private var safeSources: [WebSource] { WebSource.sanitized(sources) }
    private var previewSites: [String] {
        var seen = Set<String>()
        return safeSources.map(\.host).filter { seen.insert($0).inserted }.prefix(4).map { $0 }
    }

    var body: some View {
        let items = safeSources
        if !items.isEmpty {
            Button { showsSources = true } label: {
                HStack(spacing: 9) {
                    HStack(spacing: -7) {
                        ForEach(Array(previewSites.enumerated()), id: \.element) { index, site in
                            Text(String(site.replacingOccurrences(of: "www.", with: "").prefix(1)).uppercased())
                                .font(.system(size: 12, weight: .bold, design: .rounded))
                                .foregroundStyle(ChatTheme.text)
                                .frame(width: 23, height: 23)
                                .background(siteColor(index), in: Circle())
                                .overlay { Circle().strokeBorder(ChatTheme.surface, lineWidth: 1.5) }
                                .zIndex(Double(4 - index))
                                .accessibilityHidden(true)
                        }
                    }
                    Text("\(items.count) 个网页")
                        .font(.system(size: 14))
                        .foregroundStyle(ChatTheme.muted)
                }
                .padding(.horizontal, 13).padding(.vertical, 9)
                .background(ChatTheme.canvas, in: Capsule())
                .overlay { Capsule().strokeBorder(ChatTheme.line, lineWidth: 0.7) }
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("查看 \(items.count) 个网页来源")
            .accessibilityIdentifier("message.webSources")
            .sheet(isPresented: $showsSources) {
                NavigationStack {
                    List(items) { source in
                        if let url = URL(string: source.url) {
                            Link(destination: url) {
                                VStack(alignment: .leading, spacing: 5) {
                                    Text(source.title?.isEmpty == false ? source.title! : source.host)
                                        .font(.body).foregroundStyle(ChatTheme.text)
                                        .lineLimit(3)
                                    Text(source.host).font(.caption).foregroundStyle(ChatTheme.muted)
                                        .lineLimit(1)
                                }
                                .padding(.vertical, 5)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }
                    .navigationTitle("网页来源（\(items.count)）")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .confirmationAction) {
                        Button("完成") { showsSources = false }
                    } }
                    .safeAreaInset(edge: .bottom) {
                        Text("来源由当前模型接口返回，点按后才会打开对应网页。")
                            .font(.caption).foregroundStyle(ChatTheme.muted)
                            .padding(12).frame(maxWidth: .infinity)
                            .background(ChatTheme.surface)
                    }
                }
                .tint(ChatTheme.accent)
            }
        }
    }

    private func siteColor(_ index: Int) -> Color {
        [Color.blue.opacity(0.65), Color.purple.opacity(0.65),
         Color.teal.opacity(0.65), Color.orange.opacity(0.65)][index % 4]
    }
}
