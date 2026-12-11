import Foundation

/// MainActor-owned pending deltas, never an observable copy of the whole transcript.
@MainActor
final class ReplyStreamBuffer {
    struct Delta {
        let content: String
        let reasoning: String?
        let reasoningDuration: TimeInterval?
        let sources: [WebSource]?
    }

    let sessionID: UUID
    let replyID: UUID
    private(set) var answer = ""
    private(set) var lastPublication: TimeInterval?
    private var content = ""
    private var reasoning: String?
    private var reasoningDuration: TimeInterval?
    private var thinkingStart: TimeInterval?
    private var answering = false
    private var sources: [WebSource] = []
    private var sourceURLs: Set<String> = []
    private var sourcesChanged = false
    private let initialReasoningDuration: TimeInterval

    init(sessionID: UUID, replyID: UUID, initialAnswer: String = "",
         initialSources: [WebSource] = [], initialReasoningDuration: TimeInterval? = nil) {
        self.sessionID = sessionID
        self.replyID = replyID
        self.answer = initialAnswer
        // Seeding is not a pending delta: the live reply already owns this prefix.
        // Keep old citations verbatim; only new incoming citations need sanitizing.
        self.sources = initialSources
        self.sourceURLs = Set(initialSources.map(\.url))
        self.initialReasoningDuration = initialReasoningDuration ?? 0
    }

    var hasPending: Bool {
        !content.isEmpty || reasoning != nil || reasoningDuration != nil || sourcesChanged
    }

    func append(_ chunk: BackendChunk, now: TimeInterval) {
        switch chunk {
        case .text(let text):
            if !answering, let thinkingStart {
                reasoningDuration = initialReasoningDuration + max(0, now - thinkingStart)
            }
            answering = true
            content += text
            answer += text
        case .reasoning(let text):
            if thinkingStart == nil && !answering { thinkingStart = now }
            if reasoning == nil { reasoning = "" }
            reasoning?.append(text)
        case .skills: break // The controller records request metadata, never text/timing.
        case .sources(let incoming):
            for source in WebSource.sanitized(incoming) where sources.count < 64 {
                guard sourceURLs.insert(source.url).inserted else { continue }
                sources.append(source)
                sourcesChanged = true
            }
        }
    }

    func finishTiming(now: TimeInterval) {
        if !answering, let thinkingStart {
            reasoningDuration = initialReasoningDuration + max(0, now - thinkingStart)
        }
    }

    func takePending(now: TimeInterval) -> Delta {
        let delta = Delta(content: content, reasoning: reasoning,
                          reasoningDuration: reasoningDuration,
                          sources: sourcesChanged ? sources : nil)
        sourcesChanged = false
        content = ""
        reasoning = nil
        reasoningDuration = nil
        lastPublication = now
        return delta
    }
}
