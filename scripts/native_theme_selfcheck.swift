import Foundation

@main struct NativeThemeSelfcheck {
    static func main() throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1])
        let source = Data(#"{"schema_version":1,"theme_name":"试验","future":{"kept":7},"user_bubble":{"bg":"\#FFFF00","radius":false},"input_bar":{"radius":"bad","fontSize":18,"alpha":4,"buttons":{"attach":{"glyph":"heart","future":6}}}}"#.utf8)
        let (config, normal) = try ThemeProtocol.decode(source)
        precondition(config.schemaVersion == 1 && config.inputBar?.fontSize == 18)
        precondition(config.inputBar?.radius == nil && config.inputBar?.alpha == nil)
        precondition(config.userBubble?.bg == "#FFFF00" && config.userBubble?.radius == nil)
        precondition(config.inputBar?.buttons?["attach"]?.glyph == "heart")
        let saved = ThemeProtocol.wire(normal).dictionary!
        precondition(saved["input_bar"]?.dictionary?["fontSize"] == .integer(18))
        precondition(saved["future"]?.dictionary?["kept"] == .integer(7))
        precondition(saved["input_bar"]?.dictionary?["buttons"]?.dictionary?["attach"]?.dictionary?["future"] == .integer(6))
        precondition(ThemeProtocol.imageURL("https://example.test/asset.png") != nil)
        precondition(ThemeProtocol.imageURL("https://name@example.test/asset.png") == nil)
        precondition(ThemeProtocol.imageURL("javascript:example") == nil)
        precondition(ThemeProtocol.imageURL("/theme-presets/spring-splash.png") != nil)
        let now = Date(timeIntervalSince1970: 0)
        precondition(ThemeProtocol.available(nil, "1970-01-01T00:00:01Z", now: now))
        precondition(!ThemeProtocol.available(nil, "1970-01-01T00:00:00Z", now: now))
        for code in ["christmas","spring"] {
            let url = root.appendingPathComponent("AmoreChat/ThemePresets/\(code).json")
            let (theme, _) = try ThemeProtocol.decode(Data(contentsOf:url))
            precondition(theme.themeVersion == 2 && theme.themeCategory == code)
            precondition(theme.inputBar?.buttons?.count == 8 && theme.inputBar?.states?.count == 8)
            precondition(theme.animations?.splash?.festival == code)
            precondition(theme.assets?.splash != nil && theme.assets?.background != nil && theme.assets?.preview != nil)
        }
        print("theme_selfcheck: malformed field fallback, unknown keys, asset rules, windows and both presets passed")
    }
}
