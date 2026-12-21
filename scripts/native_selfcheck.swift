import Foundation

// A native macOS executable, not a model/parser replacement and not an XCTest target.
// All archive contents are invented by scripts/make_deepseek_fixture.py or storedZIP below.
@main
private struct NativeSelfCheck {
    private struct Failure: Error, CustomStringConvertible {
        let code: Int
        var description: String { "native_selfcheck failed check=\(code)" }
    }

    private struct Checks {
        var count = 0
        mutating func require(_ condition: Bool, _ code: Int) throws {
            count += 1
            guard condition else { throw Failure(code: code) }
        }
    }

    static func main() async throws {
        do { try await run() }
        catch let error as Failure { throw error }
        catch { throw Failure(code: 0) } // Never print archive text, filenames or raw errors.
    }

    private static func run() async throws {
        var checks = Checks()
        let args = CommandLine.arguments
        try checks.require(args.count == 3, 1)
        let root = URL(fileURLWithPath: args[2], isDirectory: true).standardizedFileURL.resolvingSymlinksInPath()
        let fixture = URL(fileURLWithPath: args[1]).standardizedFileURL.resolvingSymlinksInPath()
        try checks.require(root.lastPathComponent.hasPrefix("amore-native-selfcheck.") &&
            fixture.deletingLastPathComponent() == root && fixture.lastPathComponent == "synthetic.zip", 2)
        let manager = FileManager.default
        let productionZIP = try DeepSeekImportZIP(url: fixture)
        try checks.require(productionZIP.entries.count == 13, 3)
        // Invoke the production picker-copy path as well as the production ZIP/parser.
        let preview = try LocalDocumentImport.loadDeepSeek(fixture)
        defer { preview.staging?.discard() }
        let messages = preview.sessions.flatMap(\.messages)
        let attachments = messages.flatMap(\.attachments)
        try checks.require(preview.sourceSessionCount == 9 && preview.sessions.count == 9 && preview.branchCount == 0, 4)
        try checks.require(preview.messageCount == 28 && messages.count == 28, 5)
        try checks.require(preview.attachmentCount == 1 && preview.missingAttachmentCount == 1, 6)
        try checks.require(preview.preservedFragmentCount == 16 && preview.warnings.count == 2, 7)
        try checks.require(attachments.count == 29 && Set(attachments.map(\.localURL)).count == 29, 8)
        try checks.require(attachments.allSatisfy { preview.staging?.owns($0.localURL) == true }, 9)
        try checks.require(messages.filter { $0.role == .assistant && $0.reasoning != nil }.count == 14, 10)
        try checks.require(messages.allSatisfy { $0.status == .complete && $0.failureReason == nil }, 11)
        try checks.require(attachments.filter { $0.type == "image/webp" }.count == 1, 12)
        let metadata = attachments.filter { $0.type == "application/json" }
        try checks.require(metadata.count == 28 && metadata.allSatisfy { $0.localOnly == true }, 13)
        var fragments = [String: Int]()
        for attachment in metadata {
            let data = try Data(contentsOf: attachment.localURL)
            guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  object["format"] as? String == "deepseek-v3-message",
                  let message = object["message"] as? [String: Any],
                  let originalFragments = message["fragments"] as? [[String: Any]] else { throw Failure(code: 14) }
            for fragment in originalFragments {
                guard let type = fragment["type"] as? String else { throw Failure(code: 15) }
                fragments[type, default: 0] += 1
            }
        }
        try checks.require(fragments == ["REQUEST": 12, "RESPONSE": 14, "THINK": 18, "FILE": 2,
            "CONTENT_RISK": 2, "TOOL_SEARCH": 3, "TOOL_OPEN": 9], 16)
        let sentinel = ChatSession(title: "Invented local sentinel", messages: [
            ChatMessage(role: .user, content: "Invented preexisting message.")
        ])
        let archiveRoot = root.appendingPathComponent("archive", isDirectory: true)
        let archive = ChatArchive(root: archiveRoot)
        try await archive.save([sentinel])
        let committed = try await archive.commitDeepSeek(preview, into: [sentinel])
        try checks.require(committed.added == 9 && committed.duplicates == 0 && committed.sessions.count == 10, 17)
        try checks.require(committed.sessions.first == sentinel, 18)
        let restored = try await archive.load()
        try checks.require(restored == committed.sessions, 19)
        let committedAttachments = committed.sessions.dropFirst().flatMap(\.messages).flatMap(\.attachments)
        try checks.require(committedAttachments.count == attachments.count, 20)
        let mediaRoot = archiveRoot.appendingPathComponent("Attachments", isDirectory: true)
        let ownedPrefix = mediaRoot.standardizedFileURL.path + "/"
        for (original, saved) in zip(attachments, committedAttachments) {
            try checks.require(saved.id == original.id && saved.name == original.name && saved.type == original.type
                && saved.localOnly == original.localOnly, 21)
            try checks.require(saved.localURL.standardizedFileURL.path.hasPrefix(ownedPrefix) &&
                saved.localURL != original.localURL, 22)
            let originalData = try Data(contentsOf: original.localURL)
            let savedData = try Data(contentsOf: saved.localURL)
            try checks.require(originalData == savedData && saved.byteCount == savedData.count, 23)
        }
        let archiveFile = archiveRoot.appendingPathComponent("sessions.json")
        let archiveBytes = try Data(contentsOf: archiveFile)
        let mediaNames = try manager.contentsOfDirectory(atPath: mediaRoot.path).sorted()
        try checks.require(mediaNames.count == 29, 24)
        let repeated = try LocalDocumentImport.loadDeepSeek(fixture)
        defer { repeated.staging?.discard() }
        try checks.require(repeated.sessions.map(\.id) == preview.sessions.map(\.id) &&
            repeated.sessions.flatMap(\.messages).map(\.id) == messages.map(\.id), 25)
        // Duplicate imports must not require live staging or copy a second set of media.
        repeated.staging?.discard()
        let duplicate = try await archive.commitDeepSeek(repeated, into: committed.sessions)
        try checks.require(duplicate.added == 0 && duplicate.duplicates == 9 && duplicate.sessions == committed.sessions, 26)
        let afterDuplicateBytes = try Data(contentsOf: archiveFile)
        let afterDuplicateNames = try manager.contentsOfDirectory(atPath: mediaRoot.path).sorted()
        try checks.require(afterDuplicateBytes == archiveBytes && afterDuplicateNames == mediaNames, 27)
        // Two messages referencing the same staged original must share one committed copy.
        guard let sharedOriginal = attachments.first else { throw Failure(code: 42) }
        let sharedSession = ChatSession(messages: [
            ChatMessage(role: .user, content: "Invented shared original.", attachments: [sharedOriginal]),
            ChatMessage(role: .assistant, content: "Invented shared reply.", attachments: [sharedOriginal])
        ])
        let sharedResult = DeepSeekImportResult(sessions: [sharedSession], sourceSessionCount: 1,
            messageCount: 2, branchCount: 0, staging: preview.staging)
        let sharedRoot = root.appendingPathComponent("shared-archive", isDirectory: true)
        let sharedArchive = ChatArchive(root: sharedRoot)
        let sharedCommit = try await sharedArchive.commitDeepSeek(sharedResult, into: [])
        let sharedCopies = sharedCommit.sessions.flatMap(\.messages).flatMap(\.attachments)
        let sharedNames = try manager.contentsOfDirectory(atPath: sharedRoot.appendingPathComponent("Attachments").path)
        try checks.require(sharedCopies.count == 2 && Set(sharedCopies.map(\.localURL)).count == 1 &&
            sharedNames.count == 1, 43)
        let previewDirectory = preview.staging?.directory
        preview.staging?.discard()
        try checks.require(previewDirectory.map { !manager.fileExists(atPath: $0.path) } == true, 28)
        try checks.require(committedAttachments.allSatisfy { manager.fileExists(atPath: $0.localURL.path) }, 29)
        try await verifyRollback(fixture: fixture, root: root, sentinel: sentinel, checks: &checks)
        let md = root.appendingPathComponent("聊天.MD")
        let source = "# 对话\n## 用户\n你好\n## 助手\n答复\n```md\n## 用户\n```"
        try Data(source.utf8).write(to: md)
        let importedMD = try LocalDocumentImport.loadHistory(md)
        let turns = importedMD.sessions.flatMap(\.messages)
        try checks.require(turns.count == 2 && turns[0].role == .user && turns[1].role == .assistant && turns[1].content.contains("## 用户"), 44)
        let zipURL = root.appendingPathComponent("材料.zip")
        try storedZIP([("folder/说明.md", Data("你好𠮷".utf8)), ("table.csv", Data("x,y\n1,2".utf8)), ("skip.txt", Data([0,1]))]).write(to: zipURL)
        let zipped = try await archive.importFile(zipURL)
        let textFile = ZIPAttachmentText.sidecar(for: zipped.localURL)
        let extracted = try String(contentsOf: textFile, encoding: .utf8)
        try checks.require(zipped.type == "application/zip" && zipped.localOnly != true && extracted.contains("folder/说明.md") && extracted.contains("你好𠮷") && extracted.contains("x,y\n1,2") && !extracted.contains("skip.txt"), 45)
        await archive.removeMedia(zipped)
        try checks.require(!manager.fileExists(atPath: textFile.path) && !manager.fileExists(atPath: zipped.localURL.path), 46)
        print("native_zip_md OK: history roles, fenced code, composer ZIP text, UTF-8 and cleanup")
        let rejected = try verifyRejections(root: root, checks: &checks)
        print("native_selfcheck checks=\(checks.count) sessions=\(preview.sourceSessionCount) messages=\(preview.messageCount) attachments=\(preview.attachmentCount) metadata=\(metadata.count) missing=\(preview.missingAttachmentCount) preserved=\(preview.preservedFragmentCount) added=\(committed.added) duplicates=\(duplicate.duplicates) rejected=\(rejected)")
    }

    private static func verifyRollback(fixture: URL, root: URL, sentinel: ChatSession,
                                       checks: inout Checks) async throws {
        let preview = try LocalDocumentImport.loadDeepSeek(fixture)
        defer { preview.staging?.discard() }
        let first = preview.sessions[0].messages[0].attachments
        try checks.require(first.count >= 2, 30)
        // First file copies successfully; the second is no longer owned/available.
        try FileManager.default.removeItem(at: first[1].localURL)
        let archiveRoot = root.appendingPathComponent("rollback-archive", isDirectory: true)
        let archive = ChatArchive(root: archiveRoot)
        try await archive.save([sentinel])
        let snapshotURL = archiveRoot.appendingPathComponent("sessions.json")
        let before = try Data(contentsOf: snapshotURL)
        do {
            _ = try await archive.commitDeepSeek(preview, into: [sentinel])
            throw Failure(code: 31)
        } catch DeepSeekImportError.invalidData { /* expected production rejection */ }
        let after = try Data(contentsOf: snapshotURL)
        let restored = try await archive.load()
        let media = try FileManager.default.contentsOfDirectory(atPath:
            archiveRoot.appendingPathComponent("Attachments").path)
        try checks.require(before == after && restored == [sentinel] && media.isEmpty, 32)
    }

    private static func verifyRejections(root: URL, checks: inout Checks) throws -> Int {
        let payload = Data("invented bytes".utf8)
        let badPaths = ["../outside.txt", "/absolute.txt", "C:/drive.txt", "folder\\escape.txt",
                        "folder/../escape.txt", "folder/./file.txt", "folder//file.txt"]
        var rejected = 0
        for path in badPaths {
            let url = root.appendingPathComponent("rejection-\(rejected).zip")
            try storedZIP([(path, payload)]).write(to: url)
            do { _ = try DeepSeekImportZIP(url: url); throw Failure(code: 33) }
            catch DeepSeekImportError.unsafeArchive { rejected += 1 }
        }
        for names in [["same.txt", "SAME.txt"], ["folder", "folder/file.txt"]] {
            let url = root.appendingPathComponent("rejection-\(rejected).zip")
            try storedZIP(names.map { ($0, payload) }).write(to: url)
            do { _ = try DeepSeekImportZIP(url: url); throw Failure(code: 34) }
            catch DeepSeekImportError.unsafeArchive { rejected += 1 }
        }
        // Wrong expected CRC in BOTH headers: initialization succeeds; actual production
        // streaming decode must detect the bad checksum, not merely mismatching headers.
        let crcURL = root.appendingPathComponent("rejection-crc.zip")
        try storedZIP([("manifest.json", Data("{\"export_format_version\":3}".utf8)),
                       ("chat_session_index.json", Data("[]".utf8))], corruptIndex: 0).write(to: crcURL)
        let badCRC = try DeepSeekImportZIP(url: crcURL)
        try checks.require(badCRC.entries.count == 2, 35)
        do { _ = try badCRC.read(badCRC.entries[0]); throw Failure(code: 36) }
        catch DeepSeekImportError.invalidZIP { rejected += 1 }
        do { _ = try DeepSeekImport.parse(crcURL); throw Failure(code: 37) }
        catch DeepSeekImportError.invalidZIP { rejected += 1 }
        // Attachment CRC failure must remove its partially extracted file.
        let resourceURL = root.appendingPathComponent("rejection-resource-crc.zip")
        try storedZIP([("manifest.json", Data("{\"export_format_version\":3}".utf8)),
                       ("chat_session_index.json", Data("[]".utf8)),
                       ("chat_sessions/invented_files/file.bin", payload)], corruptIndex: 2).write(to: resourceURL)
        let resourceZIP = try DeepSeekImportZIP(url: resourceURL)
        let output = root.appendingPathComponent("failed-extract.bin")
        do { try resourceZIP.extract(resourceZIP.entries[2], to: output); throw Failure(code: 38) }
        catch DeepSeekImportError.invalidZIP { rejected += 1 }
        try checks.require(!FileManager.default.fileExists(atPath: output.path), 39)
        do { _ = try DeepSeekImport.parse(resourceURL); throw Failure(code: 40) }
        catch DeepSeekImportError.invalidZIP { rejected += 1 }
        try checks.require(rejected == 13, 41)
        return rejected
    }

    // Test fixture WRITER only: never parses an archive or implements import/commit logic.
    // CRC32 and ZIP32 headers make independently generated malformed inputs reproducible.
    private static func storedZIP(_ members: [(String, Data)], corruptIndex: Int? = nil) -> Data {
        var body = Data(), central = Data()
        for (index, member) in members.enumerated() {
            let name = Data(member.0.utf8), bytes = member.1
            var crc: UInt32 = 0xffffffff
            for byte in bytes {
                crc ^= UInt32(byte)
                for _ in 0..<8 { crc = (crc >> 1) ^ ((crc & 1) == 1 ? 0xedb88320 : 0) }
            }
            crc = ~crc
            if corruptIndex == index { crc ^= 1 }
            let offset = UInt32(body.count), size = UInt32(bytes.count)
            appendLE(UInt32(0x04034b50), to: &body)
            for value in [UInt16(20), 0x0800, 0, 0, 0] { appendLE(value, to: &body) }
            appendLE(crc, to: &body); appendLE(size, to: &body); appendLE(size, to: &body)
            appendLE(UInt16(name.count), to: &body); appendLE(UInt16(0), to: &body)
            body.append(name); body.append(bytes)
            appendLE(UInt32(0x02014b50), to: &central)
            for value in [UInt16(20), 20, 0x0800, 0, 0, 0] { appendLE(value, to: &central) }
            appendLE(crc, to: &central); appendLE(size, to: &central); appendLE(size, to: &central)
            for value in [UInt16(name.count), 0, 0, 0, 0] { appendLE(value, to: &central) }
            appendLE(UInt32(0), to: &central); appendLE(offset, to: &central); central.append(name)
        }
        let start = UInt32(body.count)
        body.append(central)
        appendLE(UInt32(0x06054b50), to: &body)
        appendLE(UInt16(0), to: &body); appendLE(UInt16(0), to: &body)
        appendLE(UInt16(members.count), to: &body); appendLE(UInt16(members.count), to: &body)
        appendLE(UInt32(central.count), to: &body); appendLE(start, to: &body)
        appendLE(UInt16(0), to: &body)
        return body
    }

    private static func appendLE<T: FixedWidthInteger>(_ value: T, to data: inout Data) {
        var little = value.littleEndian
        withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
    }
}
