import SwiftUI
import UIKit

/// 趴在输入栏上方的像素小人挂件（每主题一个 Canvas 像素小人，见 PixelCompanionFigure，
/// 小尺寸不挡按钮）。
/// 1.5 秒内连点 3 下触发戳一戳：小人冒气泡 + 感叹号动画，
/// 聊天流插系统小条并走当前模型回一句话（见 ChatController.sendPixelPoke）。
/// 触发后 8 秒冷却，生成中不计数，防连点刷屏。
@MainActor
struct PixelPokeCompanion: View {
    @Bindable var controller: ChatController
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var tapTimes: [Date] = []
    @State private var cooldownUntil: Date?
    @State private var bubbleText: String?
    @State private var bubbleToken = 0
    @State private var showExclaim = false
    @State private var bounce = false

    var body: some View {
        Button(action: handleTap) {
            ZStack(alignment: .topTrailing) {
                // 每主题不同像素小人（纯 Canvas 像素网格绘制）。
                PixelCompanionFigure(height: 40)
                    .scaleEffect(bounce ? 1.16 : 1)
                    .rotationEffect(.degrees(bounce ? -5 : 0))
                    .frame(width: 48, height: 40, alignment: .bottom)
                if showExclaim {
                    Text("!")
                        .font(.system(size: 13, weight: .heavy, design: .rounded))
                        .foregroundStyle(AmoreThemed.isActive ? AmoreThemed.onPrimary : .white)
                        .frame(width: 19, height: 19)
                        .background(AmoreThemed.isActive ? AmoreThemed.primary : ChatTheme.accent,
                                    in: Circle())
                        .overlay { Circle().strokeBorder(.white.opacity(0.85), lineWidth: 1.2) }
                        .scaleEffect(showExclaim ? 1 : 0.4)
                        .offset(x: 4, y: -8)
                        .accessibilityHidden(true)
                }
            }
            .frame(width: 48, height: 40)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .overlay(alignment: .top) {
            if let bubbleText {
                Text(bubbleText)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(AmoreThemed.isActive ? AmoreThemed.text : ChatTheme.text)
                    .fixedSize()
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .amoreGlass(radius: 999, thin: true, shadowRadius: 4)
                    .offset(y: -34)
                    .transition(.scale(scale: 0.7, anchor: .bottom).combined(with: .opacity))
                    .allowsHitTesting(false)
                    .accessibilityIdentifier("composer.pixelPoke.bubble")
            }
        }
        .accessibilityLabel("像素小人，连点三下戳一戳")
        .accessibilityIdentifier("composer.pixelPoke")
    }

    private func handleTap() {
        let now = Date.now
        // 冷却中只给一个小弹跳反馈，不计数、不重复触发。
        if let cooldownUntil, now < cooldownUntil {
            wiggle()
            return
        }
        if controller.isGenerating || controller.isLoading || controller.isImporting {
            tapTimes = []
            wiggle()
            showBubble("等一下，我还没回完")
            return
        }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        wiggle()
        tapTimes = tapTimes.filter { now.timeIntervalSince($0) <= 1.5 }
        tapTimes.append(now)
        guard tapTimes.count >= 3 else { return }
        tapTimes = []
        cooldownUntil = now.addingTimeInterval(8)
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        showBubble(["戳三下干嘛", "嗯？"].randomElement() ?? "嗯？", exclaim: true)
        controller.sendPixelPoke()
    }

    private func wiggle() {
        guard !reduceMotion else { return }
        withAnimation(.spring(response: 0.18, dampingFraction: 0.45)) { bounce = true }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(170))
            withAnimation(.spring(response: 0.28, dampingFraction: 0.55)) { bounce = false }
        }
    }

    private func showBubble(_ text: String, exclaim: Bool = false) {
        bubbleToken &+= 1
        let token = bubbleToken
        withAnimation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.6)) {
            bubbleText = text
            showExclaim = exclaim
        }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2.2))
            guard bubbleToken == token else { return }
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) {
                bubbleText = nil
                showExclaim = false
            }
        }
    }
}
