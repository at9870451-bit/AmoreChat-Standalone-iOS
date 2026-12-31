import UIKit
import XCTest
@testable import AmoreChatStandalone

final class PeachFarmTests: XCTestCase {
    // 存档按人设分开：核心 v2 JSON 字符串落盘，两个人设互不串档。
    func testSaveStoreSeparatesPersonas() throws {
        let suite = "peachfarm.tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let personaA = UUID()
        let personaB = UUID()

        let jsonA = "{\"v\":2,\"coins\":777,\"day\":5}"
        PeachFarmSaveStore.storeJSON(jsonA, personaID: personaA,
                                     defaults: defaults)
        XCTAssertEqual(
            PeachFarmSaveStore.loadJSON(personaID: personaA,
                                        defaults: defaults), jsonA)
        XCTAssertNil(PeachFarmSaveStore.loadJSON(personaID: personaB,
                                                 defaults: defaults))
        XCTAssertNotEqual(PeachFarmSaveStore.key(personaID: personaA),
                          PeachFarmSaveStore.key(personaID: personaB))
    }

    // fix49 Swift 存档（Data）一次性迁移成核心 v2：
    // 金币/天数/时刻/田地葡萄/库存带过去，小麦、胡萝卜保留原作物。
    func testFix49SaveMigration() throws {
        let suite = "peachfarm.tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let persona = UUID()
        var plots: [[String: Any]] = Array(
            repeating: ["watered": false, "progress": 0], count: 12)
        plots[0] = ["crop": "peach", "watered": true, "progress": 0.5]
        plots[1] = ["crop": "wheat", "watered": false, "progress": 0]
        plots[2] = ["crop": "carrot", "watered": true, "progress": 1]
        var grapes: [[String: Any]] = Array(
            repeating: ["watered": false, "progress": 0], count: 4)
        grapes[0] = ["crop": "grape", "watered": true, "progress": 0.2]
        let old: [String: Any] = [
            "version": 2, "coins": 432, "day": 9, "timeOfDay": 15.5,
            "plots": plots, "grapes": grapes,
            "inventory": ["peach": 3, "egg": 2],
            "playerX": 1, "playerZ": 2, "taX": 3, "taZ": 4,
            "outfitIndex": 2, "tvOn": true, "wardrobeOpen": false,
        ]
        let data = try JSONSerialization.data(withJSONObject: old)
        defaults.set(data, forKey: PeachFarmSaveStore.key(personaID: persona))

        let json = try XCTUnwrap(PeachFarmSaveStore.loadJSON(
            personaID: persona, defaults: defaults))
        let root = try XCTUnwrap(
            (try JSONSerialization.jsonObject(
                with: Data(json.utf8))) as? [String: Any])
        XCTAssertEqual((root["v"] as? NSNumber)?.intValue, 2)
        XCTAssertEqual((root["coins"] as? NSNumber)?.intValue, 432)
        XCTAssertEqual((root["day"] as? NSNumber)?.intValue, 9)
        XCTAssertEqual((root["hour"] as? NSNumber)?.doubleValue, 15.5)
        XCTAssertEqual((root["outfit"] as? NSNumber)?.intValue, 2)
        let migratedPlots = try XCTUnwrap(root["plots"] as? [[String: Any]])
        XCTAssertEqual(migratedPlots.count, 16) // 12 田 + 4 葡萄架
        XCTAssertEqual(migratedPlots[0]["kind"] as? String, "PEACH")
        XCTAssertEqual((migratedPlots[0]["stage"] as? NSNumber)?.intValue, 2)
        XCTAssertEqual(migratedPlots[1]["kind"] as? String, "WHEAT")
        XCTAssertEqual((migratedPlots[1]["stage"] as? NSNumber)?.intValue, 1)
        XCTAssertEqual(migratedPlots[2]["kind"] as? String, "CARROT")
        XCTAssertEqual((migratedPlots[2]["stage"] as? NSNumber)?.intValue, 3)
        XCTAssertEqual(migratedPlots[12]["kind"] as? String, "GRAPE")
        let inventory = try XCTUnwrap(root["inventory"] as? [String: Any])
        XCTAssertEqual((inventory["桃子"] as? NSNumber)?.intValue, 3)
        XCTAssertEqual((inventory["鸡蛋"] as? NSNumber)?.intValue, 2)
    }

    // 更旧的 WebView 存档原样下发，核心只继承金币/天数。
    func testLegacySavePassedThrough() throws {
        let suite = "peachfarm.tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(Data("{\"coins\":432,\"day\":9}".utf8),
                     forKey: "amore.peachFarm.save.v1")
        XCTAssertEqual(
            PeachFarmSaveStore.loadJSON(personaID: UUID(),
                                        defaults: defaults),
            "{\"coins\":432,\"day\":9}")
    }

    // AI 决策解析：JSON {say,action}、纯文本当 say、非法 action 丢弃。
    @MainActor
    func testParseDecisionJSON() {
        let decision = PeachFarmSession.parseDecision(
            "{\"say\":\"走，去浇水\",\"action\":\"farm\"}")
        XCTAssertEqual(decision.say, "走，去浇水")
        XCTAssertEqual(decision.action, "farm")
        XCTAssertNil(decision.x)
        XCTAssertNil(decision.z)
    }

    @MainActor
    func testParseDecisionPlainTextAndInvalidAction() {
        let plain = PeachFarmSession.parseDecision("  今天风好大  ")
        XCTAssertEqual(plain.say, "今天风好大")
        XCTAssertNil(plain.action)

        let invalid = PeachFarmSession.parseDecision(
            "{\"say\":\"嗯\",\"action\":\"dance\",\"x\":1.5,\"z\":-2}")
        XCTAssertEqual(invalid.say, "嗯")
        XCTAssertNil(invalid.action)
        XCTAssertEqual(invalid.x, 1.5)
        XCTAssertEqual(invalid.z, -2)
    }

    @MainActor
    func testParseDecisionEmptySaysNothing() {
        let empty = PeachFarmSession.parseDecision(
            "{\"say\":\"\",\"action\":\"idle\"}")
        XCTAssertTrue(empty.say.isEmpty)
        XCTAssertEqual(empty.action, "idle")
    }

    func testAvenueSavePreservesV3() throws {
        let suite = "peachfarm.tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let id = UUID(), json = #"{"v":3,"coins":808,"plots":[]}"#
        defaults.set(Data(json.utf8), forKey: PeachFarmSaveStore.key(personaID: id))
        XCTAssertEqual(PeachFarmSaveStore.loadJSON(personaID: id, defaults: defaults), json)
    }

    func testAvenueBottomControlsAndDirections() {
        for size in [CGSize(width: 518, height: 307), CGSize(width: 791, height: 362), CGSize(width: 900, height: 414)] {
            let h = FarmHUDMetrics(size: size)
            XCTAssertLessThanOrEqual(h.inputWidth, size.width / 2)
            XCTAssertLessThanOrEqual(h.inputWidth + 2 * (h.edge + h.side + 8), size.width)
        }
        for fp in [false, true] {
            var c = FarmControls()
            c.look(delta: CGSize(width: 20, height: -12), firstPerson: fp)
            XCTAssertGreaterThan(c.camYaw, 0); XCTAssertGreaterThan(c.camPitch, 0)
        }
    }

    // fix53：进农场方向掩码切横屏、退出恢复竖屏（AppDelegate 读此掩码）。
    @MainActor
    func testOrientationLockLandscapeThenPortrait() {
        OrientationLock.exitToPortrait()
        XCTAssertEqual(OrientationLock.shared.mask, .portrait)
        OrientationLock.enterLandscape()
        XCTAssertEqual(OrientationLock.shared.mask, .landscape)
        OrientationLock.exitToPortrait()
        XCTAssertEqual(OrientationLock.shared.mask, .portrait)
    }
}
