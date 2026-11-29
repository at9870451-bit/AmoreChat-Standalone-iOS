import AVFoundation
import Foundation
import Observation

/// Plays only a local API result; this is deliberately not system TTS.
@MainActor @Observable final class MediaAudioPlayer: NSObject, AVAudioPlayerDelegate {
    private(set) var isPlaying = false
    private(set) var errorText: String?
    @ObservationIgnored private var player: AVAudioPlayer?
    @ObservationIgnored private var ownsSession = false
    @ObservationIgnored private var interruptionObserver: NSObjectProtocol?

    override init() {
        super.init()
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification, object: nil, queue: .main
        ) { [weak self] _ in Task { @MainActor [weak self] in self?.stop() } }
    }
    deinit {
        player?.stop()
        if ownsSession { try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation) }
        if let interruptionObserver { NotificationCenter.default.removeObserver(interruptionObserver) }
    }
    func play(url: URL) {
        stop()
        errorText = nil
        guard url.isFileURL else { errorText = "只能播放本机生成的音频文件。"; return }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .spokenAudio)
            try session.setActive(true)
            ownsSession = true
            let value = try AVAudioPlayer(contentsOf: url)
            value.delegate = self
            player = value
            guard value.prepareToPlay(), value.play() else { stop(); errorText = "音频文件无法播放。"; return }
            isPlaying = true
        } catch { stop(); errorText = "音频文件无法播放，请重新生成或导出检查。" }
    }
    func stop() {
        player?.delegate = nil
        player?.stop()
        player = nil
        isPlaying = false
        if ownsSession {
            ownsSession = false
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }
    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor [weak self] in
            guard let self, self.player === player else { return }
            self.stop()
            if !flag { self.errorText = "音频播放未完成。" }
        }
    }
    nonisolated func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        Task { @MainActor [weak self] in
            guard let self, self.player === player else { return }
            self.stop(); self.errorText = "音频解码失败。"
        }
    }
}
