import Foundation

/// A mini-app ("小手机") delivered by the assistant inside one chat message:
/// an HTML document plus a JSON manifest. The chat keyword `小手机` in the
/// built-in persona tells the model to answer with exactly these two fences.
struct MiniAppDraft: Equatable, Sendable {
    let name: String
    let iconSymbol: String?
    let html: String
    /// The JSON block verbatim (trimmed). Nil when the model only supplied HTML.
    let manifestText: String?
    /// The JSON object that seeds a brand-new app's state: `state` if present,
    /// otherwise the whole manifest.
    let seedStateText: String?

    /// Stable content fingerprint (FNV-1a, deterministic across launches) of
    /// the whole draft (HTML plus JSON manifest), used together with the
    /// message UUID as the app's on-disk identity.
    var fingerprint: String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in (html + "\u{1F}" + (manifestText ?? "")).utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        return String(hash, radix: 16)
    }

    func seedState() -> [String: Any] {
        guard let seedStateText, let data = seedStateText.data(using: .utf8),
              let value = try? JSONSerialization.jsonObject(with: data),
              let object = value as? [String: Any] else { return [:] }
        return object
    }
}

struct MiniAppLaunch: Identifiable, Equatable, Sendable {
    let id: String
    let draft: MiniAppDraft
}

/// Extracts a mini-app from Markdown the model produced: the last full HTML
/// fence plus the last JSON fence. Pure Foundation, no UIKit in this file.
enum MiniAppExtractor {
    struct Fence: Equatable, Sendable {
        let language: String
        let body: String
    }

    static func extract(from content: String) -> MiniAppDraft? {
        let fences = fencedBlocks(content)
        guard !fences.isEmpty else { return nil }
        let htmlFence = fences.last(where: looksLikeHTML) ?? fences.last { isHTMLFence($0) }
        guard let htmlFence else { return nil }
        let html = htmlFence.body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !html.isEmpty else { return nil }
        let jsonFence = fences.last(where: isJSONFence)
        let manifest = manifestInfo(jsonFence?.body)
        let name = manifest.name ?? htmlTitle(html) ?? "小手机"
        return MiniAppDraft(
            name: name,
            iconSymbol: manifest.iconSymbol,
            html: html,
            manifestText: jsonFence?.body.trimmingCharacters(in: .whitespacesAndNewlines),
            seedStateText: manifest.seedStateText)
    }

    /// Removes the generated HTML + JSON manifest fences from a mini-app reply
    /// before rendering it in the main chat. The raw reply stays intact in
    /// history, copy and sharing; only the app code is hidden behind the card.
    static func visibleChatText(_ source: String) -> String {
        let fences = fencedBlocks(source)
        guard let htmlIndex = fences.lastIndex(where: { looksLikeHTML($0) || isHTMLFence($0) }) else {
            return source
        }
        let jsonIndex = fences.lastIndex(where: isJSONFence)
        var hidden: Set<Int> = [htmlIndex]
        if let jsonIndex { hidden.insert(jsonIndex) }
        var lines = source.components(separatedBy: "\n")
        var ranges: [Range<Int>] = []
        var index = 0
        var fenceIndex = 0
        while index < lines.count {
            let trimmed = lines[index].trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") else {
                index += 1
                continue
            }
            let marker = trimmed.first!
            let fence = String(trimmed.prefix(while: { $0 == marker }))
            var cursor = index + 1
            while cursor < lines.count, !closesFence(lines[cursor], fence: fence) { cursor += 1 }
            if hidden.contains(fenceIndex) {
                ranges.append(index..<min(cursor + 1, lines.count))
            }
            fenceIndex += 1
            index = cursor + 1
        }
        for range in ranges.reversed() { lines.removeSubrange(range) }
        return lines.joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Fenced blocks (``` or ~~~), matching the transcript renderer's fence rules:
    /// a closing fence is the same marker run with nothing but whitespace after it.
    static func fencedBlocks(_ source: String) -> [Fence] {
        var result: [Fence] = []
        let lines = source.components(separatedBy: "\n")
        var index = 0
        while index < lines.count {
            let trimmed = lines[index].trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") else {
                index += 1
                continue
            }
            let marker = trimmed.first!
            let fence = String(trimmed.prefix(while: { $0 == marker }))
            var language = String(trimmed.dropFirst(fence.count)).trimmingCharacters(in: .whitespaces)
            if let stop = language.firstIndex(where: { $0 == " " || $0 == "\t" || $0 == "{" }) {
                language = String(language[..<stop])
            }
            var cursor = index + 1
            let bodyStart = cursor
            while cursor < lines.count, !closesFence(lines[cursor], fence: fence) { cursor += 1 }
            let body = lines[bodyStart..<cursor].joined(separator: "\n")
            result.append(Fence(language: language.lowercased(), body: body))
            index = cursor + 1
        }
        return result
    }

    private static func closesFence(_ line: String, fence: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix(fence) else { return false }
        return trimmed.allSatisfy { $0 == fence.first }
    }

    private static func isHTMLFence(_ fence: Fence) -> Bool {
        ["html", "htm", "xhtml"].contains(fence.language)
    }

    private static func looksLikeHTML(_ fence: Fence) -> Bool {
        let head = fence.body.prefix(2048).lowercased()
        if head.contains("<!doctype html") || head.contains("<html") { return true }
        return isHTMLFence(fence) && fence.body.contains("<")
    }

    private static func isJSONFence(_ fence: Fence) -> Bool {
        guard fence.language == "json" || fence.language.isEmpty else { return false }
        let body = fence.body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard body.hasPrefix("{"), let data = body.data(using: .utf8),
              let value = try? JSONSerialization.jsonObject(with: data) else { return false }
        return value is [String: Any]
    }

    private struct ManifestInfo {
        var name: String?
        var iconSymbol: String?
        var seedStateText: String?
    }

    private static func manifestInfo(_ raw: String?) -> ManifestInfo {
        guard let raw, let data = raw.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return ManifestInfo() }
        var info = ManifestInfo()
        if let name = object["name"] as? String ?? object["title"] as? String {
            let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
            if !clean.isEmpty { info.name = String(clean.prefix(40)) }
        }
        if let icon = object["icon"] as? String ?? object["iconSymbol"] as? String {
            let clean = icon.trimmingCharacters(in: .whitespacesAndNewlines)
            if !clean.isEmpty, clean.unicodeScalars.allSatisfy({ $0.isASCII && !$0.properties.isWhitespace }) {
                info.iconSymbol = String(clean.prefix(60))
            }
        }
        if let state = object["state"] as? [String: Any] ?? object["initialState"] as? [String: Any] {
            info.seedStateText = jsonText(state)
        } else {
            info.seedStateText = jsonText(object)
        }
        return info
    }

    private static func jsonText(_ object: [String: Any]) -> String? {
        guard JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func htmlTitle(_ html: String) -> String? {
        guard let open = html.range(of: "<title", options: .caseInsensitive),
              let openEnd = html.range(of: ">", range: open.upperBound..<html.endIndex),
              let close = html.range(of: "</title", options: .caseInsensitive, range: openEnd.upperBound..<html.endIndex)
        else { return nil }
        let title = html[openEnd.upperBound..<close.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
        return title.isEmpty ? nil : String(title.prefix(40))
    }
}
