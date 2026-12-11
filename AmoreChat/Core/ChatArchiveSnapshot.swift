import Foundation

/// A constant-size overlay on copy-on-write archive arrays. Constructing this
/// descriptor does not walk messages or patch a shared history on MainActor.
/// Materialization/JSON encoding is performed only by ChatArchive's actor.
struct ChatArchiveSnapshot: Sendable {
    struct Composer: Sendable {
        let sessionID: UUID
        let draft: String
        let attachments: [ChatAttachment]
    }
    struct Reply: Sendable {
        let sessionID: UUID
        let message: ChatMessage
    }
    let sessions: [ChatSession]
    let composer: Composer?
    let reply: Reply?

    func materialized() -> [ChatSession] {
        var result = sessions
        if let composer, let index = result.firstIndex(where: { $0.id == composer.sessionID }) {
            if result[index].draft != composer.draft { result[index].draft = composer.draft }
            if result[index].draftAttachments != composer.attachments {
                result[index].draftAttachments = composer.attachments
            }
        }
        if let reply, let index = result.firstIndex(where: { $0.id == reply.sessionID }),
           result[index].messages.last?.id == reply.message.id {
            result[index].messages[result[index].messages.count - 1] = reply.message
        }
        return result
    }
}

struct ChatArchiveRestoration: Sendable {
    let sessions: [ChatSession]
    let recoveredInterruptedReply: Bool
}
