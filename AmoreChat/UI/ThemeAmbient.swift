import SwiftUI

/// Cheap, non-interactive ambient layer driven by the theme's `animations`
/// block. Fixed particle counts and a 30fps timeline keep it from competing
/// with the chat scroll; it renders nothing when the theme disables it or the
/// user asked for reduced motion.
struct ThemeAmbientOverlay: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    var preview: ThemeConfig.Animations? = nil
    private var effect: ThemeConfig.Animations? { preview ?? ThemeManager.shared.animations }

    private var snowEnabled: Bool {
        !reduceMotion && scenePhase == .active && (effect?.snow?.enabled ?? false)
    }
    private var fireworksEnabled: Bool {
        !reduceMotion && scenePhase == .active && (effect?.fireworks?.enabled ?? false)
    }

    var body: some View {
        if snowEnabled || fireworksEnabled {
            TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: false)) { timeline in
                Canvas { context, size in
                    let t = timeline.date.timeIntervalSinceReferenceDate
                    if snowEnabled { drawSnow(&context, size: size, time: t) }
                    if fireworksEnabled { drawFireworks(&context, size: size, time: t) }
                }
            }
            .allowsHitTesting(false)
            .ignoresSafeArea()
            .accessibilityHidden(true)
        }
    }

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
