import Foundation

/// Anonymous, non-chat server configuration only. Never an account/session grant.
struct BackendPublicConfig: Codable, Equatable, Sendable {
    let signupTokenBonus: Int64
    let inviteTokenBonus: Int64
    let maxUploadBytes: Int64
    let maxImageBytes: Int64
    let maxHistoryMessages: Int
    let maxHistoryChars: Int
    let maxConversations: Int
    let adEnabled: Bool
    let adTitle: String
    let adLink: String
    let adImageUrl: String
}
