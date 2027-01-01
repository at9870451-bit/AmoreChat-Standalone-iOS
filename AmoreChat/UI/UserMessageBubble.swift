import SwiftUI

/// Plain user text stays native and intrinsic. The row proposes the available
/// width (with its leading gutter); Text wraps within it instead of claiming it.
struct UserMessageBubble: View, Equatable {
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.source == rhs.source && lhs.maximumWidth == rhs.maximumWidth && lhs.bubble == rhs.bubble && lhs.operit == rhs.operit && lhs.themeVersion == rhs.themeVersion
    }

    let source: String
    let maximumWidth: CGFloat
    var bubble: ThemeConfig.Bubble? = nil
    var operit: OperitThemeValues? = nil
    var themeVersion: Int = 0
    var showsThemeMotif = true
    @State private var paging = UserMessageBubblePaging()
    @ScaledMetric(relativeTo: .body) private var bodySize: CGFloat = 16.5
    private var theme: ThemeConfig.Bubble? { bubble }

    var body: some View {
        let page = VisibleTextWindow.page(source, startingAt: paging.offset)
        let theme = theme
        let radius = CGFloat(ThemeProtocol.clamped(theme?.radius, 0...64, fallback: 23))
        // 主题气泡形状：蜜桃圆 / 御姐微圆 / 赛博切角 / 森系叶形 / 血族尖拱…
        let visual = AmoreThemed.style
        let shape = AmoreInsetShape(kind: visual?.bubbleShape ?? .bubbleTail,
                                    radius: visual?.bubbleRadius ?? radius)
        let alpha = ThemeProtocol.clamped(theme?.alpha, 0...1, fallback: 1)
        VStack(alignment: .trailing, spacing: 9) {
            // No infinite/fixed-width frame, horizontal fixedSize, Markdown task,
            // or nested selection gesture. The row menu still owns the full source.
            Text(verbatim: page.text)
                .font(operit == nil ? .system(size: CGFloat(ThemeProtocol.clamped(theme?.fontSize, 10...36, fallback: Double(bodySize))), weight: ThemeComposerAppearance.weight(theme?.fontWeight), design: visual?.titleDesign ?? .default) : OperitRuntime.font(CGFloat(ThemeProtocol.clamped(theme?.fontSize, 10...36, fallback: Double(bodySize))), user: true, values: operit))
                .foregroundStyle(ThemeComposerAppearance.color(theme?.fg, Color(uiColor: .label)))
                .lineSpacing(CGFloat(ThemeProtocol.clamped(theme?.lineSpacing, 0...64, fallback: 0)))
                .multilineTextAlignment(.leading)
                .padding(.leading, operit.map { CGFloat($0.bounded("bubble_content_padding_left", 0...32)) } ?? CGFloat(ThemeProtocol.clamped(theme?.paddingX, 0...64, fallback: 15)))
                .padding(.trailing, operit.map { CGFloat($0.bounded("bubble_content_padding_right", 0...32)) } ?? CGFloat(ThemeProtocol.clamped(theme?.paddingX, 0...64, fallback: 15)))
                .padding(.vertical, CGFloat(ThemeProtocol.clamped(theme?.paddingY, 0...64, fallback: 11)))
                .background {
                    ZStack {
                        // 阴影只挂气泡形状层，不再对整段文本做离屏模糊（滚动逐行）。
                        shape.fill(ThemeComposerAppearance.color(theme?.bg, ChatTheme.raised).opacity(alpha))
                            .shadow(color: visual?.glow == true ? AmoreThemed.dash.opacity(0.55)
                                    : ThemeComposerAppearance.color(theme?.shadowColor, .clear),
                                    radius: visual?.glow == true ? 9
                                    : CGFloat(ThemeProtocol.clamped(theme?.shadow, 0...64, fallback: 0)))
                        ZStack {
                            if let url = theme?.imageUrl {
                                ThemeImageLayer(raw: url, bundledName: nil, fit: false, alpha: alpha, blur: 0)
                            }
                            if let operit { OperitBubbleSurface(values: operit, user: true, radius: radius) }
                        }.clipShape(shape)
                    }
                }
                .overlay {
                    // 国风无边框留白；蜜桃虚线、其余实线（宽度按视觉语言缩放）。
                    if ThemeProtocol.validColor(theme?.borderColor), visual?.borderWidth != 0 {
                        shape.strokeBorder(ThemeComposerAppearance.color(theme?.borderColor, .clear),
                                           style: visual?.strokeStyle(lineWidth: CGFloat(ThemeProtocol.clamped(theme?.borderWidth, 0...8, fallback: 1.2)))
                                               ?? StrokeStyle(lineWidth: CGFloat(ThemeProtocol.clamped(theme?.borderWidth, 0...8, fallback: 0))))
                    }
                    if visual?.leadingAccentBar == true {
                        HStack(spacing: 0) {
                            Rectangle().fill(AmoreThemed.dash.opacity(0.8)).frame(width: 3)
                            Spacer(minLength: 0)
                        }.clipShape(shape)
                    }
                }
                .overlay(alignment: .topTrailing) {
                    if showsThemeMotif && AmoreThemed.isActive {
                        AmoreThemeMotif(size: 16).offset(x: -4, y: -4)
                    }
                }
                .modifier(IntrinsicMessageBubbleLayout(maximumWidth: maximumWidth, natural: true))
                .accessibilityIdentifier("message.user.bubble")

            // Controls/help must not stretch the background around short last pages.
            if page.hasEarlier || page.hasLater {
                VStack(alignment: .trailing, spacing: 7) {
                    if page.hasEarlier {
                        Button("查看前一段") { paging.previous() }
                        .accessibilityIdentifier("message.text.previous")
                    }
                    if page.hasLater {
                        Button("展开下一段") { paging.next(page) }
                            .accessibilityIdentifier("message.text.next")
                    }
                    Text("长消息分段显示；复制、选择文本及分享仍使用完整原文")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.trailing)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .font(.footnote)
                .buttonStyle(.plain)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
