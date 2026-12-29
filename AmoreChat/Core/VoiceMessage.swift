import AVFoundation
import Foundation
import Observation
import Speech

/// 语音条：本地录音文件 + 时长 + 转文字结果。只存文件名，文件在
/// Documents/VoiceMessages 下，旧存档无此字段不受影响。
struct VoiceClip: Codable, Sendable, Equatable {
    var fileName: String
    var duration: TimeInterval
    var transcript: String? = nil
    var secondsLabel: String { "\(max(1, Int(duration.rounded())))\"" }
}

enum VoiceMessageStore {
    static var directory: URL {
        let base = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("VoiceMessages", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
    static func url(for clip: VoiceClip) -> URL {
        directory.appendingPathComponent(clip.fileName)
    }
    static func save(data: Data, ext: String = "mp3") throws -> String {
        let name = "\(UUID().uuidString).\(ext)"
        try data.write(to: directory.appendingPathComponent(name), options: .atomic)
        return name
    }
    static func duration(of url: URL) -> TimeInterval {
        (try? AVAudioPlayer(contentsOf: url))?.duration ?? 0
    }
}

/// 按住录音：AVAudioRecorder 录 m4a，松手返回文件与时长；太短/失败抛中文提示。
@MainActor @Observable final class VoiceRecorder {
    static let shared = VoiceRecorder()
    private(set) var isRecording = false
    private(set) var elapsed: TimeInterval = 0
    private var recorder: AVAudioRecorder?
    private var startedAt: Date?
    private var timer: Timer?

    func start() async throws {
        guard !isRecording else { return }
        let granted = await AVAudioApplication.requestRecordPermission()
        guard granted else {
            throw BackendExtrasError.unavailable("麦克风权限被拒绝：请到系统「设置 > AmoreChat > 麦克风」开启。")
        }
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .spokenAudio,
                                options: [.defaultToSpeaker, .allowBluetoothHFP])
        try session.setActive(true)
        let name = "\(UUID().uuidString).m4a"
        let url = VoiceMessageStore.directory.appendingPathComponent(name)
        let settings: [String: Any] = [
            AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
            AVSampleRateKey: 44100,
            AVNumberOfChannelsKey: 1,
            AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue,
        ]
        let rec = try AVAudioRecorder(url: url, settings: settings)
        rec.isMeteringEnabled = true
        guard rec.record() else {
            throw BackendExtrasError.unavailable("录音启动失败，请稍后重试。")
        }
        recorder = rec
        startedAt = .now
        elapsed = 0
        isRecording = true
        timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, let startedAt = self.startedAt else { return }
                self.elapsed = Date.now.timeIntervalSince(startedAt)
                if self.elapsed >= 60 { self.cancel() }
            }
        }
    }

    /// 停止并返回语音条；不足 1 秒视为误触，删文件抛提示。
    func stop() throws -> VoiceClip {
        guard let rec = recorder else {
            throw BackendExtrasError.unavailable("没有正在进行的录音。")
        }
        let duration = rec.currentTime
        let url = rec.url
        rec.stop()
        cleanup()
        guard duration >= 0.8 else {
            try? FileManager.default.removeItem(at: url)
            throw BackendExtrasError.unavailable("录音太短，按住多说一会儿再松手。")
        }
        return VoiceClip(fileName: url.lastPathComponent, duration: duration)
    }

    func cancel() {
        if let rec = recorder {
            let url = rec.url
            rec.stop()
            try? FileManager.default.removeItem(at: url)
        }
        cleanup()
    }

    private func cleanup() {
        timer?.invalidate(); timer = nil
        recorder = nil; startedAt = nil
        isRecording = false; elapsed = 0
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}

/// 语音条播放：单例互斥，点同一条暂停/继续，进度供波形动画。
@MainActor @Observable final class VoiceClipPlayer: NSObject, AVAudioPlayerDelegate {
    static let shared = VoiceClipPlayer()
    private(set) var playingID: UUID?
    private(set) var isPlaying = false
    private(set) var progress: Double = 0
    private var player: AVAudioPlayer?
    private var timer: Timer?

    func toggle(messageID: UUID, clip: VoiceClip) throws {
        if playingID == messageID, let player {
            if player.isPlaying {
                player.pause(); isPlaying = false
                timer?.invalidate(); timer = nil
            } else if player.play() {
                isPlaying = true; startProgressTimer()
            }
            return
        }
        stop()
        let url = VoiceMessageStore.url(for: clip)
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw BackendExtrasError.unavailable("语音文件已不存在，无法播放。")
        }
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playback, mode: .spokenAudio)
        try session.setActive(true)
        let audio = try AVAudioPlayer(contentsOf: url)
        audio.delegate = self
        audio.prepareToPlay()
        guard audio.play() else {
            throw BackendExtrasError.unavailable("语音播放失败，请稍后重试。")
        }
        player = audio
        playingID = messageID
        isPlaying = true
        progress = 0
        startProgressTimer()
    }

    private func startProgressTimer() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, let p = self.player, p.duration > 0 else { return }
                if !p.isPlaying {
                    // 播完/被系统打断：立即复位，波纹回归静态。
                    if p.currentTime >= p.duration - 0.05 { self.stop() }
                    return
                }
                self.progress = min(1, p.currentTime / p.duration)
            }
        }
    }

    func stop() {
        timer?.invalidate(); timer = nil
        player?.stop(); player = nil
        playingID = nil; isPlaying = false; progress = 0
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in
            if self.player === player { self.stop() }
        }
    }

    nonisolated func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        Task { @MainActor in
            if self.player === player { self.stop() }
        }
    }
}

/// 语音转文字：系统 Speech 识别本地音频文件（中文优先），失败抛中文提示。
enum VoiceTranscriber {
    static func transcribe(clip: VoiceClip) async throws -> String {
        if let done = clip.transcript, !done.isEmpty { return done }
        let status = await withCheckedContinuation { cont in
            SFSpeechRecognizer.requestAuthorization { cont.resume(returning: $0) }
        }
        guard status == .authorized else {
            throw BackendExtrasError.unavailable("语音识别权限被拒绝：请到系统「设置 > AmoreChat > 语音识别」开启。")
        }
        let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "zh-CN"))
            ?? SFSpeechRecognizer()
        guard let recognizer, recognizer.isAvailable else {
            throw BackendExtrasError.unavailable("语音识别暂不可用，请稍后重试。")
        }
        let url = VoiceMessageStore.url(for: clip)
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw BackendExtrasError.unavailable("语音文件已不存在，无法转文字。")
        }
        let request = SFSpeechURLRecognitionRequest(url: url)
        request.shouldReportPartialResults = false
        if recognizer.supportsOnDeviceRecognition {
            request.requiresOnDeviceRecognition = false
        }
        return try await withCheckedThrowingContinuation { cont in
            var resumed = false
            recognizer.recognitionTask(with: request) { result, error in
                guard !resumed else { return }
                if let result, result.isFinal {
                    resumed = true
                    let text = result.bestTranscription.formattedString
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    if text.isEmpty {
                        cont.resume(throwing: BackendExtrasError.unavailable("没听清这条语音，转文字失败。"))
                    } else { cont.resume(returning: text) }
                } else if let error {
                    resumed = true
                    cont.resume(throwing: BackendExtrasError.unavailable(
                        "转文字失败：\(error.localizedDescription)"))
                }
            }
        }
    }
}
