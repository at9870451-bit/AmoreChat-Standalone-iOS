import XCTest
import SwiftUI
import UIKit
import AVFoundation
import Observation
@testable import AmoreChatStandalone

@MainActor final class ThemeVideoPlaybackTests: XCTestCase {
    @Observable private final class PlaybackState {
        var values: OperitThemeValues
        var phase: ScenePhase = .active
        var reduceMotion = false
        init(values: OperitThemeValues) { self.values = values }
    }
    private struct Canvas: View {
        let state: PlaybackState
        var body: some View {
            OperitBackground(values: state.values)
                .frame(width: 280, height: 180)
                .environment(\.scenePhase, state.phase)
                .environment(\.accessibilityReduceMotion, state.reduceMotion)
        }
    }
    private func player(in layer: CALayer) -> AVPlayer? {
        if let layer = layer as? AVPlayerLayer, let player = layer.player { return player }
        for child in layer.sublayers ?? [] { if let result = player(in: child) { return result } }
        return nil
    }
    private func settle(_ host: UIViewController, until condition: () -> Bool) async throws {
        for _ in 0..<160 {
            host.view.setNeedsLayout(); host.view.layoutIfNeeded()
            if condition() { return }
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTFail("Synthetic AVPlayer did not reach the requested state")
    }
    func testRealPlayerMuteLoopPauseResumeAndDismantle() async throws {
        let manager = ThemeManager.shared
        let reference = try manager.saveOwned(ThemeCoverageUITestFixture.videoData, extension: "mp4")
        defer { manager.discardStaged([reference]) }
        let state = PlaybackState(values: OperitThemeValues(strings: ["background_media_type": "video", "background_image_uri": reference],
            booleans: ["video_background_muted": true, "video_background_loop": true]))
        let host = UIHostingController(rootView: Canvas(state: state))
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 600))
        window.rootViewController = host; window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }
        try await settle(host) { self.player(in: host.view.layer) != nil }
        let actual = try XCTUnwrap(player(in: host.view.layer))
        try await settle(host) { actual.currentItem?.status == .readyToPlay }
        XCTAssertTrue(actual.isMuted)
        state.values.booleans["video_background_muted"] = false
        try await settle(host) { !actual.isMuted }
        state.phase = .inactive
        try await settle(host) { actual.rate == 0 }
        state.phase = .active
        try await settle(host) { actual.rate > 0 }
        state.reduceMotion = true
        try await settle(host) { actual.rate == 0 }
        state.reduceMotion = false
        try await settle(host) { actual.rate > 0 }
        // Pause explicitly through the shipping scene lifecycle so synthetic end
        // notifications cannot race a running clock; looping must still seek.
        state.phase = .inactive
        try await settle(host) { actual.rate == 0 }
        let item = try XCTUnwrap(actual.currentItem)
        await actual.seek(to: CMTime(seconds: 0.75, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        NotificationCenter.default.post(name: .AVPlayerItemDidPlayToEndTime, object: item)
        try await settle(host) { actual.currentTime().seconds < 0.1 }
        XCTAssertEqual(actual.rate, 0, "An inactive scene must not resume at a loop boundary")
        state.values.booleans["video_background_loop"] = false
        for _ in 0..<8 { host.view.layoutIfNeeded(); try await Task.sleep(for: .milliseconds(25)) }
        await actual.seek(to: CMTime(seconds: 0.75, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        NotificationCenter.default.post(name: .AVPlayerItemDidPlayToEndTime, object: item)
        for _ in 0..<8 { try await Task.sleep(for: .milliseconds(25)) }
        XCTAssertGreaterThan(actual.currentTime().seconds, 0.5, "Loop off must not rewind")
        state.values.strings["background_image_uri"] = ""
        try await settle(host) { actual.currentItem == nil }
        XCTAssertNil(player(in: host.view.layer), "Removing video must detach AVPlayerLayer and its player")
    }
}
