import Foundation
import XCTest
@testable import AmoreChatStandalone

/// Synthetic policy/DTO tests only. No BGTaskScheduler, networking, accounts, or CDN state.
final class BackgroundRefreshPolicyTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_700_000_000)
    private let origin = URL(string: "https://refresh-fixture.invalid")!

    private func config(adEnabled: Bool = true) -> BackendPublicConfig {
        BackendPublicConfig(
            signupTokenBonus: 1_234_567, inviteTokenBonus: 7_654_321,
            maxUploadBytes: 10_485_761, maxImageBytes: 3_145_729,
            maxHistoryMessages: 321, maxHistoryChars: 654_321, maxConversations: 98,
            adEnabled: adEnabled, adTitle: "合成公共公告",
            adLink: "https://refresh-fixture.invalid/ad",
            adImageUrl: "https://refresh-fixture.invalid/image.png"
        )
    }

    private func snapshot(fetchedAt: Date? = nil, storedOrigin: String? = nil,
                          adEnabled: Bool = true) -> BackgroundRefreshSnapshot {
        BackgroundRefreshSnapshot(origin: storedOrigin ?? origin.absoluteString,
                                  fetchedAt: fetchedAt ?? now,
                                  publicConfig: config(adEnabled: adEnabled))
    }

    private func requireSendable<Value: Sendable>(_ value: Value) {}

    func testConstantsMatchSystemRefreshContract() {
        XCTAssertEqual(BackgroundRefreshPolicy.taskIdentifier, "app.amorechat.standalone.refresh")
        XCTAssertEqual(BackgroundRefreshPolicy.minimumInterval, 900)
        XCTAssertEqual(BackgroundRefreshPolicy.refreshTimeout, 20)
        XCTAssertEqual(BackgroundRefreshPolicy.maximumAge, 604_800)
        XCTAssertLessThan(BackgroundRefreshPolicy.refreshTimeout, BackgroundRefreshPolicy.minimumInterval)
        requireSendable(snapshot())
    }

    func testCanScheduleExhaustiveTruthTable() {
        for enabled in [false, true] {
            for available in [false, true] {
                for testMode in [false, true] {
                    XCTAssertEqual(
                        BackgroundRefreshPolicy.canSchedule(isEnabled: enabled,
                            isSystemAvailable: available, isTestMode: testMode),
                        enabled && available && !testMode,
                        "enabled=\(enabled) available=\(available) testMode=\(testMode)"
                    )
                }
            }
        }
    }

    func testEarliestBeginDateAddsExactlyFifteenMinutes() {
        let dates = [Date(timeIntervalSince1970: 0), now,
                     Date(timeIntervalSinceReferenceDate: -1), .distantPast, .distantFuture]
        for date in dates {
            let result = BackgroundRefreshPolicy.earliestBeginDate(now: date)
            XCTAssertEqual(result.timeIntervalSince(date), 900, accuracy: 0.000_001)
            XCTAssertGreaterThan(result, date.addingTimeInterval(899.999))
            XCTAssertLessThan(result, date.addingTimeInterval(900.001))
            XCTAssertEqual(BackgroundRefreshPolicy.earliestBeginDate(now: date), result)
        }
    }

    func testDatesAreAbsoluteAcrossTimeZonesDSTLeapDayAndYearBoundary() throws {
        let formatter = ISO8601DateFormatter()
        let cases = [
            ("2024-03-10T01:55:00-08:00", "2024-03-10T09:55:00Z", "2024-03-10T03:10:00-07:00"),
            ("2024-11-03T01:55:00-07:00", "2024-11-03T08:55:00Z", "2024-11-03T01:10:00-08:00"),
            ("2024-02-29T23:55:00+08:00", "2024-02-29T15:55:00Z", "2024-03-01T00:10:00+08:00"),
            ("2024-12-31T23:55:00Z", "2025-01-01T07:55:00+08:00", "2025-01-01T00:10:00Z")
        ]
        for (local, sameInstant, expected) in cases {
            let date = try XCTUnwrap(formatter.date(from: local))
            let equivalent = try XCTUnwrap(formatter.date(from: sameInstant))
            let next = try XCTUnwrap(formatter.date(from: expected))
            XCTAssertEqual(date, equivalent)
            XCTAssertEqual(BackgroundRefreshPolicy.earliestBeginDate(now: date), next)
            XCTAssertEqual(BackgroundRefreshPolicy.earliestBeginDate(now: equivalent), next)
            XCTAssertTrue(snapshot(fetchedAt: date).isUsable(origin: origin, now: equivalent))
        }
    }

    func testSnapshotAgeAndFutureSkewInclusiveBoundaries() {
        // Literal contract limits avoid deriving expected answers from production constants.
        let cases: [(TimeInterval, Bool)] = [
            (-604_800.001, false), (-604_800, true), (-604_799.999, true),
            (-1, true), (0, true), (299.999, true), (300, true), (300.001, false)
        ]
        for (offset, expected) in cases {
            XCTAssertEqual(snapshot(fetchedAt: now.addingTimeInterval(offset))
                .isUsable(origin: origin, now: now), expected, "fetchedAt offset=\(offset)")
        }
        let cached = snapshot()
        XCTAssertTrue(cached.isUsable(origin: origin, now: now.addingTimeInterval(604_800)))
        XCTAssertFalse(cached.isUsable(origin: origin, now: now.addingTimeInterval(604_800.001)))
    }

    func testSnapshotOriginRequiresExactAbsoluteStringNotHostOrPrefixMatch() throws {
        XCTAssertTrue(snapshot().isUsable(origin: origin, now: now))
        let mismatches = [
            "", "https://other-fixture.invalid", "http://refresh-fixture.invalid",
            "https://refresh-fixture.invalid:443", "https://refresh-fixture.invalid/",
            "https://REFRESH-fixture.invalid", "https://refresh-fixture.invalid/api",
            "https://refresh-fixture.invalid?source=synthetic", "https://refresh-fixture.invalid#fragment",
            "https://refresh-fixture.invalid.evil.invalid"
        ]
        for storedOrigin in mismatches {
            XCTAssertFalse(snapshot(storedOrigin: storedOrigin).isUsable(origin: origin, now: now), storedOrigin)
        }
        let otherOrigin = try XCTUnwrap(URL(string: "https://other-fixture.invalid"))
        XCTAssertFalse(snapshot().isUsable(origin: otherOrigin, now: now))
        XCTAssertTrue(snapshot(storedOrigin: otherOrigin.absoluteString).isUsable(origin: otherOrigin, now: now))
    }

    func testSnapshotRejectsNonFiniteAndExtremeFetchedAtDates() {
        let cases: [(String, Date)] = [
            ("NaN", Date(timeIntervalSinceReferenceDate: .nan)),
            ("positive infinity", Date(timeIntervalSinceReferenceDate: .infinity)),
            ("negative infinity", Date(timeIntervalSinceReferenceDate: -Double.infinity)),
            ("finite extreme future", Date(timeIntervalSinceReferenceDate: .greatestFiniteMagnitude)),
            ("finite extreme past", Date(timeIntervalSinceReferenceDate: -Double.greatestFiniteMagnitude)),
            ("distant future", .distantFuture), ("distant past", .distantPast)
        ]
        for (label, date) in cases {
            // Do not format invalid Date values: some Foundation date formatters trap on them.
            XCTAssertFalse(snapshot(fetchedAt: date).isUsable(origin: origin, now: now), label)
        }
    }

    func testSnapshotRejectsInvalidNowEvenWhenBothDatesAreInvalid() {
        for value in [Double.nan, Double.infinity, -Double.infinity] {
            let invalid = Date(timeIntervalSinceReferenceDate: value)
            XCTAssertFalse(snapshot().isUsable(origin: origin, now: invalid))
            XCTAssertFalse(snapshot(fetchedAt: invalid).isUsable(origin: origin, now: invalid))
        }
    }

    func testSnapshotCodableRoundTripPreservesEveryPublicConfigField() throws {
        let strategies: [(JSONEncoder.DateEncodingStrategy, JSONDecoder.DateDecodingStrategy)] = [
            (.deferredToDate, .deferredToDate),
            (.millisecondsSince1970, .millisecondsSince1970), (.iso8601, .iso8601)
        ]
        for adEnabled in [false, true] {
            for (encoding, decoding) in strategies {
                let original = snapshot(adEnabled: adEnabled)
                let encoder = JSONEncoder()
                encoder.dateEncodingStrategy = encoding
                let decoder = JSONDecoder()
                decoder.dateDecodingStrategy = decoding
                let bytes = try encoder.encode(original)
                let restored = try decoder.decode(BackgroundRefreshSnapshot.self, from: bytes)
                XCTAssertEqual(restored.origin, original.origin)
                XCTAssertEqual(restored.fetchedAt, original.fetchedAt)
                XCTAssertEqual(restored.publicConfig, original.publicConfig)
                XCTAssertTrue(restored.isUsable(origin: origin, now: now))
            }
        }
    }

    func testSnapshotJSONContainsOnlyPublicSchemaAndNoAccountKeyOrChatFields() throws {
        let bytes = try JSONEncoder().encode(snapshot())
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        XCTAssertEqual(Set(root.keys), Set(["origin", "fetchedAt", "publicConfig"]))
        let publicObject = try XCTUnwrap(root["publicConfig"] as? [String: Any])
        let expectedKeys: Set<String> = [
            "signupTokenBonus", "inviteTokenBonus", "maxUploadBytes", "maxImageBytes",
            "maxHistoryMessages", "maxHistoryChars", "maxConversations", "adEnabled",
            "adTitle", "adLink", "adImageUrl"
        ]
        XCTAssertEqual(Set(publicObject.keys), expectedKeys)
        let expectedBytes = try JSONEncoder().encode(config())
        let expectedObject = try XCTUnwrap(JSONSerialization.jsonObject(with: expectedBytes) as? [String: Any])
        XCTAssertTrue(NSDictionary(dictionary: publicObject).isEqual(to: expectedObject))
        // Public signup/invite bonus counters are not authentication tokens.
        let forbidden: Set<String> = [
            "account", "accounts", "user", "users", "userid", "username", "email",
            "password", "credentials", "authorization", "cookie", "cookies", "token",
            "accesstoken", "refreshtoken", "idtoken", "apikey", "key", "secret",
            "session", "sessions", "chat", "chats", "messages", "conversation",
            "conversations", "history", "content", "reasoning", "prompt", "models"
        ]
        func inspect(_ value: Any, path: String) {
            if let object = value as? [String: Any] {
                for (key, child) in object {
                    let normalized = key.lowercased().replacingOccurrences(of: "_", with: "")
                        .replacingOccurrences(of: "-", with: "")
                    XCTAssertFalse(forbidden.contains(normalized), "Private field at \(path).\(key)")
                    inspect(child, path: "\(path).\(key)")
                }
            } else if let array = value as? [Any] {
                for (index, child) in array.enumerated() { inspect(child, path: "\(path)[\(index)]") }
            }
        }
        inspect(root, path: "snapshot")
    }
}
