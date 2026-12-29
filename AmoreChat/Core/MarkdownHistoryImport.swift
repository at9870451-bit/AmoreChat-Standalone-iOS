import CryptoKit
import Foundation

extension LocalDocumentImport {
    /// The picker and both Imports folder entry points use the same preview and commit flow.
    static func loadHistory(_ source: URL) throws -> DeepSeekImportResult {
        if source.pathExtension.lowercased() == "json" { return try AmoreExportImport.load(source) }
        if MarkdownHistoryImport.accepts(source) { return try MarkdownHistoryImport.load(source) }
        return try loadDeepSeek(source)
    }
}

enum MarkdownHistoryImport {
    static func accepts(_ url: URL) -> Bool {
        ["md", "markdown"].contains(url.pathExtension.lowercased())
    }

    enum Failure: LocalizedError {
        case encoding, empty
        var errorDescription: String? {
            switch self {
            case .encoding: return "请使用 UTF-8 编码的 Markdown 聊天记录。"
            case .empty: return "Markdown 文件中没有消息正文。"
            }
        }
    }

    static func load(_ source: URL) throws -> DeepSeekImportResult {
        let staging = try DeepSeekImportStaging()
        defer { staging.discard() }
        let file = staging.destination(extension: "md")
        try LocalDocumentImport.copy(source, to: file, maxBytes: .max)
        let input = try FileHandle(forReadingFrom: file)
        defer { try? input.close() }

        var hash = SHA256()
        hash.update(data: Data("AmoreChat:MarkdownHistory:v1\0".utf8))
        var parser = Transcript(), line = Data(), firstLine = true, pendingCR = false
        func finishLine(_ ending: String) throws {
            try Task.checkCancellation()
            guard var text = String(data: line, encoding: .utf8), !text.utf8.contains(0) else { throw Failure.encoding }
            if firstLine && text.hasPrefix("\u{feff}") { text.removeFirst() }
            firstLine = false
            parser.append(text, ending: ending)
            line.removeAll(keepingCapacity: true)
        }
        while true {
            try Task.checkCancellation()
            guard let chunk = try input.read(upToCount: 64 * 1024), !chunk.isEmpty else { break }
            hash.update(data: chunk)
            var cursor = chunk.startIndex
            while cursor < chunk.endIndex {
                if pendingCR {
                    pendingCR = false
                    if chunk[cursor] == 10 {
                        try finishLine("\r\n")
                        cursor += 1
                        continue
                    }
                    try finishLine("\r")
                }
                let end = chunk[cursor...].firstIndex { $0 == 10 || $0 == 13 } ?? chunk.endIndex
                line.append(contentsOf: chunk[cursor..<end])
                if end == chunk.endIndex { break }
                if chunk[end] == 13 { pendingCR = true } else { try finishLine("\n") }
                cursor = end + 1
            }
        }
        if pendingCR { try finishLine("\r") }
        else if !line.isEmpty { try finishLine("") }
        try Task.checkCancellation()
        let id = identifier(hash.finalize())
        return try parser.preview(id: id, filename: source.deletingPathExtension().lastPathComponent)
    }

    private static func identifier(_ digest: SHA256.Digest) -> UUID {
        var bytes = Array(digest.prefix(16))
        bytes[6] = (bytes[6] & 0x0f) | 0x50
        bytes[8] = (bytes[8] & 0x3f) | 0x80
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }

    private struct Transcript {
        var turns: [(ChatRole, String)] = []
        var role: ChatRole?
        var title: String?
        var body = ""
        // A closing fence must use the opener's character and at least its length.
        var fence: (character: Character, length: Int)?

        mutating func append(_ line: String, ending: String) {
            let indent = line.prefix(while: { $0 == " " })
            let text = line.dropFirst(indent.count)
            if indent.count < 4, let marker = text.first, marker == "`" || marker == "~" {
                let run = text.prefix(while: { $0 == marker })
                let suffix = text[run.endIndex...]
                if let open = fence {
                    if marker == open.character, run.count >= open.length, suffix.allSatisfy(\.isWhitespace) { fence = nil }
                } else if run.count >= 3, marker == "~" || !suffix.contains("`") {
                    fence = (marker, run.count)
                }
            } else if fence == nil, indent.count < 4, let (next, inline) = Self.speaker(text) {
                finishTurn()
                role = next
                if !inline.isEmpty { body += inline; body += ending }
                return
            }
            body += line
            body += ending
        }

        /// Remove only blank lines adjoining a structural speaker marker. A plain document
        /// and the indentation, code, links and internal line endings of turns stay intact.
        mutating func finishTurn() {
            if let role {
                turns.append((role, body.trimmingCharacters(in: .newlines)))
            } else {
                let preamble = body.trimmingCharacters(in: .whitespacesAndNewlines)
                if preamble.hasPrefix("# "), !preamble.contains(where: \.isNewline) {
                    title = String(preamble.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                } else if !preamble.isEmpty {
                    turns.append((.user, body))
                }
            }
            body = ""
        }

        mutating func preview(id: UUID, filename: String) throws -> DeepSeekImportResult {
            let structured = role != nil
            if structured { finishTurn() } else { turns.append((.user, body)) }
            guard turns.contains(where: { $0.1.contains(where: { !$0.isWhitespace }) }) else { throw Failure.empty }
            let now = Date()
            let messages = try turns.enumerated().map { index, turn in
                try Task.checkCancellation()
                let key = Data("AmoreChat:MarkdownMessage:v1|\(id.uuidString)|\(index)".utf8)
                return ChatMessage(id: identifier(SHA256.hash(data: key)), role: turn.0, content: turn.1, createdAt: now)
            }
            let name = (title?.isEmpty == false ? title : nil) ?? filename
            let session = ChatSession(id: id, title: name.isEmpty ? "Markdown 聊天记录" : String(name.prefix(100)),
                                      createdAt: now, updatedAt: now, messages: messages)
            let warnings = structured ? [] : ["未找到发言人标记，Markdown 全文将作为一条用户消息保留。"]
            return DeepSeekImportResult(sessions: [session], sourceSessionCount: 1, messageCount: messages.count,
                                        branchCount: 0, warnings: warnings)
        }

        static func speaker(_ source: Substring) -> (ChatRole, Substring)? {
            var text = source
            let hashes = text.prefix(while: { $0 == "#" })
            let heading = !hashes.isEmpty
            if heading {
                guard hashes.count <= 6, text[hashes.endIndex...].first?.isWhitespace == true else { return nil }
                text = text[hashes.endIndex...].drop(while: \.isWhitespace)
            }
            let bold = text.hasPrefix("**") || text.hasPrefix("__")
            let label: Substring, remainder: Substring
            if bold {
                let delimiter = String(text.prefix(2))
                text = text.dropFirst(2)
                guard let close = text.range(of: delimiter) else { return nil }
                label = text[..<close.lowerBound]
                remainder = text[close.upperBound...]
            } else if let colon = text.firstIndex(where: { $0 == ":" || $0 == "：" }) {
                label = text[..<colon]; remainder = text[text.index(after: colon)...]
            } else if heading {
                label = text; remainder = ""
            } else { return nil }
            var name = label.trimmingCharacters(in: .whitespaces)
            if name.hasSuffix(":") || name.hasSuffix("：") { name.removeLast() }
            let role: ChatRole
            switch name.lowercased() {
            case "user", "human", "you", "用户", "我", "提问", "问题": role = .user
            case "assistant", "ai", "chatgpt", "deepseek", "助手", "回答": role = .assistant
            default: return nil
            }
            var inline = remainder.drop(while: \.isWhitespace)
            if bold, inline.first == ":" || inline.first == "：" { inline = inline.dropFirst().drop(while: \.isWhitespace) }
            return (role, inline)
        }
    }
}

/// 本 App 导出 JSON 往返导入：[ChatSession] 或 {sessions:[ChatSession]}。
enum AmoreExportImport {
    private struct Wrapper: Decodable { let sessions: [ChatSession] }
    static func load(_ source: URL) throws -> DeepSeekImportResult {
        let data = try Data(contentsOf: source)
        let decoder = JSONDecoder()
        let sessions: [ChatSession]
        if let list = try? decoder.decode([ChatSession].self, from: data) { sessions = list }
        else if let wrap = try? decoder.decode(Wrapper.self, from: data) { sessions = wrap.sessions }
        else { throw DeepSeekImportError.invalidData("不是本 App 导出的聊天 JSON。") }
        guard !sessions.isEmpty else { throw DeepSeekImportError.invalidData("导出文件中没有会话。") }
        return DeepSeekImportResult(sessions: sessions, sourceSessionCount: sessions.count,
            messageCount: sessions.reduce(0){$0+$1.messages.count}, branchCount: 0,
            warnings: ["本 App 导出格式，附件仅路径不含文件本身。"])
    }
}
