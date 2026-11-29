import Foundation

/// Navigation only. Chat and media retain their existing stores, keys and protocols.
enum ModelManagementCategory: String, CaseIterable, Identifiable, Sendable {
    case chat, image, speech, transcription

    var id: String { rawValue }
    var title: String {
        switch self {
        case .chat: return "聊天模型"
        case .image: return "图片生成"
        case .speech: return "语音合成"
        case .transcription: return "语音识别"
        }
    }
    var symbol: String {
        switch self {
        case .chat: return "cpu"
        case .image: return "photo.badge.plus"
        case .speech: return "speaker.wave.2"
        case .transcription: return "waveform"
        }
    }
    var mediaKind: MediaKind? {
        switch self {
        case .chat: return nil
        case .image: return .image
        case .speech: return .speech
        case .transcription: return .transcription
        }
    }
    init(kind: MediaKind) {
        switch kind {
        case .image: self = .image
        case .speech: self = .speech
        case .transcription: self = .transcription
        }
    }
}
