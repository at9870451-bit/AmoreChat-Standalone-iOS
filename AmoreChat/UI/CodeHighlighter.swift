import Foundation
import SwiftUI
import UIKit

/// Minimal offline syntax colouring for common source and JSON replies.
/// Unsupported languages remain monospaced text, never executed.
enum CodeHighlighter {
    // Compiled once; attributed output belongs only to the visible view's render snapshot.
    private static let keywords = try? NSRegularExpression(pattern: #"\b(let|var|func|class|struct|enum|actor|import|return|if|else|for|while|guard|async|await|throws|try|def|from|with|yield|const|function|export|default|true|false|null|nil|None|True|False)\b"#)
    private static let numbers = try? NSRegularExpression(pattern: #"\b\d+(\.\d+)?\b"#)
    private static let strings = try? NSRegularExpression(pattern: #"\"(?:\\.|[^\"\\])*\"|'(?:\\.|[^'\\])*'"#)

    static func render(_ code: String, language: String) -> AttributedString {
        let result = NSMutableAttributedString(string: code)
        let full = NSRange(location: 0, length: (code as NSString).length)
        result.addAttribute(.foregroundColor, value: UIColor.label, range: full)
        // fix52：正则区间核下沉 C++（amore_highlight_ranges，按原配色顺序
        // 关键词→数字→字符串）；失败回退原 NSRegularExpression。
        if let ranges = AmoreCore.highlightRanges(code: code, language: language) {
            let colors = [UIColor(red: 0.25, green: 0.44, blue: 0.83, alpha: 1),
                          UIColor(red: 0.40, green: 0.42, blue: 0.70, alpha: 1),
                          UIColor(red: 0.69, green: 0.30, blue: 0.42, alpha: 1)]
            for range in ranges where range.count == 3
                && colors.indices.contains(range[2])
                && range[0] >= 0 && range[1] >= 0
                && range[0] + range[1] <= full.length {
                result.addAttribute(.foregroundColor, value: colors[range[2]],
                                    range: NSRange(location: range[0], length: range[1]))
            }
            return AttributedString(result)
        }
        let lang = language.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard ["swift", "python", "py", "javascript", "js", "typescript", "ts", "json"].contains(lang) else {
            return AttributedString(result)
        }
        func colour(_ regex: NSRegularExpression?, _ color: UIColor) {
            guard let regex else { return }
            for match in regex.matches(in: code, range: full) {
                result.addAttribute(.foregroundColor, value: color, range: match.range)
            }
        }
        let key = UIColor(red: 0.25, green: 0.44, blue: 0.83, alpha: 1)
        let literal = UIColor(red: 0.69, green: 0.30, blue: 0.42, alpha: 1)
        colour(keywords, key)
        colour(numbers, UIColor(red: 0.40, green: 0.42, blue: 0.70, alpha: 1))
        colour(strings, literal)
        return AttributedString(result)
    }
}
