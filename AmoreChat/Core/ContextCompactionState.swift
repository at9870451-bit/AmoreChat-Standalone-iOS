import Foundation

/// Local-only, bounded derived data. Never replaces ChatSession.messages or owns media.
/// Old archives omit this optional field; unknown versions/digests are ignored.
struct ContextCompactionState: Codable, Sendable, Equatable {
    let version: Int
    let summary: String
    let coveredMessageIDs: [UUID]
    let sourceDigest: String
    let createdAt: Date
    /// Optional in v1 archives. Repeating/continuing the same real user turn must
    /// not advance another paid batch; only a subsequent user send may do so.
    let lastCompactedUserID: UUID?

    init(summary: String, coveredMessageIDs: [UUID], sourceDigest: String, createdAt: Date = .now,
         lastCompactedUserID: UUID? = nil) {
        self.version = 1
        self.summary = summary
        self.coveredMessageIDs = coveredMessageIDs
        self.sourceDigest = sourceDigest
        self.createdAt = createdAt
        self.lastCompactedUserID = lastCompactedUserID
    }
}
