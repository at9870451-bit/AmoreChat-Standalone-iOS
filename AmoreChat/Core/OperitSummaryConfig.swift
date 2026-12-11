// Adapted from AAswordman/Operit, commit a3613c86176c555dce34e0274c997e3ffdc4ad3e.
// LGPL-3.0-only. Modified for AmoreChat native iOS, 2026-12-12.
import Foundation

struct OperitSummarySection: Codable, Sendable, Equatable, Identifiable {
    var id: String
    var enabled = true
    var title = ""
    var instruction = ""
}

struct OperitSummaryConfig: Codable, Sendable, Equatable {
    var enableSummary = true
    var contextLength = 64
    var maxContextLength = 200
    var enableMaxContextMode = false
    var summaryTokenThreshold = 0.70
    var enableSummaryByMessageCount = true
    var summaryMessageCountThreshold = 16
    /// Nil follows the active chat model; UUIDs are existing ModelCatalog stable IDs.
    var summaryModelID: UUID? = nil
    var globalRules = ""
    var sections: [OperitSummarySection] = OperitSummaryPrompt.sectionIDs.map { .init(id: $0) }
    var dialogueReviewEnabled = true
    var dialogueReviewTitle = ""

    var capacity: Int { min(max(enableMaxContextMode ? maxContextLength : contextLength, 1), 1_000_000) * 1024 }
    var normalized: Self {
        var result = self
        result.contextLength = min(max(contextLength, 1), 1_000_000)
        result.maxContextLength = min(max(maxContextLength, 1), 1_000_000)
        if !summaryTokenThreshold.isFinite || summaryTokenThreshold <= 0 || summaryTokenThreshold >= 1 {
            result.summaryTokenThreshold = 0.70
        }
        result.summaryMessageCountThreshold = min(max(1, summaryMessageCountThreshold), 1_000_000)
        result.sections = OperitSummaryPrompt.sectionIDs.map { id in
            sections.first(where: { $0.id == id }) ?? .init(id: id)
        }
        return result
    }
    func shouldGenerate(tokens: Int, users: Int) -> Bool {
        let value = normalized
        return value.enableSummary && (Double(tokens) / Double(value.capacity) >= value.summaryTokenThreshold
            || (value.enableSummaryByMessageCount && users >= value.summaryMessageCountThreshold))
    }
    static let storageKey = "standalone.operit.summary.models.v1"
    static let injectedModelID = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
    static func load(modelID: UUID, defaults: UserDefaults) -> Self {
        if let data = defaults.data(forKey: storageKey),
           let values = try? JSONDecoder().decode([String: Self].self, from: data),
           let saved = values[modelID.uuidString] { return saved.normalized }
        var initial = Self()
        // Respect an explicit legacy opt-out without importing the old 16k/6-turn policy.
        initial.enableSummary = ContextCompactor.isEnabled(in: defaults)
        return initial
    }
    func save(modelID: UUID, defaults: UserDefaults) {
        var values = defaults.data(forKey: Self.storageKey).flatMap {
            try? JSONDecoder().decode([String: Self].self, from: $0)
        } ?? [:]
        values[modelID.uuidString] = normalized
        if let data = try? JSONEncoder().encode(values) { defaults.set(data, forKey: Self.storageKey) }
    }
}
