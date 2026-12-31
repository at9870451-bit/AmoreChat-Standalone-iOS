import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// A file reference is a typed text fragment, never a placeholder to replace in JSON.
/// Only request messages with such a fragment need the file-backed transport.
enum ZIPWireBody {
    enum Failure: LocalizedError {
        case directive, attachment, temporaryBody
        var errorDescription: String? {
            switch self {
            case .directive: return "ZIP 附件分段格式无效。请在首行写 @zip i/n（1 ≤ i ≤ n），或删除该行发送全文。"
            case .attachment: return "ZIP 附件或其本机正文不可读取，请重新导入原始 ZIP。"
            case .temporaryBody: return "无法写入本次发送的临时请求文件，请检查本机可用空间。"
            }
        }
    }

    struct Segment: Equatable {
        let index: UInt64, count: UInt64
        private init(_ index: UInt64, _ count: UInt64) { self.index = index; self.count = count }

        /// Called on the authoring user message *before* role merging, only if it owns a ZIP.
        /// An invalid explicit command fails closed instead of unexpectedly billing for the full text.
        static func parse(_ prompt: String) throws -> (segment: Segment?, prompt: String) {
            guard prompt.hasPrefix("@zip") else { return (nil, prompt) }
            let end = prompt.firstIndex(where: { $0.isNewline }) ?? prompt.endIndex
            let line = prompt[..<end], rest = line.dropFirst(4)
            guard rest.isEmpty || rest.first == " " || rest.first == "\t" else { return (nil, prompt) }
            let fields = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard fields.count == 2 else { throw Failure.directive }
            let digits = fields[1].split(separator: "/", omittingEmptySubsequences: false)
            guard digits.count == 2, digits.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) } }),
                  let i = UInt64(digits[0]), let n = UInt64(digits[1]), i > 0, i <= n else { throw Failure.directive }
            return (Segment(i, n), end == prompt.endIndex ? "" : String(prompt[prompt.index(after: end)...]))
        }
    }

    struct Source {
        let id: UUID, archive: URL, sidecar: URL
        let segment: Segment?
    }
    enum Fragment { case text(String), source(Source) }
    enum Part { case text([Fragment]), imageURL(String) }
    enum Content {
        case text([Fragment]), parts([Part])
        var parts: [Part] {
            switch self { case .text(let s): return [.text(s)]; case .parts(let p): return p }
        }
    }
    struct Message {
        let role: String
        var content: Content
        init(_ role: String, _ text: String) { self.role = role; content = .text([.text(text)]) }
        init(_ role: String, text: [Fragment], images: [String]) {
            self.role = role
            content = images.isEmpty ? .text(text) : .parts([.text(text)] + images.map(Part.imageURL))
        }
        mutating func append(_ next: Message) {
            if case .text(let a) = content, case .text(let b) = next.content {
                content = .text(a + [.text("\n\n")] + b)
            } else {
                content = .parts(content.parts + next.content.parts)
            }
        }
        /// Legacy Data encoder for requests WITHOUT ZIPs. Never materialize a sidecar here.
        func memoryObject() throws -> [String: Any] {
            func joined(_ fragments: [Fragment]) throws -> String {
                try fragments.map { guard case .text(let t) = $0 else { throw Failure.attachment }; return t }.joined()
            }
            switch content {
            case .text(let t): return ["role": role, "content": try joined(t)]
            case .parts(let parts):
                let values: [[String: Any]] = try parts.map {
                    switch $0 {
                    case .text(let t): return ["type": "text", "text": try joined(t)]
                    case .imageURL(let u): return ["type": "image_url", "image_url": ["url": u]]
                    }
                }
                return ["role": role, "content": values]
            }
        }
    }

    /// The kernel creates the file 0600/O_EXCL (mkstemp); no check-then-create or shared name.
    /// A lease also covers cancellation between encoder completion and transfer to the response task.
    final class BodyFile: Sendable {
        let url: URL, byteCount: UInt64
        fileprivate init(_ url: URL, _ byteCount: UInt64) { self.url = url; self.byteCount = byteCount }
        func remove() { try? FileManager.default.removeItem(at: url) }
        deinit { remove() }
    }

    static func write(fields: [String: Any], messages: [Message], attachmentsDirectory: URL,
                      temporaryDirectory: URL = FileManager.default.temporaryDirectory) throws -> BodyFile {
        try Task.checkCancellation()
        var template = Array(temporaryDirectory.appendingPathComponent("amore-zipwire-XXXXXX").path.utf8CString)
        let fd = mkstemp(&template)
        guard fd >= 0 else { throw Failure.temporaryBody }
        let url = URL(fileURLWithPath: String(cString: template))
        let output = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        do {
            #if os(iOS)
            // May finish a user-initiated stream after the phone locks, but never before first unlock.
            try FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: url.path)
            #endif
            let writer = Writer(output: output, directory: attachmentsDirectory)
            try writer.write(fields, messages)
            let length = try output.offset()
            try output.close()
            try Task.checkCancellation()
            return BodyFile(url, length)
        } catch {
            try? output.close()
            try? FileManager.default.removeItem(at: url)
            if error is CancellationError { throw error }
            throw (error as? Failure) ?? .temporaryBody
        }
    }

    private static let block = 64 * 1024
    private struct Writer {
        let output: FileHandle, directory: URL
        func raw(_ value: String) throws { try output.write(contentsOf: Data(value.utf8)) }
        func json(_ value: Any) throws {
            try output.write(contentsOf: JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed]))
        }
        func write(_ fields: [String: Any], _ messages: [Message]) throws {
            try raw("{")
            for (key, value) in fields {
                try Task.checkCancellation()
                try json(key); try raw(":"); try json(value); try raw(",")
            }
            try raw("\"messages\":[")
            for (i, message) in messages.enumerated() {
                try Task.checkCancellation()
                if i != 0 { try raw(",") }
                try raw("{\"role\":"); try json(message.role); try raw(",\"content\":")
                switch message.content {
                case .text(let t): try quoted(t)
                case .parts(let p):
                    try raw("[")
                    for (j, part) in p.enumerated() {
                        if j != 0 { try raw(",") }
                        switch part {
                        case .text(let t): try raw("{\"type\":\"text\",\"text\":"); try quoted(t); try raw("}")
                        case .imageURL(let u):
                            try raw("{\"type\":\"image_url\",\"image_url\":{\"url\":"); try quoted([.text(u)]); try raw("}}")
                        }
                    }
                    try raw("]")
                }
                try raw("}")
            }
            try raw("]}")
        }
        func quoted(_ fragments: [Fragment]) throws {
            try raw("\"")
            var escaper = Escaper(output: output)
            for f in fragments {
                try Task.checkCancellation()
                switch f {
                case .text(let s): try escaper.appendChunk(Data(s.utf8))
                case .source(let s): try writeSource(s, into: &escaper)
                }
            }
            try escaper.flush(); try raw("\"")
        }
        func writeSource(_ source: Source, into escaper: inout Escaper) throws {
            let (input, size) = try openOwned(source, in: directory)
            defer { try? input.close() }
            func seek(_ offset: UInt64) throws {
                do { try input.seek(toOffset: offset) } catch { throw Failure.attachment }
            }
            func read(_ limit: Int) throws -> Data {
                guard let chunk = try? input.read(upToCount: limit), !chunk.isEmpty else { throw Failure.attachment }
                return chunk
            }
            var start: UInt64 = 0, end = size
            if let segment = source.segment {
                // floor(size * k/n), overflow-free even for UInt64.max parts. The same
                // forward-rounded cut is used by both neighbors, with no gaps or duplication.
                func cut(_ k: UInt64) throws -> UInt64 {
                    var p = segment.count.dividingFullWidth(size.multipliedFullWidth(by: k)).quotient
                    var skipped = 0
                    while p > 0, p < size {
                        try seek(p)
                        let byte = try read(1).first!
                        if byte & 0xC0 != 0x80 { break }
                        skipped += 1; guard skipped <= 3 else { throw Failure.attachment }; p += 1
                    }
                    return p
                }
                start = try cut(segment.index - 1); end = try cut(segment.index)
            }
            try seek(start)
            var left = end - start, utf8 = UTF8State()
            var coreState = AmoreCore.UTF8State()
            while left > 0 {
                try Task.checkCancellation()
                let bytes = try read(Int(min(UInt64(block), left)))
                // fix51：整块 UTF-8 校验+JSON 转义下沉 amore_core C++，
                // 失败回退原逐字节校验/转义（线格式逐字节不变）。
                if let valid = AmoreCore.utf8Validate(bytes, state: &coreState) {
                    guard valid else { throw Failure.attachment }
                    try escaper.appendChunk(bytes)
                } else {
                    utf8.remaining = coreState.remaining
                    utf8.lo = coreState.lo
                    utf8.hi = coreState.hi
                    for b in bytes {
                        guard utf8.accept(b) else { throw Failure.attachment }
                        try escaper.append(b)
                    }
                    coreState.remaining = utf8.remaining
                    coreState.lo = utf8.lo
                    coreState.hi = utf8.hi
                }
                left -= UInt64(bytes.count)
            }
            guard coreState.remaining == 0 else { throw Failure.attachment }
        }
    }

    private struct Escaper {
        let output: FileHandle
        var buffer = [UInt8]()
        static let hex = Array("0123456789abcdef".utf8)
        init(output: FileHandle) { self.output = output; buffer.reserveCapacity(block + 6) }
        mutating func append(_ b: UInt8) throws {
            switch b {
            case 34, 92: buffer.append(92); buffer.append(b)
            case 8: buffer.append(contentsOf: [92, 98])
            case 9: buffer.append(contentsOf: [92, 116])
            case 10: buffer.append(contentsOf: [92, 110])
            case 12: buffer.append(contentsOf: [92, 102])
            case 13: buffer.append(contentsOf: [92, 114])
            case 0...31: buffer.append(contentsOf: [92, 117, 48, 48, Self.hex[Int(b >> 4)], Self.hex[Int(b & 15)]])
            default: buffer.append(b)
            }
            if buffer.count >= block { try flush() }
        }
        /// 整块转义（fix51 C++ 字节环），失败回退逐字节 append。
        mutating func appendChunk(_ data: Data) throws {
            if let escaped = AmoreCore.jsonEscape(data) {
                buffer.append(contentsOf: escaped)
                if buffer.count >= block { try flush() }
            } else {
                for b in data { try append(b) }
            }
        }
        mutating func flush() throws {
            try Task.checkCancellation()
            if !buffer.isEmpty { try output.write(contentsOf: Data(buffer)); buffer.removeAll(keepingCapacity: true) }
        }
    }

    /// Check UTF-8 across read buffers. Never turn corrupt local bytes into bogus JSON/model input.
    private struct UTF8State {
        var remaining = 0, lo: UInt8 = 0x80, hi: UInt8 = 0xbf
        mutating func accept(_ b: UInt8) -> Bool {
            if remaining > 0 {
                guard (lo...hi).contains(b) else { return false }
                remaining -= 1; lo = 0x80; hi = 0xbf
            } else {
                switch b {
                case 0...0x7f: break
                case 0xc2...0xdf: remaining = 1
                case 0xe0...0xef: remaining = 2; lo = b == 0xe0 ? 0xa0 : 0x80; hi = b == 0xed ? 0x9f : 0xbf
                case 0xf0...0xf4: remaining = 3; lo = b == 0xf0 ? 0x90 : 0x80; hi = b == 0xf4 ? 0x8f : 0xbf
                default: return false
                }
            }
            return true
        }
    }

    /// Archive metadata and display names are not authority to read a file. Derive both leaves
    /// from the UUID, require exact direct-child paths, then open relative to pinned directories.
    /// O_NOFOLLOW/fstat on the actual descriptors avoids check-then-follow symlink races;
    /// O_NONBLOCK prevents a swapped FIFO from hanging cancellation. Never read the ZIP bytes.
    private static func openOwned(_ s: Source, in directory: URL) throws -> (FileHandle, UInt64) {
        let zipName = s.id.uuidString + ".zip", textName = s.id.uuidString + ".ziptext"
        func matches(_ url: URL, _ leaf: String) -> Bool {
            guard url.baseURL == nil, url.isFileURL, let c = URLComponents(url: url, resolvingAgainstBaseURL: false),
                  c.host?.isEmpty != false, c.user == nil, c.password == nil, c.port == nil,
                  c.query == nil, c.fragment == nil, !c.percentEncodedPath.lowercased().contains("%2f"),
                  !url.hasDirectoryPath, !url.path.utf8.contains(0) else { return false }
            return url.path == directory.appendingPathComponent(leaf).path
        }
        guard directory.isFileURL, directory.lastPathComponent == "Attachments",
              matches(s.archive, zipName), matches(s.sidecar, textName) else { throw Failure.attachment }
        let flags = O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK
        let root = directory.deletingLastPathComponent()
        let base = open(root.deletingLastPathComponent().path, flags | O_DIRECTORY)
        guard base >= 0 else { throw Failure.attachment }; defer { _ = close(base) }
        let owner = openat(base, root.lastPathComponent, flags | O_DIRECTORY)
        guard owner >= 0 else { throw Failure.attachment }; defer { _ = close(owner) }
        let media = openat(owner, "Attachments", flags | O_DIRECTORY)
        guard media >= 0 else { throw Failure.attachment }; defer { _ = close(media) }
        func regular(_ name: String) throws -> (FileHandle, UInt64) {
            let fd = openat(media, name, flags)
            guard fd >= 0 else { throw Failure.attachment }
            var st = stat()
            guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG,
                  st.st_uid == geteuid(), st.st_nlink == 1, st.st_size > 0 else {
                _ = close(fd); throw Failure.attachment
            }
            return (FileHandle(fileDescriptor: fd, closeOnDealloc: true), UInt64(st.st_size))
        }
        let (archive, _) = try regular(zipName)
        defer { try? archive.close() }
        return try regular(textName)
    }
}
