import SwiftUI
import UIKit
import WebKit

/// A deliberately small, offline Markdown renderer; unsupported LaTeX remains readable.
struct RichTextView: View, Equatable {
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.source == rhs.source
            && lhs.isReasoning == rhs.isReasoning
            && lhs.isStreaming == rhs.isStreaming && lhs.isPlainText == rhs.isPlainText
            && lhs.assistantBubble == rhs.assistantBubble && lhs.bubbleTextColor == rhs.bubbleTextColor && lhs.operit == rhs.operit && lhs.themeVersion == rhs.themeVersion
    }
    let source: String
    var isReasoning = false
    var isStreaming = false
    var isPlainText = false
    var assistantBubble: ThemeConfig.Bubble? = nil
    var bubbleTextColor: Color? = nil
    var operit: OperitThemeValues? = nil
    var themeVersion: Int = 0
    var showsThemeMotif = true
    // At most one page is laid out, even after repeatedly browsing a huge message.
    @State private var pageOffset = 0
    @State private var followsStream = true
    @State private var rendering = MessageRenderState()
    @ScaledMetric(relativeTo: .body) private var bodySize: CGFloat = 16.5
    @ScaledMetric(relativeTo: .subheadline) private var reasoningSize: CGFloat = 15.5

    var body: some View {
        let page = isStreaming && followsStream
            ? VisibleTextWindow.latest(source)
            : VisibleTextWindow.page(source, startingAt: pageOffset)
        let visibleText = isReasoning || isPlainText ? page.text : MessageBubblePresentation.visibleText(page.text)
        VStack(alignment: .leading, spacing: 9) {
            if page.hasEarlier {
                Button("查看前一段") {
                    followsStream = false
                    pageOffset = max(0, page.range.lowerBound - VisibleTextWindow.byteLimit)
                }.font(.footnote).accessibilityIdentifier("message.text.previous")
            }
            if isReasoning || isPlainText {
                messageBody(visibleText)
            } else {
                messageBody(visibleText)
                    .modifier(ThemedMessageBubbleStyle(bubble: assistantBubble, isUser: false, operit: operit, showsMotif: showsThemeMotif))
                    .accessibilityIdentifier("message.assistant.content")
            }
            if page.hasLater {
                Button("展开下一段") {
                    followsStream = false
                    pageOffset = page.range.upperBound
                }.font(.footnote).accessibilityIdentifier("message.text.next")
            }
            if page.hasEarlier || page.hasLater {
                Text("长消息分段显示；复制、选择文本及分享仍使用完整原文")
                    .font(.caption).foregroundStyle(.secondary)
                if isStreaming && !followsStream {
                    Button("跟随最新内容") { followsStream = true }
                        .font(.footnote)
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .onChange(of: visibleText, initial: true) { _, value in
            if !isPlainText { rendering.update(source: value, isStreaming: isStreaming, windowStart: page.range.lowerBound) }
        }
        .onChange(of: isStreaming) { wasStreaming, value in
            if wasStreaming && !value && followsStream {
                pageOffset = max(0, page.totalBytes - VisibleTextWindow.byteLimit)
            }
            if !isPlainText { rendering.update(source: visibleText, isStreaming: value, windowStart: page.range.lowerBound) }
        }
        .onAppear {
            if !isPlainText { rendering.update(source: visibleText, isStreaming: isStreaming, windowStart: page.range.lowerBound) }
        }
        .onDisappear { rendering.stop() }
    }

    private func messageBody(_ visibleText: String) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            if isPlainText {
                Text(verbatim: visibleText).font(.system(size: bodySize, weight: .regular))
            } else {
                if let snapshot = rendering.snapshot {
                    ForEach(snapshot.blocks) { block in
                        switch block.content {
                        case .text(let text): prose(Text(text) + Text(verbatim: inlineTail(for: block)))
                        case .blank: Color.clear.frame(width: 0, height: 4).accessibilityHidden(true)
                        case .code(let language, let code, let highlighted):
                            codeBlock(language, code, highlighted: highlighted)
                        case .table(let rows, let columns): table(rows, columns: columns)
                        case .formula(let input, let display, let html): formulaView(input, display: display, html: html)
                        case .image(let url, let alt): messageImage(url: url, alt: alt)
                        }
                    }
                }
                // The same layout measures the pending text, snapshot, and appended tail.
                let pending = rendering.snapshot == nil ? visibleText : (canAppendTailInline ? "" : rendering.tail)
                if !pending.isEmpty { prose(Text(verbatim: pending)) }
            }
        }
    }

    private var canAppendTailInline: Bool {
        guard !rendering.tail.isEmpty, let last = rendering.snapshot?.blocks.last else { return false }
        if case .text = last.content { return true }
        return false
    }

    private func inlineTail(for block: MessageRenderSnapshot.Block) -> String {
        canAppendTailInline && rendering.snapshot?.blocks.last?.id == block.id ? rendering.tail : ""
    }

    @ViewBuilder private func messageImage(url raw: String, alt: String) -> some View {
        if let url = URL(string: raw) {
            AsyncImage(url: url) { phase in
                switch phase {
                case .success(let image):
                    image.resizable().scaledToFit()
                        .frame(maxWidth: 320, maxHeight: 360)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                case .failure:
                    VStack(alignment: .leading, spacing: 4) {
                        Label("图片加载失败", systemImage: "photo")
                            .font(.footnote).foregroundStyle(.secondary)
                        Text(raw).font(.caption2).foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                default:
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("图片加载中…").font(.footnote).foregroundStyle(.secondary)
                    }
                    .frame(minHeight: 60)
                }
            }
            .accessibilityLabel(alt.isEmpty ? "回复图片" : alt)
        }
    }

    private func prose(_ text: Text) -> some View {
        let size = isReasoning ? reasoningSize : CGFloat(ThemeProtocol.clamped(assistantBubble?.fontSize, 10...36, fallback: Double(bodySize)))
        return text.font(operit == nil ? .system(size: size, weight: ThemeComposerAppearance.weight(assistantBubble?.fontWeight)) : OperitRuntime.font(size, user: false, values: operit))
            .foregroundColor(bubbleTextColor ?? (!isReasoning && !isPlainText
                ? ThemeComposerAppearance.color(assistantBubble?.fg, ChatTheme.text) : nil))
            .lineSpacing(CGFloat(ThemeProtocol.clamped(assistantBubble?.lineSpacing, 0...64, fallback: isReasoning ? 6 : 8)) * (operit?.bounded("font_scale", 0.8...1.5) ?? 1))
            // 不挂 .textSelection：每块文本的选择手势/布局 machinery 是滚动卡顿源；
            // 复制/选择文本仍走消息行菜单与选择页。
    }
    private func codeBlock(_ language: String, _ code: String, highlighted: AttributedString) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Text(language.isEmpty ? "代码" : language).font(.caption).foregroundStyle(.secondary)
                Button { UIPasteboard.general.string = code } label: { Label("复制代码", systemImage: "doc.on.doc").labelStyle(.iconOnly) }
                    .accessibilityLabel("复制代码")
            }.padding(.horizontal, 12).padding(.vertical, 8)
            FittingHorizontalBlock {
                Text(highlighted)
                    .font(.system(.footnote, design: .monospaced))
                    .fixedSize(horizontal: true, vertical: false).padding(12)
            }
        }.background(ChatTheme.surface, in: RoundedRectangle(cornerRadius: 12))
    }
    private func table(_ rows: [[AttributedString]], columns: Int) -> some View {
        FittingHorizontalBlock {
            Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 0) {
                ForEach(rows.indices, id: \.self) { row in
                    GridRow {
                        ForEach(0..<columns, id: \.self) { column in
                            let cell = column < rows[row].count ? rows[row][column] : AttributedString("")
                            Text(cell)
                                .font(.subheadline).frame(minWidth: 70, alignment: .leading)
                                .padding(9).background(row == 0 ? ChatTheme.accentWash : ChatTheme.surface)
                                .overlay(alignment: .bottom) { ChatTheme.line.frame(height: 0.5) }
                        }
                    }
                }
            }.clipShape(RoundedRectangle(cornerRadius: 10))
        }.accessibilityLabel("表格，共\(rows.count)行")
    }
    @ViewBuilder private func formulaView(_ input: String, display: Bool, html: String?) -> some View {
        if let html {
            MathWebView(html: html).frame(height: display ? 72 : 42)
                .accessibilityLabel("数学公式：\(input)")
        } else {
            VStack(alignment: .leading, spacing: 3) {
                Text("公式源码（此语法暂不支持）").font(.caption).foregroundStyle(.secondary)
                Text(input).font(.system(.footnote, design: .monospaced)).textSelection(.enabled)
            }.padding(10).background(ChatTheme.surface, in: RoundedRectangle(cornerRadius: 10))
        }
    }
}

/// Offer the block at its natural width first. Only an oversized grid or code line
/// needs a horizontal scroll viewport, whose own ideal width is unrelated to its content.
private struct FittingHorizontalBlock<Content: View>: View {
    private let content: Content

    init(@ViewBuilder content: () -> Content) { self.content = content() }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            content.fixedSize(horizontal: true, vertical: false)
            ScrollView(.horizontal) { content.fixedSize(horizontal: true, vertical: false) }
        }
    }
}

private struct MathWebView: UIViewRepresentable {
    let html: String
    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        config.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: .zero, configuration: config)
        view.isOpaque = false; view.backgroundColor = .clear
        view.scrollView.isScrollEnabled = false
        return view
    }
    func updateUIView(_ view: WKWebView, context: Context) {
        guard context.coordinator.lastHTML != html else { return }
        context.coordinator.lastHTML = html
        view.loadHTMLString(html, baseURL: nil)
    }
    func makeCoordinator() -> Coordinator { Coordinator() }
    final class Coordinator { var lastHTML = "" }
}

/// Only a documented subset is converted. No remote assets, scripts, or raw HTML enter the view.
enum MathMarkup {
    private static let inlineMath = try? NSRegularExpression(pattern: #"(?<!\\)\$([^$\n]+)\$|\\\((.+?)\\\)"#)
    private static let styledLatex = try? NSRegularExpression(pattern: #"\\\((.+?)\\\)"#)

    static func containsInlineMath(_ input: String) -> Bool {
        // fix52：判定下沉 C++；失败回退原正则。
        if let core = AmoreCore.markdownContainsInlineMath(input) { return core }
        guard input.contains("$") || input.contains("\\(") else { return false }
        return inlineMath?.firstMatch(in: input, range: NSRange(input.startIndex..<input.endIndex, in: input)) != nil
    }

    /// Convert the documented text-styling subset to native text. This keeps CJK glyphs,
    /// colour and relative size exact instead of relying on a MathML viewer for prose.
    /// C++ 样式段组装（颜色/字号/段内 Markdown 仍宿主，与原 styledInline 同序）。
    static func attributed(from segments: [AmoreCore.StyledSegment]) -> AttributedString {
        var output = AttributedString()
        for segment in segments {
            if segment.markdown {
                appendMarkdown(&output, segment.text)
            } else {
                var run = AttributedString(segment.text)
                if let color = segment.color {
                    run.foregroundColor = ThemeColor.parse(color, fallback: .secondary)
                }
                if segment.scale != 1 {
                    run.font = Font.system(size: 16.5 * segment.scale)
                }
                output.append(run)
            }
        }
        return output
    }

    static func styledInline(_ input: String) -> AttributedString? {
        // fix52：解析下沉 C++；桥失败回退原解析器，内层 nil 即原 nil。
        if let core = AmoreCore.markdownStyled(input) {
            return core.map { attributed(from: $0) }
        }
        guard input.contains("\\("), let regex = styledLatex else { return nil }
        let whole = NSRange(input.startIndex..<input.endIndex, in: input)
        let matches = regex.matches(in: input, range: whole)
        guard !matches.isEmpty else { return nil }
        var output = AttributedString()
        var cursor = input.startIndex
        for match in matches {
            guard let full = Range(match.range, in: input),
                  let inner = Range(match.range(at: 1), in: input) else { return nil }
            var parser = StyledLatexParser(String(input[inner]))
            guard let parsed = parser.parse() else { return nil }
            appendMarkdown(&output, String(input[cursor..<full.lowerBound]))
            var run = AttributedString(parsed.text)
            if let color = parsed.color {
                run.foregroundColor = ThemeColor.parse(color, fallback: .secondary)
            }
            if parsed.scale != 1 {
                run.font = Font.system(size: 16.5 * parsed.scale)
            }
            output.append(run)
            cursor = full.upperBound
        }
        appendMarkdown(&output, String(input[cursor...]))
        return output
    }

    private static func appendMarkdown(_ output: inout AttributedString, _ raw: String) {
        guard !raw.isEmpty else { return }
        output.append((try? AttributedString(markdown: raw)) ?? AttributedString(raw))
    }

    static func escape(_ value: String) -> String {
        value.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&#39;")
    }
    static func html(_ input: String, display: Bool) -> String? {
        // fix52：MathML 生成下沉 C++；桥失败回退原解析器，内层 nil 即原 nil。
        if let core = AmoreCore.markdownMathHTML(input, display: display) {
            return core
        }
        let regex = inlineMath
        let rendered: String
        if display {
            var parser = Parser(input)
            guard let math = parser.parse() else { return nil }
            rendered = "<math display='block' xmlns='http://www.w3.org/1998/Math/MathML'>\(math)</math>"
        } else {
            let range = NSRange(input.startIndex..<input.endIndex, in: input)
            guard let matches = regex?.matches(in: input, range: range), !matches.isEmpty else { return nil }
            var output = "", start = input.startIndex
            for match in matches {
                guard let full = Range(match.range, in: input) else { return nil }
                output += escape(String(input[start..<full.lowerBound]))
                let group = match.range(at: 1).location == NSNotFound ? 2 : 1
                guard let expression = Range(match.range(at: group), in: input) else { return nil }
                var parser = Parser(String(input[expression]))
                guard let math = parser.parse() else { return nil }
                output += "<math xmlns='http://www.w3.org/1998/Math/MathML'>\(math)</math>"
                start = full.upperBound
            }
            rendered = output + escape(String(input[start...]))
        }
        return """
        <!doctype html><html><head><meta name='viewport' content='width=device-width,initial-scale=1'>
        <meta http-equiv='Content-Security-Policy' content="default-src 'none'; style-src 'unsafe-inline'">
        <style>html,body{margin:0;background:transparent;color:#29262a;font:17px -apple-system,BlinkMacSystemFont,sans-serif}
        @media(prefers-color-scheme:dark){html,body{color:#f3eff1}}body{padding:7px 2px}math{vertical-align:middle}</style>
        </head><body>\(rendered)</body></html>
        """
    }
    private struct Parser {
        let symbols = ["alpha":"α", "beta":"β", "gamma":"γ", "theta":"θ", "lambda":"λ", "mu":"μ",
                       "sigma":"σ", "omega":"ω", "pi":"π", "infty":"∞", "times":"×", "cdot":"·",
                       "pm":"±", "leq":"≤", "geq":"≥", "neq":"≠", "sum":"∑", "int":"∫"]
        let chars: [Character]; var index = 0; var depth = 0
        init(_ input: String) { chars = Array(input) }
        mutating func parse() -> String? {
            guard !chars.isEmpty, chars.count <= 300, let result = sequence(), index == chars.count else { return nil }
            return result
        }
        mutating func sequence(until close: Character? = nil) -> String? {
            depth += 1; defer { depth -= 1 }
            guard depth <= 12 else { return nil }
            var result = ""
            while index < chars.count && chars[index] != close {
                guard var atom = element() else { return nil }
                var sub: String?, sup: String?
                while index < chars.count && (chars[index] == "_" || chars[index] == "^") {
                    let script = chars[index]; index += 1
                    guard let value = argument() else { return nil }
                    if script == "_" { sub = value } else { sup = value }
                }
                if let sub, let sup { atom = "<msubsup>\(atom)\(sub)\(sup)</msubsup>" }
                else if let sub { atom = "<msub>\(atom)\(sub)</msub>" }
                else if let sup { atom = "<msup>\(atom)\(sup)</msup>" }
                result += atom
            }
            if let close { guard index < chars.count && chars[index] == close else { return nil }; index += 1 }
            return "<mrow>\(result)</mrow>"
        }
        mutating func argument() -> String? {
            guard index < chars.count else { return nil }
            if chars[index] == "{" { index += 1; return sequence(until: "}") }
            return element()
        }
        mutating func element() -> String? {
            guard index < chars.count else { return nil }
            let char = chars[index]; index += 1
            if char == "{" { return sequence(until: "}") }
            if char == "\\" {
                let start = index
                while index < chars.count && chars[index].isLetter { index += 1 }
                let command = String(chars[start..<index])
                if command == "frac", let a = argument(), let b = argument() { return "<mfrac>\(a)\(b)</mfrac>" }
                if command == "sqrt", let a = argument() { return "<msqrt>\(a)</msqrt>" }
                if let value = symbols[command] { return "<mo>\(value)</mo>" }
                return nil
            }
            if char == "}" || char == "^" || char == "_" || char == "$" { return nil }
            if char.isWhitespace { return "<mspace width='0.3em'/>" }
            let tag = char.isNumber ? "mn" : char.isLetter ? "mi" : "mo"
            return "<\(tag)>\(MathMarkup.escape(String(char)))</\(tag)>"
        }
    }
}
private struct StyledLatexParser {
    let chars: [Character]
    var index = 0

    init(_ input: String) { chars = Array(input) }

    mutating func parse() -> (text: String, color: String?, scale: Double)? {
        var output = ""
        var color: String?
        var scale = 1.0
        var sawCommand = false
        while index < chars.count {
            let char = chars[index]
            if char == "\\" {
                index += 1
                let start = index
                while index < chars.count && chars[index].isLetter { index += 1 }
                guard start < index else { return nil }
                let command = String(chars[start..<index])
                switch command {
                case "textcolor":
                    guard let value = group(), let body = group() else { return nil }
                    var nestedParser = StyledLatexParser(body)
                    guard let nested = nestedParser.parse() else { return nil }
                    color = value.trimmingCharacters(in: .whitespacesAndNewlines)
                    scale = nested.scale
                    output += nested.text
                    sawCommand = true
                case "scriptsize": scale = 0.75; sawCommand = true
                case "tiny": scale = 0.55; sawCommand = true
                case "footnotesize": scale = 0.85; sawCommand = true
                case "small": scale = 0.9; sawCommand = true
                case "normalsize": scale = 1; sawCommand = true
                case "large": scale = 1.2; sawCommand = true
                case "Large": scale = 1.44; sawCommand = true
                case "text":
                    guard let body = group() else { return nil }
                    output += unescape(body)
                    sawCommand = true
                default:
                    return nil
                }
            } else if char == "{" {
                guard let body = group() else { return nil }
                var nestedParser = StyledLatexParser(body)
                guard let nested = nestedParser.parse() else { return nil }
                output += nested.text
                if let nestedColor = nested.color { color = nestedColor }
                scale = nested.scale
            } else if char == "}" {
                return nil
            } else {
                output.append(char)
                index += 1
            }
        }
        let visible = output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard sawCommand, !visible.isEmpty else { return nil }
        return (visible, color, scale)
    }

    private mutating func group() -> String? {
        while index < chars.count && chars[index].isWhitespace { index += 1 }
        guard index < chars.count && chars[index] == "{" else { return nil }
        index += 1
        let start = index
        var depth = 1
        while index < chars.count {
            if chars[index] == "{" { depth += 1 }
            else if chars[index] == "}" {
                depth -= 1
                if depth == 0 {
                    let value = String(chars[start..<index])
                    index += 1
                    return value
                }
            }
            index += 1
        }
        return nil
    }

    private func unescape(_ value: String) -> String {
        var output = ""
        var cursor = value.startIndex
        while cursor < value.endIndex {
            let char = value[cursor]
            if char == "\\" {
                let next = value.index(after: cursor)
                if next < value.endIndex, "\\{}%_&#$".contains(value[next]) {
                    output.append(value[next])
                    cursor = value.index(after: next)
                    continue
                }
            }
            output.append(char)
            cursor = value.index(after: cursor)
        }
        return output
    }
}
