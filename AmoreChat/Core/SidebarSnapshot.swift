import Foundation

/// Sidebar-only metadata. Never retains message bodies, drafts or attachments.
struct SidebarSnapshot {
    struct Item: Identifiable, Equatable {
        let id: UUID
        let title: String
        let updatedAt: Date
        let isPinned: Bool

        init(_ session: ChatSession) {
            id = session.id
            title = session.title
            updatedAt = session.updatedAt
            isPinned = session.isPinned
        }
    }

    struct Section: Identifiable {
        let id: Int
        let items: [Item]
    }

    static let titles = ["置顶", "今天", "昨天", "7 天内", "30 天内", "更早"]
    let sections: [Section]
    let generatedAt: Date
    let nextRefresh: Date

    init(items: [Item], now: Date, calendar: Calendar) {
        generatedAt = now
        // Calendar days handle DST; the older buckets intentionally retain the
        // existing rolling 7/30 * 86400 second semantics, not calendar-day counts.
        let today = calendar.dateInterval(of: .day, for: now)
        let yesterday = calendar.date(byAdding: .day, value: -1, to: now)
            .flatMap { calendar.dateInterval(of: .day, for: $0) }
        var refresh = today?.end ?? now.addingTimeInterval(60)
        var buckets = Array(repeating: [Item](), count: Self.titles.count)
        let ordered = items.sorted {
            if $0.isPinned != $1.isPinned { return $0.isPinned }
            return $0.updatedAt > $1.updatedAt
        }
        for item in ordered {
            let bucket: Int
            if item.isPinned {
                bucket = 0
            } else if let today, item.updatedAt >= today.start, item.updatedAt < today.end {
                bucket = 1
            } else if let yesterday, item.updatedAt >= yesterday.start, item.updatedAt < yesterday.end {
                bucket = 2
            } else {
                let age = now.timeIntervalSince(item.updatedAt)
                bucket = age < 7 * 86400 ? 3 : (age < 30 * 86400 ? 4 : 5)
            }
            buckets[bucket].append(item)
            if !item.isPinned {
                for days in [7.0, 30.0] {
                    let boundary = item.updatedAt.addingTimeInterval(days * 86400)
                    if boundary > now { refresh = min(refresh, boundary) }
                }
            }
        }
        sections = buckets.indices.compactMap { index in
            buckets[index].isEmpty ? nil : Section(id: index, items: buckets[index])
        }
        nextRefresh = refresh
    }

    /// One view-lifetime entry, keyed by exact metadata/order and calendar, not
    /// a hash or full ChatSession equality. Body reevaluation still costs O(n)
    /// metadata extraction, but unchanged metadata never sorts or groups again.
    final class Cache {
        private var source: [Item] = []
        private var sourceCalendar: Calendar?
        private var value: SidebarSnapshot?
        private(set) var rebuildCount = 0

        func snapshot(for sessions: [ChatSession], now: Date, calendar: Calendar) -> SidebarSnapshot {
            let items = sessions.map(Item.init)
            if let value, source == items, sourceCalendar == calendar,
               now >= value.generatedAt, now < value.nextRefresh {
                return value
            }
            let result = SidebarSnapshot(items: items, now: now, calendar: calendar)
            source = items
            sourceCalendar = calendar
            value = result
            rebuildCount += 1
            return result
        }
    }
}
