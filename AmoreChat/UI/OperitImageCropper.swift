// Native crop interaction for Operit appearance adaptation. LGPL-3.0-only.
// Upstream AAswordman/Operit a3613c86176c555dce34e0274c997e3ffdc4ad3e.
import SwiftUI
import UIKit

struct OperitCropRequest: Identifiable {
    let id = UUID()
    let image: UIImage
    let ticket: OperitThemeEditor.ImportTicket
    let square: Bool
}

struct OperitImageCropper: View {
    let request: OperitCropRequest
    let onApply: (Data) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var left = 0.0
    @State private var top = 0.0
    @State private var right = 1.0
    @State private var bottom = 1.0
    @State private var zoom = 1.0
    private var crop: CGRect {
        let w = request.image.size.width, h = request.image.size.height
        if request.square {
            let side = min(w, h) / zoom
            return CGRect(x: (w-side) * left, y: (h-side) * top, width: side, height: side)
        }
        return CGRect(x: w * left, y: h * top, width: max(1, w * (right-left)), height: max(1, h * (bottom-top)))
    }
    private var cropped: UIImage? {
        guard let cg = request.image.cgImage else { return nil }
        let scale = CGFloat(cg.width) / request.image.size.width
        let rect = crop.applying(CGAffineTransform(scaleX: scale, y: scale)).integral
        guard let value = cg.cropping(to: rect) else { return nil }
        return UIImage(cgImage: value)
    }
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if let image = cropped {
                        Image(uiImage: image).resizable().scaledToFit().frame(maxWidth: .infinity, maxHeight: 320)
                            .background(Color.black.opacity(0.06)).clipShape(RoundedRectangle(cornerRadius: 12))
                    }
                    Text(request.square ? "头像按 1:1 裁剪，调整位置和缩放。" : "自由比例裁剪；原始已保存资源不会被覆盖。")
                        .font(.footnote).foregroundStyle(.secondary)
                    if request.square {
                        field("横向位置", value: $left, range: 0...1)
                        field("纵向位置", value: $top, range: 0...1)
                        field("缩放", value: $zoom, range: 1...4)
                    } else {
                        field("左边界", value: $left, range: 0...max(0.01, right-0.05))
                        field("右边界", value: $right, range: min(0.99, left+0.05)...1)
                        field("上边界", value: $top, range: 0...max(0.01, bottom-0.05))
                        field("下边界", value: $bottom, range: min(0.99, top+0.05)...1)
                    }
                }.padding()
            }
            .navigationTitle(request.square ? "裁剪头像" : "裁剪背景").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("使用裁剪结果") {
                        guard let data = cropped?.pngData() else { return }
                        onApply(data); dismiss()
                    }
                }
            }
        }
    }
    private func field(_ title: String, value: Binding<Double>, range: ClosedRange<Double>) -> some View {
        VStack(alignment: .leading) {
            HStack { Text(title); Spacer(); Text(value.wrappedValue, format: .number.precision(.fractionLength(2))) }
            Slider(value: value, in: range)
                .accessibilityIdentifier("operit.crop." + title)
        }
    }
}
