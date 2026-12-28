import Foundation

// Pure Foundation checks for the 小手机 mini-app protocol: no UIKit, WebKit,
// network, credentials, or user data. Build with Core/MiniApp.swift,
// Core/MiniAppStore.swift and Core/BuiltInPersona.swift.
@main struct NativeMiniAppSelfcheck {
    static func main() throws {
        let content = """
        这是你的小手机。

        ```html
        <!DOCTYPE html>
        <html><head><title>备用标题</title></head><body><script>
        window.PolarisRoom.whenReady().then(function (saved) { render(saved); });
        </script></body></html>
        ```

        ```json
        {"name":"小手机 · 干净版","icon":"carrot.fill","state":{"wall":"snow","n":1}}
        ```
        """
        guard let draft = MiniAppExtractor.extract(from: content) else { fatalError("HTML+JSON draft missing") }
        precondition(draft.name == "小手机 · 干净版")
        precondition(draft.iconSymbol == "carrot.fill")
        precondition(draft.html.hasPrefix("<!DOCTYPE html>"))
        precondition(draft.manifestText?.contains("\"wall\"") == true)
        precondition(draft.seedState()["wall"] as? String == "snow")
        precondition(draft.seedState()["n"] as? Int == 1)
        precondition(draft.fingerprint == MiniAppExtractor.extract(from: content)?.fingerprint)
        precondition(!draft.fingerprint.isEmpty)
        precondition(MiniAppExtractor.extract(from: content.replacingOccurrences(of: "n\":1", with: "n\":2"))?.fingerprint
            != draft.fingerprint)

        // HTML without JSON still opens; the name falls back to <title>.
        let htmlOnly = "```html\n<html><head><title>闹钟</title></head><body>hi</body></html>\n```"
        guard let only = MiniAppExtractor.extract(from: htmlOnly) else { fatalError("HTML-only draft missing") }
        precondition(only.name == "闹钟" && only.manifestText == nil && only.seedState().isEmpty)

        // A manifest without a state key seeds from the whole manifest.
        let flatManifest = "```html\n<!doctype html><html></html>\n```\n```json\n{\"name\":\"桌面\",\"wall\":\"snow\"}\n```"
        guard let flat = MiniAppExtractor.extract(from: flatManifest) else { fatalError("flat manifest missing") }
        precondition(flat.name == "桌面" && flat.seedState()["wall"] as? String == "snow")

        // JSON alone or plain prose is not an app.
        precondition(MiniAppExtractor.extract(from: "```json\n{\"name\":\"x\"}\n```") == nil)
        precondition(MiniAppExtractor.extract(from: "just text") == nil)

        // Tilde fences and mixed-case language names work like backticks.
        let tilde = "~~~HTML\n<!doctype html><title>x</title>\n~~~"
        precondition(MiniAppExtractor.extract(from: tilde)?.html.contains("<!doctype html>") == true)

        // The built-in persona carries the keyword, the output contract, the
        // WeChat dark UI reference and the real-model chat requirement.
        precondition(BuiltInPersona.instruction(mentionsMiniApp: true).contains("小手机"))
        precondition(BuiltInPersona.instruction(mentionsMiniApp: true).contains("window.PolarisRoom"))
        precondition(BuiltInPersona.instruction(mentionsMiniApp: true).contains("whenReady()"))
        precondition(BuiltInPersona.instruction(mentionsMiniApp: true).contains("微信"))
        precondition(BuiltInPersona.instruction(mentionsMiniApp: true).contains("严禁写死回复"))

        // Main chat hides the generated code fences behind the mini-app card.
        let visible = MiniAppExtractor.visibleChatText(content)
        precondition(!visible.contains("<!DOCTYPE html>"))
        precondition(!visible.contains("\"wall\""))
        precondition(!visible.contains("```"))
        precondition(visible.contains("这是你的小手机"))
        let plainCode = "```swift\nprint(1)\n```"
        precondition(MiniAppExtractor.visibleChatText(plainCode) == plainCode)

        // Store: writes index.html/manifest.json once and round-trips state.json.
        let root = URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent("mini", isDirectory: true)
        let store = MiniAppStore(root: root)
        let appID = "msg1-\(draft.fingerprint)"
        let prepared = try store.prepare(draft, id: appID)
        precondition(FileManager.default.fileExists(atPath: prepared.htmlURL.path))
        precondition(FileManager.default.fileExists(atPath: prepared.directory.appendingPathComponent("manifest.json").path))
        precondition(store.loadState(id: appID) == nil)
        store.saveState(id: appID, state: ["wall": "night", "count": 3])
        let loaded = store.loadState(id: appID)
        precondition(loaded?["wall"] as? String == "night")
        precondition(loaded?["count"] as? Int == 3)

        // Export: traversal-safe name, no overwrite, decoded bytes on disk.
        let exports = root.appendingPathComponent("exports", isDirectory: true)
        let base64 = Data("<html>ok</html>".utf8).base64EncodedString()
        guard let name = store.saveExport(name: "../坏/名字.html", base64: base64, exportsDirectory: exports) else {
            fatalError("export failed")
        }
        precondition(!name.contains("/") && !name.hasPrefix("."))
        precondition(FileManager.default.fileExists(atPath: exports.appendingPathComponent(name).path))
        let second = store.saveExport(name: "../坏/名字.html", base64: base64, exportsDirectory: exports)
        precondition(second != nil && second != name)
        let suffix = (name as NSString).deletingPathExtension + "-2." + (name as NSString).pathExtension
        precondition(second == suffix)

        print("miniapp_selfcheck: fence extraction, visible chat text, manifest/state seed, fingerprint, built-in keyword, store round-trip and export passed")
    }
}
