// Adapted from Operit background/font lifecycle; LGPL-3.0-only.
// a3613c86176c555dce34e0274c997e3ffdc4ad3e; native iOS adaptation 2026-12-12.
import SwiftUI
import UIKit
import AVFoundation
import CoreText

@MainActor enum OperitFontRegistry {
    private static var registered: [String: String] = [:]
    static func name(_ reference: String) -> String? {
        guard let url = ThemeManager.shared.ownedURL(reference) else { return nil }
        let key = url.path
        if let name = registered[key] { return name }
        guard let descriptors = CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor],
              let first = descriptors.first,
              let name = CTFontDescriptorCopyAttribute(first, kCTFontNameAttribute) as? String else { return nil }
        CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        registered[key] = name; return name
    }
}

struct OperitGlass: View {
    let water: Bool
    var radius: CGFloat = 20
    @Environment(\.accessibilityReduceTransparency) private var reduced
    var body: some View {
        RoundedRectangle(cornerRadius: radius, style: .continuous)
            .fill(reduced ? .regularMaterial : (water ? .ultraThinMaterial : .thinMaterial))
            .overlay {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(.white.opacity(water ? 0.3 : 0.5), lineWidth: water ? 0.7 : 1.2)
            }
            .shadow(color: .black.opacity(water ? 0.08 : 0.16), radius: water ? 3 : 8, y: 2)
            .allowsHitTesting(false)
    }
}

struct OperitBackground: View {
    let values: OperitThemeValues
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        let ref = values.string("background_image_uri")
        ZStack {
            scheme == .dark ? Color.black : Color.white
            if values.string("background_media_type") == "video", let url = ThemeManager.shared.ownedURL(ref) {
                OperitVideo(url: url, muted: values.bool("video_background_muted"), loop: values.bool("video_background_loop"))
                    .id(url).opacity(values.bounded("background_image_opacity", 0.1...1))
            } else if let data = ThemeManager.shared.ownedURL(ref).flatMap({ try? Data(contentsOf: $0) }), let image = UIImage(data: data) {
                GeometryReader { proxy in
                    Image(uiImage: image).resizable().scaledToFill()
                        .frame(width: proxy.size.width, height: proxy.size.height).clipped()
                        .opacity(values.bounded("background_image_opacity", 0.1...1))
                        .blur(radius: values.bool("use_background_blur") ? values.bounded("background_blur_radius", 1...30) : 0)
                }
            } else {
                ThemeImageLayer(raw: ref, bundledName: nil, fit: false,
                    alpha: values.bounded("background_image_opacity", 0.1...1),
                    blur: values.bool("use_background_blur") ? values.bounded("background_blur_radius", 1...30) : 0)
            }
        }.clipped().allowsHitTesting(false)
    }
}

private final class VideoSurface: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
}
private struct OperitVideo: UIViewRepresentable {
    let url: URL
    let muted: Bool
    let loop: Bool
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reducedMotion
    final class Coordinator {
        let player: AVPlayer
        var observation: NSObjectProtocol?
        init(url: URL) { player = AVPlayer(url: url); player.actionAtItemEnd = .pause }
        deinit { if let observation { NotificationCenter.default.removeObserver(observation) }; player.pause(); player.replaceCurrentItem(with: nil) }
    }
    func makeCoordinator() -> Coordinator { Coordinator(url: url) }
    func makeUIView(context: Context) -> VideoSurface {
        let view = VideoSurface(); view.isUserInteractionEnabled = false
        view.playerLayer.videoGravity = .resizeAspectFill; view.playerLayer.player = context.coordinator.player
        return view
    }
    func updateUIView(_ view: VideoSurface, context: Context) {
        let owner = context.coordinator
        owner.player.isMuted = muted
        if let old = owner.observation { NotificationCenter.default.removeObserver(old); owner.observation = nil }
        if loop {
            let allowPlay = phase == .active && !reducedMotion
            owner.observation = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime,
                object: owner.player.currentItem, queue: .main) { [weak owner] _ in
                    owner?.player.seek(to: .zero)
                    if allowPlay { owner?.player.play() }
                }
        }
        if phase == .active && !reducedMotion { owner.player.play() } else { owner.player.pause() }
    }
    static func dismantleUIView(_ view: VideoSurface, coordinator: Coordinator) {
        coordinator.player.pause(); coordinator.player.replaceCurrentItem(with: nil); view.playerLayer.player = nil
        if let observer = coordinator.observation { NotificationCenter.default.removeObserver(observer); coordinator.observation = nil }
    }
}
