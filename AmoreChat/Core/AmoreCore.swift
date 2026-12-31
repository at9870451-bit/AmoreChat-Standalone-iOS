import Foundation

/// amore_core 共享 C++ 核心的 Swift 宿主包装（fix51，与安卓 fix38
/// 同一份 amore_core 源码，工程内副本 AmoreChat/AmoreCpp/）。
/// 下沉：Token 估算批量、锁标记 decided/strip/流式可见、摘要
/// clean、ZIP JSON 转义字节环+UTF-8 校验、CRC32（fix51）；Markdown
/// 切分/公式/样式段、历史搜索、记忆网召回主路径（双端统一中文
/// 二元组+子串打分+topics 图召回）、世界书触发、可见窗口、代码
/// 高亮区间（fix52，见文件尾 extension）。
/// 任一调用失败返回 nil，调用方自动回退原 Swift 实现（原实现保留）。
enum AmoreCore {
    static let opLockStrip = 0
    static let opLockVisible = 1
    static let opSummaryClean = 2

    /// 批量 token 估算：一次跨桥传全部文本。
    static func tokensBatch(_ texts: [String]) -> [Int]? {
        AmoreCoreBridge.tokensBatch(texts)?.map { $0.intValue }
    }

    static func transform(op: Int, text: String) -> String? {
        AmoreCoreBridge.transformOp(op, text: text)
    }

    /// 锁决定：true=AI 决定锁（iOS 独立行标记，固定 10 分钟）。
    static func lockDecided(_ text: String) -> Bool? {
        guard let parsed = AmoreCoreBridge.lockParse(text), parsed.count == 2 else { return nil }
        return parsed[0].intValue == 1
    }

    /// ZIP JSON 转义一块字节（线格式与原 Swift 逐字节一致）。
    static func jsonEscape(_ data: Data) -> Data? {
        AmoreCoreBridge.jsonEscape(data)
    }

    /// CRC32 一块字节；state 未取反 running 值，初值 0xFFFFFFFF。
    static func crc32(_ data: Data, state: UInt32) -> UInt32? {
        AmoreCoreBridge.crc32(data, state: state)?.uint32Value
    }

    /// 跨块 UTF-8 校验状态（与 ZIPWireBody.UTF8State 同语义）。
    struct UTF8State {
        var remaining = 0
        var lo: UInt8 = 0x80
        var hi: UInt8 = 0xBF
    }

    /// 整块校验并推进状态；桥失败返回 nil（宿主回退逐字节校验）。
    static func utf8Validate(_ data: Data, state: inout UTF8State) -> Bool? {
        let boxed = NSMutableArray(array: [NSNumber(value: state.remaining),
                                           NSNumber(value: state.lo),
                                           NSNumber(value: state.hi)])
        guard let ok = AmoreCoreBridge.utf8Validate(data, state: boxed),
              boxed.count == 3,
              let remaining = (boxed[0] as? NSNumber)?.intValue,
              let lo = (boxed[1] as? NSNumber)?.unsignedCharValue,
              let hi = (boxed[2] as? NSNumber)?.unsignedCharValue else { return nil }
        state.remaining = remaining
        state.lo = lo
        state.hi = hi
        return ok.boolValue
    }
}

// MARK: - fix52 下沉（Markdown 切分 / 历史搜索 / 记忆网召回 / 纯计算审计）
//
// 协议见 AmoreChat/AmoreCpp/amore_core.h 文件尾：输入打包缓冲、
// 输出 JSON。任一调用失败返回 nil，调用方回退原 Swift 实现。
extension AmoreCore {
    struct StyledSegment: Decodable, Sendable {
        let text: String
        let markdown: Bool
        let color: String?
        let scale: Double
    }

    struct MarkdownBlock: Decodable, Sendable {
        let kind: String
        let raw: String
        let text: String?
        let verbatim: Bool?
        let language: String?
        let code: String?
        let rows: [[String]]?
        let columns: Int?
        let source: String?
        let display: Bool?
        let url: String?
        let alt: String?
        let segments: [StyledSegment]?
    }

    private struct SplitResult: Decodable { let blocks: [MarkdownBlock] }
    private struct MathHTMLResult: Decodable { let html: String? }
    private struct StyledResult: Decodable { let segments: [StyledSegment]? }

    struct HistoryHit: Decodable, Sendable {
        let s: Int
        let m: Int
        let excerpt: String?
    }

    struct GraphPromptResult: Decodable {
        let graph: MemoryGraph
        let prompt: String?
    }

    private struct GraphBuildResult: Decodable { let graph: MemoryGraph }

    struct WindowPageResult: Decodable {
        let lower: Int
        let upper: Int
        let total: Int
    }

    struct WindowRangeResult: Decodable {
        let lower: Int
        let upper: Int
    }

    private static func decode<T: Decodable>(_ json: String?) -> T? {
        guard let json, let data = json.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    /// Markdown 结构切分（MessageRenderPipeline 核）。
    static func markdownSplit(_ source: String, maxBlocks: Int,
                              tableCellLimit: Int) -> [MarkdownBlock]? {
        let result: SplitResult? = decode(AmoreCoreBridge.markdownSplit(
            source, maxBlocks: Int64(maxBlocks),
            tableCellLimit: Int64(tableCellLimit)))
        return result?.blocks
    }

    /// 公式 HTML 本体。外层 nil=桥失败回退；内层 nil=原实现也生成不了。
    static func markdownMathHTML(_ input: String, display: Bool) -> String?? {
        let result: MathHTMLResult? = decode(
            AmoreCoreBridge.markdownMathHTML(input, display: display))
        return result.map { $0.html }
    }

    /// 样式段解析。外层 nil=桥失败回退；内层 nil=不是样式公式。
    static func markdownStyled(_ input: String) -> [StyledSegment]?? {
        let result: StyledResult? = decode(AmoreCoreBridge.markdownStyled(input))
        return result.map { $0.segments }
    }

    static func markdownContainsInlineMath(_ input: String) -> Bool? {
        AmoreCoreBridge.markdownContainsInlineMath(input)?.boolValue
    }

    /// 历史搜索。sessions 须已按 updatedAt 降序（与原 lookup 同序）。
    static func historySearch(term: String, sessions: [ChatSession],
                              limit: Int = 200) -> [HistoryHit]? {
        var texts: [String] = []
        var counts: [NSNumber] = []
        for session in sessions {
            texts.append(session.title)
            texts.append(contentsOf: session.messages.map(\.content))
            counts.append(NSNumber(value: 1 + session.messages.count))
        }
        return decode(AmoreCoreBridge.historySearch(
            term, texts: texts, sessionTextCounts: counts, limit: Int32(limit)))
    }

    static func memoryTopics(_ text: String) -> [String]? {
        decode(AmoreCoreBridge.memoryTopics(text))
    }

    private static func packSessions(
        _ sessions: [ChatSession]
    ) -> (texts: [String], counts: [NSNumber], roles: Data) {
        var texts: [String] = []
        var counts: [NSNumber] = []
        var roles: [UInt8] = []
        for session in sessions {
            counts.append(NSNumber(value: session.messages.count))
            for message in session.messages {
                texts.append(message.content)
                roles.append(message.role == .user ? 0
                             : message.role == .assistant ? 1 : 2)
            }
        }
        return (texts, counts, Data(roles))
    }

    /// 长期记忆召回主路径（ContextLibrary.recall 核）。
    static func memoryRecall(query: String, sessions: [ChatSession],
                             currentSessionID: UUID?, count: Int) -> [String]? {
        let packed = packSessions(sessions)
        let isCurrent = Data(sessions.map { $0.id == currentSessionID ? 1 : 0 }
            .map(UInt8.init))
        return decode(AmoreCoreBridge.memoryRecall(
            query, texts: packed.texts, sessionMsgCounts: packed.counts,
            roles: packed.roles, isCurrent: isCurrent, limit: Int32(count)))
    }

    /// 记忆网建图窗口：最近 12 会话、每会话最近 80 条（原 build 扫描窗）。
    private static func graphWindow(_ sessions: [ChatSession]) -> [ChatSession] {
        sessions.prefix(12).map { session in
            var copy = session
            copy.messages = Array(session.messages.suffix(80))
            return copy
        }
    }

    static func memoryGraphBuild(personaName: String, sessions: [ChatSession],
                                 ledger: [String]) -> MemoryGraph? {
        let packed = packSessions(graphWindow(sessions))
        let result: GraphBuildResult? = decode(AmoreCoreBridge.memoryGraphBuild(
            personaName, ledger: ledger, texts: packed.texts,
            sessionMsgCounts: packed.counts, roles: packed.roles))
        return result?.graph
    }

    /// 建图+子图召回注入文本（注入主路径，一次跨桥）。
    static func memoryGraphPrompt(personaName: String, sessions: [ChatSession],
                                  ledger: [String], query: String)
        -> GraphPromptResult? {
        let packed = packSessions(graphWindow(sessions))
        return decode(AmoreCoreBridge.memoryGraphPrompt(
            personaName, ledger: ledger, texts: packed.texts,
            sessionMsgCounts: packed.counts, roles: packed.roles, query: query))
    }

    /// 关键记忆条提取核（扫描顺序与原 refreshLedger 一致）。
    static func memoryExtract(sessions: [ChatSession], limit: Int) -> [String]? {
        var texts: [String] = []
        for session in sessions.reversed() {
            for message in session.messages.reversed()
            where message.role == .user || message.role == .assistant {
                texts.append(message.content)
            }
        }
        return decode(AmoreCoreBridge.memoryExtract(texts, limit: Int32(limit)))
    }

    /// 世界书触发选择，返回命中条目下标（注入顺序）。
    static func memoryWorldbookSelect(query: String,
                                      entries: [WorldBookEntry]) -> [Int]? {
        let flags = Data(entries.map {
            UInt8(($0.enabled ? 1 : 0) | ($0.constant ? 2 : 0))
        })
        return decode(AmoreCoreBridge.memoryWorldbookSelect(
            query, contents: entries.map(\.content),
            keywords: entries.flatMap(\.keywords),
            keywordCounts: entries.map { NSNumber(value: $0.keywords.count) },
            flags: flags))
    }

    static func windowPage(_ source: String, offset: Int,
                           byteLimit: Int) -> WindowPageResult? {
        decode(AmoreCoreBridge.windowPage(source, offset: Int64(offset),
                                          byteLimit: Int64(byteLimit)))
    }

    static func windowRange(costs: [Int], mode: Int, anchor: Int,
                            rowLimit: Int, textBudget: Int) -> WindowRangeResult? {
        decode(AmoreCoreBridge.windowRange(
            costs.map { NSNumber(value: $0) }, mode: Int32(mode),
            anchor: Int64(anchor), rowLimit: Int64(rowLimit),
            textBudget: Int64(textBudget)))
    }

    /// 代码高亮区间：[utf16Start, utf16Len, kind]，kind 0 关键词 1 数字 2 字符串。
    static func highlightRanges(code: String, language: String) -> [[Int]]? {
        decode(AmoreCoreBridge.highlightRanges(code, language: language))
    }
}
