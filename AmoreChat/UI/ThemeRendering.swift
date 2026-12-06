import SwiftUI
import UIKit

/// Real, bundled-first chat canvas. Public HTTPS images use AsyncImage and never
/// inherit the account's bearer token, photos, or conversation content.
struct ThemeCanvas: View {
    var page = "chat"
    var preview: ThemeConfig? = nil
    private var manager: ThemeManager { ThemeManager.shared }

    var body: some View {
        let root = (preview ?? manager.config).background
        let background = root?.perPage?[page] ?? root
        ZStack {
            ThemeColor.parse(ThemeProtocol.validColor(background?.color) ? background?.color : nil,
                             fallback: ChatTheme.canvas)
            if background?.type == "gradient",
               let colors = background?.colors, !colors.isEmpty, colors.count <= 8 {
                let valid = colors.filter(ThemeProtocol.validColor)
                    .map { ThemeColor.parse($0, fallback: .clear) }
                if !valid.isEmpty {
                    LinearGradient(colors: valid, startPoint: .topLeading, endPoint: .bottomTrailing)
                }
            }
            if background?.type == "image" || background?.imageUrl != nil {
                ThemeImageLayer(raw: background?.imageUrl,
                                bundledName: manager.presetAssetName("background", page: page),
                                fit: background?.fit == "fit",
                                alpha: ThemeProtocol.clamped(background?.alpha, 0...1, fallback: 1),
                                blur: CGFloat(ThemeProtocol.clamped(background?.blur, 0...24, fallback: 0)))
                if let overlay = background?.color, ThemeProtocol.validColor(overlay) {
                    ThemeColor.parse(overlay, fallback: .clear)
                        .opacity(ThemeProtocol.clamped(background?.overlayAlpha, 0...1, fallback: 0))
                }
            }
        }
        .clipped()
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }
}

struct ThemeImageLayer: View {
    let raw: String?
    let bundledName: String?
    let fit: Bool
    let alpha: Double
    let blur: CGFloat
    @State private var remoteImage: UIImage?

    private var url: URL? { ThemeProtocol.imageURL(raw) }
    private var localImage: UIImage? {
        if let url, url.scheme == "amoretheme" { return UIImage(named: url.lastPathComponent) }
        if let last = url?.lastPathComponent, last.hasSuffix(".png") {
            return UIImage(named: String(last.dropLast(4)))
        }
        guard let bundledName else { return nil }
        return UIImage(named: bundledName)
    }

    var body: some View {
        GeometryReader { geometry in
            Group {
                if let image = localImage ?? remoteImage {
                    Image(uiImage: image)
                        .resizable()
                        .aspectRatio(contentMode: fit ? .fit : .fill)
                        .frame(width: geometry.size.width, height: geometry.size.height)
                        .clipped()
                } else if let url, url.scheme == "https" {
                    ProgressView().task(id: url) { await load(url) }
                }
            }
            .opacity(alpha)
            .blur(radius: blur)
        }
        .clipped()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    @MainActor private func load(_ url: URL) async {
        // URL is checked against the server origin or pinned HTTPS in imageURL.
        // AsyncImage performs normal public, anonymous asset loading.
        guard !Task.isCancelled else { return }
        do {
            let (data, response) = try await URLSession.shared.data(from: url)
            guard !Task.isCancelled, let http = response as? HTTPURLResponse,
                  http.statusCode == 200, data.count <= 8_388_608,
                  let image = UIImage(data: data) else { return }
            remoteImage = image
        } catch { remoteImage = nil }
    }
}

/// Retains native wrapping, selection, context menus and row placement.
struct ThemedMessageBubbleStyle: ViewModifier {
    let bubble: ThemeConfig.Bubble?
    let isUser: Bool

    func body(content: Content) -> some View {
        let radius = CGFloat(ThemeProtocol.clamped(bubble?.radius, 0...64,
                                                    fallback: isUser ? 23 : 0))
        let defaults: Color = isUser ? ChatTheme.raised : ChatTheme.text
        let color = ThemeColor.parse(ThemeProtocol.validColor(bubble?.fg) ? bubble?.fg : nil,
                                     fallback: defaults)
        content
            .font(.system(size: CGFloat(ThemeProtocol.clamped(bubble?.fontSize, 10...36, fallback: 16.5)),
                          weight: Self.weight(bubble?.fontWeight)))
            .foregroundStyle(color)
            .padding(.horizontal, CGFloat(ThemeProtocol.clamped(bubble?.paddingX, 0...48, fallback: isUser ? 15 : 0)))
            .padding(.vertical, CGFloat(ThemeProtocol.clamped(bubble?.paddingY, 0...48, fallback: isUser ? 11 : 0)))
            .background {
                let alpha = ThemeProtocol.clamped(bubble?.alpha, 0...1, fallback: 1)
                ZStack {
                    if ThemeProtocol.validColor(bubble?.bg) {
                        RoundedRectangle(cornerRadius: radius, style: .continuous)
                            .fill(ThemeColor.parse(bubble?.bg, fallback: .clear).opacity(alpha))
                    }
                    if let image = bubble?.imageUrl {
                        ThemeImageLayer(raw: image, bundledName: nil, fit: false, alpha: alpha, blur: 0)
                            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
                    }
                }
            }
            .overlay {
                if ThemeProtocol.validColor(bubble?.borderColor) {
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .strokeBorder(ThemeColor.parse(bubble?.borderColor, fallback: .clear),
                                      lineWidth: CGFloat(ThemeProtocol.clamped(bubble?.borderWidth, 0...8, fallback: 0)))
                        .allowsHitTesting(false)
                }
            }
            .shadow(color: ThemeColor.parse(ThemeProtocol.validColor(bubble?.shadowColor) ? bubble?.shadowColor : nil,
                                            fallback: .clear),
                    radius: CGFloat(ThemeProtocol.clamped(bubble?.shadow, 0...64, fallback: 0)))
    }

    private static func weight(_ raw: String?) -> Font.Weight {
        switch raw {
        case "medium": .medium
        case "semibold": .semibold
        case "bold": .bold
        default: .regular
        }
    }
}
