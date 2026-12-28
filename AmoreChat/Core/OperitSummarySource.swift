// Adapted from Operit a3613c86176c555dce34e0274c997e3ffdc4ad3e; LGPL-3.0-only.
// Native attachment retention and exact-prefix validation added 2026-12-12.
import Foundation
import CryptoKit

enum OperitSummarySource {
    struct Row: Encodable {
        let id: UUID
        let role: ChatRole
        let content: String
        let status: MessageStatus
        let attachments: [Attachment]
    }
    struct Attachment: Encodable {
        let id: UUID
        let name: String
        let type: String
        let url: String
        let text: String?
        let localOnly: Bool?
        let byteCount: Int?
        let fingerprint: String
    }
    struct Snapshot {
        let digest: String
        let eligibleIDs: [UUID]
        let textByID: [UUID: String]
    }
    private static let textExtensions: Set<String> = ["txt", "md", "markdown", "json", "csv", "xml", "yaml", "yml", "swift", "kt", "java", "py", "js", "ts", "html", "css", "log", "ziptext"]
    static func isRawMedia(_ value: ChatAttachment) -> Bool {
        let mime = value.type.lowercased()
        let ext = value.localURL.pathExtension.lowercased()
        return mime.hasPrefix("image/") || mime.hasPrefix("audio/") || mime.hasPrefix("video/")
            || ["png", "jpg", "jpeg", "heic", "webp", "gif", "mp3", "m4a", "wav", "mp4", "mov"].contains(ext)
    }
    static func extractedText(_ attachment: ChatAttachment) throws -> String? {
        try Task.checkCancellation()
        if let text = attachment.text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return text }
        guard attachment.localOnly != true, !isRawMedia(attachment),
              textExtensions.contains(attachment.localURL.pathExtension.lowercased()) else { return nil }
        let resource = try? attachment.localURL.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
        guard resource?.isRegularFile == true, resource?.isSymbolicLink != true,
              let size = resource?.fileSize, size <= 8 * 1024 * 1024 else { return nil }
        guard let data = try? Data(contentsOf: attachment.localURL), let text = String(data: data, encoding: .utf8),
              !text.isEmpty else { return nil }
        try Task.checkCancellation()
        return text
    }
    private static func fingerprint(_ url: URL) throws -> String {
        try Task.checkCancellation()
        guard let file = try? FileHandle(forReadingFrom: url) else { return "missing" }
        defer { try? file.close() }
        var hash = SHA256()
        while true {
            try Task.checkCancellation()
            guard let data = try? file.read(upToCount: 65_536), !data.isEmpty else { break }
            hash.update(data: data)
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
    static func snapshot(_ messages: [ChatMessage]) throws -> Snapshot {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        var hash = SHA256(), eligible = [UUID](), texts = [UUID: String]()
        hash.update(data: Data("[".utf8))
        for (index, message) in messages.enumerated() {
            try Task.checkCancellation()
            var attachments = [Attachment](), text = message.content
            var canCover = message.status == .complete
            for attachment in message.attachments {
                let extracted = try extractedText(attachment)
                if let extracted { text += "\n\n[Attached text: \(attachment.name)]\n\(extracted)\n[/Attached text]" }
                if extracted == nil || isRawMedia(attachment) { canCover = false }
                attachments.append(Attachment(id: attachment.id, name: attachment.name, type: attachment.type,
                    url: attachment.localURL.absoluteString, text: attachment.text,
                    localOnly: attachment.localOnly, byteCount: attachment.byteCount,
                    fingerprint: try fingerprint(attachment.localURL)))
            }
            let row = Row(id: message.id, role: message.role, content: message.content,
                          status: message.status, attachments: attachments)
            if index > 0 { hash.update(data: Data(",".utf8)) }
            hash.update(data: try encoder.encode(row))
            texts[message.id] = text
            if canCover { eligible.append(message.id) }
        }
        hash.update(data: Data("]".utf8))
        return Snapshot(digest: hash.finalize().map { String(format: "%02x", $0) }.joined(),
                        eligibleIDs: eligible, textByID: texts)
    }
}
