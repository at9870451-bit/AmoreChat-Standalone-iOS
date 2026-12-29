import XCTest
@testable import AmoreChatStandalone

final class AppInferenceTests: XCTestCase {
    func testAudioBoostsMusicAndVideo() {
        var signals = InferenceSignals()
        signals.awaySeconds = 900
        signals.otherAudioPlaying = true
        let result = AppInferenceEngine.infer(
            signals: signals,
            installedNames: ["微信", "网易云音乐", "淘宝"],
            history: [])
        XCTAssertEqual(result.first?.name, "网易云音乐")
        XCTAssertTrue(result.first?.reasons.contains("外面有音频在放") ?? false)
    }

    func testClipboardAndShortAwayBoostSocial() {
        var signals = InferenceSignals()
        signals.awaySeconds = 20
        signals.clipboardChanged = true
        let result = AppInferenceEngine.infer(
            signals: signals,
            installedNames: ["微信", "哔哩哔哩", "高德地图"],
            history: [])
        XCTAssertEqual(result.first?.name, "微信")
    }

    func testHistoryPriorAndEmptyPool() {
        var signals = InferenceSignals()
        signals.awaySeconds = 300
        signals.hour = Calendar.current.component(.hour, from: Date())
        let history = (0..<5).map { _ in
            AppOpenEvent(appName: "抖音", date: Date(), source: "快捷指令")
        }
        let result = AppInferenceEngine.infer(
            signals: signals, installedNames: ["微信", "抖音"], history: history)
        XCTAssertEqual(result.first?.name, "抖音")
        XCTAssertTrue(AppInferenceEngine.infer(
            signals: signals, installedNames: [], history: []).isEmpty)
    }

    func testPercentsBounded() {
        var signals = InferenceSignals()
        signals.awaySeconds = 120
        let result = AppInferenceEngine.infer(
            signals: signals,
            installedNames: ["微信", "QQ", "抖音", "淘宝", "知乎", "Chrome"],
            history: [])
        XCTAssertLessThanOrEqual(result.count, 5)
        for candidate in result {
            XCTAssertGreaterThanOrEqual(candidate.percent, 1)
            XCTAssertLessThanOrEqual(candidate.percent, 100)
        }
    }
}
