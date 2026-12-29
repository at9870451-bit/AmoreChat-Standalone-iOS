import SwiftUI

/// 主题动态背景开关（设置 → 个性化）。默认开；减动效/切后台自动停。
enum AmoreAmbientSettings {
    static let enabledKey = "amore.ambientParticles.enabled"
}

/// Cheap, non-interactive ambient layer driven by the theme's `animations`
/// block, plus per-theme particles for the built-in sticker themes.
/// Fixed particle counts and a 20fps timeline keep it from competing
/// with the chat scroll; it renders nothing when disabled or reduced motion.
struct ThemeAmbientOverlay: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(AmoreAmbientSettings.enabledKey) private var particlesEnabled = true
    var preview: ThemeConfig.Animations? = nil
    /// 非聊天 tab 时停粒子（四页保活隐藏页不跑 20fps，SwiftUI TimelineView paused 思路）。
    var active: Bool = true
    private var effect: ThemeConfig.Animations? { preview ?? ThemeManager.shared.animations }

    /// 内置贴纸主题的轻量动态背景：只在聊天页（preview 为空）跑，
    /// 主题编辑预览不串入当前主题粒子。20fps、18 粒，Canvas 一次绘制。
    private var amorePalette: AmoreThemePalette? {
        guard active, preview == nil, particlesEnabled, !reduceMotion, scenePhase == .active else { return nil }
        return AmoreThemed.palette
    }

    /// AI 自定义主题的粒子（snow/fireworks 走 animations，其余走这里）：
    /// 颜色取主题图标 tint，形态按 AIThemeRuntime.particle。
    private var aiParticle: (kind: AmoreParticleKind, color: Color)? {
        guard active, preview == nil, particlesEnabled, !reduceMotion, scenePhase == .active,
              AmoreThemed.palette == nil,
              let particle = AIThemeRuntime.particle else { return nil }
        let kind: AmoreParticleKind
        switch particle {
        case "clouds": kind = .clouds
        case "petals": kind = .petals
        case "leaves": kind = .leaves
        case "neon": kind = .neonLines
        case "gold": kind = .goldDust
        case "dots": kind = .risingDots
        default: return nil
        }
        return (kind, ThemeManager.shared.color(.icon, fallback: ChatTheme.accent))
    }

    private var snowEnabled: Bool {
        active && !reduceMotion && scenePhase == .active && (effect?.snow?.enabled ?? false)
    }
    private var fireworksEnabled: Bool {
        active && !reduceMotion && scenePhase == .active && (effect?.fireworks?.enabled ?? false)
    }

    var body: some View {
        if snowEnabled || fireworksEnabled || amorePalette != nil || aiParticle != nil {
            TimelineView(.animation(minimumInterval: 1.0 / 20.0, paused: false)) { timeline in
                Canvas { context, size in
                    let t = timeline.date.timeIntervalSinceReferenceDate
                    if snowEnabled { drawSnow(&context, size: size, time: t) }
                    if fireworksEnabled { drawFireworks(&context, size: size, time: t) }
                    if let palette = amorePalette {
                        drawAmoreParticles(&context, size: size, time: t, palette: palette)
                    }
                    if let ai = aiParticle {
                        drawParticles(&context, size: size, time: t, kind: ai.kind, color: ai.color)
                    }
                }
            }
            .allowsHitTesting(false)
            .ignoresSafeArea()
            .accessibilityHidden(true)
        }
    }

    /// 按主题区分的粒子形态：蜜桃云朵飘/御姐玫瑰瓣/赛博霓虹线/森系叶/
    /// 国风·公子竹叶/霸总金尘等。确定性种子排布，无逐帧分配大数组。
    private func drawAmoreParticles(_ context: inout GraphicsContext, size: CGSize,
                                    time t: TimeInterval, palette: AmoreThemePalette) {
        guard size.width > 1, size.height > 1 else { return }
        let kind: AmoreParticleKind
        switch palette.category {
        case "amore-pink": kind = .clouds
        case "amore-yujie", "amore-vampire": kind = .petals
        case "amore-cyber", "amore-saibo", "amore-esports": kind = .neonLines
        case "amore-senxi", "amore-guofeng", "amore-gongzi": kind = .leaves
        case "amore-bazong", "amore-knight": kind = .goldDust
        default: kind = .risingDots // 少年/学长/医生：上浮光点
        }
        drawParticles(&context, size: size, time: t, kind: kind, color: palette.accentText)
    }

    private func drawParticles(_ context: inout GraphicsContext, size: CGSize,
                               time t: TimeInterval, kind: AmoreParticleKind, color: Color) {
        guard size.width > 1, size.height > 1 else { return }
        let count = 18
        for i in 0..<count {
            let seed = Double(i) * 12.9898
            let baseX = (sin(seed) * 0.5 + 0.5) * size.width
            let speed = 0.016 + Double(i % 5) * 0.004
            let phase = (t * speed + Double(i) * 0.173).truncatingRemainder(dividingBy: 1)
            let sway = sin(t * 0.5 + seed) * 14
            let alpha = 0.16 + 0.22 * (0.5 + 0.5 * sin(t * 0.7 + seed * 2))
            switch kind {
            case .neonLines:
                // 横向霓虹短线快速划过，纵向位置固定分层。
                let y = (cos(seed) * 0.5 + 0.5) * size.height
                let x = phase * (size.width + 120) - 60
                var line = Path()
                line.move(to: CGPoint(x: x, y: y))
                line.addLine(to: CGPoint(x: x + 34 + Double(i % 3) * 16, y: y))
                context.stroke(line, with: .color(color.opacity(alpha + 0.12)), lineWidth: 1.6)
            case .risingDots, .goldDust:
                let y = (1 - phase) * (size.height + 40) - 20
                let radius = kind == .goldDust ? 1.3 + Double(i % 3) * 0.9 : 2.2 + Double(i % 3) * 1.4
                let rect = CGRect(x: baseX + sway - radius, y: y - radius,
                                  width: radius * 2, height: radius * 2)
                context.fill(Path(ellipseIn: rect), with: .color(color.opacity(alpha + 0.1)))
                if kind == .goldDust && i % 4 == 0 {
                    var star = Path()
                    let r = radius * 3.2
                    let cx = baseX + sway
                    star.move(to: CGPoint(x: cx - r, y: y)); star.addLine(to: CGPoint(x: cx + r, y: y))
                    star.move(to: CGPoint(x: cx, y: y - r)); star.addLine(to: CGPoint(x: cx, y: y + r))
                    context.stroke(star, with: .color(color.opacity(alpha * 0.8)), lineWidth: 0.7)
                }
            case .clouds, .petals, .leaves:
                // 下飘：云朵为横椭圆，花瓣/叶为旋转竖椭圆。
                let y = phase * (size.height + 60) - 30
                var local = context
                local.translateBy(x: baseX + sway, y: y)
                local.rotate(by: .radians(sin(t * 0.4 + seed) * 0.7))
                let w: CGFloat = kind == .clouds ? 16 + CGFloat(i % 3) * 7 : 6 + CGFloat(i % 3) * 2
                let h: CGFloat = kind == .clouds ? w * 0.45 : w * 1.7
                let rect = CGRect(x: -w / 2, y: -h / 2, width: w, height: h)
                local.fill(Path(ellipseIn: rect),
                           with: .color(color.opacity(kind == .clouds ? alpha * 0.8 : alpha)))
            }
        }
    }

    private enum AmoreParticleKind { case clouds, petals, neonLines, leaves, goldDust, risingDots }

    private func drawSnow(_ context: inout GraphicsContext, size: CGSize, time t: TimeInterval) {
        let count = Int(ThemeProtocol.clamped(effect?.snow?.density, 1...48, fallback: 30))
        let speed = ThemeProtocol.clamped(effect?.snow?.speed, 0.25...3, fallback: 1)
        for i in 0..<count {
            // Deterministic pseudo-random layout: no per-frame allocation.
            let seed = Double(i) * 12.9898
            let x = (sin(seed) * 0.5 + 0.5) * size.width
            let phase = (t * 0.04 * speed + Double(i) * 0.137).truncatingRemainder(dividingBy: 1)
            let y = phase * (size.height + 40) - 20
            let radius = 1.4 + (Double(i % 3) * 0.9)
            let opacity = 0.35 + 0.4 * (sin(t * 0.6 + seed).magnitude)
            let rect = CGRect(x: x, y: y, width: radius * 2, height: radius * 2)
            context.fill(Path(ellipseIn: rect), with: .color(.white.opacity(opacity)))
        }
    }

    private func drawFireworks(_ context: inout GraphicsContext, size: CGSize, time t: TimeInterval) {
        let bursts = min(7, Int(ThemeProtocol.clamped(effect?.fireworks?.density, 1...48, fallback: 12)))
        let speed = ThemeProtocol.clamped(effect?.fireworks?.speed, 0.25...3, fallback: 1)
        let gold = Color(red: 0.91, green: 0.72, blue: 0.35)
        let red = Color(red: 0.78, green: 0.06, blue: 0.18)
        for b in 0..<bursts {
            let cycle = 3.2
            let offset = Double(b) * 0.73
            let phase = ((t * speed + offset).truncatingRemainder(dividingBy: cycle)) / cycle
            let originX = (sin(Double(b) * 7.31) * 0.5 + 0.5) * size.width
            let originY = (cos(Double(b) * 3.17) * 0.5 + 0.5) * size.height * 0.55
            let radius = phase * 90
            let alpha = max(0, 1 - phase) * 0.55
            guard alpha > 0.02 else { continue }
            let color = b % 2 == 0 ? gold : red
            for spoke in 0..<8 {
                let angle = Double(spoke) * .pi / 4 + Double(b)
                let point = CGPoint(x: originX + cos(angle) * radius, y: originY + sin(angle) * radius)
                var dot = Path(ellipseIn: CGRect(x: point.x - 1.5, y: point.y - 1.5, width: 3, height: 3))
                dot.addEllipse(in: CGRect(x: point.x - 1.5, y: point.y - 1.5, width: 3, height: 3))
                context.fill(dot, with: .color(color.opacity(alpha)))
            }
        }
    }
}

private extension Int {
    func clamped(to range: ClosedRange<Int>) -> Int { Swift.min(Swift.max(self, range.lowerBound), range.upperBound) }
}
/// Native launch screen stays static; this first-frame decoration is driven by the current theme.
@MainActor struct ThemeFestivalSplash: View {
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var displayed = false
    var body: some View {
        let config = ThemeManager.shared.config
        let splash = config.animations?.splash
        let festival = splash?.festival ?? config.themeCategory
        let active = splash?.enabled == true && (festival == "christmas" || festival == "spring")
        let id = active ? "\(config.themeId ?? 0):\(config.themeVersion ?? 0):\(festival ?? "")" : "none"
        ZStack(alignment: .top) {
            if active, displayed, scenePhase == .active {
                VStack(spacing: 0) {
                    Text(festival == "christmas" ? "🎄 圣诞快乐 ❄" : "🧧 新春大吉 🏮")
                        .font(.subheadline.weight(.semibold)).padding(.horizontal, 14).padding(.vertical, 7)
                        .foregroundStyle(ThemeComposerAppearance.color(config.cards?.fg, ChatTheme.text))
                        .background(ChatTheme.surface.opacity(0.94), in: Capsule())
                    if let image = splash?.imageUrl ?? config.assets?.splash {
                        ThemeImageLayer(raw: image,bundledName: nil,fit: true,alpha: 1,blur: 0).frame(maxHeight: 140)
                    }
                }.padding(.top, 62)
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .accessibilityHidden(true).allowsHitTesting(false)
            .task(id: id) {
                guard active, !reduceMotion else { displayed = false; return }
                displayed = true
                try? await Task.sleep(for: .seconds(1.9))
                if !Task.isCancelled { displayed = false }
            }
    }
}
