import Foundation

// Build with only Core/BackendPublicConfig.swift, Core/BackgroundRefreshPolicy.swift,
// and this file (swiftc -parse-as-library). No BackendAPI.swift, UIKit, Security,
// BGTaskScheduler, XCTest, simulator, live endpoints, credentials, or CDN bypass.
private struct BackgroundRefreshCheckFailure: Error, CustomStringConvertible {
    let description: String
}

private struct BackgroundRefreshProbe {
    private(set) var checks = 0
    private(set) var passed = 0

    mutating func require(_ condition: Bool, _ label: String) throws {
        checks += 1
        guard condition else { throw BackgroundRefreshCheckFailure(description: label) }
        passed += 1
    }

    mutating func object(_ value: Any?, _ label: String) throws -> [String: Any] {
        try require(value is [String: Any], label)
        guard let object = value as? [String: Any] else {
            throw BackgroundRefreshCheckFailure(description: label)
        }
        return object
    }
}

@main private struct NativeBackgroundRefreshSelfCheck {
    private static let now = Date(timeIntervalSince1970: 1_700_000_000)
    private static let origin = URL(string: "https://refresh-fixture.invalid")!

    private static func config(adEnabled: Bool = true) -> BackendPublicConfig {
        BackendPublicConfig(
            signupTokenBonus: 1_234_567, inviteTokenBonus: 7_654_321,
            maxUploadBytes: 10_485_761, maxImageBytes: 3_145_729,
            maxHistoryMessages: 321, maxHistoryChars: 654_321, maxConversations: 98,
            adEnabled: adEnabled, adTitle: "合成公共公告",
            adLink: "https://refresh-fixture.invalid/ad",
            adImageUrl: "https://refresh-fixture.invalid/image.png"
        )
    }

    private static func snapshot(fetchedAt: Date? = nil, storedOrigin: String? = nil,
                                 adEnabled: Bool = true) -> BackgroundRefreshSnapshot {
        BackgroundRefreshSnapshot(origin: storedOrigin ?? origin.absoluteString,
                                  fetchedAt: fetchedAt ?? now,
                                  publicConfig: config(adEnabled: adEnabled))
    }

    private static func requireSendable<Value: Sendable>(_ value: Value) {}

    private static func checkPolicy(_ probe: inout BackgroundRefreshProbe) throws {
        try probe.require(BackgroundRefreshPolicy.taskIdentifier == "app.amorechat.standalone.refresh", "task identifier")
        try probe.require(BackgroundRefreshPolicy.minimumInterval == 900, "minimum interval is 15 minutes")
        try probe.require(BackgroundRefreshPolicy.refreshTimeout == 20, "refresh timeout is 20 seconds")
        try probe.require(BackgroundRefreshPolicy.maximumAge == 604_800, "maximum age is 7 days")
        try probe.require(BackgroundRefreshPolicy.refreshTimeout < BackgroundRefreshPolicy.minimumInterval, "timeout below interval")
        requireSendable(snapshot()) // Compile-time conformance check; no runtime dependencies.
        for enabled in [false, true] {
            for available in [false, true] {
                for testMode in [false, true] {
                    try probe.require(BackgroundRefreshPolicy.canSchedule(isEnabled: enabled,
                        isSystemAvailable: available, isTestMode: testMode) == (enabled && available && !testMode),
                        "schedule truth table enabled=\(enabled) available=\(available) testMode=\(testMode)")
                }
            }
        }
        let dates = [Date(timeIntervalSince1970: 0), now,
                     Date(timeIntervalSinceReferenceDate: -1), .distantPast, .distantFuture]
        for (index, date) in dates.enumerated() {
            let next = BackgroundRefreshPolicy.earliestBeginDate(now: date)
            try probe.require(abs(next.timeIntervalSince(date) - 900) <= 0.000_001, "interval case \(index)")
            try probe.require(next > date.addingTimeInterval(899.999), "interval lower boundary \(index)")
            try probe.require(next < date.addingTimeInterval(900.001), "interval upper boundary \(index)")
            try probe.require(BackgroundRefreshPolicy.earliestBeginDate(now: date) == next, "deterministic date \(index)")
        }
    }

    private static func checkAbsoluteDates(_ probe: inout BackgroundRefreshProbe) throws {
        let formatter = ISO8601DateFormatter()
        let cases = [
            ("2024-03-10T01:55:00-08:00", "2024-03-10T09:55:00Z", "2024-03-10T03:10:00-07:00"),
            ("2024-11-03T01:55:00-07:00", "2024-11-03T08:55:00Z", "2024-11-03T01:10:00-08:00"),
            ("2024-02-29T23:55:00+08:00", "2024-02-29T15:55:00Z", "2024-03-01T00:10:00+08:00"),
            ("2024-12-31T23:55:00Z", "2025-01-01T07:55:00+08:00", "2025-01-01T00:10:00Z")
        ]
        for (index, dates) in cases.enumerated() {
            let (local, sameInstant, expected) = dates
            let date = formatter.date(from: local), equivalent = formatter.date(from: sameInstant)
            let next = formatter.date(from: expected)
            try probe.require(date != nil && equivalent != nil && next != nil, "parse date fixture \(index)")
            guard let date, let equivalent, let next else {
                throw BackgroundRefreshCheckFailure(description: "Invalid synthetic date fixture")
            }
            try probe.require(date == equivalent, "timezone equality \(index)")
            try probe.require(BackgroundRefreshPolicy.earliestBeginDate(now: date) == next, "DST/calendar transition \(index)")
            try probe.require(BackgroundRefreshPolicy.earliestBeginDate(now: equivalent) == next, "timezone-independent interval \(index)")
            try probe.require(snapshot(fetchedAt: date).isUsable(origin: origin, now: equivalent), "timezone-independent snapshot \(index)")
        }
    }

    private static func checkSnapshotValidity(_ probe: inout BackgroundRefreshProbe) throws {
        // Literal limits ensure changes to the implementation do not change the oracle.
        let ageCases: [(TimeInterval, Bool)] = [
            (-604_800.001, false), (-604_800, true), (-604_799.999, true),
            (-1, true), (0, true), (299.999, true), (300, true), (300.001, false)
        ]
        for (offset, expected) in ageCases {
            try probe.require(snapshot(fetchedAt: now.addingTimeInterval(offset))
                .isUsable(origin: origin, now: now) == expected, "snapshot age/skew offset=\(offset)")
        }
        let cached = snapshot()
        try probe.require(cached.isUsable(origin: origin, now: now.addingTimeInterval(604_800)), "exact expiry accepted")
        try probe.require(!cached.isUsable(origin: origin, now: now.addingTimeInterval(604_800.001)), "past expiry rejected")
        try probe.require(cached.isUsable(origin: origin, now: now), "same origin accepted")
        let mismatches = [
            "", "https://other-fixture.invalid", "http://refresh-fixture.invalid",
            "https://refresh-fixture.invalid:443", "https://refresh-fixture.invalid/",
            "https://REFRESH-fixture.invalid", "https://refresh-fixture.invalid/api",
            "https://refresh-fixture.invalid?source=synthetic", "https://refresh-fixture.invalid#fragment",
            "https://refresh-fixture.invalid.evil.invalid"
        ]
        for storedOrigin in mismatches {
            try probe.require(!snapshot(storedOrigin: storedOrigin).isUsable(origin: origin, now: now),
                              "exact origin isolation: \(storedOrigin)")
        }
        guard let otherOrigin = URL(string: "https://other-fixture.invalid") else {
            throw BackgroundRefreshCheckFailure(description: "Invalid synthetic alternate origin")
        }
        try probe.require(!cached.isUsable(origin: otherOrigin, now: now), "origin isolation is bidirectional")
        try probe.require(snapshot(storedOrigin: otherOrigin.absoluteString).isUsable(origin: otherOrigin, now: now),
                          "alternate origin matches only itself")

        let invalidFetchedAt: [(String, Date)] = [
            ("NaN", Date(timeIntervalSinceReferenceDate: .nan)),
            ("positive infinity", Date(timeIntervalSinceReferenceDate: .infinity)),
            ("negative infinity", Date(timeIntervalSinceReferenceDate: -Double.infinity)),
            ("finite extreme future", Date(timeIntervalSinceReferenceDate: .greatestFiniteMagnitude)),
            ("finite extreme past", Date(timeIntervalSinceReferenceDate: -Double.greatestFiniteMagnitude)),
            ("distant future", .distantFuture), ("distant past", .distantPast)
        ]
        for (label, date) in invalidFetchedAt {
            // Never format invalid Date values: Foundation formatters can trap on them.
            try probe.require(!snapshot(fetchedAt: date).isUsable(origin: origin, now: now), "reject fetchedAt: \(label)")
        }
        for (index, value) in [Double.nan, Double.infinity, -Double.infinity].enumerated() {
            let invalid = Date(timeIntervalSinceReferenceDate: value)
            try probe.require(!cached.isUsable(origin: origin, now: invalid), "reject invalid now \(index)")
            try probe.require(!snapshot(fetchedAt: invalid).isUsable(origin: origin, now: invalid),
                              "reject invalid date pair \(index)")
        }
    }

    private static func checkRoundTrips(_ probe: inout BackgroundRefreshProbe) throws {
        let strategies: [(JSONEncoder.DateEncodingStrategy, JSONDecoder.DateDecodingStrategy)] = [
            (.deferredToDate, .deferredToDate),
            (.millisecondsSince1970, .millisecondsSince1970), (.iso8601, .iso8601)
        ]
        for adEnabled in [false, true] {
            for (index, strategy) in strategies.enumerated() {
                let original = snapshot(adEnabled: adEnabled)
                let encoder = JSONEncoder()
                encoder.dateEncodingStrategy = strategy.0
                let decoder = JSONDecoder()
                decoder.dateDecodingStrategy = strategy.1
                let bytes = try encoder.encode(original)
                let restored = try decoder.decode(BackgroundRefreshSnapshot.self, from: bytes)
                try probe.require(restored.origin == original.origin, "Codable origin \(index) ad=\(adEnabled)")
                try probe.require(restored.fetchedAt == original.fetchedAt, "Codable date \(index) ad=\(adEnabled)")
                try probe.require(restored.publicConfig == original.publicConfig, "Codable all public fields \(index) ad=\(adEnabled)")
                try probe.require(restored.isUsable(origin: origin, now: now), "decoded snapshot valid \(index) ad=\(adEnabled)")
            }
        }
    }

    private static func checkPublicSchema(_ probe: inout BackgroundRefreshProbe) throws {
        let bytes = try JSONEncoder().encode(snapshot())
        let raw = try JSONSerialization.jsonObject(with: bytes)
        let root = try probe.object(raw, "snapshot JSON object")
        try probe.require(Set(root.keys) == Set(["origin", "fetchedAt", "publicConfig"]), "snapshot root public-only schema")
        let publicObject = try probe.object(root["publicConfig"], "public config JSON object")
        let expectedKeys: Set<String> = [
            "signupTokenBonus", "inviteTokenBonus", "maxUploadBytes", "maxImageBytes",
            "maxHistoryMessages", "maxHistoryChars", "maxConversations", "adEnabled",
            "adTitle", "adLink", "adImageUrl"
        ]
        try probe.require(Set(publicObject.keys) == expectedKeys, "public config exact schema")
        let expectedBytes = try JSONEncoder().encode(config())
        let expectedRaw = try JSONSerialization.jsonObject(with: expectedBytes)
        let expectedObject = try probe.object(expectedRaw, "expected public config JSON object")
        try probe.require(NSDictionary(dictionary: publicObject).isEqual(to: expectedObject), "all public JSON values retained")
        // A substring ban on 'token'/'history' would falsely reject public quota fields.
        let forbidden: Set<String> = [
            "account", "accounts", "user", "users", "userid", "username", "email",
            "password", "credentials", "authorization", "cookie", "cookies", "token",
            "accesstoken", "refreshtoken", "idtoken", "apikey", "key", "secret",
            "session", "sessions", "chat", "chats", "messages", "conversation",
            "conversations", "history", "content", "reasoning", "prompt", "models"
        ]
        try inspectPublicFields(root, path: "snapshot", forbidden: forbidden, probe: &probe)
    }

    private static func inspectPublicFields(_ value: Any, path: String, forbidden: Set<String>,
                                            probe: inout BackgroundRefreshProbe) throws {
        if let object = value as? [String: Any] {
            for key in object.keys.sorted() {
                let normalized = key.lowercased().replacingOccurrences(of: "_", with: "")
                    .replacingOccurrences(of: "-", with: "")
                try probe.require(!forbidden.contains(normalized), "no private field at \(path).\(key)")
                if let child = object[key] {
                    try inspectPublicFields(child, path: "\(path).\(key)", forbidden: forbidden, probe: &probe)
                }
            }
        } else if let array = value as? [Any] {
            for (index, child) in array.enumerated() {
                try inspectPublicFields(child, path: "\(path)[\(index)]", forbidden: forbidden, probe: &probe)
            }
        }
    }

    static func main() throws {
        var probe = BackgroundRefreshProbe()
        do {
            try checkPolicy(&probe)
            try checkAbsoluteDates(&probe)
            try checkSnapshotValidity(&probe)
            try checkRoundTrips(&probe)
            try checkPublicSchema(&probe)
            print("native_background_refresh_selfcheck checks=\(probe.checks) passed=\(probe.passed) network=none simulator=false")
        } catch {
            print("native_background_refresh_selfcheck checks=\(probe.checks) passed=\(probe.passed) network=none simulator=false result=failed")
            throw error // Nonzero exit; a failed assertion must never look like a successful run.
        }
    }
}
