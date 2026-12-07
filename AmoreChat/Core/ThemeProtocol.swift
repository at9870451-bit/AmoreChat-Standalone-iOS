import Foundation

/// Lossless Codable JSON tree used at the theme API boundary. Unknown properties
/// survive a device round-trip, while ThemeConfig renders only validated fields.
private struct DynamicCodingKey: CodingKey {
    let stringValue: String
    let intValue: Int?
    init(_ value: String) { stringValue = value; intValue = nil }
    init?(stringValue: String) { self.init(stringValue) }
    init?(intValue: Int) { stringValue = String(intValue); self.intValue = intValue }
}

enum ThemeJSONValue: Codable, Sendable, Equatable {
    case object([String: ThemeJSONValue])
    case array([ThemeJSONValue])
    case string(String)
    case integer(Int64)
    case number(Double)
    case bool(Bool)
    case null

    init(from decoder: Decoder) throws {
        if let keyed = try? decoder.container(keyedBy: DynamicCodingKey.self) {
            var values: [String: ThemeJSONValue] = [:]
            for key in keyed.allKeys { values[key.stringValue] = try keyed.decode(ThemeJSONValue.self, forKey: key) }
            self = .object(values); return
        }
        if var unkeyed = try? decoder.unkeyedContainer() {
            var values: [ThemeJSONValue] = []
            while !unkeyed.isAtEnd { values.append(try unkeyed.decode(ThemeJSONValue.self)) }
            self = .array(values); return
        }
        let single = try decoder.singleValueContainer()
        if single.decodeNil() { self = .null }
        else if let value = try? single.decode(Bool.self) { self = .bool(value) }
        else if let value = try? single.decode(Int64.self) { self = .integer(value) }
        else if let value = try? single.decode(Double.self) { self = .number(value) }
        else if let value = try? single.decode(String.self) { self = .string(value) }
        else { throw DecodingError.dataCorruptedError(in: single, debugDescription: "Invalid JSON value") }
    }

    func encode(to encoder: Encoder) throws {
        switch self {
        case let .object(value): var c = encoder.container(keyedBy: DynamicCodingKey.self); for (key, item) in value { try c.encode(item, forKey: DynamicCodingKey(key)) }
        case let .array(value): var c = encoder.unkeyedContainer(); for item in value { try c.encode(item) }
        case let .string(value): var c = encoder.singleValueContainer(); try c.encode(value)
        case let .integer(value): var c = encoder.singleValueContainer(); try c.encode(value)
        case let .number(value): var c = encoder.singleValueContainer(); try c.encode(value)
        case let .bool(value): var c = encoder.singleValueContainer(); try c.encode(value)
        case .null: var c = encoder.singleValueContainer(); try c.encodeNil()
        }
    }

    var dictionary: [String: ThemeJSONValue]? { if case let .object(value) = self { return value }; return nil }
    var foundation: Any {
        switch self {
        case let .object(o): o.mapValues(\.foundation)
        case let .array(a): a.map(\.foundation)
        case let .string(s): s
        case let .integer(n): n
        case let .number(n): n
        case let .bool(b): b
        case .null: NSNull()
        }
    }
    static func parse(_ data: Data) -> ThemeJSONValue? { try? JSONDecoder().decode(Self.self, from: data) }
    func encoded() -> Data? { try? JSONEncoder().encode(self) }
}

/// Shared v1 validation / decoding / asset-origin rules for remote, preset, and DIY JSON.
enum ThemeProtocol {
    private static let aliases: [String: String] = {
        let fields = "schema_version theme_id theme_name theme_version theme_category theme_status theme_start_time theme_end_time user_bubble assistant_bubble input_bar glass_effect image_url per_page overlay_alpha inner_alpha pressed_alpha disabled_alpha glass_alpha crop_x crop_y max_width_ratio border_width border_color shadow_color padding_x padding_y font_size font_weight line_height icon_size min_size bottom_inset line_spacing primary_bg primary_fg send_bg send_fg voice_bg voice_fg on_bg on_fg on_icon font_family title_size body_size caption_size action_bar"
        return Dictionary(fields.split(separator: " ").map { (String($0), camel(String($0))) }, uniquingKeysWith: { _, latest in latest })
    }()

    private static func camel(_ value: String) -> String {
        let parts = value.split(separator: "_")
        guard let first = parts.first else { return value }
        return String(first) + parts.dropFirst().map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined()
    }

    private static func normalize(_ value: ThemeJSONValue) -> ThemeJSONValue {
        switch value {
        case let .object(input):
            var output: [String: ThemeJSONValue] = [:]
            for (key, child) in input { output[aliases[key] ?? key] = normalize(child) }
            return .object(output)
        case let .array(items): return .array(items.map(normalize))
        default: return value
        }
    }

    static func decode(_ data: Data) throws -> (ThemeConfig, ThemeJSONValue) {
        guard let source = ThemeJSONValue.parse(data), case let .object(raw) = source else {
            throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "Theme must be a JSON object"))
        }
        let safe = normalize(.object(raw))
        guard let bytes = safe.encoded() else { throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "Theme is not encodable")) }
        let render = sanitized(safe)
        return (try JSONDecoder().decode(ThemeConfig.self, from: render.encoded() ?? bytes), safe)
    }

    private static let objectFields: Set<String> = ["background", "userBubble", "assistantBubble", "inputBar", "glassEffect",
        "buttons", "icons", "navigation", "cards", "typography", "animations", "assets", "perPage", "labels", "states",
        "navigation", "drawer", "bottom", "actionBar", "avatar", "floating", "default", "focus", "typing", "expanded", "sending",
        "recording", "call", "keyboard", "attach", "send", "voice", "thinking", "search", "image", "file", "pressed", "disabled",
        "chat", "sidebar", "settings", "snow", "fireworks", "splash"]
    private static let colorFields: Set<String> = ["bg", "fg", "borderColor", "shadowColor", "color", "tint", "primaryBg", "primaryFg",
        "sendBg", "sendFg", "voiceBg", "voiceFg", "placeholder", "caret", "innerBg", "onBg", "onFg", "icon", "onIcon", "divider", "muted"]
    private static let numbers: [String: ClosedRange<Double>] = {
        var r: [String: ClosedRange<Double>] = [:]
        for k in ["alpha","overlayAlpha","innerAlpha","pressedAlpha","disabledAlpha","glassAlpha","cropX","cropY"] { r[k] = 0...1 }
        for k in ["radius","paddingX","paddingY","bottomInset","gap","blur","shadow","lineSpacing"] { r[k] = 0...64 }
        for k in ["fontSize","titleSize","bodySize","captionSize"] { r[k] = 10...36 }
        r["borderWidth"] = 0...8; r["maxWidthRatio"] = 0.35...1; r["angle"] = 0...360; r["scale"] = 1...3
        r["height"] = 32...220; r["size"] = 10...56; r["iconSize"] = 10...32; r["minSize"] = 36...64
        r["lineHeight"] = 1...2.5; r["speed"] = 0.25...3; r["density"] = 1...48
        return r
    }()

    private static func sanitized(_ value: ThemeJSONValue, level: Int = 0, parent: String = "") -> ThemeJSONValue {
        guard level < 12, let root = value.dictionary else { return value }
        var valid: [String:ThemeJSONValue] = [:]
        for (key, entry) in root {
            if key == "imageUrl" || (parent == "assets" && ["background","preview","splash"].contains(key)) {
                if case let .string(raw) = entry, imageURL(raw) != nil { valid[key] = entry }
            } else if objectFields.contains(key) {
                if entry.dictionary != nil { valid[key] = sanitized(entry, level: level+1, parent: key) }
            } else if colorFields.contains(key) {
                if case let .string(raw) = entry, validColor(raw) { valid[key] = entry }
            } else if key == "colors" {
                if case let .array(items) = entry, (2...8).contains(items.count), items.allSatisfy({ if case let .string(raw) = $0 { return validColor(raw) }; return false }) { valid[key] = entry }
            } else if let range = numbers[key] {
                let v: Double?
                switch entry { case let .number(n): v = n; case let .integer(n): v = Double(n); default: v = nil }
                if let v, v.isFinite && range.contains(v) { valid[key] = entry }
            } else if key == "enabled" {
                if case .bool = entry { valid[key] = entry }
            } else if ["type","fit","fontWeight","fontFamily","glyph","alignment","festival","themeName","themeCategory","themeStartTime","themeEndTime"].contains(key) {
                if case .string = entry { valid[key] = entry }
            } else { valid[key] = entry }
        }
        return .object(valid)
    }

    static func wire(_ source: ThemeJSONValue) -> ThemeJSONValue {
        guard var root = source.dictionary else { return source }
        for (snake, camel) in aliases where ["schema", "theme", "user_bubble", "assistant_bubble", "input_bar", "glass_effect"].contains(where: { snake.hasPrefix($0) }) {
            if let value = root.removeValue(forKey: camel) { root[snake] = value }
        }
        return .object(root)
    }

    static func decode(_ source: ThemeJSONValue) -> (ThemeConfig, ThemeJSONValue)? {
        guard let data = source.encoded() else { return nil }
        return try? decode(data)
    }

    /// Apply edited known fields to an existing document without deleting future keys.
    static func merging(_ original: ThemeJSONValue?, _ edited: ThemeJSONValue?) -> ThemeJSONValue? {
        guard let edited else { return original }
        guard let original, let old = original.dictionary, let new = edited.dictionary else { return edited }
        var result = old
        for (key, value) in new {
            if case .object = value, let previous = old[key] {
                result[key] = merging(previous, value) ?? value
            } else {
                result[key] = value
            }
        }
        return .object(result)
    }

    static func available(_ start: String?, _ end: String?, now: Date = Date()) -> Bool {
        let parser = ISO8601DateFormatter()
        parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        func parse(_ raw: String) -> Date? {
            parser.formatOptions.insert(.withFractionalSeconds)
            if let date = parser.date(from: raw) { return date }
            parser.formatOptions.remove(.withFractionalSeconds)
            return parser.date(from: raw)
        }
        if let start, let date = parse(start), date > now { return false }
        if let end, let date = parse(end), date <= now { return false }
        return true
    }

    static func validColor(_ value: String?) -> Bool {
        guard var value else { return false }
        if value.hasPrefix("#") { value.removeFirst() }
        return (value.count == 6 || value.count == 8) && value.allSatisfy { $0.isHexDigit }
    }

    static func clamped(_ value: Double?, _ range: ClosedRange<Double>, fallback: Double) -> Double {
        guard let value, value.isFinite, range.contains(value) else { return fallback }
        return value
    }

    /// Only app-bundled preset paths or credential-free HTTPS image URLs are loadable.
    static func imageURL(_ raw: String?) -> URL? {
        guard let raw, !raw.isEmpty, raw.count <= 2048, !raw.contains("\\"),
              !raw.contains("..") else { return nil }
        if raw.hasPrefix("https://"), let url = URL(string: raw), url.scheme?.lowercased() == "https",
           url.host != nil, url.user == nil, url.password == nil, url.fragment == nil { return url }
        if raw.hasPrefix("/api/v1/public/theme-image/"), let url = BackendConfig.absoluteURL(raw),
           url.scheme?.lowercased() == "https", let host = url.host,
           host.lowercased() == BackendConfig.baseURL.host?.lowercased() { return url }
        if raw.hasPrefix("assets/background/") {
            let name = String(raw.dropFirst("assets/background/".count))
            guard !name.isEmpty, name.range(of: #"^[A-Za-z0-9_-]+(?:\\.(?:png|jpg|jpeg|webp))?$"#, options: .regularExpression) != nil else { return nil }
            return URL(string: "amoretheme://bundle/\(name)")
        }
        if raw.hasPrefix("/theme-presets/"), let url = BackendConfig.absoluteURL(raw),
           url.scheme?.lowercased() == "https", url.host?.lowercased() == BackendConfig.baseURL.host?.lowercased() { return url }
        if raw.hasPrefix("amoretheme://local/"),
           let url = URL(string: raw), url.host == "local", url.user == nil, url.password == nil,
           url.query == nil, url.fragment == nil, url.pathComponents.count == 2,
           localImageFilename(raw) != nil { return url }
        return nil
    }

    static func localImageFilename(_ raw: String) -> String? {
        let prefix = "amoretheme://local/"
        guard raw.hasPrefix(prefix) else { return nil }
        let filename = String(raw.dropFirst(prefix.count))
        guard filename.count == 40, filename.hasSuffix(".jpg") else { return nil }
        let value = String(filename.dropLast(4))
        guard let uuid = UUID(uuidString: value), uuid.uuidString.lowercased() == value else { return nil }
        return filename
    }

    static func localImageReferences(in document: ThemeJSONValue) -> [String]? {
        var refs: [String] = []
        func walk(_ value: ThemeJSONValue) -> Bool {
            switch value {
            case .object(let values):
                for item in values.values where !walk(item) { return false }
            case .array(let values):
                for item in values where !walk(item) { return false }
            case .string(let raw) where raw.hasPrefix("amoretheme://local/"):
                guard localImageFilename(raw) != nil else { return false }
                refs.append(raw)
            default: break
            }
            return true
        }
        return walk(document) ? refs : nil
    }

    static func remoteImageFields(in document: ThemeJSONValue) -> [([String], URL)] {
        var found: [([String], URL)] = []
        func walk(_ value: ThemeJSONValue, path: [String], parent: String?) {
            if let object = value.dictionary {
                for (key, child) in object {
                    let imageKey = key == "imageUrl" || (parent == "assets" && ["background", "preview", "splash"].contains(key))
                    if imageKey, case .string(let raw) = child,
                       let url = imageURL(raw), url.scheme?.lowercased() == "https" {
                        found.append((path + [key], url))
                    } else { walk(child, path: path + [key], parent: key) }
                }
            } else if case .array(let values) = value {
                for (i, child) in values.enumerated() { walk(child, path: path + [String(i)], parent: parent) }
            }
        }
        walk(document, path: [], parent: nil)
        return found
    }

}





extension ThemeProtocol {
    /// Convert validated public theme images into private files before saving
    /// the full theme record. Custom/untrusted schemes are never downloaded.
    static func materializeImages(_ document: ThemeJSONValue,
                                  store: ThemeLocalStore) async throws -> ThemeJSONValue {
        var output = document
        for (path, url) in remoteImageFields(in: document) {
            let reference = try await store.downloadImage(url)
            output = replacing(output, at: path[...], with: .string(reference))
        }
        return output
    }

    private static func replacing(_ value: ThemeJSONValue, at path: ArraySlice<String>,
                                  with replacement: ThemeJSONValue) -> ThemeJSONValue {
        guard let key = path.first else { return replacement }
        if let object = value.dictionary {
            var updated = object
            if let old = object[key] { updated[key] = replacing(old, at: path.dropFirst(), with: replacement) }
            return .object(updated)
        }
        if case let .array(values) = value, let index = Int(key), values.indices.contains(index) {
            var updated = values
            updated[index] = replacing(updated[index], at: path.dropFirst(), with: replacement)
            return .array(updated)
        }
        return value
    }
}
