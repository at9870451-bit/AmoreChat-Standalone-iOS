import Foundation

// MARK: - 模型能力标注

enum ModelCapabilities {
    /// 优先接口字段（capabilities / supportsImage / supportsVoice / supportsSearch /
    /// supportsReasoning / supportsThinking），缺失的类别按模型名本地兜底识别。
    static func tags(modelName: String, label: String = "",
                     capabilities: [String]? = nil,
                     supportsImage: Bool? = nil, supportsVoice: Bool? = nil,
                     supportsSearch: Bool? = nil, supportsReasoning: Bool? = nil,
                     supportsThinking: Bool = false) -> [String] {
        let name = (modelName + " " + label).lowercased()
        var image = supportsImage, voice = supportsVoice
        var search = supportsSearch, reasoning = supportsReasoning
        if let capabilities, !capabilities.isEmpty {
            let set = Set(capabilities.map { $0.lowercased() })
            func has(_ words: [String]) -> Bool { set.contains { cap in words.contains { cap.contains($0) } } }
            // capabilities 已下发时以它为准，不再用名字猜测未列出的类别。
            image = image ?? has(["image", "vision", "multimodal", "picture", "draw"])
            voice = voice ?? has(["voice", "audio", "tts", "speech"])
            search = search ?? has(["search", "web", "browse"])
            reasoning = reasoning ?? has(["reason", "think"])
        }
        if image == nil { image = nameHasImage(name) }
        if voice == nil { voice = ["tts", "audio", "voice", "speech"].contains { name.contains($0) } }
        if search == nil { search = ["search", "perplexity", "sonar"].contains { name.contains($0) } }
        if reasoning == nil {
            reasoning = ["reason", "think", "qwq", "deepseek-r"].contains { name.contains($0) }
                || name.split(whereSeparator: { "-_/ .".contains($0) }).contains("r1")
        }
        var tags: [String] = []
        if image == true { tags.append("支持图片") }
        if voice == true { tags.append("支持音色") }
        if search == true { tags.append("支持搜索") }
        if reasoning == true || supportsThinking { tags.append("支持推理") }
        return tags
    }

    private static func nameHasImage(_ name: String) -> Bool {
        if ["gpt-image", "dall", "flux", "imagen", "midjourney", "stable-diffusion",
            "sdxl", "image", "vision", "multimodal"].contains(where: { name.contains($0) }) {
            return true
        }
        // sd 作为独立词段才算图片模型，避免子串误判。
        let parts = name.split(whereSeparator: { "-_/ .".contains($0) }).map(String.init)
        return parts.contains("sd") || parts.contains("sd3") || parts.contains("vl")
    }
}
