import Foundation
import XCTest
@testable import AmoreChatStandalone

final class MessageTextSelectionTests: XCTestCase {
    func testChineseAndEmojiUseUTF16Offsets() throws {
        let text = "前文🙂你好👨‍👩‍👧‍👦结束"
        let fragment = "🙂你好👨‍👩‍👧‍👦"
        let range = (text as NSString).range(of: fragment)
        XCTAssertEqual(copySelectedText(in: text, range: range), fragment)
        XCTAssertEqual(copySelectedText(in: text, range: NSRange(location: 2, length: 2)), "🙂")
    }

    func testSelectionCanSpanParagraphsAndRawCode() {
        let text = "第一段\n\n```swift\nlet value = \"🙂\"\n```\n末段"
        let fragment = "段\n\n```swift\nlet value = \"🙂\"\n```\n末"
        XCTAssertEqual(copySelectedText(in: text, range: (text as NSString).range(of: fragment)), fragment)
        XCTAssertEqual(copySelectedText(in: text, range: NSRange(location: 0, length: text.utf16.count)), text)
    }

    func testEmptyInvalidAndOverflowRangesAreRejected() {
        let text = "你好🙂"
        let invalid = [
            NSRange(location: NSNotFound, length: 1),
            NSRange(location: -1, length: 1),
            NSRange(location: 0, length: -1),
            NSRange(location: 0, length: 0),
            NSRange(location: 5, length: 1),
            NSRange(location: 3, length: 2),
            NSRange(location: 1, length: Int.max),
            NSRange(location: Int.max - 1, length: Int.max)
        ]
        for range in invalid { XCTAssertNil(copySelectedText(in: text, range: range)) }
        XCTAssertNil(copySelectedText(in: "", range: NSRange(location: 0, length: 0)))
    }

    func testSplitSurrogatesAndGraphemesAreRejected() {
        XCTAssertNil(copySelectedText(in: "🙂", range: NSRange(location: 0, length: 1)))
        XCTAssertNil(copySelectedText(in: "🙂", range: NSRange(location: 1, length: 1)))
        XCTAssertNil(copySelectedText(in: "e\u{301}", range: NSRange(location: 0, length: 1)))
        XCTAssertNil(copySelectedText(in: "e\u{301}", range: NSRange(location: 1, length: 1)))
        XCTAssertNil(copySelectedText(in: "👨‍👩‍👧‍👦", range: NSRange(location: 0, length: 2)))
        XCTAssertEqual(copySelectedText(in: "e\u{301}", range: NSRange(location: 0, length: 2)), "e\u{301}")
        XCTAssertEqual(copySelectedText(in: "  \n", range: NSRange(location: 0, length: 3)), "  \n")
    }
}
