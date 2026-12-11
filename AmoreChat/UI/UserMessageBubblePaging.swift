import Foundation

/// UI-only byte offsets, never a copy/truncation of the stored user message.
/// Remember visited boundaries so Back/Next are reversible even when a page
/// ends before byteLimit to avoid splitting a multibyte Unicode scalar.
struct UserMessageBubblePaging {
    private(set) var offset = 0
    private var previousOffsets: [Int] = []

    mutating func next(_ page: VisibleTextWindow.Page) {
        guard page.hasLater, page.range.lowerBound == offset,
              page.range.upperBound > offset else { return }
        previousOffsets.append(page.range.lowerBound)
        offset = page.range.upperBound
    }

    mutating func previous() {
        offset = previousOffsets.popLast() ?? 0
    }
}
