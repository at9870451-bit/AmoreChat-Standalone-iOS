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
        return (try JSONDecoder().decode(ThemeConfig.self, from: bytes), safe)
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
        return nil
    }
}
