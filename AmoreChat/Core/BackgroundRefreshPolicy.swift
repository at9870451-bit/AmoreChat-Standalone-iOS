import Foundation

/// Earliest scheduling hints, never promises of execution or perpetual chat.
struct BackgroundRefreshPolicy {
    static let taskIdentifier = "app.amorechat.standalone.refresh"
    static let processingIdentifier = "app.amorechat.standalone.processing"
    static let preferenceKey = "standalone.backgroundRefresh.enabled"
    static let minimumInterval: TimeInterval = 15 * 60
    static let refreshTimeout: TimeInterval = 20
    static let maximumAge: TimeInterval = 7 * 24 * 60 * 60

    static func canSchedule(isEnabled: Bool, isSystemAvailable: Bool, isTestMode: Bool) -> Bool {
        isEnabled && isSystemAvailable && !isTestMode
    }

    static func earliestBeginDate(now: Date) -> Date {
        now.addingTimeInterval(minimumInterval)
    }
}

/// Public configuration only: no account, bearer, API key, chats, attachments, or
/// model generation state. Cannot authorize a server request or resume a reply.
struct BackgroundRefreshSnapshot: Codable, Sendable {
    let origin: String
    let fetchedAt: Date
    let publicConfig: BackendPublicConfig

    func isUsable(origin expected: URL, now: Date) -> Bool {
        let age = now.timeIntervalSince(fetchedAt)
        return expected.scheme?.lowercased() == "https" && origin == expected.absoluteString
            && age.isFinite && now.timeIntervalSinceReferenceDate.isFinite
            && fetchedAt.timeIntervalSinceReferenceDate.isFinite
            && age >= -300 && age <= BackgroundRefreshPolicy.maximumAge
    }
}
