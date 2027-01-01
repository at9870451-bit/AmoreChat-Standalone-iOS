import SwiftUI

/// 每主题独立视觉语言：背景纹理 / 卡片边框 / 气泡形状 / 标题字体 /
/// 图标容器形状 / tab 形状至少三处结构差异，不再是同一虚线卡换色。
/// 蜜桃保留虚线波点圆气泡，其余主题各走自己的形状与纹理。
enum AmoreShapeKind {
    case capsule        // 蜜桃 / 少年 tab
    case rounded        // 少年 / 医生 / 阳光
    case micro          // 御姐 / 霸总：微圆角实线
    case cut            // 赛博：切角
    case slant          // 电竞：斜切平行四边形
    case leaf           // 森系：叶形不对称圆角
    case ink            // 国风 / 公子：墨迹不对称大圆角
    case shield         // 骑士：盾形
    case arch           // 血族：哥特尖拱
    case bubbleTail     // 非主题默认气泡（右下小圆角）
}

enum AmoreTextureKind {
    case dots           // 蜜桃波点（原实现）
    case damask         // 御姐金闪 + 锦缎弧纹
    case circuit        // 赛博霓虹电路网格
    case hexGrid        // 赛博少年六边点阵
    case inkWash        // 国风宣纸墨晕
    case bambooColumns  // 公子竖排竹影
    case leaves         // 森系叶影
    case lattice        // 骑士银蓝菱格
    case gothicArches   // 血族尖拱轮廓
    case ruledPaper     // 阳光笔记本横线
    case pinstripes     // 霸总黑金细竖线
    case fineDiagonal   // 少年蓝白细斜线
    case plusGrid       // 医生白青十字
    case speedLines     // 电竞斜切速度线
}

struct AmoreVisualStyle {
    let cardShape: AmoreShapeKind
    let bubbleShape: AmoreShapeKind
    let iconShape: AmoreShapeKind
    let tabShape: AmoreShapeKind
    let cardRadius: CGFloat
    let bubbleRadius: CGFloat
    let borderWidth: CGFloat
    /// 只有蜜桃用虚线；其余实线（国风无边框留白，borderWidth 为 0）。
    let dash: [CGFloat]
    let doubleBorder: Bool
    let glow: Bool
    let texture: AmoreTextureKind
    let titleDesign: Font.Design
    let titleTracking: CGFloat
    /// 公子竖排点缀 / 国风墨迹左栏。
    let leadingAccentBar: Bool

    func titleFont(size: CGFloat, weight: Font.Weight = .semibold) -> Font {
        .system(size: size, weight: weight, design: titleDesign)
    }
    func strokeStyle(lineWidth: CGFloat) -> StrokeStyle {
        StrokeStyle(lineWidth: borderWidth == 0 ? 0 : lineWidth * borderWidth / 1.5,
                    dash: dash)
    }

    static func forCategory(_ category: String?) -> AmoreVisualStyle? {
        switch category {
        case "amore-pink": // 蜜桃：虚线波点圆气泡
            return .init(cardShape: .rounded, bubbleShape: .rounded, iconShape: .capsule,
                         tabShape: .capsule, cardRadius: 28, bubbleRadius: 26,
                         borderWidth: 1.5, dash: [7, 5], doubleBorder: false, glow: false,
                         texture: .dots, titleDesign: .rounded, titleTracking: 0,
                         leadingAccentBar: false)
        case "amore-yujie": // 御姐：实线金边微圆衬线 + 双线框
            return .init(cardShape: .micro, bubbleShape: .micro, iconShape: .micro,
                         tabShape: .micro, cardRadius: 10, bubbleRadius: 10,
                         borderWidth: 1.2, dash: [], doubleBorder: true, glow: false,
                         texture: .damask, titleDesign: .serif, titleTracking: 0.6,
                         leadingAccentBar: false)
        case "amore-cyber": // 赛博霓虹：描边切角等宽发光
            return .init(cardShape: .cut, bubbleShape: .cut, iconShape: .cut,
                         tabShape: .cut, cardRadius: 14, bubbleRadius: 14,
                         borderWidth: 1.4, dash: [], doubleBorder: false, glow: true,
                         texture: .circuit, titleDesign: .monospaced, titleTracking: 0.8,
                         leadingAccentBar: false)
        case "amore-saibo": // 赛博少年：小切角 + 六边点阵
            return .init(cardShape: .cut, bubbleShape: .cut, iconShape: .cut,
                         tabShape: .cut, cardRadius: 10, bubbleRadius: 10,
                         borderWidth: 1.2, dash: [], doubleBorder: false, glow: true,
                         texture: .hexGrid, titleDesign: .monospaced, titleTracking: 0.4,
                         leadingAccentBar: false)
        case "amore-guofeng": // 国风：宣纸墨迹无边框留白
            return .init(cardShape: .ink, bubbleShape: .ink, iconShape: .capsule,
                         tabShape: .rounded, cardRadius: 26, bubbleRadius: 24,
                         borderWidth: 0, dash: [], doubleBorder: false, glow: false,
                         texture: .inkWash, titleDesign: .serif, titleTracking: 1.2,
                         leadingAccentBar: false)
        case "amore-gongzi": // 公子：墨绿细线 + 竖排点缀
            return .init(cardShape: .ink, bubbleShape: .ink, iconShape: .rounded,
                         tabShape: .rounded, cardRadius: 18, bubbleRadius: 18,
                         borderWidth: 1, dash: [], doubleBorder: false, glow: false,
                         texture: .bambooColumns, titleDesign: .serif, titleTracking: 1.6,
                         leadingAccentBar: true)
        case "amore-senxi": // 森系：叶形圆角
            return .init(cardShape: .leaf, bubbleShape: .leaf, iconShape: .leaf,
                         tabShape: .leaf, cardRadius: 26, bubbleRadius: 24,
                         borderWidth: 1.2, dash: [], doubleBorder: false, glow: false,
                         texture: .leaves, titleDesign: .rounded, titleTracking: 0,
                         leadingAccentBar: false)
        case "amore-knight": // 骑士：银蓝盾形衬线
            return .init(cardShape: .shield, bubbleShape: .shield, iconShape: .shield,
                         tabShape: .shield, cardRadius: 14, bubbleRadius: 14,
                         borderWidth: 1.2, dash: [], doubleBorder: true, glow: false,
                         texture: .lattice, titleDesign: .serif, titleTracking: 0.4,
                         leadingAccentBar: false)
        case "amore-vampire": // 血族：哥特尖拱衬线
            return .init(cardShape: .arch, bubbleShape: .arch, iconShape: .arch,
                         tabShape: .arch, cardRadius: 14, bubbleRadius: 14,
                         borderWidth: 1.2, dash: [], doubleBorder: false, glow: true,
                         texture: .gothicArches, titleDesign: .serif, titleTracking: 0.8,
                         leadingAccentBar: false)
        case "amore-xuezhang": // 阳光：笔记本横线
            return .init(cardShape: .rounded, bubbleShape: .rounded, iconShape: .rounded,
                         tabShape: .rounded, cardRadius: 14, bubbleRadius: 14,
                         borderWidth: 1.2, dash: [], doubleBorder: false, glow: false,
                         texture: .ruledPaper, titleDesign: .rounded, titleTracking: 0,
                         leadingAccentBar: true)
        case "amore-bazong": // 霸总：黑金极简大字距
            return .init(cardShape: .micro, bubbleShape: .micro, iconShape: .micro,
                         tabShape: .micro, cardRadius: 4, bubbleRadius: 6,
                         borderWidth: 1, dash: [], doubleBorder: false, glow: false,
                         texture: .pinstripes, titleDesign: .serif, titleTracking: 2.4,
                         leadingAccentBar: false)
        case "amore-shaonian": // 少年：蓝白细线
            return .init(cardShape: .rounded, bubbleShape: .rounded, iconShape: .capsule,
                         tabShape: .capsule, cardRadius: 18, bubbleRadius: 18,
                         borderWidth: 1, dash: [], doubleBorder: false, glow: false,
                         texture: .fineDiagonal, titleDesign: .default, titleTracking: 0,
                         leadingAccentBar: false)
        case "amore-doctor": // 医生：白青十字极简
            return .init(cardShape: .rounded, bubbleShape: .rounded, iconShape: .rounded,
                         tabShape: .rounded, cardRadius: 16, bubbleRadius: 16,
                         borderWidth: 1, dash: [], doubleBorder: false, glow: false,
                         texture: .plusGrid, titleDesign: .default, titleTracking: 0.2,
                         leadingAccentBar: false)
        case "amore-deepseek": // DeepSeek 纯黑：圆角实线细边、无纹理
            return .init(cardShape: .rounded, bubbleShape: .rounded, iconShape: .capsule,
                         tabShape: .capsule, cardRadius: 20, bubbleRadius: 20,
                         borderWidth: 1, dash: [], doubleBorder: false, glow: false,
                         texture: .dots, titleDesign: .default, titleTracking: 0,
                         leadingAccentBar: false)
        case "amore-esports": // 电竞：紫蓝斜切发光
            return .init(cardShape: .slant, bubbleShape: .slant, iconShape: .slant,
                         tabShape: .slant, cardRadius: 12, bubbleRadius: 12,
                         borderWidth: 1.4, dash: [], doubleBorder: false, glow: true,
                         texture: .speedLines, titleDesign: .monospaced, titleTracking: 0.6,
                         leadingAccentBar: false)
        default:
            return nil
        }
    }
}

@MainActor
extension AmoreThemed {
    static var style: AmoreVisualStyle? {
        AmoreVisualStyle.forCategory(ThemeManager.shared.activeCategory)
    }
    /// 各页面旧虚线描边统一走这里：只有蜜桃出虚线，其余按主题实线/无边。
    static var dashPattern: [CGFloat] { style?.dash ?? [] }
    static func strokeStyle(lineWidth: CGFloat) -> StrokeStyle {
        style?.strokeStyle(lineWidth: lineWidth) ?? StrokeStyle(lineWidth: lineWidth, dash: [7, 5])
    }
    static func titleFont(size: CGFloat, weight: Font.Weight = .semibold) -> Font {
        style?.titleFont(size: size, weight: weight) ?? .system(size: size, weight: weight)
    }
    static var titleTracking: CGFloat { style?.titleTracking ?? 0 }
    /// 卡片形状：主题切角/叶形/尖拱/盾形/微圆…，非主题保持原圆角。
    static func cardShape(radius: CGFloat = 24) -> AmoreInsetShape {
        guard let style else { return AmoreInsetShape(kind: .rounded, radius: radius) }
        return AmoreInsetShape(kind: style.cardShape, radius: style.cardRadius)
    }
}

/// 主题形状（可内缩描边）：卡片/气泡/图标容器/tab/输入栏共用。
struct AmoreInsetShape: InsettableShape {
    let kind: AmoreShapeKind
    var radius: CGFloat = 16
    var insetAmount: CGFloat = 0

    func inset(by amount: CGFloat) -> AmoreInsetShape {
        var copy = self
        copy.insetAmount += amount
        return copy
    }

    func path(in rect: CGRect) -> Path {
        let r = rect.insetBy(dx: insetAmount, dy: insetAmount)
        guard r.width > 0, r.height > 0 else { return Path() }
        let rad = min(radius, min(r.width, r.height) / 2)
        switch kind {
        case .capsule:
            return Path(roundedRect: r, cornerRadius: r.height / 2, style: .continuous)
        case .rounded, .micro:
            return Path(roundedRect: r, cornerRadius: rad, style: .continuous)
        case .bubbleTail:
            return UnevenRoundedRectangle(
                topLeadingRadius: rad, bottomLeadingRadius: rad,
                bottomTrailingRadius: min(5, rad), topTrailingRadius: rad,
                style: .continuous).path(in: r)
        case .leaf:
            return UnevenRoundedRectangle(
                topLeadingRadius: rad, bottomLeadingRadius: 4,
                bottomTrailingRadius: rad, topTrailingRadius: 4,
                style: .continuous).path(in: r)
        case .ink:
            return UnevenRoundedRectangle(
                topLeadingRadius: rad, bottomLeadingRadius: rad * 0.55,
                bottomTrailingRadius: rad, topTrailingRadius: rad * 0.4,
                style: .continuous).path(in: r)
        case .cut:
            let c = min(max(rad, 8), min(r.width, r.height) / 2.5)
            var p = Path()
            p.move(to: CGPoint(x: r.minX + c, y: r.minY))
            p.addLine(to: CGPoint(x: r.maxX, y: r.minY))
            p.addLine(to: CGPoint(x: r.maxX, y: r.maxY - c))
            p.addLine(to: CGPoint(x: r.maxX - c, y: r.maxY))
            p.addLine(to: CGPoint(x: r.minX, y: r.maxY))
            p.addLine(to: CGPoint(x: r.minX, y: r.minY + c))
            p.closeSubpath()
            return p
        case .slant:
            let s = min(12, r.width * 0.09)
            var p = Path()
            p.move(to: CGPoint(x: r.minX + s, y: r.minY))
            p.addLine(to: CGPoint(x: r.maxX, y: r.minY))
            p.addLine(to: CGPoint(x: r.maxX - s, y: r.maxY))
            p.addLine(to: CGPoint(x: r.minX, y: r.maxY))
            p.closeSubpath()
            return p
        case .arch:
            let apex = min(14, r.height * 0.24)
            let cr = min(8, rad)
            var p = Path()
            p.move(to: CGPoint(x: r.minX, y: r.maxY - cr))
            p.addLine(to: CGPoint(x: r.minX, y: r.minY + apex))
            p.addQuadCurve(to: CGPoint(x: r.midX, y: r.minY),
                           control: CGPoint(x: r.minX, y: r.minY + apex * 0.15))
            p.addQuadCurve(to: CGPoint(x: r.maxX, y: r.minY + apex),
                           control: CGPoint(x: r.maxX, y: r.minY + apex * 0.15))
            p.addLine(to: CGPoint(x: r.maxX, y: r.maxY - cr))
            p.addQuadCurve(to: CGPoint(x: r.maxX - cr, y: r.maxY),
                           control: CGPoint(x: r.maxX, y: r.maxY))
            p.addLine(to: CGPoint(x: r.minX + cr, y: r.maxY))
            p.addQuadCurve(to: CGPoint(x: r.minX, y: r.maxY - cr),
                           control: CGPoint(x: r.minX, y: r.maxY))
            p.closeSubpath()
            return p
        case .shield:
            let cr = min(10, rad)
            let depth = min(14, r.height * 0.2)
            var p = Path()
            p.move(to: CGPoint(x: r.minX + cr, y: r.minY))
            p.addLine(to: CGPoint(x: r.maxX - cr, y: r.minY))
            p.addQuadCurve(to: CGPoint(x: r.maxX, y: r.minY + cr),
                           control: CGPoint(x: r.maxX, y: r.minY))
            p.addLine(to: CGPoint(x: r.maxX, y: r.maxY - depth))
            p.addQuadCurve(to: CGPoint(x: r.midX, y: r.maxY),
                           control: CGPoint(x: r.maxX, y: r.maxY - depth * 0.15))
            p.addQuadCurve(to: CGPoint(x: r.minX, y: r.maxY - depth),
                           control: CGPoint(x: r.minX, y: r.maxY - depth * 0.15))
            p.addLine(to: CGPoint(x: r.minX, y: r.minY + cr))
            p.addQuadCurve(to: CGPoint(x: r.minX + cr, y: r.minY),
                           control: CGPoint(x: r.minX, y: r.minY))
            p.closeSubpath()
            return p
        }
    }
}

/// 主题卡片面：形状填充 + 边框（虚线/实线/双线/无边）+ 发光/竖栏点缀。
struct AmoreThemeCardSurface: View {
    let palette: AmoreThemePalette
    let style: AmoreVisualStyle
    var radius: CGFloat? = nil
    var body: some View {
        let shape = AmoreInsetShape(kind: style.cardShape,
                                    radius: radius ?? style.cardRadius)
        ZStack {
            shape.fill(palette.card.opacity(palette.isDark ? 0.88 : 0.96))
                .shadow(color: style.glow ? palette.dash.opacity(0.45)
                        : palette.dash.opacity(palette.isDark ? 0.24 : 0.14),
                        radius: style.glow ? 9 : 5, y: 2)
            if style.doubleBorder {
                shape.inset(by: 4).strokeBorder(palette.dash.opacity(0.55), lineWidth: 0.7)
            }
            if style.borderWidth > 0 {
                shape.strokeBorder(palette.dash, style: style.strokeStyle(lineWidth: 1.5))
            }
            if style.leadingAccentBar {
                // 公子竖排 / 阳光笔记本装订线：左缘竖栏。
                HStack(spacing: 0) {
                    Rectangle().fill(palette.dash.opacity(0.75)).frame(width: 3)
                    Spacer(minLength: 0)
                }
                .clipShape(shape)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// 背景纹理层（静态光栅化进 AmoreBackgroundRaster 后只是贴图）。
struct AmoreThemeTexture: View {
    let palette: AmoreThemePalette
    let style: AmoreVisualStyle
    var body: some View {
        Canvas { context, size in
            let ink = palette.dash
            switch style.texture {
            case .dots:
                drawDots(context, size, color: palette.dot.opacity(0.5))
            case .damask:
                drawSparkle(context, size, color: palette.dot)
                drawArcs(context, size, color: ink.opacity(0.16))
            case .circuit:
                drawGrid(context, size, spacing: 44, color: ink.opacity(0.14))
                drawCircuitNodes(context, size, color: ink.opacity(0.5))
            case .hexGrid:
                drawHexDots(context, size, color: ink.opacity(0.28))
            case .inkWash:
                drawInkBlobs(context, size, color: ink)
                drawPaperFibers(context, size, color: palette.muted.opacity(0.12))
            case .bambooColumns:
                drawBamboo(context, size, color: ink)
                drawPaperFibers(context, size, color: palette.muted.opacity(0.10))
            case .leaves:
                drawLeaves(context, size, color: ink)
            case .lattice:
                drawLattice(context, size, color: ink.opacity(0.22))
            case .gothicArches:
                drawArches(context, size, color: ink.opacity(0.20))
                drawSparkle(context, size, color: palette.dot)
            case .ruledPaper:
                drawRuled(context, size, line: ink.opacity(0.35),
                          margin: palette.primary.opacity(0.45))
            case .pinstripes:
                drawPinstripes(context, size, color: ink.opacity(0.13))
            case .fineDiagonal:
                drawDiagonal(context, size, spacing: 26, color: ink.opacity(0.16))
            case .plusGrid:
                drawPlus(context, size, color: ink.opacity(0.4))
            case .speedLines:
                drawDiagonal(context, size, spacing: 54, color: ink.opacity(0.22))
                drawSparkle(context, size, color: palette.dot)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func seeded(_ seedStart: UInt64) -> () -> Double {
        var seed = seedStart
        return {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Double(seed >> 33) / Double(UInt32.max)
        }
    }

    private func drawDots(_ context: GraphicsContext, _ size: CGSize, color: Color) {
        let spacing: CGFloat = 42
        var row = 0
        var y: CGFloat = spacing / 2
        while y < size.height + spacing {
            var x: CGFloat = (row % 2 == 0) ? spacing / 2 : spacing
            while x < size.width + spacing {
                let d: CGFloat = ((row + Int(x / spacing)) % 3 == 0) ? 8 : 5
                context.fill(Path(ellipseIn: CGRect(x: x - d / 2, y: y - d / 2, width: d, height: d)),
                             with: .color(color))
                x += spacing
            }
            y += spacing
            row += 1
        }
    }

    private func drawSparkle(_ context: GraphicsContext, _ size: CGSize, color: Color) {
        let next = seeded(0x2545F4914F6CDD1D)
        let count = max(60, Int(size.width * size.height / 5200))
        for _ in 0..<count {
            let x = CGFloat(next()) * size.width
            let y = CGFloat(next()) * size.height
            let d = 1.2 + CGFloat(next()) * 2.6
            let alpha = 0.25 + next() * 0.6
            context.fill(Path(ellipseIn: CGRect(x: x - d / 2, y: y - d / 2, width: d, height: d)),
                         with: .color(color.opacity(alpha)))
            if d > 3.1 {
                var star = Path()
                let r = d * 2.4
                star.move(to: CGPoint(x: x - r, y: y)); star.addLine(to: CGPoint(x: x + r, y: y))
                star.move(to: CGPoint(x: x, y: y - r)); star.addLine(to: CGPoint(x: x, y: y + r))
                context.stroke(star, with: .color(color.opacity(alpha * 0.55)), lineWidth: 0.7)
            }
        }
    }

    private func drawArcs(_ context: GraphicsContext, _ size: CGSize, color: Color) {
        // 锦缎扇纹：交错半圆弧。
        let r: CGFloat = 46
        var row = 0
        var y: CGFloat = 0
        while y < size.height + r {
            var x: CGFloat = (row % 2 == 0) ? 0 : r
            while x < size.width + r {
                var p = Path()
                p.addArc(center: CGPoint(x: x, y: y), radius: r,
                         startAngle: .degrees(0), endAngle: .degrees(180), clockwise: false)
                context.stroke(p, with: .color(color), lineWidth: 1)
                x += r * 2
            }
            y += r * 0.72
            row += 1
        }
    }

    private func drawGrid(_ context: GraphicsContext, _ size: CGSize,
                          spacing: CGFloat, color: Color) {
        var p = Path()
        var x: CGFloat = spacing
        while x < size.width { p.move(to: CGPoint(x: x, y: 0)); p.addLine(to: CGPoint(x: x, y: size.height)); x += spacing }
        var y: CGFloat = spacing
        while y < size.height { p.move(to: CGPoint(x: 0, y: y)); p.addLine(to: CGPoint(x: size.width, y: y)); y += spacing }
        context.stroke(p, with: .color(color), lineWidth: 0.7)
    }

    private func drawCircuitNodes(_ context: GraphicsContext, _ size: CGSize, color: Color) {
        let next = seeded(0x9E3779B97F4A7C15)
        for _ in 0..<46 {
            let x = (CGFloat(next()) * size.width / 44).rounded() * 44
            let y = (CGFloat(next()) * size.height / 44).rounded() * 44
            context.fill(Path(ellipseIn: CGRect(x: x - 2.5, y: y - 2.5, width: 5, height: 5)),
                         with: .color(color))
            var trace = Path()
            trace.move(to: CGPoint(x: x, y: y))
            trace.addLine(to: CGPoint(x: x + (next() > 0.5 ? 44 : -44), y: y))
            trace.addLine(to: CGPoint(x: x + (next() > 0.5 ? 44 : -44), y: y + 44))
            context.stroke(trace, with: .color(color.opacity(0.55)), lineWidth: 1.1)
        }
    }

    private func drawHexDots(_ context: GraphicsContext, _ size: CGSize, color: Color) {
        let spacing: CGFloat = 34
        var row = 0
        var y: CGFloat = spacing / 2
        while y < size.height + spacing {
            var x: CGFloat = (row % 2 == 0) ? spacing / 2 : spacing
            while x < size.width + spacing {
                var hex = Path()
                for i in 0..<6 {
                    let a = Double(i) * .pi / 3 + .pi / 6
                    let pt = CGPoint(x: x + CGFloat(5 * cos(a)), y: y + CGFloat(5 * sin(a)))
                    if i == 0 { hex.move(to: pt) } else { hex.addLine(to: pt) }
                }
                hex.closeSubpath()
                context.stroke(hex, with: .color(color), lineWidth: 0.9)
                x += spacing
            }
            y += spacing * 0.87
            row += 1
        }
    }

    private func drawInkBlobs(_ context: GraphicsContext, _ size: CGSize, color: Color) {
        // 宣纸墨晕：大面积低透明椭圆叠层 + 远山弧线。
        let blobs: [(CGFloat, CGFloat, CGFloat, CGFloat, Double)] = [
            (0.85, 0.12, 300, 150, 0.10), (0.1, 0.55, 340, 180, 0.08),
            (0.8, 0.85, 380, 200, 0.12), (0.25, 0.95, 300, 140, 0.07),
        ]
        for (fx, fy, w, h, alpha) in blobs {
            let rect = CGRect(x: size.width * fx - w / 2, y: size.height * fy - h / 2,
                              width: w, height: h)
            context.fill(Path(ellipseIn: rect), with: .color(color.opacity(alpha)))
        }
        var hills = Path()
        hills.move(to: CGPoint(x: 0, y: size.height * 0.88))
        hills.addQuadCurve(to: CGPoint(x: size.width * 0.45, y: size.height * 0.8),
                           control: CGPoint(x: size.width * 0.2, y: size.height * 0.74))
        hills.addQuadCurve(to: CGPoint(x: size.width, y: size.height * 0.86),
                           control: CGPoint(x: size.width * 0.72, y: size.height * 0.76))
        context.stroke(hills, with: .color(color.opacity(0.28)), lineWidth: 1.4)
    }

    private func drawPaperFibers(_ context: GraphicsContext, _ size: CGSize, color: Color) {
        let next = seeded(0x123456789ABCDEF)
        var p = Path()
        for _ in 0..<220 {
            let x = CGFloat(next()) * size.width
            let y = CGFloat(next()) * size.height
            let len = 4 + next() * 9
            p.move(to: CGPoint(x: x, y: y))
            p.addLine(to: CGPoint(x: x + len, y: y + CGFloat(next() - 0.5) * 3))
        }
        context.stroke(p, with: .color(color), lineWidth: 0.6)
    }

    private func drawBamboo(_ context: GraphicsContext, _ size: CGSize, color: Color) {
        // 竖排竹影：右侧竖竹节 + 斜叶。
        for (index, fx) in [CGFloat(0.86), 0.93, 0.97].enumerated() {
            let x = size.width * fx
            let alpha = 0.20 - Double(index) * 0.05
            var stalk = Path()
            stalk.move(to: CGPoint(x: x, y: 0))
            stalk.addLine(to: CGPoint(x: x, y: size.height))
            context.stroke(stalk, with: .color(color.opacity(alpha)), lineWidth: 5)
            var y: CGFloat = 60
            while y < size.height {
                var joint = Path()
                joint.move(to: CGPoint(x: x - 4, y: y))
                joint.addLine(to: CGPoint(x: x + 4, y: y))
                context.stroke(joint, with: .color(color.opacity(alpha + 0.12)), lineWidth: 1.6)
                var leaf = Path()
                leaf.move(to: CGPoint(x: x, y: y))
                leaf.addQuadCurve(to: CGPoint(x: x - 44, y: y - 18),
                                  control: CGPoint(x: x - 22, y: y - 20))
                leaf.addQuadCurve(to: CGPoint(x: x, y: y),
                                  control: CGPoint(x: x - 20, y: y - 2))
                context.fill(leaf, with: .color(color.opacity(alpha * 0.8)))
                y += 128
            }
        }
    }

    private func drawLeaves(_ context: GraphicsContext, _ size: CGSize, color: Color) {
        let next = seeded(0x0F1E2D3C4B5A6978)
        for _ in 0..<42 {
            let x = CGFloat(next()) * size.width
            let y = CGFloat(next()) * size.height
            let len = 16 + next() * 22
            let angle = next() * Double.pi * 2
            let tip = CGPoint(x: x + len * CGFloat(cos(angle)), y: y + len * CGFloat(sin(angle)))
            let side = CGPoint(x: x + len * 0.45 * CGFloat(cos(angle + 0.7)),
                               y: y + len * 0.45 * CGFloat(sin(angle + 0.7)))
            let side2 = CGPoint(x: x + len * 0.45 * CGFloat(cos(angle - 0.7)),
                                y: y + len * 0.45 * CGFloat(sin(angle - 0.7)))
            var leaf = Path()
            leaf.move(to: CGPoint(x: x, y: y))
            leaf.addQuadCurve(to: tip, control: side)
            leaf.addQuadCurve(to: CGPoint(x: x, y: y), control: side2)
            context.fill(leaf, with: .color(color.opacity(0.10 + next() * 0.10)))
        }
    }

    private func drawLattice(_ context: GraphicsContext, _ size: CGSize, color: Color) {
        let spacing: CGFloat = 38
        var p = Path()
        var x: CGFloat = -size.height
        while x < size.width + size.height {
            p.move(to: CGPoint(x: x, y: 0))
            p.addLine(to: CGPoint(x: x + size.height, y: size.height))
            p.move(to: CGPoint(x: x + size.height, y: 0))
            p.addLine(to: CGPoint(x: x, y: size.height))
            x += spacing
        }
        context.stroke(p, with: .color(color), lineWidth: 0.7)
    }

    private func drawArches(_ context: GraphicsContext, _ size: CGSize, color: Color) {
        let w: CGFloat = 118
        var x: CGFloat = 10
        while x < size.width {
            var p = Path()
            let top: CGFloat = 26
            let bottom = size.height - 10
            p.move(to: CGPoint(x: x, y: bottom))
            p.addLine(to: CGPoint(x: x, y: top + 70))
            p.addQuadCurve(to: CGPoint(x: x + w / 2, y: top),
                           control: CGPoint(x: x, y: top + 8))
            p.addQuadCurve(to: CGPoint(x: x + w, y: top + 70),
                           control: CGPoint(x: x + w, y: top + 8))
            p.addLine(to: CGPoint(x: x + w, y: bottom))
            context.stroke(p, with: .color(color), lineWidth: 1.2)
            x += w + 14
        }
    }

    private func drawRuled(_ context: GraphicsContext, _ size: CGSize,
                           line: Color, margin: Color) {
        var p = Path()
        var y: CGFloat = 44
        while y < size.height {
            p.move(to: CGPoint(x: 0, y: y))
            p.addLine(to: CGPoint(x: size.width, y: y))
            y += 34
        }
        context.stroke(p, with: .color(line), lineWidth: 0.8)
        var m = Path()
        m.move(to: CGPoint(x: 34, y: 0))
        m.addLine(to: CGPoint(x: 34, y: size.height))
        context.stroke(m, with: .color(margin), lineWidth: 1.2)
    }

    private func drawPinstripes(_ context: GraphicsContext, _ size: CGSize, color: Color) {
        var p = Path()
        var x: CGFloat = 30
        while x < size.width {
            p.move(to: CGPoint(x: x, y: 0))
            p.addLine(to: CGPoint(x: x, y: size.height))
            x += 60
        }
        context.stroke(p, with: .color(color), lineWidth: 0.8)
    }

    private func drawDiagonal(_ context: GraphicsContext, _ size: CGSize,
                              spacing: CGFloat, color: Color) {
        var p = Path()
        var x: CGFloat = -size.height
        while x < size.width {
            p.move(to: CGPoint(x: x, y: size.height))
            p.addLine(to: CGPoint(x: x + size.height, y: 0))
            x += spacing
        }
        context.stroke(p, with: .color(color), lineWidth: 0.8)
    }

    private func drawPlus(_ context: GraphicsContext, _ size: CGSize, color: Color) {
        let spacing: CGFloat = 56
        var p = Path()
        var row = 0
        var y: CGFloat = spacing / 2
        while y < size.height + spacing {
            var x: CGFloat = (row % 2 == 0) ? spacing / 2 : spacing
            while x < size.width + spacing {
                p.move(to: CGPoint(x: x - 5, y: y)); p.addLine(to: CGPoint(x: x + 5, y: y))
                p.move(to: CGPoint(x: x, y: y - 5)); p.addLine(to: CGPoint(x: x, y: y + 5))
                x += spacing
            }
            y += spacing
            row += 1
        }
        context.stroke(p, with: .color(color), lineWidth: 1.4)
    }
}
