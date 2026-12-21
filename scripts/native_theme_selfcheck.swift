import Foundation

@main struct NativeThemeSelfcheck {
    static func main() throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1])
        let raw = ##"{"schema_version":1,"theme_name":"试验","future":{"kept":7},"user_bubble":{"bg":"#FFFF00","radius":false},"input_bar":{"radius":"bad","fontSize":18,"alpha":4,"buttons":{"attach":{"glyph":"heart","future":6}}}}"##
        let (config, normal) = try ThemeProtocol.decode(Data(raw.utf8))
        precondition(config.schemaVersion == 1 && config.inputBar?.fontSize == 18)
        precondition(config.inputBar?.radius == nil && config.inputBar?.alpha == nil)
        precondition(config.userBubble?.bg == "\u{23}FFFF00" && config.userBubble?.radius == nil)
        precondition(config.inputBar?.buttons?["attach"]?.glyph == "heart")
        let wire = ThemeProtocol.wire(normal).dictionary!
        func integer(_ value: ThemeJSONValue?) -> Int64? {
            guard let value else { return nil }
            switch value { case .integer(let n): return n; case .number(let n): return Int64(n); default: return nil }
        }
        precondition(integer(wire["input_bar"]?.dictionary?["fontSize"]) == 18)
        precondition(integer(wire["future"]?.dictionary?["kept"]) == 7)
        precondition(integer(wire["input_bar"]?.dictionary?["buttons"]?.dictionary?["attach"]?.dictionary?["future"]) == 6)
        precondition(ThemeProtocol.imageURL("https://example.test/asset.png") != nil)
        precondition(ThemeProtocol.imageURL("https://name@example.test/asset.png") == nil)
        precondition(ThemeProtocol.imageURL("javascript:example") == nil)
        precondition(ThemeProtocol.imageURL("/theme-presets/spring-splash.png") != nil)
        let now = Date(timeIntervalSince1970: 0)
        precondition(ThemeProtocol.available(nil, "1970-01-01T00:00:01Z", now: now))
        precondition(!ThemeProtocol.available(nil, "1970-01-01T00:00:00Z", now: now))
        for code in ["christmas", "spring"] {
            let url = root.appendingPathComponent("AmoreChat/ThemePresets/\(code).json")
            let (theme, _) = try ThemeProtocol.decode(Data(contentsOf: url))
            precondition(theme.themeVersion == 2 && theme.themeCategory == code)
            precondition(theme.inputBar?.buttons?.count == 8 && theme.inputBar?.states?.count == 8)
            precondition(theme.animations?.splash?.festival == code)
            precondition(theme.assets?.splash != nil && theme.assets?.background != nil && theme.assets?.preview != nil)
        }
        print("theme_selfcheck: invalid value fallback, unknown JSON retention, resource security, publication windows and two presets passed")
    }
}
