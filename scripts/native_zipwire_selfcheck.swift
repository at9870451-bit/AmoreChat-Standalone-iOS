import Foundation

// Production file-backed JSON encoder: synthetic files only, no network/model invocation.
@main
struct NativeZIPWireSelfcheck {
    static func main() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("amore-wire-test-\(UUID().uuidString)", isDirectory: true)
        let attachments = root.appendingPathComponent("Attachments", isDirectory: true)
        try fm.createDirectory(at: attachments, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let id = UUID()
        let archive = attachments.appendingPathComponent(id.uuidString + ".zip")
        let text = attachments.appendingPathComponent(id.uuidString + ".ziptext")
        try Data("Synthetic archive never on wire".utf8).write(to: archive)
        let original = "文件：资料.md\n" + String(repeating: "\"quote\" \\ \t\n𠮷☃️中文", count: 90_000)
        try Data(original.utf8).write(to: text)
        func encode(_ segment: ZIPWireBody.Segment? = nil, sidecar: URL? = nil) throws -> String {
            let source = ZIPWireBody.Source(id: id, archive: archive, sidecar: sidecar ?? text, segment: segment)
            let messages = [ZIPWireBody.Message("user", text: [.text("BEGIN\n"), .source(source), .text("\nEND")], images: [])]
            let file = try ZIPWireBody.write(fields: ["model": "synthetic", "stream": true], messages: messages,
                                              attachmentsDirectory: attachments, temporaryDirectory: root)
            defer { file.remove() }
            let data = try Data(contentsOf: file.url)
            precondition(UInt64(data.count) == file.byteCount)
            let json = try JSONSerialization.jsonObject(with: data) as! [String: Any]
            let content = (json["messages"] as! [[String: Any]])[0]["content"] as! String
            precondition(!content.contains(archive.path) && !content.contains("Synthetic archive never on wire"))
            return content
        }
        let full = try encode()
        precondition(full == "BEGIN\n" + original + "\nEND")
        var joined = ""
        for i in 1...17 {
            let (segment, question) = try ZIPWireBody.Segment.parse("@zip \(i)/17\nRead")
            precondition(question == "Read")
            let result = try encode(segment)
            joined += String(result.dropFirst("BEGIN\n".count).dropLast("\nEND".count))
        }
        precondition(joined == original)
        for directive in ["@zip 0/3", "@zip 2/1", "@zip 1/0", "@zip x/4"] {
            do { _ = try ZIPWireBody.Segment.parse(directive); preconditionFailure("Bad directive accepted") }
            catch ZIPWireBody.Failure.directive { }
        }
        let foreign = root.appendingPathComponent("foreign.txt")
        try Data("not owned".utf8).write(to: foreign)
        do { _ = try encode(sidecar: foreign); preconditionFailure("Foreign sidecar accepted") }
        catch ZIPWireBody.Failure.attachment { }
        try fm.removeItem(at: text)
        try fm.createSymbolicLink(at: text, withDestinationURL: foreign)
        do { _ = try encode(); preconditionFailure("Symlink accepted") }
        catch ZIPWireBody.Failure.attachment { }
        let leftovers = try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        precondition(!leftovers.contains { $0.lastPathComponent.hasPrefix("amore-zipwire-") })
        print("native ZIP wire selfcheck: full >2MB Unicode, JSON escaping, 17 exact segments, ownership, symlinks and cleanup OK")
    }
}
