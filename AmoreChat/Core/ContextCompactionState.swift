import Foundation

/// Local-only, bounded derived data. Never replaces ChatSession.messages or owns media.
/// Old archives omit this optional field; unknown versions/digests are ignored.
struct ContextCompactionState: Codable, Sendable, Equatable {
    let version: Int
    let summary: String
    let coveredMessageIDs: [UUID]
    let sourceDigest: String
    let createdAt: Date

    init(summary: String, coveredMessageIDs: [UUID], sourceDigest: String, createdAt: Date = .now) {
        self.version = 1
        self.summary = summary
        self.coveredMessageIDs = coveredMessageIDs
        self.sourceDigest = sourceDigest
        self.createdAt = createdAt
    }
}
