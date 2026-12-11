import Foundation

@main
struct MarketSelfCheck {
    static func main() throws {
        guard CommandLine.arguments.count == 2 else { throw CocoaError(.fileNoSuchFile) }
        let value = try OfficeDocumentText.docx(URL(fileURLWithPath: CommandLine.arguments[1]))
        guard value.contains("合成 DOCX 正文") && value.contains("second line") else {
            fatalError("DOCX text extraction mismatch: \(value)")
        }
        // Python zipfile, ZIP_DEFLATED on a non-seekable sink with ZIP64_LIMIT = 1.
        // Includes 64-bit local/central sizes, a 64-bit descriptor, EOCD and locator.
        let encoded = "UEsDBC0ACAAIAAAAIVoAAAAA//////////8LABQAcGF5bG9hZC50eHQBABAAAAAAAAAAAAAAAAAAAAAAAIvyDDAzUSguKUpNzFXw9wYAUEsHCCnOnPURAAAAAAAAAA8AAAAAAAAAUEsBAi0DLQAIAAgAAAAhWinOnPX//////////wsAFAAAAAAAAAAAAIABAAAAAHBheWxvYWQudHh0AQAQAA8AAAAAAAAAEQAAAAAAAABQSwYGLAAAAAAAAAAtAC0AAAAAAAAAAAABAAAAAAAAAAEAAAAAAAAATQAAAAAAAABmAAAAAAAAAFBLBgcAAAAAswAAAAAAAAABAAAAUEsFBgAAAAABAAEATQAAAGYAAAAAAA=="
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".zip")
        defer { try? FileManager.default.removeItem(at: url) }
        guard let bytes = Data(base64Encoded: encoded) else { fatalError("Invalid test fixture") }
        try bytes.write(to: url)
        let archive = try DeepSeekImportZIP(url: url)
        guard archive.entries.count == 1, let entry = archive.entries.first, entry.path == "payload.txt",
              try archive.read(entry) == Data("ZIP64 stream OK".utf8) else { fatalError("ZIP64 DEFLATE mismatch") }
        print("native market selfcheck ok")
    }
}
