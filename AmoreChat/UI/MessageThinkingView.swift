import SwiftUI

/// A request opting in is distinct from the provider returning a reasoning body.
/// Never invent reasoning, and never expose unsolicited reasoning from an off request.
struct MessageThinkingPresentation: Equatable {
    let message: ChatMessage
    let showProcess: Bool
    var hasReasoning: Bool {
        message.reasoning?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
    }
    var visible: Bool {
        message.role == .assistant && showProcess && message.thinkingRequested != false &&
            (hasReasoning || message.thinkingRequested == true)
    }
    var awaitingReasoning: Bool {
        visible && message.status == .streaming && message.content.isEmpty
    }
    var title: String {
        if awaitingReasoning { return "正在思考…" }
        if message.status == .failed && message.content.isEmpty { return "思考已中断" }
        if hasReasoning {
            if let duration = message.reasoningDuration, duration.isFinite, duration > 0 {
                let seconds = Int(min(86_400, max(1, duration.rounded())))
                return "已思考（用时 \(seconds) 秒）"
            }
            return "已思考"
        }
        return message.status == .streaming ? "思考模式已开启" : "思考已开启，模型未返回思考过程"
    }
}

struct MessageThinkingView: View {
    let message: ChatMessage
    let showProcess: Bool
    @AppStorage("standalone.reasoning.autoFold") private var autoFold = true
    @State private var open = false
    @ScaledMetric(relativeTo: .subheadline) private var labelSize: CGFloat = 15.5
    private var presentation: MessageThinkingPresentation {
        MessageThinkingPresentation(message: message, showProcess: showProcess)
    }
    var body: some View {
        if presentation.visible {
            VStack(alignment: .leading, spacing: 10) {
                Button {
                    if presentation.hasReasoning { open.toggle() }
                } label: {
                    HStack(spacing: 8) {
                        if presentation.awaitingReasoning {
                            ThinkingDots()
                        } else if message.thinkingRequested == true {
                            DeepThinkingGlyph()
                        }
                        Text(presentation.title)
                        if presentation.hasReasoning {
                            Image(systemName: open ? "chevron.down" : "chevron.right")
                                .font(.caption.weight(.semibold))
                        }
                    }
                    .foregroundStyle(ChatTheme.muted)
                    .font(.system(size: labelSize, weight: .regular))
                    .frame(minHeight: 37, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("message.reasoning")
                .accessibilityValue(presentation.hasReasoning ? (open ? "已展开" : "已折叠") : "等待思考内容")
                if open && presentation.hasReasoning, let reasoning = message.reasoning {
                    RichTextView(source: reasoning, isReasoning: true, isStreaming: presentation.awaitingReasoning)
                        .equatable()
                        .foregroundStyle(ChatTheme.muted)
                        .padding(.leading, 14)
                        .overlay(alignment: .leading) { ChatTheme.line.frame(width: 1) }
                        .accessibilityIdentifier("message.reasoning.content")
                        .padding(.bottom, 7)
                }
            }
            .onAppear { open = presentation.awaitingReasoning || !autoFold }
            .onChange(of: presentation.awaitingReasoning) { wasThinking, thinking in
                if thinking { open = true }
                else if wasThinking && autoFold { open = false }
            }
            .onChange(of: autoFold) { _, fold in
                if !presentation.awaitingReasoning { open = !fold }
            }
        }
    }
}
