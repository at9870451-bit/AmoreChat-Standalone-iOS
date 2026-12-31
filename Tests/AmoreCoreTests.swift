import Foundation
import XCTest
@testable import AmoreChatStandalone

/// fix51 amore_core 下沉：公开行为与原 Swift 实现逐项一致
/// （native 失败自动回退原实现，两条路同断言）。
final class AmoreCoreTests: XCTestCase {
    func testTokenEstimateMatchesOriginalFormula() {
        XCTAssertEqual(ContextCompactor.estimatedTokens(""), 0)
        XCTAssertEqual(ContextCompactor.estimatedTokens("hello"), 1)
        XCTAssertEqual(ContextCompactor.estimatedTokens("你好世界"), 6)
        XCTAssertEqual(ContextCompactor.estimatedTokens("a😀b"), 1)
        XCTAssertEqual(ContextCompactor.estimatedTokens(String(repeating: "a", count: 1000)), 250)
    }

    func testLockMarkerDecidedStripStreaming() {
        XCTAssertTrue(AppLockMarker.decided("正文\n[[锁手机]]"))
        XCTAssertFalse(AppLockMarker.decided("```\n[[锁手机]]\n```"))
        XCTAssertFalse(AppLockMarker.decided("[[锁手机:30]]"))
        XCTAssertEqual(AppLockMarker.strip("正文\n[[锁手机]]\n尾"), "正文\n尾")
        XCTAssertEqual(AppLockMarker.stripStreaming("正文\n[[锁手"), "正文")
    }

    func testAmoreCoreBridgePrimitives() {
        XCTAssertEqual(AmoreCore.tokensBatch(["你好", "hello"]), [3, 1])
        XCTAssertEqual(AmoreCore.transform(op: AmoreCore.opSummaryClean,
                                           text: "<think>x</think>正文"), "正文")
        XCTAssertEqual(AmoreCore.transform(op: AmoreCore.opSummaryClean,
                                           text: "<THINK>x</THINK>正文"), "<THINK>x</THINK>正文")
        let escaped = AmoreCore.jsonEscape(Data([34, 92, 8, 12, 1]))
        XCTAssertEqual(escaped, Data("\\\"\\\\\\b\\f\\u0001".utf8))
        let crc = AmoreCore.crc32(Data("123456789".utf8), state: 0xFFFF_FFFF)
        XCTAssertEqual(crc.map { ~$0 }, 0xCBF4_3926)
    }

    // fix52：Markdown 切分 / 历史搜索 / 记忆网召回下沉，公开行为不变。
    func testMarkdownSplitCore() {
        let blocks = AmoreCore.markdownSplit(
            "标题\n```swift\nlet n = 1\n```\n| A | B |\n|---|---|\n|1|2|",
            maxBlocks: .max, tableCellLimit: 256)
        XCTAssertEqual(blocks?.map(\.kind), ["text", "code", "table"])
        XCTAssertEqual(blocks?[1].language, "swift")
        XCTAssertEqual(blocks?[1].code, "let n = 1")
        XCTAssertEqual(blocks?[2].rows, [["A", "B"], ["1", "2"]])
        XCTAssertEqual(AmoreCore.markdownContainsInlineMath("a $x^2$ b"), true)
        XCTAssertEqual(AmoreCore.markdownContainsInlineMath("\\$x$"), false)
        let html = AmoreCore.markdownMathHTML("\\frac{1}{2}", display: true)
        XCTAssertTrue(html??.contains("<mfrac>") == true)
    }

    func testHistorySearchCore() {
        var session = ChatSession(title: "猫粮计划")
        session.messages = [ChatMessage(role: .user, content: "昨天买了猫粮"),
                            ChatMessage(role: .assistant, content: "今天也提猫粮了")]
        let hits = AmoreCore.historySearch(term: "猫粮", sessions: [session])
        XCTAssertEqual(hits?.count, 1)
        XCTAssertEqual(hits?.first?.m, 1)
        XCTAssertEqual(hits?.first?.excerpt, "今天也提猫粮了")
    }

    func testMemoryRecallAndGraphCore() {
        var current = ChatSession(title: "当前")
        current.messages = [ChatMessage(role: .user, content: "猫粮买了吗")]
        var past = ChatSession(title: "过去")
        past.messages = [ChatMessage(role: .assistant, content: "猫粮和旅行都安排好了"),
                         ChatMessage(role: .user, content: "我喜欢猫粮，答应买好的")]
        let recall = AmoreCore.memoryRecall(query: "猫粮", sessions: [current, past],
                                            currentSessionID: current.id, count: 8)
        XCTAssertEqual(recall?.contains("助手：猫粮和旅行都安排好了"), true)
        XCTAssertEqual(recall?.contains("用户：猫粮买了吗"), false)
        XCTAssertEqual(AmoreCore.memoryTopics("我喜欢猫粮")?.first, "我喜")
        let graph = AmoreCore.memoryGraphPrompt(
            personaName: "小桃", sessions: [past],
            ledger: ["答应给猫买猫粮"], query: "猫粮")
        XCTAssertEqual(graph?.graph.nodes.first?.label, "小桃")
        XCTAssertTrue(graph?.prompt?.contains("【记忆网") == true)
        XCTAssertEqual(AmoreCore.memoryExtract(sessions: [past], limit: 40)?
            .contains("我喜欢猫粮，答应买好的"), true)
    }

    func testWindowAndHighlightCore() {
        XCTAssertEqual(AmoreCore.windowRange(costs: [100, 100, 100, 100], mode: 0,
                                             anchor: 4, rowLimit: 40,
                                             textBudget: 250)?.lower, 2)
        XCTAssertEqual(AmoreCore.highlightRanges(code: "let n = 42",
                                                 language: "swift"),
                       [[0, 3, 0], [8, 2, 1]])
        XCTAssertEqual(AmoreCore.highlightRanges(code: "let n = 42",
                                                 language: "rust"), [])
    }
}
