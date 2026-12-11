// Adapted from Operit BubbleImageBackgroundSurface.kt; LGPL-3.0-only.
// a3613c86176c555dce34e0274c997e3ffdc4ad3e; CoreGraphics native port 2026-12-12.
import SwiftUI
import UIKit

struct OperitBubbleSurface: View {
    let values: OperitThemeValues
    let user: Bool
    var radius: CGFloat = 18
    var body: some View {
        let side = user ? "user" : "ai"
        let prefix = values.string("chat_style") == "bubble" ? "bubble_\(side)_bubble" : "cursor_user_bubble"
        Group {
            if values.bool(prefix + "_water_glass") || values.bool(prefix + "_liquid_glass") {
                OperitGlass(water: values.bool(prefix + "_water_glass"), radius: radius)
            } else if values.string("chat_style") == "bubble", values.bool("bubble_\(side)_use_image"),
                      let url = ThemeManager.shared.ownedURL(values.string("bubble_\(side)_image_uri")),
                      let image = UIImage(contentsOfFile: url.path)?.cgImage {
                NineSliceImage(image: image, values: values, side: side)
                    .clipShape(RoundedRectangle(cornerRadius: radius))
            }
        }.allowsHitTesting(false).accessibilityHidden(true)
    }
}

struct NineSliceImage: UIViewRepresentable {
    let image: CGImage
    let values: OperitThemeValues
    let side: String
    func makeUIView(context: Context) -> NineSliceView { NineSliceView() }
    func updateUIView(_ view: NineSliceView, context: Context) {
        view.image = image; view.values = values; view.side = side; view.setNeedsDisplay()
    }
}
final class NineSliceView: UIView {
    var image: CGImage?
    var values = OperitThemeValues()
    var side = "user"
    override init(frame: CGRect) { super.init(frame: frame); isOpaque = false; contentMode = .redraw; isUserInteractionEnabled = false }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
    override func draw(_ rect: CGRect) {
        guard let image, let ctx = UIGraphicsGetCurrentContext(), bounds.width > 0, bounds.height > 0 else { return }
        let p = "bubble_\(side)_image_"
        let w = CGFloat(image.width), h = CGFloat(image.height)
        let crop = CGRect(x: w * values.bounded(p + "crop_left", 0...0.45),
            y: h * values.bounded(p + "crop_top", 0...0.45),
            width: w * (1 - values.bounded(p + "crop_left", 0...0.45) - values.bounded(p + "crop_right", 0...0.45)),
            height: h * (1 - values.bounded(p + "crop_top", 0...0.45) - values.bounded(p + "crop_bottom", 0...0.45)))
        guard let cropped = image.cropping(to: crop.integral) else { return }
        let cw = CGFloat(cropped.width), ch = CGFloat(cropped.height)
        let xs = values.bounded(p + "repeat_start", 0.05...0.9)
        let xe = max(xs + 0.01, values.bounded(p + "repeat_end", 0.06...0.95))
        let ys = values.floats[p + "repeat_y_start"] ?? xs
        let ye = max(ys + 0.01, values.floats[p + "repeat_y_end"] ?? xe)
        let sx: [CGFloat] = [0, cw * xs, cw * xe, cw]
        let sy: [CGFloat] = [0, ch * max(0.05, min(0.9, ys)), ch * max(0.06, min(0.95, ye)), ch]
        let scale = CGFloat(values.bounded(p + "scale", 0.2...3)) / UIScreen.main.scale
        let left = min(sx[1] * scale, bounds.width / 2), right = min((cw - sx[2]) * scale, bounds.width / 2)
        let top = min(sy[1] * scale, bounds.height / 2), bottom = min((ch - sy[2]) * scale, bounds.height / 2)
        let dx: [CGFloat] = [0, left, bounds.width - right, bounds.width]
        let dy: [CGFloat] = [0, top, bounds.height - bottom, bounds.height]
        ctx.interpolationQuality = .high
        for y in 0..<3 { for x in 0..<3 {
            let source = CGRect(x: sx[x], y: sy[y], width: sx[x+1] - sx[x], height: sy[y+1] - sy[y]).integral
            let target = CGRect(x: dx[x], y: dy[y], width: dx[x+1] - dx[x], height: dy[y+1] - dy[y])
            guard source.width > 0, source.height > 0, target.width > 0, target.height > 0,
                  let piece = cropped.cropping(to: source) else { continue }
            let ui = UIImage(cgImage: piece)
            ctx.saveGState(); ctx.clip(to: target)
            if values.string("bubble_image_render_mode") == "nine_patch" || (x != 1 && y != 1) { ui.draw(in: target) }
            else {
                let tw = max(1, x == 1 ? CGFloat(piece.width) * scale : target.width)
                let th = max(1, y == 1 ? CGFloat(piece.height) * scale : target.height)
                // Bound draw work for maliciously small tiles on very tall messages.
                let bw = max(tw, target.width / 128), bh = max(th, target.height / 128)
                var yy = target.minY
                while yy < target.maxY { var xx = target.minX
                    while xx < target.maxX { ui.draw(in: CGRect(x: xx, y: yy, width: bw, height: bh)); xx += bw }
                    yy += bh
                }
            }
            ctx.restoreGState()
        } }
    }
}
