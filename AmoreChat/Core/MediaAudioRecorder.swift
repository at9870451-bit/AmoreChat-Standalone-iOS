import AVFoundation
import Foundation
import Observation
import UIKit

/// A foreground, explicit-tap recorder. It never uploads and never resumes itself.
@MainActor @Observable final class MediaAudioRecorder: NSObject, AVAudioRecorderDelegate {
    private(set) var isRecording = false
    private(set) var isRequestingPermission = false
    private(set) var audioURL: URL?
    private(set) var errorText: String?
    @ObservationIgnored private var recorder: AVAudioRecorder?
    @ObservationIgnored private var fileURL: URL?
    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private var ownsSession = false
    @ObservationIgnored private var interruptionObserver: NSObjectProtocol?

    override init() {
        super.init()
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isRecording || self.isRequestingPermission else { return }
                self.cancel()
                self.errorText = "录音被系统中断，已丢弃未完成录音。请再次点击录音。"
            }
        }
    }
    deinit {
        recorder?.stop()
        if ownsSession { try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation) }
        if let interruptionObserver { NotificationCenter.default.removeObserver(interruptionObserver) }
        if let fileURL { try? FileManager.default.removeItem(at: fileURL) }
    }

    func start() async {
        guard !isRecording, !isRequestingPermission else { return }
        discardRecording()
        let identity = UUID()
        generation = identity
        errorText = nil
        isRequestingPermission = true
        let granted = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            AVAudioApplication.requestRecordPermission { continuation.resume(returning: $0) }
        }
        guard generation == identity else { return }
        isRequestingPermission = false
        guard !Task.isCancelled, UIApplication.shared.applicationState != .background else { return }
        guard granted else { errorText = "没有麦克风权限，请在系统设置中允许后重试。"; return }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.record, mode: .default)
            try session.setActive(true)
            ownsSession = true
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("media-recording-\(UUID().uuidString).m4a")
            fileURL = url
            let value = try AVAudioRecorder(url: url, settings: [
                AVFormatIDKey: Int(kAudioFormatMPEG4AAC), AVSampleRateKey: 44_100,
                AVNumberOfChannelsKey: 1, AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue,
                AVEncoderBitRateKey: 96_000
            ])
            value.delegate = self
            recorder = value
            guard value.prepareToRecord(), value.record(forDuration: 300) else {
                throw MediaRecordingError("无法开始录音，请检查麦克风是否被其他应用占用。")
            }
            try? FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: url.path)
            isRecording = true
        } catch {
            cancel()
            errorText = "无法启动录音，请检查麦克风权限和音频设备。"
        }
    }

    func stop() {
        guard isRecording else { return }
        recorder?.stop()
        recorder = nil
        isRecording = false
        releaseSession()
        finishFile()
    }
    func cancel() {
        generation = UUID()
        isRequestingPermission = false
        recorder?.delegate = nil
        recorder?.stop()
        recorder = nil
        isRecording = false
        releaseSession()
        discardRecording()
    }
    private func discardRecording() {
        audioURL = nil
        if let fileURL { try? FileManager.default.removeItem(at: fileURL) }
        fileURL = nil
    }
    private func finishFile() {
        guard let fileURL,
              let attributes = try? FileManager.default.attributesOfItem(atPath: fileURL.path),
              let size = attributes[.size] as? NSNumber, size.int64Value > 0, size.int64Value <= 24 * 1024 * 1024 else {
            discardRecording(); errorText = "录音为空或超过 24 MiB，请重新录制。"; return
        }
        audioURL = fileURL
    }
    private func releaseSession() {
        guard ownsSession else { return }
        ownsSession = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
    nonisolated func audioRecorderDidFinishRecording(_ recorder: AVAudioRecorder, successfully flag: Bool) {
        Task { @MainActor [weak self] in
            guard let self, self.recorder === recorder else { return }
            self.recorder = nil; self.isRecording = false; self.releaseSession()
            if flag { self.finishFile() }
            else { self.discardRecording(); self.errorText = "录音未完成，请重新录制。" }
        }
    }
    nonisolated func audioRecorderEncodeErrorDidOccur(_ recorder: AVAudioRecorder, error: Error?) {
        Task { @MainActor [weak self] in
            guard let self, self.recorder === recorder else { return }
            self.cancel(); self.errorText = "录音编码失败，请重新录制。"
        }
    }
}

private struct MediaRecordingError: LocalizedError {
    let text: String
    init(_ text: String) { self.text = text }
    var errorDescription: String? { text }
}
