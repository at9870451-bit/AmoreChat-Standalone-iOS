import XCTest
@testable import AmoreChatStandalone

final class PeachFarmTests: XCTestCase {
    // 存档：save 事件的对象原样存、init 原样下发（类型不丢）。
    func testSaveStoreRoundTripsObject() throws {
        let suite = "peachfarm.tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        XCTAssertNil(PeachFarmSaveStore.load(defaults: defaults))
        PeachFarmSaveStore.store(
            ["coins": 42, "day": 3, "crops": ["peach", "wheat"]],
            defaults: defaults)
        let loaded = try XCTUnwrap(
            PeachFarmSaveStore.load(defaults: defaults) as? [String: Any])
        XCTAssertEqual((loaded["coins"] as? NSNumber)?.intValue, 42)
        XCTAssertEqual((loaded["day"] as? NSNumber)?.intValue, 3)
        XCTAssertEqual(loaded["crops"] as? [String], ["peach", "wheat"])
    }

    func testSaveStoreRoundTripsString() throws {
        let suite = "peachfarm.tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        PeachFarmSaveStore.store("save-blob", defaults: defaults)
        XCTAssertEqual(
            PeachFarmSaveStore.load(defaults: defaults) as? String, "save-blob")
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
}
