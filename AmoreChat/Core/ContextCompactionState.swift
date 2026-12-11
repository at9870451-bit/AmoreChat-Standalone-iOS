// Adapted from AAswordman/Operit a3613c86176c555dce34e0274c997e3ffdc4ad3e.
// LGPL-3.0-only. Native derived-cache/provenance modifications, 2026-12-12.
import Foundation

/// Optional derived data only. V1 archives still decode; their policy/digest is ignored.
/// A v2 boundary covers an exact original prefix, with media exceptions NOT in covered IDs.
struct ContextCompactionState: Codable, Sendable, Equatable {
    let version: Int
    var summary: String
    let coveredMessageIDs: [UUID]
    let sourceDigest: String
    let createdAt: Date
    let lastCompactedUserID: UUID?
    let boundaryMessageID: UUID?
    let sourcePrefixIDs: [UUID]?
    let modelID: UUID?

    init(summary: String, coveredMessageIDs: [UUID], sourceDigest: String, createdAt: Date = .now,
         lastCompactedUserID: UUID? = nil, boundaryMessageID: UUID? = nil,
         sourcePrefixIDs: [UUID]? = nil, modelID: UUID? = nil) {
        self.version = 2
        self.summary = summary
        self.coveredMessageIDs = coveredMessageIDs
        self.sourceDigest = sourceDigest
        self.createdAt = createdAt
        self.lastCompactedUserID = lastCompactedUserID
        self.boundaryMessageID = boundaryMessageID
        self.sourcePrefixIDs = sourcePrefixIDs
        self.modelID = modelID
    }
}
