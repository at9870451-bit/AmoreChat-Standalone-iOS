import XCTest
@testable import AmoreChatStandalone

final class SidebarSnapshotTests: XCTestCase {
    private func calendar(_ zone: String = "UTC") -> Calendar {
        var result = Calendar(identifier: .gregorian)
        result.timeZone = TimeZone(identifier: zone)!
        return result
    }

    private func date(_ value: String) -> Date {
        ISO8601DateFormatter().date(from: value)!
    }

    private func ids(_ snapshot: SidebarSnapshot, in section: Int) -> [UUID] {
        snapshot.sections.first(where: { $0.id == section })?.items.map(\.id) ?? []
    }

    func testUnsortedRealSessionsRetainPinnedRecencyAndEveryBucket() {
        let now = date("2026-06-15T12:00:00Z")
        let pinnedOld = ChatSession(title: "pinned old", updatedAt: now.addingTimeInterval(-90 * 86400), isPinned: true)
        let pinnedNew = ChatSession(title: "pinned new", updatedAt: now.addingTimeInterval(-60), isPinned: true)
        let today = ChatSession(title: "today", updatedAt: now.addingTimeInterval(-120))
        let yesterday = ChatSession(title: "yesterday", updatedAt: now.addingTimeInterval(-86400))
        let week = ChatSession(title: "week", updatedAt: now.addingTimeInterval(-3 * 86400))
        let month = ChatSession(title: "month", updatedAt: now.addingTimeInterval(-10 * 86400))
        let older = ChatSession(title: "older", updatedAt: now.addingTimeInterval(-40 * 86400))
        let sessions = [older, week, today, pinnedOld, yesterday, month, pinnedNew]
        let snapshot = SidebarSnapshot.Cache().snapshot(for: sessions, now: now, calendar: calendar())
        XCTAssertEqual(snapshot.sections.map(\.id), [0, 1, 2, 3, 4, 5])
        XCTAssertEqual(ids(snapshot, in: 0), [pinnedNew.id, pinnedOld.id])
        for (bucket, session) in [(1, today), (2, yesterday), (3, week), (4, month), (5, older)] {
            XCTAssertEqual(ids(snapshot, in: bucket), [session.id])
        }
        XCTAssertEqual(snapshot.sections.flatMap(\.items).count, sessions.count)
    }

    func testEqualTimestampsKeepSourceOrderAndEmptyHistoryHasNoHeaders() {
        let now = date("2026-06-15T12:00:00Z")
        let sessions = (0..<12).map { ChatSession(title: "\($0)", updatedAt: now) }
        let cache = SidebarSnapshot.Cache()
        let snapshot = cache.snapshot(for: sessions, now: now, calendar: calendar())
        XCTAssertEqual(ids(snapshot, in: 1), sessions.map(\.id))
        XCTAssertTrue(cache.snapshot(for: [], now: now, calendar: calendar()).sections.isEmpty)
    }

    func testRepeatedBodyInputsAndMessageOnlyChangesDoNotRebuild() throws {
        let now = date("2026-06-15T12:00:00Z")
        var session = ChatSession(title: "metadata", updatedAt: now,
                                  messages: [ChatMessage(role: .assistant, content: "first")])
        let cache = SidebarSnapshot.Cache()
        let first = cache.snapshot(for: [session], now: now, calendar: calendar())
        for second in 1...20 {
            session.messages[0].content += " streaming"
            session.draft = "new draft \(second)"
            _ = cache.snapshot(for: [session], now: now.addingTimeInterval(Double(second)), calendar: calendar())
        }
        XCTAssertEqual(cache.rebuildCount, 1)
        XCTAssertEqual(first.sections.first?.items.first?.title, "metadata")
        let item = try XCTUnwrap(first.sections.first?.items.first)
        XCTAssertEqual(Set(Mirror(reflecting: item).children.compactMap(\.label)),
                       ["id", "title", "updatedAt", "isPinned"])
    }

    func testEveryActualMetadataFieldAndSessionMembershipInvalidate() {
        let now = date("2026-06-15T12:00:00Z")
        var session = ChatSession(title: "before", updatedAt: now)
        let cache = SidebarSnapshot.Cache()
        _ = cache.snapshot(for: [session], now: now, calendar: calendar())
        session.title = "after"
        var snapshot = cache.snapshot(for: [session], now: now, calendar: calendar())
        XCTAssertEqual(snapshot.sections.first?.items.first?.title, "after")
        session.updatedAt = now.addingTimeInterval(-10 * 86400)
        snapshot = cache.snapshot(for: [session], now: now, calendar: calendar())
        XCTAssertEqual(ids(snapshot, in: 4), [session.id])
        session.isPinned = true
        snapshot = cache.snapshot(for: [session], now: now, calendar: calendar())
        XCTAssertEqual(ids(snapshot, in: 0), [session.id])
        let replacement = ChatSession(title: session.title, updatedAt: session.updatedAt, isPinned: true)
        snapshot = cache.snapshot(for: [replacement], now: now, calendar: calendar())
        XCTAssertEqual(ids(snapshot, in: 0), [replacement.id])
        snapshot = cache.snapshot(for: [replacement, session], now: now, calendar: calendar())
        XCTAssertEqual(ids(snapshot, in: 0), [replacement.id, session.id])
        snapshot = cache.snapshot(for: [session, replacement], now: now, calendar: calendar())
        XCTAssertEqual(ids(snapshot, in: 0), [session.id, replacement.id])
        XCTAssertTrue(cache.snapshot(for: [], now: now, calendar: calendar()).sections.isEmpty)
        XCTAssertEqual(cache.rebuildCount, 8)
    }

    func testMidnightAndDaylightSavingUseCalendarDays() {
        let cal = calendar("America/Los_Angeles")
        let now = date("2026-03-08T08:00:00Z") // DST-start day, local midnight.
        let session = ChatSession(updatedAt: now.addingTimeInterval(60))
        let cache = SidebarSnapshot.Cache()
        var snapshot = cache.snapshot(for: [session], now: now, calendar: cal)
        let midnight = date("2026-03-09T07:00:00Z")
        XCTAssertEqual(snapshot.nextRefresh, midnight)
        XCTAssertEqual(snapshot.nextRefresh.timeIntervalSince(now), 23 * 3600)
        XCTAssertEqual(ids(snapshot, in: 1), [session.id])
        snapshot = cache.snapshot(for: [session], now: midnight, calendar: cal)
        XCTAssertEqual(ids(snapshot, in: 2), [session.id])
        XCTAssertEqual(cache.rebuildCount, 2)
        let previous = ChatSession(updatedAt: date("2026-03-08T08:30:00Z"))
        let afterDST = date("2026-03-09T07:30:00Z")
        XCTAssertEqual(ids(cache.snapshot(for: [previous], now: afterDST, calendar: cal), in: 2), [previous.id])
    }

    func testRollingSevenAndThirtyDayThresholdsAreStrictAndRefreshWithoutEdits() {
        let now = date("2026-06-15T12:00:00Z")
        for (days, before, after) in [(7.0, 3, 4), (30.0, 4, 5)] {
            let session = ChatSession(updatedAt: now.addingTimeInterval(-days * 86400 + 10))
            let cache = SidebarSnapshot.Cache()
            let first = cache.snapshot(for: [session], now: now, calendar: calendar())
            XCTAssertEqual(ids(first, in: before), [session.id])
            XCTAssertEqual(first.nextRefresh, now.addingTimeInterval(10))
            let next = cache.snapshot(for: [session], now: first.nextRefresh, calendar: calendar())
            XCTAssertEqual(ids(next, in: after), [session.id])
            XCTAssertEqual(cache.rebuildCount, 2)
        }
    }

    func testTimezoneCalendarAndClockRollbackInvalidateEvenWithIdenticalSessions() {
        let now = date("2026-06-15T01:00:00Z")
        let session = ChatSession(updatedAt: date("2026-06-14T23:00:00Z"))
        let cache = SidebarSnapshot.Cache()
        XCTAssertEqual(ids(cache.snapshot(for: [session], now: now, calendar: calendar()), in: 2), [session.id])
        let tokyo = calendar("Asia/Tokyo")
        XCTAssertEqual(ids(cache.snapshot(for: [session], now: now, calendar: tokyo), in: 1), [session.id])
        let rollback = now.addingTimeInterval(-60)
        XCTAssertEqual(cache.snapshot(for: [session], now: rollback, calendar: tokyo).generatedAt, rollback)
        var otherCalendar = Calendar(identifier: .buddhist)
        otherCalendar.timeZone = tokyo.timeZone
        _ = cache.snapshot(for: [session], now: rollback, calendar: otherCalendar)
        XCTAssertEqual(cache.rebuildCount, 4)
    }

    func testTodayYesterdayBoundariesAndFutureImportedDatesMatchExistingRules() {
        let now = date("2026-06-15T12:00:00Z")
        let today = ChatSession(updatedAt: date("2026-06-15T00:00:00Z"))
        let yesterday = ChatSession(updatedAt: date("2026-06-14T00:00:00Z"))
        let future = ChatSession(updatedAt: date("2026-06-16T01:00:00Z"))
        let cache = SidebarSnapshot.Cache()
        var snapshot = cache.snapshot(for: [yesterday, future, today], now: now, calendar: calendar())
        XCTAssertEqual(ids(snapshot, in: 1), [today.id])
        XCTAssertEqual(ids(snapshot, in: 2), [yesterday.id])
        XCTAssertEqual(ids(snapshot, in: 3), [future.id])
        snapshot = cache.snapshot(for: [future], now: date("2026-06-16T00:00:00Z"), calendar: calendar())
        XCTAssertEqual(ids(snapshot, in: 1), [future.id])
    }
}
