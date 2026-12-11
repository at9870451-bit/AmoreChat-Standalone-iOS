// Adapted from AAswordman/Operit ThemePreferenceSnapshot / ThemeEditorSession.
// LGPL-3.0-only; a3613c86176c555dce34e0274c997e3ffdc4ad3e; modified 2026-12-12.
import SwiftUI

struct OperitThemeValues: Codable, Sendable, Equatable {
    var strings: [String: String] = [:]
    var booleans: [String: Bool] = [:]
    var ints: [String: Int64] = [:]
    var floats: [String: Double] = [:]
    init(strings: [String: String] = [:], booleans: [String: Bool] = [:], ints: [String: Int64] = [:], floats: [String: Double] = [:]) {
        self.strings = strings; self.booleans = booleans; self.ints = ints; self.floats = floats
    }
    init(from decoder: Decoder) throws {
        let map = try ThemeJSONValue(from: decoder).dictionary ?? [:]
        strings = (map["strings"]?.dictionary ?? [:]).compactMapValues { if case .string(let value) = $0 { return value }; return nil }
        booleans = (map["booleans"]?.dictionary ?? [:]).compactMapValues { if case .bool(let value) = $0 { return value }; return nil }
        ints = (map["ints"]?.dictionary ?? [:]).compactMapValues { if case .integer(let value) = $0 { return value }; return nil }
        floats = (map["floats"]?.dictionary ?? [:]).compactMapValues {
            switch $0 { case .number(let value) where value.isFinite: return value; case .integer(let value): return Double(value); default: return nil }
        }
    }
    func string(_ key: String) -> String { strings[key] ?? Self.defaultStrings[key] ?? "" }
    func bool(_ key: String) -> Bool { booleans[key] ?? Self.defaultBooleans[key] ?? false }
    /// Android defaults must not opt a sparse iOS theme into a different composer.
    var explicitInputStyle: String? {
        guard let style = strings["input_style"], ["original", "classic", "agent"].contains(style) else { return nil }
        return style
    }
    var explicitInputFloating: Bool? { booleans["chat_input_floating"] }
    var explicitInputTransparent: Bool { booleans["chat_input_transparent"] == true }
    func float(_ key: String) -> Double {
        let value = floats[key] ?? Self.defaultFloats[key] ?? 0
        return value.isFinite ? value : (Self.defaultFloats[key] ?? 0)
    }
    func bounded(_ key: String, _ range: ClosedRange<Double>) -> Double {
        min(range.upperBound, max(range.lowerBound, float(key)))
    }
    /// Operit uses Android ARGB Int; the legacy theme protocol uses RRGGBBAA.
    func hex(_ key: String) -> String? {
        guard let value = ints[key] else { return nil }
        let argb = UInt32(truncatingIfNeeded: value)
        return String(format: "#%08X", (argb << 8) | (argb >> 24))
    }
    mutating func setHex(_ hex: String, _ key: String) {
        let s = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        guard let value = UInt32(s, radix: 16) else { return }
        let argb: UInt32 = s.count == 8 ? (value >> 8) | (value << 24) : 0xFF000000 | value
        ints[key] = Int64(Int32(bitPattern: argb))
    }
    /// Merge typed maps into the lossless original, including unknown Operit keys.
    func document(over original: ThemeJSONValue) -> ThemeJSONValue {
        let encoded = ThemeJSONValue.parse((try? JSONEncoder().encode(self)) ?? Data()) ?? .object([:])
        var root = original.dictionary ?? [:]
        var operit = root["operit"]?.dictionary ?? [:]
        for group in ["strings", "booleans", "ints", "floats"] {
            var old = operit[group]?.dictionary ?? [:]
            let replacement = encoded.dictionary?[group]?.dictionary ?? [:]
            for key in Self.knownKeys[group] ?? [] { old.removeValue(forKey: key) }
            for (key, value) in replacement { old[key] = value }
            operit[group] = .object(old)
        }
        root["operit"] = .object(operit)
        return .object(root)
    }
    static func read(_ doc: ThemeJSONValue) -> Self {
        guard let data = doc.dictionary?["operit"]?.encoded() else { return Self() }
        return (try? JSONDecoder().decode(Self.self, from: data)) ?? Self()
    }
    mutating func setToggle(_ key: String, _ value: Bool) {
        booleans[key] = value
        guard value else { return }
        for prefix in ["chat_input", "cursor_user_bubble", "bubble_user_bubble", "bubble_ai_bubble"] {
            if key == prefix + "_liquid_glass" { booleans[prefix + "_water_glass"] = false }
            if key == prefix + "_water_glass" { booleans[prefix + "_liquid_glass"] = false }
        }
        if key.hasPrefix("bubble_user_bubble_") { booleans["bubble_user_use_image"] = false }
        if key.hasPrefix("bubble_ai_bubble_") { booleans["bubble_ai_use_image"] = false }
        if key == "bubble_user_use_image" {
            booleans["bubble_user_bubble_water_glass"] = false; booleans["bubble_user_bubble_liquid_glass"] = false
        }
        if key == "bubble_ai_use_image" {
            booleans["bubble_ai_bubble_water_glass"] = false; booleans["bubble_ai_bubble_liquid_glass"] = false
        }
    }
}

struct OperitThemeDraft {
    private(set) var baseline: ThemeJSONValue
    var document: ThemeJSONValue
    var values: OperitThemeValues { get { .read(document) } set { document = newValue.document(over: document) } }
    var dirty: Bool { document != baseline }
    init(_ doc: ThemeJSONValue) { baseline = doc; document = doc }
    mutating func discard() { document = baseline }
    mutating func saved() { baseline = document }
    mutating func reset() {
        let old = values
        var fresh = OperitThemeValues(strings: OperitThemeValues.defaultStrings,
            booleans: OperitThemeValues.defaultBooleans, ints: [:], floats: OperitThemeValues.defaultFloats)
        // Reset restores the native iOS composer without manufacturing Android opt-ins.
        fresh.strings.removeValue(forKey: "input_style")
        for key in ["chat_input_floating", "chat_input_transparent", "chat_input_liquid_glass", "chat_input_water_glass"] {
            fresh.booleans.removeValue(forKey: key)
        }
        for key in ["custom_ai_avatar_uri", "custom_chat_title"] { fresh.strings[key] = old.strings[key] }
        document = fresh.document(over: document)
    }
}
