import SwiftUI

/// AmoreChat 融合 logo：蓝鲸 + 蜜桃爱心（透明底，纯黑主题下无缝）。
/// 会话空状态、设置横幅、主题中心共用；size 为高度。
struct WhaleMark: View {
    var size: CGFloat = 36
    var body: some View {
        Image("amore_whale_fusion")
            .resizable()
            .scaledToFit()
            .frame(width: size * 1.18, height: size)
            .accessibilityHidden(true)
    }
}
