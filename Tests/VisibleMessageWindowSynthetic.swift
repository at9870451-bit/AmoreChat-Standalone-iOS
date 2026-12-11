import Foundation

/// Compile with the production UI helper on a native macOS host; no XCTest,
/// simulator, network, chat archives, or attachments are involved.
/// swiftc -O -D VISIBLE_MESSAGE_SYNTHETIC -parse-as-library AmoreChat/UI/VisibleMessageWindow.swift \
///   Tests/VisibleMessageWindowSynthetic.swift -o /tmp/amore-visible-check
#if VISIBLE_MESSAGE_SYNTHETIC
@main enum VisibleMessageWindowSynthetic {
    static func main() {
        var probes = 0
        let count = 1_000_000
        let latest = VisibleMessageWindow.ending(at: count, count: count) { _ in probes += 1; return 256 }
        precondition(latest == (count - 40)..<count)
        precondition(probes == 40, "History size must not affect visible-window work")
        for target in [0, 1, 400_000, count - 1] {
            probes = 0
            let window = VisibleMessageWindow.around(target, count: count) { _ in probes += 1; return 256 }
            precondition(window.contains(target) && window.count <= VisibleMessageWindow.rowLimit)
            precondition(probes <= 82)
        }
        var end = count
        for _ in 0..<2_000 {
            let earlier = VisibleMessageWindow.ending(at: end, count: count) { _ in 12_000 }
            precondition(earlier.count <= 4 && !earlier.isEmpty)
            precondition(earlier.upperBound == end)
            end = earlier.lowerBound
        }
        let costly = VisibleMessageWindow.around(123, count: count) { _ in Int.max }
        precondition(costly == 123..<124)
        precondition(VisibleMessageWindow.ending(at: 0, count: 0, cost: { _ in 0 }).isEmpty)

        // Include scalar boundaries, graphemes split by byte budgets, long lines,
        // a pathological single grapheme, lots of Markdown lines and emoji.
        let unicode = String(repeating: "中文e\u{301}👩🏽‍💻🇨🇳\n", count: 30_000)
        let combining = "e" + String(repeating: "\u{301}", count: 100_000)
        let manyLines = String(repeating: "**synthetic**\n", count: 70_000)
        let hugeLine = String(repeating: "a", count: 1_000_000)
        var pagesChecked = 0
        for input in [unicode, combining, manyLines, hugeLine] {
            var output = ""
            var offset = 0
            repeat {
                let page = VisibleTextWindow.page(input, startingAt: offset)
                precondition(!page.text.isEmpty)
                precondition(page.text.utf8.count <= VisibleTextWindow.byteLimit)
                precondition(page.range.lowerBound == offset)
                precondition(!page.text.contains("\u{FFFD}"))
                precondition(page.range.upperBound > offset)
                output += page.text
                offset = page.range.upperBound
                pagesChecked += 1
            } while offset < input.utf8.count
            precondition(output == input, "Paging must preserve the exact original bytes")
            let tail = VisibleTextWindow.latest(input)
            precondition(!tail.text.isEmpty && !tail.hasLater)
            precondition(input.utf8.suffix(tail.text.utf8.count).elementsEqual(tail.text.utf8))
        }
        for (before, after, expected) in [
            ("e", "e\u{301}", "\u{301}"),
            ("👩", "👩🏽", "🏽"),
            ("中文\n", "中文\n🧪", "🧪"),
            ("same", "same", "")
        ] {
            precondition(VisibleTextWindow.appendedTail(previous: before, updated: after) == expected)
        }
        precondition(VisibleTextWindow.appendedTail(previous: "old", updated: "new") == nil)
        precondition(VisibleTextWindow.appendedTail(previous: "long", updated: "lo") == nil)
        let hugePrefix = String(repeating: "x", count: 1_000_000)
        precondition(VisibleTextWindow.appendedTail(previous: hugePrefix, updated: hugePrefix + "终🧪") == "终🧪")

        // Long-stream generations: reconstructing only the visible window must
        // agree with the exact end bytes at every update, including modifiers.
        var stream = String(repeating: "合成", count: 170_000)
        var revision = 0
        for piece in ["e", "\u{301}", "👩", "🏽", "\u{200D}", "💻", "\n末行"] {
            revision += 1
            stream += piece
            let page = VisibleTextWindow.latest(stream)
            precondition(page.range.upperBound == stream.utf8.count)
            precondition(page.text.utf8.count <= VisibleTextWindow.byteLimit)
            precondition(stream.utf8.suffix(page.text.utf8.count).elementsEqual(page.text.utf8))
        }
        precondition(revision == 7)
        func accepts(_ generation: UInt64 = 1, _ current: UInt64 = 1,
                     _ finished: Bool = false, _ start: Int = 0,
                     _ updated: String = "a🧪") -> Bool {
            VisibleTextWindow.acceptsResult(generation: generation, currentGeneration: current,
                revision: 1, currentRevision: 2, wasStreaming: true, isStreaming: !finished,
                inputStart: 0, currentStart: start, input: "a", updated: updated)
        }
        precondition(accepts())
        precondition(!accepts(1, 2), "Cancelled generations cannot publish")
        precondition(!accepts(1, 1, true), "Completion must wait for its exact final revision")
        precondition(!accepts(1, 1, false, 0, "replacement"))
        precondition(accepts(1, 1, false, 10, "sliding tail"))
        precondition(!VisibleTextWindow.page("nonempty", startingAt: Int.max).text.isEmpty)
        print("visible-message synthetic: PASS; million-row windows <=40 rows; \(pagesChecked) lossless UTF-8 pages; 1MB stream/tails; Unicode combining/emoji")
    }
}
#endif
