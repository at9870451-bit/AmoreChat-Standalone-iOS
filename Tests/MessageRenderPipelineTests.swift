import Foundation
import XCTest
@testable import AmoreChatStandalone

/// Synthetic fixtures only. These tests do not access conversations, network, or persistence.
final class MessageRenderPipelineTests: XCTestCase {
    func testUnchangedBlocksKeepIdentityWhenAppending() async throws {
        let pipeline = MessageRenderPipeline()
        let prefix = "**标题**\n公式 $x^2$\n```swift\nlet n = 1\n```\n尾部"
        let first = try await pipeline.render(prefix)
        let second = try await pipeline.render(prefix + "增加\n新行", previous: first)
        XCTAssertEqual(Array(first.blocks.prefix(3).map(\.id)), Array(second.blocks.prefix(3).map(\.id)))
        XCTAssertEqual(first.blocks[3].id, second.blocks[3].id, "The growing text line also retains identity")
        guard case .code(_, let code, let highlighted) = second.blocks[2].content else {
            return XCTFail("Code block missing")
        }
        XCTAssertEqual(code, "let n = 1")
        XCTAssertEqual(String(highlighted.characters), code)
    }

    func testUnchangedSnapshotIsReusedWithoutLosingBlocks() async throws {
        let pipeline = MessageRenderPipeline()
        let first = try await pipeline.render("hello\nworld")
        let second = try await pipeline.render(first.source, previous: first)
        XCTAssertEqual(first.blocks.map(\.id), second.blocks.map(\.id))
        XCTAssertEqual(second.source, first.source)
    }

    func testUnclosedFenceEventuallyCompletesWithSameIDAndCopySource() async throws {
        let pipeline = MessageRenderPipeline()
        let open = try await pipeline.render("```python\nprint('合成')")
        let closed = try await pipeline.render("```python\nprint('合成')\n```\n**done**", previous: open)
        XCTAssertEqual(open.blocks[0].id, closed.blocks[0].id)
        guard case .code(let language, let source, _) = closed.blocks[0].content else {
            return XCTFail("Fence no longer renders as code")
        }
        XCTAssertEqual(language, "python")
        XCTAssertEqual(source, "print('合成')")
        guard case .text(let done) = closed.blocks[1].content else { return XCTFail("Missing final Markdown") }
        XCTAssertEqual(String(done.characters), "done")
    }

    func testLongFenceDoesNotCloseAtShorterOrLanguageFence() async throws {
        let result = try await MessageRenderPipeline().render("````swift\n```\n```json\nlet x = 1\n````")
        guard case .code(let language, let code, _) = result.blocks[0].content else { return XCTFail("Missing code") }
        XCTAssertEqual(language, "swift")
        XCTAssertEqual(code, "```\n```json\nlet x = 1")
    }

    func testTableRetainsMarkdownAndRaggedColumns() async throws {
        let result = try await MessageRenderPipeline().render("| **A** | B |\n| :--- | ---: |\n| one |\n| two | three | four |")
        guard case .table(let rows, let columns) = result.blocks[0].content else { return XCTFail("Missing table") }
        XCTAssertEqual(rows.count, 3)
        XCTAssertEqual(columns, 3)
        XCTAssertEqual(rows[1].count, 1)
        XCTAssertEqual(String(rows[0][0].characters), "A")
    }

    func testMathAndUnsupportedSourceStayAvailable() async throws {
        let result = try await MessageRenderPipeline().render("$$\\frac{1}{2}$$\ninline $x^2$\n$$\\unknown{x}$$")
        guard case .formula(let formula, let display, let html) = result.blocks[0].content else {
            return XCTFail("Missing display math")
        }
        XCTAssertEqual(formula, "\\frac{1}{2}")
        XCTAssertTrue(display)
        XCTAssertTrue(html?.contains("<mfrac>") == true)
        guard case .formula(_, let inlineDisplay, let inlineHTML) = result.blocks[1].content else {
            return XCTFail("Missing inline math")
        }
        XCTAssertFalse(inlineDisplay)
        XCTAssertNotNil(inlineHTML)
        guard case .formula(let unsupported, _, let fallback) = result.blocks[2].content else {
            return XCTFail("Unsupported math source was removed")
        }
        XCTAssertEqual(unsupported, "\\unknown{x}")
        XCTAssertNil(fallback)
    }

    func testUnicodeTailAndReplacementDoNotDuplicateOldContent() async throws {
        let result = try await MessageRenderPipeline().render("中文 👩🏽‍💻\n")
        XCTAssertEqual(result.tail(for: result.source + "**新内容** 🧪"), "**新内容** 🧪")
        XCTAssertEqual(result.tail(for: result.source), "")
        XCTAssertEqual(result.tail(for: "replacement"), "")
        XCTAssertEqual(result.tail(for: ""), "")
        let grapheme = try await MessageRenderPipeline().render("e")
        XCTAssertEqual(grapheme.tail(for: "e\u{301}"), "\u{301}")
        let emoji = try await MessageRenderPipeline().render("👩")
        XCTAssertEqual(emoji.tail(for: "👩🏽"), "🏽")
    }

    func testUnknownLanguageKeepsVerbatimCode() async throws {
        let result = try await MessageRenderPipeline().render("~~~unknown\n<&> \"synthetic\"\n~~~")
        guard case .code(_, let code, let highlighted) = result.blocks[0].content else { return XCTFail("Missing code") }
        XCTAssertEqual(String(highlighted.characters), code)
        XCTAssertEqual(code, "<&> \"synthetic\"")
    }

    func testLongSyntheticAppendKeepsAllExistingIDs() async throws {
        let pipeline = MessageRenderPipeline()
        let source = (0..<2_000).map { "合成行 \($0): **value**" }.joined(separator: "\n")
        let first = try await pipeline.render(source)
        let final = try await pipeline.render(source + "\n**最后一行**", previous: first)
        XCTAssertEqual(first.blocks.map(\.id), Array(final.blocks.prefix(first.blocks.count).map(\.id)))
        XCTAssertEqual(final.source, source + "\n**最后一行**")
        XCTAssertEqual(final.blocks.count, first.blocks.count + 1)
    }

    @MainActor func testReplacementKeepsPreviousSnapshotUntilExactResultAndFinishWins() async throws {
        let state = MessageRenderState()
        state.update(source: "**old**", isStreaming: false)
        for _ in 0..<200 {
            if state.snapshot?.source == "**old**" { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(state.snapshot?.source, "**old**")
        let id = state.snapshot?.blocks.first?.id
        state.update(source: "replacement", isStreaming: true)
        XCTAssertEqual(state.snapshot?.source, "**old**", "Pending work must not blank the last valid text")
        XCTAssertEqual(state.snapshot?.blocks.first?.id, id)
        XCTAssertEqual(state.tail, "", "A replacement must not be appended to unrelated old text")
        state.update(source: "**final**\n```json\n{\"n\":1}\n```", isStreaming: false)
        for _ in 0..<200 {
            if state.snapshot?.source.hasPrefix("**final**") == true { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(state.snapshot?.source, "**final**\n```json\n{\"n\":1}\n```")
        XCTAssertEqual(state.tail, "")
        state.stop()
    }

    @MainActor func testStreamingTailVisibleAndStopDoesNotClearSnapshot() async throws {
        let state = MessageRenderState()
        state.update(source: "visible", isStreaming: false)
        for _ in 0..<200 {
            if state.snapshot?.source == "visible" { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        state.update(source: "visible新增", isStreaming: true)
        XCTAssertEqual(state.snapshot?.source, "visible")
        XCTAssertEqual(state.tail, "新增")
        state.stop()
        XCTAssertEqual(state.snapshot?.source, "visible")
        state.update(source: "visible新增**done**", isStreaming: false)
        for _ in 0..<200 {
            if state.snapshot?.source == "visible新增**done**" { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(state.snapshot?.source, "visible新增**done**")
        XCTAssertEqual(state.tail, "")
        state.stop()
    }

    func testVisiblePageHasHardBlockAndTableBudgets() async throws {
        let lines = String(repeating: "line\n", count: 4_000)
        let page = VisibleTextWindow.page(lines)
        let result = try await MessageRenderPipeline().render(page.text, maxBlocks: VisibleTextWindow.blockLimit)
        XCTAssertLessThanOrEqual(result.blocks.count, VisibleTextWindow.blockLimit)
        XCTAssertEqual(result.source, page.text)
        let table = "| A | B |\n| --- | --- |\n" + String(repeating: "| a | b |\n", count: 200)
        let fallback = try await MessageRenderPipeline().render(table, maxBlocks: VisibleTextWindow.blockLimit)
        guard case .text(let text) = fallback.blocks[0].content else { return XCTFail("Oversized grid must stay readable") }
        XCTAssertEqual(String(text.characters), String(table.dropLast()))
    }

    @MainActor func testLongStreamingStateIsBoundedAndCancelledGenerationCannotWin() async throws {
        let state = MessageRenderState()
        var input = String(repeating: "合成", count: 170_000)
        for piece in ["e", "\u{301}", "👩", "🏽", "\u{200D}", "💻"] {
            input += piece
            state.update(source: input, isStreaming: true)
        }
        state.stop()
        state.update(source: "**final generation**", isStreaming: false)
        for _ in 0..<200 {
            if state.snapshot?.source == "**final generation**" { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(state.snapshot?.source, "**final generation**")
        XCTAssertEqual(state.tail, "")
        state.stop()
    }

    @MainActor func testStreamingFlagParticipatesInViewEquality() {
        XCTAssertNotEqual(RichTextView(source: "same", isStreaming: true), RichTextView(source: "same", isStreaming: false))
        XCTAssertEqual(RichTextView(source: "same"), RichTextView(source: "same", isStreaming: false))
    }
}
