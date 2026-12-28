import Foundation

enum ContextJSON {
    private static func object(_ raw: String) -> [String: Any]? {
        guard let data = raw.data(using: .utf8),
              let value = try? JSONSerialization.jsonObject(with: data),
              let obj = value as? [String: Any] else { return nil }
        return (obj["data"] as? [String: Any]) ?? obj
    }

    static func persona(_ raw: String) -> PersonaProfile? {
        guard let o = object(raw) else { return nil }
        let name = string(o, "name", "char_name")
        let description = string(o, "description")
        let personality = string(o, "personality")
        let scenario = string(o, "scenario")
        let first = string(o, "first_mes", "first_message")
        let example = string(o, "mes_example")
        let system = string(o, "system_prompt")
        let instruction = string(o, "post_history_instructions")
        if [name, description, personality, scenario, first, example, system, instruction]
            .allSatisfy({ $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) { return nil }
        var basic = ""
        if !personality.isEmpty { basic += "性格：\(personality)\n" }
        if !scenario.isEmpty { basic += "场景：\(scenario)\n" }
        if !first.isEmpty { basic += "开场白：\(first)\n" }
        if !example.isEmpty { basic += "对话示例：\n\(example)" }
        var p = PersonaProfile()
        p.name = name
        p.description = description
        p.basic = basic.trimmingCharacters(in: .whitespacesAndNewlines)
        p.systemPrompt = system
        p.instruction = instruction
        return p
    }

    static func world(_ raw: String, fallback name: String) -> (String, String) {
        guard let o = object(raw) else { return (name, raw) }
        var lines: [String] = []
        if let entries = o["entries"] as? [String: Any] {
            for key in entries.keys.sorted() {
                if let entry = entries[key] as? [String: Any] {
                    let line = formatEntry(fallback: key, entry: entry)
                    if !line.isEmpty { lines.append(line) }
                }
            }
        } else if let entries = o["entries"] as? [Any] {
            for (index, value) in entries.enumerated() {
                if let entry = value as? [String: Any] {
                    let line = formatEntry(fallback: "\(index + 1)", entry: entry)
                    if !line.isEmpty { lines.append(line) }
                }
            }
        }
        let title = string(o, "name", "world_name")
        if !lines.isEmpty {
            return (title.isEmpty ? name : title, lines.joined(separator: "\n\n"))
        }
        return (title.isEmpty ? name : title, readable(o))
    }

    static func readable(_ raw: String) -> String {
        guard let o = object(raw) else { return raw }
        if let p = persona(raw) {
            var out: [String] = []
            if !p.name.isEmpty { out.append("名称：\(p.name)") }
            if !p.description.isEmpty { out.append("简介：\(p.description)") }
            if !p.basic.isEmpty { out.append(p.basic) }
            if !p.systemPrompt.isEmpty { out.append("系统提示词：\n\(p.systemPrompt)") }
            if !p.instruction.isEmpty { out.append("指令：\n\(p.instruction)") }
            return out.joined(separator: "\n")
        }
        if o["entries"] != nil { return world(raw, fallback: "").1 }
        return readable(o)
    }

    /// 解析为带条目的世界书：保留关键词 / 常驻 / 启用状态，注入时按条目生效，
    /// 不再把条目拍平成一整段（旧行为会丢触发词、且禁用条目也被注入）。
    static func worldBook(_ raw: String, fallback name: String) -> WorldBook {
        let (title, flat) = world(raw, fallback: name)
        var book = WorldBook(name: title, description: "", content: flat, enabled: true)
        guard let o = object(raw) else { return book }
        var rawEntries: [[String: Any]] = []
        if let entries = o["entries"] as? [String: Any] {
            for key in entries.keys.sorted() {
                if let entry = entries[key] as? [String: Any] { rawEntries.append(entry) }
            }
        } else if let entries = o["entries"] as? [Any] {
            rawEntries = entries.compactMap { $0 as? [String: Any] }
        }
        let parsed: [WorldBookEntry] = rawEntries.compactMap { entry in
            let content = string(entry, "content", "text")
            guard !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            var keywords: [String] = []
            for key in ["key", "keys", "keywords", "keysecondary"] {
                if let values = entry[key] as? [String] { keywords += values }
                else if let value = entry[key] as? String, !value.isEmpty { keywords.append(value) }
            }
            let disabled = (entry["disable"] as? Bool) ?? (entry["disabled"] as? Bool) ?? false
            let enabledFlag = (entry["enabled"] as? Bool) ?? !disabled
            return WorldBookEntry(
                title: string(entry, "comment", "name", "title"),
                keywords: keywords,
                content: content,
                enabled: enabledFlag,
                constant: (entry["constant"] as? Bool) ?? keywords.isEmpty)
        }
        if !parsed.isEmpty { book.entries = parsed }
        return book
    }

    private static func formatEntry(fallback: String, entry: [String: Any]) -> String {
        let title = string(entry, "comment", "name").isEmpty ? fallback : string(entry, "comment", "name")
        let keys: [String]
        if let values = entry["key"] as? [String] { keys = values }
        else if let value = entry["key"] as? String { keys = [value] }
        else { keys = [] }
        let content = string(entry, "content", "text")
        guard !content.isEmpty else { return "" }
        _ = title
        _ = keys
        // Only the entry body is model-facing; comments/trigger keys stay metadata.
        return content.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func readable(_ object: [String: Any], depth: Int = 0) -> String {
        guard depth <= 6 else { return "" }
        var out: [String] = []
        for key in object.keys.sorted() {
            if let value = object[key] as? String, !value.isEmpty { out.append("\(key)：\(value)") }
            else if let value = object[key] as? [String: Any] { let nested = readable(value, depth: depth + 1); if !nested.isEmpty { out.append(nested) } }
        }
        return out.joined(separator: "\n")
    }

    private static func string(_ object: [String: Any], _ keys: String...) -> String {
        for key in keys { if let value = object[key] as? String, !value.isEmpty { return value } }
        return ""
    }
}