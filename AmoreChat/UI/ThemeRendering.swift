import SwiftUI
import UIKit
import ImageIO

private enum ThemeRaster {
    static let session: URLSession = {
        let options = URLSessionConfiguration.default
        options.httpCookieStorage = nil
        options.httpShouldSetCookies = false
        options.httpCookieAcceptPolicy = .never
        options.urlCredentialStorage = nil
        options.timeoutIntervalForRequest = 15
        options.urlCache = URLCache(memoryCapacity: 8 * 1024 * 1024, diskCapacity: 32 * 1024 * 1024,
                                    directory: nil)
        return URLSession(configuration: options, delegate: ModelNoRedirect.shared, delegateQueue: nil)
    }()

    static func image(_ url: URL) async throws -> CGImage? {
        let (bytes, response) = try await session.bytes(from: url)
        let lim = 16 * 1024 * 1024
        guard let http = response as? HTTPURLResponse, http.url == url, http.statusCode == 200,
              ["image/png", "image/jpeg", "image/webp"].contains(http.mimeType ?? ""),
              http.expectedContentLength <= Int64(lim) else { return nil }
        var data = Data()
        for try await byte in bytes {
            guard data.count < lim else { return nil }
            data.append(byte)
        }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 1536, kCGImageSourceCreateThumbnailWithTransform: true] as CFDictionary)
    }
}

/// 本机主题图片只读盘+解码一次后缓存；此前 ThemeImageLayer、Operit 头像/气泡/
/// 背景在每次 body 求值时都同步读文件解码，滚动与流式刷新都会重复付这笔开销。
/// key 带账户 scope，避免切账号后同名引用串图。
enum ThemeOwnedImageCache {
    private static let cache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 32
        cache.totalCostLimit = 48 * 1024 * 1024
        return cache
    }()

    /// 降采样到最长边 1536px 再缓存：主题背景/气泡图原图可能数千像素，
    /// 全尺寸位图常驻并在每帧合成时缩放是滚动/抽屉卡顿源。
    private static func downsampled(_ data: Data) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                        kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceThumbnailMaxPixelSize: 1536]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        else { return UIImage(data: data) }
        return UIImage(cgImage: cgImage)
    }

    private static func store(_ image: UIImage, key: NSString) {
        let pixels = Int(image.size.width * image.scale * image.size.height * image.scale)
        cache.setObject(image, forKey: key, cost: pixels * 4)
    }

    @MainActor static func image(reference: String) -> UIImage? {
        let key = "\(ThemeManager.shared.resourceScope)|\(reference)" as NSString
        if let cached = cache.object(forKey: key) { return cached }
        guard let url = ThemeManager.shared.ownedURL(reference),
              let data = try? Data(contentsOf: url),
              let image = downsampled(data) else { return nil }
        store(image, key: key)
        return image
    }

    @MainActor static func localImage(raw: String) -> UIImage? {
        let key = "\(ThemeManager.shared.resourceScope)|local|\(raw)" as NSString
        if let cached = cache.object(forKey: key) { return cached }
        guard let data = ThemeManager.shared.localImageData(raw),
              let image = downsampled(data) else { return nil }
        store(image, key: key)
        return image
    }

    /// 内置资源图同样缓存，避免每次 body 求值 UIImage(named:) 重建包装。
    @MainActor static func bundledImage(named name: String) -> UIImage? {
        let key = "bundle|\(name)" as NSString
        if let cached = cache.object(forKey: key) { return cached }
        guard let image = UIImage(named: name) else { return nil }
        store(image, key: key)
        return image
    }
}

/// Real, bundled-first chat canvas. Public HTTPS images use AsyncImage and never
/// inherit the account's bearer token, photos, or conversation content.
struct ThemeCanvas: View {
    var page = "chat"
    var preview: ThemeConfig? = nil
    private var manager: ThemeManager { ThemeManager.shared }

    var body: some View {
        let config = preview ?? manager.config
        let root = config.background
        let background = root?.perPage?[page] ?? root
        let drawer = page == "sidebar" ? config.navigation?.drawer : nil
        let base = ThemeComposerAppearance.color(drawer?.bg, ChatTheme.canvas)
        let angle = ThemeProtocol.clamped(background?.angle, 0...360, fallback: 135) * .pi / 180
        let deltaX = sin(angle) / 2, deltaY = -cos(angle) / 2
        // 蜜桃/御姐背景是不透明整层，下面的底色/渐变/图片层完全被盖住，
        // 跳过渲染省掉全屏渐变模糊与图片层合成。
        let themed = AmoreThemePalettes.palette(for: config.themeCategory) != nil
        ZStack {
            if !themed {
            ThemeComposerAppearance.color(background?.color ?? root?.color, base)
            if background?.type == "gradient",
               let colors = background?.colors, colors.count >= 2, colors.count <= 8 {
                let valid = colors.filter(ThemeProtocol.validColor).map { ThemeColor.parse($0, fallback: .clear) }
                if valid.count >= 2 {
                    LinearGradient(colors: valid, startPoint: UnitPoint(x: 0.5 - deltaX, y: 0.5 - deltaY),
                                   endPoint: UnitPoint(x: 0.5 + deltaX, y: 0.5 + deltaY))
                        .opacity(ThemeProtocol.clamped(background?.alpha, 0...1, fallback: 1))
                        .blur(radius: CGFloat(ThemeProtocol.clamped(background?.blur, 0...64, fallback: 0)))
                }
            }
            if background?.type == "image" || drawer?.imageUrl != nil {
                ThemeImageLayer(raw: background?.imageUrl ?? drawer?.imageUrl ?? config.assets?.background,
                                bundledName: page == "chat" && preview == nil ? manager.presetAssetName("background", page: page) : nil,
                                fit: background?.fit == "fit",
                                alpha: ThemeProtocol.clamped(background?.alpha, 0...1, fallback: 1),
                                blur: CGFloat(ThemeProtocol.clamped(background?.blur, 0...64, fallback: 0)),
                                scale: CGFloat(ThemeProtocol.clamped(background?.scale, 1...3, fallback: 1)),
                                cropX: CGFloat(ThemeProtocol.clamped(background?.cropX, 0...1, fallback: 0.5)),
                                cropY: CGFloat(ThemeProtocol.clamped(background?.cropY, 0...1, fallback: 0.5)))
                Color.black.opacity(ThemeProtocol.clamped(background?.overlayAlpha, 0...1, fallback: 0))
            }
            }
            if themed { AmoreThemedBackground(category: config.themeCategory) }
            if let o = config.operit, o.bool("use_background_image") { OperitBackground(values: o) }
            if page == "sidebar", let o = config.operit, o.bool("navigation_drawer_water_glass") { OperitGlass(water: true, radius: 0) }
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
    var scale: CGFloat = 1
    var cropX: CGFloat = 0.5
    var cropY: CGFloat = 0.5
    @State private var remoteImage: UIImage?

    private var url: URL? { ThemeProtocol.imageURL(raw) }
    private var localImage: UIImage? {
        if let url, url.scheme == "amoretheme", url.host == "local" {
            return ThemeOwnedImageCache.localImage(raw: raw ?? "")
        }
        if let url, url.scheme == "amoretheme", url.host == "bundle" {
            return ThemeOwnedImageCache.bundledImage(named: url.lastPathComponent)
        }
        if let last = url?.lastPathComponent, last.hasSuffix(".png") {
            return ThemeOwnedImageCache.bundledImage(named: String(last.dropLast(4)))
        }
        guard let bundledName else { return nil }
        return ThemeOwnedImageCache.bundledImage(named: bundledName)
    }

    var body: some View {
        GeometryReader { geometry in
            Group {
                if let image = localImage ?? remoteImage {
                    Image(uiImage: image)
                        .resizable()
                        .aspectRatio(contentMode: fit ? .fit : .fill)
                        .frame(width: geometry.size.width, height: geometry.size.height)
                        .scaleEffect(scale)
                        .offset(x: (0.5 - cropX) * geometry.size.width * (scale - 1),
                                y: (0.5 - cropY) * geometry.size.height * (scale - 1))
                        .clipped()
                }
            }
            .opacity(alpha)
            .blur(radius: blur)
            .task(id: url) {
                remoteImage = nil
                if localImage == nil, let url, url.scheme == "https" { await load(url) }
            }
        }
        .clipped()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    @MainActor private func load(_ url: URL) async {
        guard !Task.isCancelled else { return }
        do {
            guard let image = try await ThemeRaster.image(url), !Task.isCancelled else { return }
            remoteImage = UIImage(cgImage: image)
        } catch { if !Task.isCancelled { remoteImage = nil } }
    }
}

/// Retains native wrapping, selection, context menus and row placement.
struct ThemedMessageBubbleStyle: ViewModifier {
    let bubble: ThemeConfig.Bubble?
    let isUser: Bool
    var operit: OperitThemeValues? = nil
    /// 主题编辑/预览传 false：挂件只属于当前激活主题，不串到预览主题。
    var showsMotif = true

    func body(content: Content) -> some View {
        let radius = CGFloat(ThemeProtocol.clamped(bubble?.radius, 0...64,
                                                    fallback: isUser ? 23 : 0))
        let defaults: Color = isUser ? Color(uiColor: .label) : ChatTheme.text
        let color = ThemeColor.parse(ThemeProtocol.validColor(bubble?.fg) ? bubble?.fg : nil,
                                     fallback: defaults)
        let shadowColor = ThemeColor.parse(ThemeProtocol.validColor(bubble?.shadowColor) ? bubble?.shadowColor : nil,
                                           fallback: .clear)
        let shadowRadius = CGFloat(ThemeProtocol.clamped(bubble?.shadow, 0...16, fallback: 0))
        let hasBubbleFill = ThemeProtocol.validColor(bubble?.bg)
        let visual = showsMotif ? AmoreThemed.style : nil
        let shape = AmoreInsetShape(kind: visual?.bubbleShape ?? .rounded,
                                    radius: visual?.bubbleRadius ?? radius)
        let painted = content
            .font(.system(size: CGFloat(ThemeProtocol.clamped(bubble?.fontSize, 10...36, fallback: 16.5)),
                          weight: Self.weight(bubble?.fontWeight),
                          design: visual?.titleDesign ?? .default))
            .foregroundStyle(color)
            .padding(.leading, operit.map { CGFloat($0.string("chat_style") == "bubble" ? $0.bounded(isUser ? "bubble_content_padding_left" : "bubble_ai_content_padding_left", 0...32) : 0) } ?? CGFloat(ThemeProtocol.clamped(bubble?.paddingX, 0...48, fallback: isUser ? 15 : 14)))
            .padding(.trailing, operit.map { CGFloat($0.string("chat_style") == "bubble" ? $0.bounded(isUser ? "bubble_content_padding_right" : "bubble_ai_content_padding_right", 0...32) : 0) } ?? CGFloat(ThemeProtocol.clamped(bubble?.paddingX, 0...48, fallback: isUser ? 15 : 14)))
            .padding(.vertical, CGFloat(ThemeProtocol.clamped(bubble?.paddingY, 0...48, fallback: isUser ? 11 : 10)))
            .background {
                let alpha = ThemeProtocol.clamped(bubble?.alpha, 0...1, fallback: 1)
                ZStack {
                    if hasBubbleFill {
                        // 阴影只挂气泡形状层：此前挂在整段文本上，
                        // 每行滚动都要对文本做离屏模糊。形状按主题视觉语言。
                        shape.fill(ThemeColor.parse(bubble?.bg, fallback: .clear).opacity(alpha))
                            .shadow(color: visual?.glow == true ? AmoreThemed.dash.opacity(0.5) : shadowColor,
                                    radius: visual?.glow == true ? 9 : shadowRadius)
                    }
                    if let image = bubble?.imageUrl {
                        ThemeImageLayer(raw: image, bundledName: nil, fit: false, alpha: alpha, blur: 0)
                            .clipShape(shape)
                    }
                    if let operit { OperitBubbleSurface(values: operit, user: isUser, radius: radius) }
                }
            }
            .overlay {
                // 国风无边框；蜜桃虚线、其余实线。
                if ThemeProtocol.validColor(bubble?.borderColor), visual?.borderWidth != 0 {
                    shape.strokeBorder(ThemeColor.parse(bubble?.borderColor, fallback: .clear),
                                       style: visual?.strokeStyle(lineWidth: CGFloat(ThemeProtocol.clamped(bubble?.borderWidth, 0...8, fallback: 1.2)))
                                           ?? StrokeStyle(lineWidth: CGFloat(ThemeProtocol.clamped(bubble?.borderWidth, 0...8, fallback: 0))))
                        .allowsHitTesting(false)
                }
                if visual?.leadingAccentBar == true, hasBubbleFill {
                    HStack(spacing: 0) {
                        Rectangle().fill(AmoreThemed.dash.opacity(0.8)).frame(width: 3)
                        Spacer(minLength: 0)
                    }.clipShape(shape).allowsHitTesting(false)
                }
            }
            .overlay(alignment: isUser ? .topTrailing : .topLeading) {
                // 气泡角小挂件：压在边框角上、向外偏 7pt，不挡气泡内文字。
                if showsMotif && AmoreThemed.isActive && hasBubbleFill {
                    AmoreThemeMotif(size: 16)
                        .offset(x: isUser ? -4 : 4, y: -4)
                }
            }
            // 无气泡底色时保留原行为（阴影来自内容本身）；有底色时形状层已带阴影。
            .shadow(color: hasBubbleFill ? .clear : shadowColor,
                    radius: hasBubbleFill ? 0 : shadowRadius)
        let ratio = CGFloat(ThemeProtocol.clamped(bubble?.maxWidthRatio, 0.35...1, fallback: isUser ? 0.78 : 0.91))
        if isUser {
            painted.modifier(IntrinsicMessageBubbleLayout(maximumWidth: 590 * ratio, natural: true))
        } else {
            AssistantBubbleLayout(ratio: ratio) { painted }
        }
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
