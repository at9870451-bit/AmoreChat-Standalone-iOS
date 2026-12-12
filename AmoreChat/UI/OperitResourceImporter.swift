// Operit .9.png marker adaptation, LGPL-3.0-only.
// a3613c86176c555dce34e0274c997e3ffdc4ad3e; modified for AmoreChat 2026-12-12.
import UIKit
import ImageIO
import AVFoundation
import CoreText

@MainActor enum OperitResourceImporter {
    struct Result { let reference: String; var numbers: [String: Double] = [:]; var ninePatch = false }
    static func importData(_ data: Data, filename: String, key: String) throws -> Result {
        let manager = ThemeManager.shared
        let ext = URL(fileURLWithPath: filename).pathExtension.lowercased()
        if key.contains("font_path") {
            guard ["ttf", "otf", "ttc"].contains(ext), data.count <= 16 * 1024 * 1024 else { throw ThemeLocalError.invalidDocument }
            let ref = try manager.saveOwned(data, extension: ext)
            guard OperitFontRegistry.name(ref) != nil else { manager.discardStaged([ref]); throw ThemeLocalError.invalidDocument }
            return Result(reference: ref)
        }
        if ["mp4", "mov", "m4v"].contains(ext) {
            guard key == "background_image_uri", data.count <= 30 * 1024 * 1024 else { throw ThemeLocalError.tooLarge }
            return Result(reference: try manager.saveOwned(data, extension: ext == "mov" ? "mov" : "mp4"))
        }
        guard data.count <= ThemeLocalStore.maxImageBytes,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? NSNumber,
              let height = properties[kCGImagePropertyPixelHeight] as? NSNumber,
              width.doubleValue * height.doubleValue <= 64_000_000 else { throw ThemeLocalError.invalidImage }
        let nine = filename.lowercased().hasSuffix(".9.png")
        var cg: CGImage?
        if nine { cg = CGImageSourceCreateImageAtIndex(source, 0, nil) }
        else { cg = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 2048, kCGImageSourceCreateThumbnailWithTransform: true] as CFDictionary) }
        guard var image = cg else { throw ThemeLocalError.invalidImage }
        var numbers: [String: Double] = [:]
        if nine {
            let w = image.width, h = image.height
            guard w >= 3, h >= 3, w <= 4096, h <= 4096 else { throw ThemeLocalError.invalidImage }
            var pixels = [UInt8](repeating: 0, count: w * h * 4)
            let success = pixels.withUnsafeMutableBytes { buffer -> Bool in
                guard let context = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8,
                    bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
                // Scan explicit RGBA bytes in the CGImage's top-to-bottom row order.
                // A UIKit-style flip here would swap the top and bottom marker borders.
                context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h)); return true
            }
            guard success else { throw ThemeLocalError.invalidImage }
            func black(_ x: Int, _ y: Int) -> Bool {
                let i = (y * w + x) * 4
                return pixels[i+3] >= 128 && pixels[i] < 32 && pixels[i+1] < 32 && pixels[i+2] < 32
            }
            func span(_ length: Int, _ horizontal: Bool) -> (Double, Double) {
                let marks = (1..<(length-1)).filter { horizontal ? black($0, 0) : black(0, $0) }
                guard let a = marks.first, let b = marks.last else { return (0.35, 0.65) }
                return (Double(a-1) / Double(length-2), Double(b) / Double(length-2))
            }
            let x = span(w, true), y = span(h, false)
            numbers = ["repeat_start": x.0, "repeat_end": x.1, "repeat_y_start": y.0, "repeat_y_end": y.1, "scale": 1]
            guard let stripped = image.cropping(to: CGRect(x: 1, y: 1, width: w-2, height: h-2)) else { throw ThemeLocalError.invalidImage }
            image = stripped
        }
        guard let png = UIImage(cgImage: image).pngData() else { throw ThemeLocalError.invalidImage }
        return Result(reference: try manager.saveOwned(png, extension: "png"), numbers: numbers, ninePatch: nine)
    }
}
