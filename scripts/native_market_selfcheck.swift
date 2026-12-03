import Foundation

@main
struct MarketSelfCheck {
    static func main() throws {
        guard CommandLine.arguments.count == 2 else { throw CocoaError(.fileNoSuchFile) }
        let value = try OfficeDocumentText.docx(URL(fileURLWithPath: CommandLine.arguments[1]))
        guard value.contains("合成 DOCX 正文") && value.contains("second line") else {
            fatalError("DOCX text extraction mismatch: \(value)")
        }
        guard DeepSeekImportZIP.maxEntries == 65_535 else {
            fatalError("ZIP entry budget was not raised")
        }
        print("native market selfcheck ok")
    }
}
