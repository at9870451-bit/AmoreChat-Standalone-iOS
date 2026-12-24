import Foundation
import XCTest
@testable import AmoreChatStandalone

/// Synthetic fixtures only: no network, session, or user file is touched.
final class MiniAppTests: XCTestCase {
    private let sample = """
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

    func testExtractsHTMLAndJSONManifest() throws {
        let draft = try XCTUnwrap(MiniAppExtractor.extract(from: sample))
        XCTAssertEqual(draft.name, "小手机 · 干净版")
        XCTAssertEqual(draft.iconSymbol, "carrot.fill")
        XCTAssertTrue(draft.html.hasPrefix("<!DOCTYPE html>"))
        XCTAssertEqual(draft.seedState()["wall"] as? String, "snow")
        XCTAssertEqual(draft.seedState()["n"] as? Int, 1)
        XCTAssertNotNil(draft.manifestText)
    }

    func testHTMLWithoutJSONFallsBackToTitle() throws {
        let draft = try XCTUnwrap(MiniAppExtractor.extract(
            from: "```html\n<html><head><title>闹钟</title></head><body>hi</body></html>\n```"))
        XCTAssertEqual(draft.name, "闹钟")
        XCTAssertNil(draft.manifestText)
        XCTAssertTrue(draft.seedState().isEmpty)
    }

    func testJSONWithoutHTMLIsNotAnApp() {
        XCTAssertNil(MiniAppExtractor.extract(from: "```json\n{\"name\":\"x\"}\n```"))
        XCTAssertNil(MiniAppExtractor.extract(from: "plain prose"))
    }

    func testFingerprintIsDeterministicAndContentBased() throws {
        let first = try XCTUnwrap(MiniAppExtractor.extract(from: sample))
        let second = try XCTUnwrap(MiniAppExtractor.extract(from: sample))
        XCTAssertEqual(first.fingerprint, second.fingerprint)
        let changed = sample.replacingOccurrences(of: "n\":1", with: "n\":2")
        XCTAssertNotEqual(try XCTUnwrap(MiniAppExtractor.extract(from: changed)).fingerprint, first.fingerprint)
    }

    func testStoreRoundTripsStateAndSanitizesExports() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("amore-miniapp-tests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let draft = try XCTUnwrap(MiniAppExtractor.extract(from: sample))
        let store = MiniAppStore(root: root)
        let prepared = try store.prepare(draft, id: "msg-\(draft.fingerprint)")
        XCTAssertTrue(FileManager.default.fileExists(atPath: prepared.htmlURL.path))
        XCTAssertNil(store.loadState(id: "msg-\(draft.fingerprint)"))
        store.saveState(id: "msg-\(draft.fingerprint)", state: ["wall": "night"])
        XCTAssertEqual(store.loadState(id: "msg-\(draft.fingerprint)")?["wall"] as? String, "night")

        let exports = root.appendingPathComponent("exports", isDirectory: true)
        let name = try XCTUnwrap(store.saveExport(name: "../坏/名字.html",
            base64: Data("<html>ok</html>".utf8).base64EncodedString(), exportsDirectory: exports))
        XCTAssertFalse(name.contains("/"))
        XCTAssertFalse(name.hasPrefix("."))
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: exports.appendingPathComponent(name).path))
    }

    func testBuiltInPersonaCarriesMiniAppKeyword() {
        XCTAssertTrue(BuiltInPersona.instruction.contains("小手机"))
        XCTAssertTrue(BuiltInPersona.instruction.contains("window.PolarisRoom"))
        XCTAssertTrue(BuiltInPersona.instruction.contains("微信"))
        XCTAssertTrue(BuiltInPersona.instruction.contains("严禁写死回复"))
    }

    func testVisibleChatTextHidesGeneratedCodeFences() throws {
        let reply = """
        已按深色微信界面生成小手机，点卡片打开即可聊天。

        ```html
        <!DOCTYPE html><html><body>wechat</body></html>
        ```

        ```json
        {"name":"微信","state":{"chats":[]}}
        ```
        """
        XCTAssertNotNil(MiniAppExtractor.extract(from: reply))
        let visible = MiniAppExtractor.visibleChatText(reply)
        XCTAssertFalse(visible.contains("<!DOCTYPE html>"))
        XCTAssertFalse(visible.contains("```"))
        XCTAssertFalse(visible.contains("\"name\":\"微信\""))
        XCTAssertTrue(visible.contains("已按深色微信界面生成小手机"))

        // Ordinary code blocks in non-mini-app replies must remain untouched.
        let plain = "```swift\nprint(1)\n```"
        XCTAssertEqual(MiniAppExtractor.visibleChatText(plain), plain)
        XCTAssertEqual(MiniAppExtractor.visibleChatText("普通回复"), "普通回复")
    }
}
