import Foundation

/// Metadata only. Neither parsing nor displaying a source fetches a page or favicon.
struct WebSource: Codable, Equatable, Identifiable, Sendable {
    let url: String
    let title: String?
    var id: String { url }
    var host: String { Self.safeURL(url)?.host?.lowercased() ?? "" }

    init(url: String, title: String? = nil) {
        self.url = url
        self.title = title
    }

    /// Also usable when merging frames/restoring archives. Never trust raw stored metadata.
    static func sanitized(_ sources: [WebSource]) -> [WebSource] {
        var result = [WebSource]()
        var seen = Set<String>()
        for source in sources {
            guard let url = safeURL(source.url) else { continue }
            let value = url.absoluteString
            guard seen.insert(value).inserted else { continue }
            let title = source.title.map { raw in
                let scalars = raw.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }.prefix(512)
                return String(String.UnicodeScalarView(scalars)).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            result.append(WebSource(url: value, title: title?.isEmpty == false ? title : nil))
            if result.count == 64 { break }
        }
        return result
    }

    private static func safeURL(_ value: String) -> URL? {
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.utf8.count <= 4096,
              !text.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
              !text.contains("\\"),
              var parts = URLComponents(string: text),
              let scheme = parts.scheme?.lowercased(), ["http", "https"].contains(scheme),
              parts.user == nil, parts.password == nil,
              let url = parts.url, let rawHost = url.host?.lowercased(), validHost(canonicalHost(rawHost)),
              parts.port == nil || (1...65535).contains(parts.port ?? 0) else { return nil }
        let host = canonicalHost(rawHost)
        parts.scheme = scheme
        // URL.host supplies the ASCII/IDNA representation on supported iOS versions.
        parts.host = host
        if (scheme == "https" && parts.port == 443) || (scheme == "http" && parts.port == 80) {
            parts.port = nil
        }
        return parts.url
    }

    private static func canonicalHost(_ host: String) -> String {
        // URL.host may omit RFC 3986 IPv6 brackets on recent Foundation builds,
        // while URLComponents.host requires them when rebuilding the URL.
        if host.contains(":"), !host.hasPrefix("[") { return "[\(host)]" }
        return host
    }

    private static func validHost(_ host: String) -> Bool {
        if host.hasPrefix("["), host.hasSuffix("]") {
            let address = String(host.dropFirst().dropLast())
            let halves = address.components(separatedBy: "::")
            guard halves.count <= 2, !address.contains(":::"),
                  !address.hasPrefix(":") || address.hasPrefix("::"),
                  !address.hasSuffix(":") || address.hasSuffix("::") else { return false }
            var units = 0
            for (index, group) in address.split(separator: ":", omittingEmptySubsequences: true).enumerated() {
                if group.contains(".") {
                    guard address.hasSuffix(String(group)), index > 0, validIPv4(String(group)) else { return false }
                    units += 2
                } else {
                    guard (1...4).contains(group.count), group.allSatisfy({ $0.isASCII && $0.isHexDigit }) else { return false }
                    units += 1
                }
            }
            if halves.count == 2 { return units < 8 }
            return units == 8 && !address.hasPrefix(":") && !address.hasSuffix(":")
        }
        let name = host.hasSuffix(".") ? String(host.dropLast()) : host
        guard !name.isEmpty, name.utf8.count <= 253 else { return false }
        if name.contains("."), name.allSatisfy({ $0 == "." || ($0.isASCII && $0.isNumber) }) {
            return validIPv4(name)
        }
        return name.split(separator: ".", omittingEmptySubsequences: false).allSatisfy { label in
            !label.isEmpty && label.utf8.count <= 63 && label.first != "-" && label.last != "-" &&
                label.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
        }
    }

    private static func validIPv4(_ address: String) -> Bool {
        let bytes = address.split(separator: ".", omittingEmptySubsequences: false)
        return bytes.count == 4 && bytes.allSatisfy {
            !$0.isEmpty && $0.count <= 3 && $0.allSatisfy({ $0.isASCII && $0.isNumber }) &&
                (Int($0).map { (0...255).contains($0) } ?? false)
        }
    }
}

/// Only walks named metadata fields, never answer/reasoning text or arbitrary URL-like strings.
/// This same pure parser handles JSON completions and decoded SSE JSON frames.
enum WebSourceParser {
    static func sources(in json: [String: Any]) -> [WebSource] {
        var candidates = [WebSource]()
        func append(_ value: Any?, depth: Int = 0) {
            guard depth < 5 else { return }
            if let text = value as? String {
                candidates.append(WebSource(url: text))
            } else if let list = value as? [Any] {
                for item in list { append(item, depth: depth + 1) }
            } else if let object = value as? [String: Any] {
                let url = (object["url"] as? String) ?? (object["uri"] as? String) ?? (object["link"] as? String)
                if let url {
                    candidates.append(WebSource(url: url, title: (object["title"] as? String) ?? (object["name"] as? String)))
                }
                // Common structured wrappers, not an unrestricted recursive dictionary scan.
                for key in ["url_citation", "source", "web", "results", "items", "data", "sources", "search_results"] {
                    if let child = object[key] { append(child, depth: depth + 1) }
                }
            }
        }
        func metadata(_ object: [String: Any]) {
            for key in ["citations", "sources", "search_results"] { append(object[key]) }
            if let annotations = object["annotations"] as? [[String: Any]] {
                for annotation in annotations where annotation["type"] as? String == "url_citation" {
                    append(annotation["url_citation"] ?? annotation)
                }
            }
        }
        metadata(json)
        for key in ["message", "delta"] {
            if let payload = json[key] as? [String: Any] { metadata(payload) }
        }
        if let choices = json["choices"] as? [[String: Any]] {
            for choice in choices where (choice["index"] as? Int ?? 0) == 0 {
                metadata(choice)
                for key in ["message", "delta"] {
                    if let payload = choice[key] as? [String: Any] { metadata(payload) }
                }
            }
        }
        return WebSource.sanitized(candidates)
    }
}
