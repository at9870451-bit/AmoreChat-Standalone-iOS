import Foundation
import Observation

/// Immutable, view-local render data. No transcript, disk, or process-wide message cache.
struct MessageRenderSnapshot: Sendable {
    struct Block: Identifiable, Sendable {
        let id: UUID
        let source: String
        let content: Content
    }
    enum Content: Sendable {
        case text(AttributedString)
        case blank
        case code(language: String, source: String, highlighted: AttributedString)
        case table(rows: [[AttributedString]], columns: Int)
        case formula(source: String, display: Bool, html: String?)
        case image(url: String, alt: String)

        fileprivate var kind: Int {
            switch self {
            case .text: return 0
            case .blank: return 1
            case .code: return 2
            case .table: return 3
            case .formula: return 4
            case .image: return 5
            }
        }
    }
    let source: String
    let utf8Count: Int
    let blocks: [Block]

    /// Byte prefixes also handle a combining mark/emoji modifier appended to the last grapheme.
    /// Replacements retain the old render until ready, rather than duplicating unrelated content.
    func tail(for updatedSource: String) -> String {
        VisibleTextWindow.appendedTail(previous: source, updated: updatedSource) ?? ""
    }
}

/// Each visible RichTextView owns one actor. Parsing never runs on MainActor.
actor MessageRenderPipeline {
    func render(_ source: String, previous: MessageRenderSnapshot? = nil,
                maxBlocks: Int = .max) throws -> MessageRenderSnapshot {
        try Task.checkCancellation()
        if let previous, previous.source == source { return previous }
        // fix52：结构切分下沉 C++（amore_markdown_split）；失败回退下面原实现。
        if let coreBlocks = Self.coreBlocks(source, previous: previous,
                                            maxBlocks: maxBlocks) {
            try Task.checkCancellation()
            return .init(source: source, utf8Count: source.utf8.count,
                         blocks: coreBlocks)
        }
        let lines = source.components(separatedBy: "\n")
        var blocks: [MessageRenderSnapshot.Block] = []
        var index = 0
        func append(_ raw: String, kind: Int, build: () -> MessageRenderSnapshot.Content) {
            let old = previous.flatMap { blocks.count < $0.blocks.count ? $0.blocks[blocks.count] : nil }
            if let old, old.source == raw, old.content.kind == kind {
                blocks.append(old)
            } else {
                let id = old.flatMap { $0.content.kind == kind ? $0.id : nil } ?? UUID()
                blocks.append(.init(id: id, source: raw, content: build()))
            }
        }
        while index < lines.count {
            try Task.checkCancellation()
            // The UI requests a hard structural budget as well as a byte budget.
            // Keep the remainder readable as one verbatim block, not thousands of Views.
            if blocks.count >= max(1, maxBlocks) - 1 {
                let remainder = lines[index...].joined(separator: "\n")
                append(remainder, kind: 0) { .text(AttributedString(remainder)) }
                break
            }
            let start = index
            let line = lines[index]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                let marker = trimmed.first!
                let fence = String(trimmed.prefix(while: { $0 == marker }))
                let language = String(trimmed.dropFirst(fence.count)).trimmingCharacters(in: .whitespaces)
                index += 1
                let codeStart = index
                while index < lines.count && !Self.closesFence(lines[index], fence: fence) {
                    if index.isMultiple(of: 128) { try Task.checkCancellation() }
                    index += 1
                }
                let code = lines[codeStart..<index].joined(separator: "\n")
                if index < lines.count { index += 1 }
                let raw = lines[start..<index].joined(separator: "\n")
                append(raw, kind: 2) { .code(language: language, source: code,
                                             highlighted: CodeHighlighter.render(code, language: language)) }
            } else if index + 1 < lines.count, line.contains("|"), Self.isRule(lines[index + 1]) {
                var rows = [Self.cells(line)]
                index += 2
                while index < lines.count && lines[index].contains("|") {
                    if index.isMultiple(of: 128) { try Task.checkCancellation() }
                    rows.append(Self.cells(lines[index])); index += 1
                }
                let raw = lines[start..<index].joined(separator: "\n")
                let columns = rows.map(\.count).max() ?? 0
                if maxBlocks != .max && columns * rows.count > VisibleTextWindow.tableCellLimit {
                    append(raw, kind: 0) { .text(AttributedString(raw)) }
                } else {
                    append(raw, kind: 3) {
                        .table(rows: rows.map { $0.map(Self.markdown) }, columns: columns)
                    }
                }
            } else if trimmed.hasPrefix("$$") || trimmed.hasPrefix("\\[") {
                let opener = trimmed.hasPrefix("$$") ? "$$" : "\\["
                let closer = opener == "$$" ? "$$" : "\\]"
                var formula = String(trimmed.dropFirst(opener.count)); index += 1
                while !formula.trimmingCharacters(in: .whitespaces).hasSuffix(closer) && index < lines.count {
                    if index.isMultiple(of: 128) { try Task.checkCancellation() }
                    formula += "\n" + lines[index]; index += 1
                }
                formula = formula.trimmingCharacters(in: .whitespacesAndNewlines)
                if formula.hasSuffix(closer) { formula = String(formula.dropLast(closer.count)) }
                let input = formula.trimmingCharacters(in: .whitespacesAndNewlines)
                let raw = lines[start..<index].joined(separator: "\n")
                append(raw, kind: 4) { .formula(source: input, display: true, html: MathMarkup.html(input, display: true)) }
            } else {
                index += 1
                if let image = Self.imageReference(in: trimmed) {
                    // 图片模型回复：Markdown 图或裸图片 URL 直接渲染为图片块。
                    let rest = trimmed
                        .replacingOccurrences(of: image.markdown, with: "")
                        .trimmingCharacters(in: .whitespaces)
                    if !rest.isEmpty {
                        append(line + "\u{1}text", kind: 0) { .text(Self.markdown(rest)) }
                    }
                    append(line, kind: 5) { .image(url: image.url, alt: image.alt) }
                } else if line.isEmpty {
                    append(line, kind: 1) { .blank }
                } else if let styled = MathMarkup.styledInline(line) {
                    append(line, kind: 0) { .text(styled) }
                } else if MathMarkup.containsInlineMath(line) {
                    append(line, kind: 4) { .formula(source: line, display: false, html: MathMarkup.html(line, display: false)) }
                } else {
                    append(line, kind: 0) { .text(Self.markdown(line)) }
                }
            }
        }
        try Task.checkCancellation()
        return .init(source: source, utf8Count: source.utf8.count, blocks: blocks)
    }


    /// C++ 切分结果组装成 Block（AttributedString/高亮/公式 HTML 仍宿主）；
    /// 任一字段缺失或 kind 未知返回 nil，整单回退原 Swift 切分。
    private static func coreBlocks(_ source: String,
                                   previous: MessageRenderSnapshot?,
                                   maxBlocks: Int) -> [MessageRenderSnapshot.Block]? {
        guard let split = AmoreCore.markdownSplit(
            source, maxBlocks: maxBlocks,
            tableCellLimit: VisibleTextWindow.tableCellLimit) else { return nil }
        var blocks: [MessageRenderSnapshot.Block] = []
        func append(_ raw: String, kind: Int,
                    build: () -> MessageRenderSnapshot.Content) {
            let old = previous.flatMap {
                blocks.count < $0.blocks.count ? $0.blocks[blocks.count] : nil
            }
            if let old, old.source == raw, old.content.kind == kind {
                blocks.append(old)
            } else {
                let id = old.flatMap { $0.content.kind == kind ? $0.id : nil } ?? UUID()
                blocks.append(.init(id: id, source: raw, content: build()))
            }
        }
        for block in split {
            switch block.kind {
            case "text":
                guard let text = block.text, let verbatim = block.verbatim
                else { return nil }
                append(block.raw, kind: 0) {
                    .text(verbatim ? AttributedString(text) : Self.markdown(text))
                }
            case "blank":
                append(block.raw, kind: 1) { .blank }
            case "code":
                guard let language = block.language, let code = block.code
                else { return nil }
                append(block.raw, kind: 2) {
                    .code(language: language, source: code,
                          highlighted: CodeHighlighter.render(code, language: language))
                }
            case "table":
                guard let rows = block.rows, let columns = block.columns
                else { return nil }
                append(block.raw, kind: 3) {
                    .table(rows: rows.map { $0.map(Self.markdown) }, columns: columns)
                }
            case "formula":
                guard let formula = block.source, let display = block.display
                else { return nil }
                append(block.raw, kind: 4) {
                    .formula(source: formula, display: display,
                             html: MathMarkup.html(formula, display: display))
                }
            case "image":
                guard let url = block.url, let alt = block.alt else { return nil }
                append(block.raw, kind: 5) { .image(url: url, alt: alt) }
            case "styled":
                guard let segments = block.segments else { return nil }
                append(block.raw, kind: 0) {
                    .text(MathMarkup.attributed(from: segments))
                }
            default:
                return nil
            }
        }
        return blocks
    }

    /// 识别 ![alt](url) 与裸图片 URL（https 或本机生成图片 file://）。
    static func imageReference(in line: String) -> (url: String, alt: String, markdown: String)? {
        if let open = line.range(of: "!["),
           let closeAlt = line.range(of: "](", range: open.upperBound..<line.endIndex),
           let closeURL = line.range(of: ")", range: closeAlt.upperBound..<line.endIndex) {
            let alt = String(line[open.upperBound..<closeAlt.lowerBound])
            var url = String(line[closeAlt.upperBound..<closeURL.lowerBound])
                .trimmingCharacters(in: .whitespaces)
            if let space = url.firstIndex(of: " ") { url = String(url[..<space]) }
            url = url.trimmingCharacters(in: CharacterSet(charactersIn: "<>"))
            if isImageURL(url, allowExtensionless: true) {
                return (url, alt, String(line[open.lowerBound..<closeURL.upperBound]))
            }
        }
        let bare = line.trimmingCharacters(in: CharacterSet(charactersIn: "<> \t"))
        if isImageURL(bare), !bare.contains(" ") {
            return (bare, "", line)
        }
        return nil
    }

    private static func isImageURL(_ raw: String, allowExtensionless: Bool = false) -> Bool {
        guard let url = URL(string: raw), url.scheme == "https" || url.scheme == "file" else { return false }
        let path = url.path.lowercased()
        if [".png", ".jpg", ".jpeg", ".webp", ".gif", ".heic"].contains(where: { path.hasSuffix($0) }) {
            return true
        }
        // 无扩展名的图片 CDN 链接只在 Markdown 图语法里认，裸链接必须带图片扩展名。
        return allowExtensionless
    }

    private static func markdown(_ source: String) -> AttributedString {
        (try? AttributedString(markdown: source)) ?? AttributedString(source)
    }
    private static func closesFence(_ line: String, fence: String) -> Bool {
        let value = line.trimmingCharacters(in: .whitespaces)
        guard let marker = fence.first else { return false }
        return value.hasPrefix(fence) && value.dropFirst(fence.count).allSatisfy { $0 == marker || $0.isWhitespace }
    }
    private static func cells(_ line: String) -> [String] {
        var text = line.trimmingCharacters(in: .whitespaces)
        if text.hasPrefix("|") { text.removeFirst() }
        if text.hasSuffix("|") { text.removeLast() }
        return text.split(separator: "|", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
    }
    private static func isRule(_ line: String) -> Bool {
        let columns = cells(line)
        return !columns.isEmpty && columns.allSatisfy {
            let value = $0.replacingOccurrences(of: ":", with: "").replacingOccurrences(of: " ", with: "")
            return value.count >= 3 && value.allSatisfy { $0 == "-" }
        }
    }
}

/// A coalescing worker, not a cancel/restart debounce: a continuous 30 Hz stream cannot starve it.
/// It retains only the current snapshot, the latest input, and at most one in-flight result.
@MainActor @Observable final class MessageRenderState {
    private(set) var snapshot: MessageRenderSnapshot?
    private(set) var tail = ""
    @ObservationIgnored private let pipeline = MessageRenderPipeline()
    @ObservationIgnored private var worker: Task<Void, Never>?
    @ObservationIgnored private var source = ""
    @ObservationIgnored private var isStreaming = false
    @ObservationIgnored private var revision: UInt64 = 0
    @ObservationIgnored private var generation: UInt64 = 0
    @ObservationIgnored private var lastRender: ContinuousClock.Instant?
    @ObservationIgnored private var windowStart = 0

    func update(source rawSource: String, isStreaming: Bool, windowStart: Int = 0) {
        // RichTextView already passes a page. Keep the invariant at the state API
        // boundary too, so equality/tail validation never scan a full 1 MB stream.
        let page = isStreaming ? VisibleTextWindow.latest(rawSource) : VisibleTextWindow.page(rawSource)
        let source = page.text
        let start = windowStart + page.range.lowerBound
        let advancesWindow = self.isStreaming && isStreaming && start > self.windowStart
        let replaced = !self.source.isEmpty && !source.utf8.starts(with: self.source.utf8)
        if replaced && !advancesWindow, worker != nil {
            worker?.cancel()
            worker = nil
            generation &+= 1
        }
        self.windowStart = start
        if self.source != source || self.isStreaming != isStreaming {
            self.source = source
            self.isStreaming = isStreaming
            revision &+= 1
        }
        tail = snapshot?.tail(for: source) ?? source
        guard worker == nil, snapshot?.source != source else { return }
        generation &+= 1
        let token = generation
        worker = Task { [weak self] in
            guard let self else { return }
            await self.drain(generation: token)
        }
    }

    func stop() {
        worker?.cancel()
        worker = nil
        generation &+= 1
        revision &+= 1
        // Do not blank a valid snapshot when SwiftUI temporarily takes the row off screen.
    }

    private func drain(generation token: UInt64) async {
        defer { if generation == token { worker = nil } }
        while !Task.isCancelled && generation == token {
            do {
                // Throttle even when the previous parse was faster than the incoming 30 Hz tick.
                // Checking in short slices lets completion bypass the remaining streaming delay.
                while isStreaming, let lastRender, lastRender.duration(to: .now) < .milliseconds(120) {
                    try await Task.sleep(for: .milliseconds(20))
                }
                try Task.checkCancellation()
                let input = source
                let inputRevision = revision
                let wasStreaming = isStreaming
                let inputStart = windowStart
                let next = try await pipeline.render(input, previous: snapshot,
                    maxBlocks: VisibleTextWindow.blockLimit)
                try Task.checkCancellation()
                guard generation == token else { return }
                lastRender = .now
                // Append-only intermediate results remain useful while the stream continues.
                // Replacements and completion must never publish an obsolete result.
                if VisibleTextWindow.acceptsResult(generation: token, currentGeneration: generation,
                    revision: inputRevision, currentRevision: revision,
                    wasStreaming: wasStreaming, isStreaming: isStreaming,
                    inputStart: inputStart, currentStart: windowStart, input: input, updated: source) {
                    snapshot = next
                    tail = next.tail(for: source)
                }
            } catch { return }
            if snapshot?.source == source { return }
        }
    }
}
