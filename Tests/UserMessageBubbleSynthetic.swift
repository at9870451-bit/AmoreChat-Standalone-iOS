import Foundation

/// Native host only; no XCTest, simulator, user archives, credentials or network.
/// swiftc -O -D USER_BUBBLE_SYNTHETIC -parse-as-library \
///   AmoreChat/UI/VisibleMessageWindow.swift AmoreChat/UI/UserMessageBubblePaging.swift \
///   Tests/UserMessageBubbleSynthetic.swift -o /tmp/amore-user-bubble-check
/// /tmp/amore-user-bubble-check
/// This checks paging, not SwiftUI geometry or runtime performance.
#if USER_BUBBLE_SYNTHETIC
@main enum UserMessageBubbleSynthetic {
    static func main() {
        let samples = [
            "", "你能做什么", "**literal, not Markdown**\n下一行🙂",
            String(repeating: "a", count: 1_000_000),
            String(repeating: "中文e\u{301}👩🏽‍💻🇨🇳\n", count: 30_000),
            "e" + String(repeating: "\u{301}", count: 100_000),
            String(repeating: "中", count: 2_731) + "🙂末页"
        ]
        var checkedPages = 0
        for source in samples {
            var paging = UserMessageBubblePaging()
            var pages: [VisibleTextWindow.Page] = []
            var reconstructed = ""
            while true {
                let page = VisibleTextWindow.page(source, startingAt: paging.offset)
                precondition(page.text.utf8.count <= 8_192)
                precondition(page.range.lowerBound == paging.offset)
                precondition(!page.text.contains("\u{FFFD}"))
                pages.append(page)
                reconstructed += page.text
                checkedPages += 1
                if !page.hasLater { break }
                let before = paging.offset
                paging.next(page)
                precondition(paging.offset > before)
                let nextOffset = paging.offset
                paging.next(page)
                precondition(paging.offset == nextOffset, "A stale Next action must not advance again")
            }
            precondition(reconstructed == source, "Every byte must survive paging")
            let lastOffset = paging.offset
            paging.next(pages.last!)
            precondition(paging.offset == lastOffset, "Next at the end is a no-op")
            for expected in pages.dropLast().reversed() {
                paging.previous()
                let actual = VisibleTextWindow.page(source, startingAt: paging.offset)
                precondition(actual == expected, "Back must restore the exact previous page")
                // Visiting Next then Back again must not lose cursor history.
                paging.next(actual)
                paging.previous()
                precondition(paging.offset == expected.range.lowerBound)
            }
            paging.previous()
            precondition(paging.offset == 0)
            precondition(source == reconstructed, "Paging must not change the source for copy/select/share")
        }
        print("user-bubble synthetic: PASS; \(checkedPages) bounded UTF-8 pages; exact Next/Back boundaries; source preserved (not a geometry/performance test)")
    }
}
#endif
