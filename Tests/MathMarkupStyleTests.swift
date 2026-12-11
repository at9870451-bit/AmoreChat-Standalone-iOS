import SwiftUI
import XCTest
@testable import AmoreChatStandalone

final class MathMarkupStyleTests: XCTestCase {
    func testSmallGreyInlineLatexBecomesNativeText() throws {
        let source = "前缀 \\( \\textcolor{#999999}{\\scriptsize 唔好縮，夾實我。} \\) 后缀"
        let value = try XCTUnwrap(MathMarkup.styledInline(source))
        let text = String(value.characters)
        XCTAssertTrue(text.contains("唔好縮，夾實我。"))
        XCTAssertFalse(text.contains("textcolor"))
        var styled = false
        for run in value.runs where String(value[run.range].characters).contains("唔好縮") {
            XCTAssertNotNil(run.foregroundColor)
            XCTAssertNotNil(run.font)
            styled = true
        }
        XCTAssertTrue(styled)
    }

    func testUnsupportedMathIsLeftForFormulaRenderer() {
        XCTAssertNil(MathMarkup.styledInline("\\(\\frac{1}{2}\\)"))
    }
}
