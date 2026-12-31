import Foundation

/// UI-only budgets. Never use these ranges to build model context or mutate archives.
enum VisibleMessageWindow {
    static let rowLimit = 40
    static let textBudget = 48_000

    /// Walk only the local page, not every preceding row. A huge row still gets one slot.
    static func ending(at proposedEnd: Int, count: Int, cost: (Int) -> Int) -> Range<Int> {
        let end = min(max(0, proposedEnd), count)
        #if !VISIBLE_MESSAGE_SYNTHETIC && !USER_BUBBLE_SYNTHETIC
        // fix52：窗口计算下沉 C++（amore_window_range）。只预取本地页成本
        // （至多 rowLimit 个探针，与原实现同界），失败回退原算法。
        let sliceLower = max(0, end - rowLimit)
        if let core = AmoreCore.windowRange(
            costs: (sliceLower..<end).map(cost), mode: 0,
            anchor: end - sliceLower, rowLimit: rowLimit, textBudget: textBudget) {
            return (sliceLower + core.lower)..<(sliceLower + core.upper)
        }
        #endif
        var start = end
        var remaining = textBudget
        while start > 0 && end - start < rowLimit {
            let value = min(textBudget, max(1, cost(start - 1)))
            if start < end && value > remaining { break }
            start -= 1
            remaining -= value
        }
        return start..<end
    }

    static func around(_ index: Int, count: Int, cost: (Int) -> Int) -> Range<Int> {
        guard count > 0 else { return 0..<0 }
        let target = min(max(0, index), count - 1)
        #if !VISIBLE_MESSAGE_SYNTHETIC && !USER_BUBBLE_SYNTHETIC
        // fix52：同 ending，只预取目标邻域成本（至多 2*rowLimit+1 个探针）。
        let sliceLower = max(0, target - rowLimit)
        let sliceUpper = min(count, target + rowLimit + 1)
        if let core = AmoreCore.windowRange(
            costs: (sliceLower..<sliceUpper).map(cost), mode: 1,
            anchor: target - sliceLower, rowLimit: rowLimit, textBudget: textBudget) {
            return (sliceLower + core.lower)..<(sliceLower + core.upper)
        }
        #endif
        // Include the selected row even when its neighbours use the entire budget.
        var range = target..<(target + 1)
        var remaining = textBudget - min(textBudget, max(1, cost(target)))
        while range.count < rowLimit {
            var changed = false
            if range.lowerBound > 0 {
                let value = min(textBudget, max(1, cost(range.lowerBound - 1)))
                if value <= remaining {
                    range = (range.lowerBound - 1)..<range.upperBound
                    remaining -= value; changed = true
                }
            }
            if range.count < rowLimit && range.upperBound < count {
                let value = min(textBudget, max(1, cost(range.upperBound)))
                if value <= remaining {
                    range = range.lowerBound..<(range.upperBound + 1)
                    remaining -= value; changed = true
                }
            }
            if !changed { break }
        }
        return range
    }
}

/// Scalar-safe byte windows keep a 1 MB line (or one enormous grapheme) off Text's
/// layout path. Work per page is bounded; String.count/prefix(Character) is not.
enum VisibleTextWindow {
    static let byteLimit = 8_192
    static let blockLimit = 96
    static let tableCellLimit = 256

    struct Page: Equatable, Sendable {
        let text: String
        let range: Range<Int>
        let totalBytes: Int
        var hasEarlier: Bool { range.lowerBound > 0 }
        var hasLater: Bool { range.upperBound < totalBytes }
    }

    static func page(_ source: String, startingAt offset: Int = 0) -> Page {
        let bytes = source.utf8
        let total = bytes.count
        var lower = min(max(0, offset), total)
        if total > 0 && lower == total { lower = max(0, total - byteLimit) }
        var start = bytes.index(bytes.startIndex, offsetBy: lower)
        // UTF-8 scalar boundaries, not grapheme boundaries: even hostile combining
        // sequences have a hard budget. No replacement characters are introduced.
        while start < bytes.endIndex && bytes[start] & 0xC0 == 0x80 {
            bytes.formIndex(after: &start); lower += 1
        }
        var upper = min(total, lower + byteLimit)
        var end = bytes.index(start, offsetBy: upper - lower)
        while end < bytes.endIndex && bytes[end] & 0xC0 == 0x80 {
            bytes.formIndex(before: &end); upper -= 1
        }
        return Page(text: String(decoding: bytes[start..<end], as: UTF8.self),
                    range: lower..<upper, totalBytes: total)
    }

    static func latest(_ source: String) -> Page {
        page(source, startingAt: max(0, source.utf8.count - byteLimit))
    }

    static func acceptsResult(generation: UInt64, currentGeneration: UInt64,
                              revision: UInt64, currentRevision: UInt64,
                              wasStreaming: Bool, isStreaming: Bool,
                              inputStart: Int, currentStart: Int,
                              input: String, updated: String) -> Bool {
        guard generation == currentGeneration else { return false }
        if revision == currentRevision { return true }
        guard wasStreaming && isStreaming else { return false }
        return currentStart > inputStart || updated.utf8.starts(with: input.utf8)
    }

    /// Full-prefix validation belongs off MainActor. Byte offsets also preserve
    /// combining-mark/emoji-modifier appends that change the final Character.
    static func appendedTail(previous: String, updated: String) -> String? {
        let count = previous.utf8.count
        guard updated.utf8.count >= count, updated.utf8.starts(with: previous.utf8) else { return nil }
        let start = updated.utf8.index(updated.utf8.startIndex, offsetBy: count)
        return String(decoding: updated.utf8[start...], as: UTF8.self)
    }
}
