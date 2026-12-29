import XCTest
@testable import AmoreChatStandalone

@MainActor
final class AppOpenReportTests: XCTestCase {
    private func makeStore() -> AppOpenReportStore {
        let suite = "test.appOpen.\(UUID().uuidString)"
        return AppOpenReportStore(defaults: UserDefaults(suiteName: suite)!)
    }

    func testRecordAndURL() {
        let store = makeStore()
        store.recordOpened(appName: "微信", source: "快捷指令")
        XCTAssertEqual(store.latestOpened?.appName, "微信")
        XCTAssertTrue(store.handle(url: URL(string: "amorechat://app-opened?name=%E6%8A%96%E9%9F%B3")!))
        XCTAssertEqual(store.latestOpened?.appName, "抖音")
        XCTAssertFalse(store.handle(url: URL(string: "https://example.com")!))
    }

    func testClosedPairingAndEvent() {
        let store = makeStore()
        let start = Date()
        store.recordOpened(appName: "微信", source: "快捷指令", at: start)
        store.recordClosed(appName: "微信", at: start.addingTimeInterval(600))
        XCTAssertEqual(store.events.first?.awaySeconds ?? 0, 600, accuracy: 0.1)
        // 重复关闭不重复配对
        store.recordClosed(appName: "微信", at: start.addingTimeInterval(700))
        XCTAssertNil(store.events.first?.awaySeconds)
        store.recordEvent(name: "专注模式开", at: start)
        XCTAssertEqual(store.events.first?.source, "快捷指令事件")
        XCTAssertEqual(store.todaySummary.first?.openCount, 1)
        XCTAssertEqual(store.todaySummary.first?.staySeconds ?? 0, 600, accuracy: 0.1)
    }

    func testAwaySettle() {
        let store = makeStore()
        let start = Date(timeIntervalSince1970: 1_000_000)
        store.markAway(at: start)
        store.settleAway(at: start.addingTimeInterval(3))
        XCTAssertTrue(store.events.isEmpty)
        store.markAway(at: start)
        store.settleAway(at: start.addingTimeInterval(125))
        XCTAssertEqual(store.events.first?.awaySeconds ?? 0, 125, accuracy: 0.1)
        XCTAssertNil(store.latestOpened)
    }
}
