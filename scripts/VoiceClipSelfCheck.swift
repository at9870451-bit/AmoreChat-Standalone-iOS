import Foundation

struct VoiceClip: Codable, Sendable, Equatable {
    var fileName: String
    var duration: TimeInterval
    var transcript: String? = nil
    var secondsLabel: String { "\(max(1, Int(duration.rounded())))\"" }
}
