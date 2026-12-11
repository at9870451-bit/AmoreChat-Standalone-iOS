import Foundation

/// Only the visual perimeter is normalized. Stored, copied and model-visible
/// content stays untouched; indentation and blank lines inside a block survive.
enum MessageBubblePresentation {
    static func visibleText(_ source: String) -> String {
        guard let first = source.firstIndex(where: { !$0.isWhitespace }),
              let last = source.lastIndex(where: { !$0.isWhitespace }) else { return "" }
        let before = source[..<first]
        let after = source[source.index(after: last)...]
        let start = before.lastIndex(where: { $0.isNewline }).map { source.index(after: $0) } ?? source.startIndex
        let end = after.firstIndex(where: { $0.isNewline }) ?? source.endIndex
        return String(source[start..<end])
    }
}
