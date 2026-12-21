import Foundation

/// The original and its derived UTF-8 text share a generated archive-owned basename.
/// A directory entry's display name is never used as a filesystem destination.
enum ZIPAttachmentText {
    private static let extensions: Set<String> = ["txt", "md", "markdown", "json", "jsonl", "csv", "tsv", "xml", "yaml", "yml", "log"]
    static func sidecar(for archive: URL) -> URL {
        archive.deletingPathExtension().appendingPathExtension("ziptext")
    }

    static func extract(from source: URL, to destination: URL) throws {
        let zip = try DeepSeekImportZIP(url: source)
        let fm = FileManager.default
        let temp = destination.deletingLastPathComponent().appendingPathComponent(".ziptext-\(UUID().uuidString).part")
        guard fm.createFile(atPath: temp.path, contents: nil, attributes: [.posixPermissions: 0o600]) else { throw CocoaError(.fileWriteUnknown) }
        defer { try? fm.removeItem(at: temp) }
        let output = try FileHandle(forWritingTo: temp)
        defer { try? output.close() }
        var accepted = 0, skipped = 0
        for entry in zip.entries {
            try Task.checkCancellation()
            guard extensions.contains((entry.path as NSString).pathExtension.lowercased()), !entry.path.hasPrefix("__MACOSX/") else {
                try zip.stream(entry) { _ in }; skipped += 1; continue
            }
            let beginning = try output.offset()
            try output.write(contentsOf: Data("\n\n=== 文件：\(entry.path) ===\n".utf8))
            var utf8 = UTF8Text()
            try zip.stream(entry) { chunk in
                try Task.checkCancellation()
                utf8.accept(chunk)
                if utf8.valid { try output.write(contentsOf: chunk) }
            }
            if utf8.complete { accepted += 1 } else {
                try output.truncate(atOffset: beginning); try output.seek(toOffset: beginning); skipped += 1
            }
        }
        guard accepted > 0 else { throw DeepSeekImportError.unsupportedFormat("ZIP 中没有可读取的 UTF-8 文本文件（支持 MD、TXT、JSON、CSV 等）") }
        try output.write(contentsOf: Data("\n\n[ZIP：已读取 \(accepted) 个文本文件；跳过 \(skipped) 个其他或非 UTF-8 文件。]\n".utf8))
        try output.close()
        try Task.checkCancellation()
        try fm.moveItem(at: temp, to: destination)
    }

    private struct UTF8Text {
        private(set) var valid = true
        private var remaining = 0
        private var low: UInt8 = 0x80, high: UInt8 = 0xbf
        var complete: Bool { valid && remaining == 0 }
        mutating func accept(_ data: Data) {
            guard valid else { return }
            for byte in data {
                if remaining > 0 {
                    guard (low...high).contains(byte) else { valid = false; return }
                    remaining -= 1; low = 0x80; high = 0xbf
                } else {
                    switch byte {
                    case 9, 10, 13, 0x20...0x7e: break
                    case 0xc2...0xdf: remaining = 1
                    case 0xe0...0xef:
                        remaining = 2; low = byte == 0xe0 ? 0xa0 : 0x80; high = byte == 0xed ? 0x9f : 0xbf
                    case 0xf0...0xf4:
                        remaining = 3; low = byte == 0xf0 ? 0x90 : 0x80; high = byte == 0xf4 ? 0x8f : 0xbf
                    default: valid = false; return
                    }
                }
            }
        }
    }
}
