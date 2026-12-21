import Foundation

/// Minimal, read-only WordprocessingML text extraction for user-selected .docx files.
/// The archive is parsed by the same CRC-checked ZIP reader used by DeepSeek import.
enum OfficeDocumentText {
    enum Failure: LocalizedError {
        case invalid, empty
        var errorDescription: String? {
            switch self {
            case .invalid: return "DOCX 结构无效或缺少正文。"
            case .empty: return "DOCX 中没有可读取的文字。"
            }
        }
    }

    static func docx(_ url: URL) throws -> String {
        let zip = try DeepSeekImportZIP(url: url)
        guard let entry = zip.entries.first(where: {
            $0.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased() == "word/document.xml"
        }) else {
            throw Failure.invalid
        }
        let parser = XMLParser(data: try zip.read(entry))
        let delegate = TextDelegate()
        parser.delegate = delegate
        guard parser.parse() else { throw Failure.invalid }
        let value = delegate.result.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { throw Failure.empty }
        return value
    }

    private final class TextDelegate: NSObject, XMLParserDelegate {
        private(set) var result = ""
        private var paragraph = ""

        func parser(_ parser: XMLParser, didStartElement elementName: String,
                    namespaceURI: String?, qualifiedName: String?,
                    attributes: [String: String] = [:]) {
            if elementName == "w:p" || elementName == "w:br" { paragraph += "\n" }
            if elementName == "w:tab" { paragraph += "\t" }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            paragraph += string
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String,
                    namespaceURI: String?, qualifiedName: String?) {
            if elementName == "w:p" {
                result += paragraph.trimmingCharacters(in: .whitespacesAndNewlines) + "\n"
                paragraph = ""
            }
        }
    }
}
