import Foundation

/// Evening work slot used both for writing work events and for reading busy days. `endHour` may exceed 24 (past midnight).
public struct WorkWindow: Codable, Equatable, Sendable {
    public var startHour: Int
    public var endHour: Int
    public init(startHour: Int, endHour: Int) { self.startHour = startHour; self.endHour = endHour }
    public var hours: Double { Double(endHour - startHour) }
}

/// Calendar event as TrackFlow needs it (EventKit-free so the rules are testable).
public struct CalendarEvent: Equatable, Sendable {
    public var start: Date
    public var end: Date
    public var isAllDay: Bool { didSet { classify() } }
    /// EventKit availability: holidays/birthdays are all-day but "free" and must not block a day.
    public var isBusy: Bool
    /// Display only ("予定" rows in the schedule).
    public var title: String { didSet { classify() } }
    /// Title of the calendar the event belongs to (holiday calendars mark days off).
    public var calendar: String { didSet { classify() } }
    /// Out-of-office from a work calendar (Google sends these as timed busy events). Never a commitment by itself.
    public private(set) var isAbsence = false
    /// An all-day holiday or leave: no commute that day, and it frees the day rather than blocking it.
    public private(set) var isDayOff = false

    public init(start: Date, end: Date, isAllDay: Bool, isBusy: Bool, title: String = "", calendar: String = "") {
        self.start = start; self.end = end; self.isAllDay = isAllDay; self.isBusy = isBusy; self.title = title; self.calendar = calendar
        classify()
    }

    static let holidayWords = ["祝日", "休日", "振替"]
    static let absenceWords = ["不在", "有給", "有休", "休暇", "Holiday", "Out of office", "Vacation", "OOO"]

    // The planner asks these for every event on every day of a year, for every project; the word search runs once here.
    private mutating func classify() {
        isAbsence = Self.absenceWords.contains { title.localizedCaseInsensitiveContains($0) }
        let text = title + " " + calendar
        isDayOff = isAllDay && (isAbsence || Self.holidayWords.contains { text.localizedCaseInsensitiveContains($0) })
    }
}

public struct WorkEvent: Equatable, Sendable {
    public var title: String
    public var notes: String
    public var start: Date
    public var end: Date
    public init(title: String, notes: String, start: Date, end: Date) {
        self.title = title; self.notes = notes; self.start = start; self.end = end
    }
}

public struct CalendarSyncPlan: Equatable, Sendable {
    public var create: [Date]
    public var update: [Date: String]
    public var delete: [String]
}

public enum CalendarRules {
    public struct OwnEvent: Sendable {
        public var id: String
        public var title: String
        public var start: Date
        public init(id: String, title: String, start: Date) { self.id = id; self.title = title; self.start = start }
    }

    /// An event TrackFlow wrote earlier whose identifier changed after a server sync: same project, same start, and not
    /// already assigned to another session (several sessions can share a day).
    public static func ownEventToReuse(_ events: [OwnEvent], prefix: String, start: Date, excluding: Set<String>) -> String? {
        events.first { $0.title.hasPrefix(prefix) && $0.start == start && !excluding.contains($0.id) }?.id
    }

    /// A day is blocked when a busy all-day event covers it, or busy timed events take at least half of the work window.
    public static func blockedDays(events: [CalendarEvent], window: WorkWindow, calendar: Calendar) -> Set<Date> {
        var blocked = Set<Date>()
        var taken: [Date: TimeInterval] = [:]
        for e in events where e.isBusy && e.end > e.start {
            var day = calendar.startOfDay(for: e.isAllDay ? e.start : e.start.addingTimeInterval(-Double(max(0, window.endHour - 24)) * 3600))
            while day < e.end {
                if e.isAllDay {
                    blocked.insert(day)
                } else {
                    let ws = day.addingTimeInterval(Double(window.startHour) * 3600)
                    let we = day.addingTimeInterval(Double(window.endHour) * 3600)
                    let overlap = min(we, e.end).timeIntervalSince(max(ws, e.start))
                    if overlap > 0 { taken[day, default: 0] += overlap }
                }
                day = calendar.date(byAdding: .day, value: 1, to: day)!
            }
        }
        for (day, secs) in taken where secs >= window.hours * 3600 / 2 { blocked.insert(day) }
        return blocked
    }

    public static func event(for block: ScheduleBlock, project: String, tasks: [TaskItem], window: WorkWindow, calendar: Calendar) -> WorkEvent {
        let day = calendar.startOfDay(for: block.date)
        let names = block.taskIDs.compactMap { id in tasks.first { $0.id == id }?.title }
        var notes = L("TrackFlow の作業予定（\(block.stage.label)・目標 \(Int(block.targetScore.rounded())) 点）", "TrackFlow work session (\(block.stage.label), target \(Int(block.targetScore.rounded())) points)")
        if !names.isEmpty { notes += "\n" + names.map { "・\($0)" }.joined(separator: "\n") }
        return WorkEvent(title: L("🎵 \(project)：\(block.stage.label)（→\(Int(block.targetScore.rounded()))点）", "🎵 \(project)：\(block.stage.label) (→\(Int(block.targetScore.rounded())) pts)"), notes: notes,
                         start: day.addingTimeInterval(Double(window.startHour) * 3600),
                         end: day.addingTimeInterval(Double(window.endHour) * 3600))
    }

    public struct SessionSync: Equatable, Sendable {
        public struct Move: Equatable, Sendable { public var id: String; public var from: Date; public var to: Date }
        public var create: [Date]
        public var update: [Move]
        public var delete: [String]
    }

    /// Diff between planned session starts and events TrackFlow wrote before. Sessions on the same work day reuse the
    /// existing events in time order (a time change is an update, never delete+create). Events that already started are left alone.
    public static func syncSessions(wanted: [Date], existing: [Date: String], now: Date, calendar: Calendar) -> SessionSync {
        func day(_ d: Date) -> Date { Pacemaker.workDay(d, calendar: calendar) }
        let future = existing.filter { $0.key >= now }
        let wantedByDay = Dictionary(grouping: wanted.filter { $0 >= now }, by: day)
        let existingByDay = Dictionary(grouping: future, by: { day($0.key) })
        var out = SessionSync(create: [], update: [], delete: [])
        for d in Set(wantedByDay.keys).union(existingByDay.keys).sorted() {
            let w = (wantedByDay[d] ?? []).sorted()
            let e = (existingByDay[d] ?? []).sorted { $0.key < $1.key }
            for (i, start) in w.enumerated() {
                if i < e.count { out.update.append(.init(id: e[i].value, from: e[i].key, to: start)) } else { out.create.append(start) }
            }
            if e.count > w.count { out.delete += e[w.count...].map(\.value) }
        }
        return out
    }

    /// The start → event-ID table after applying `sync`. Computed as a whole: applying moves one by one loses an event
    /// whenever one session's new start equals another's old start (a one-slot shift on the same day).
    public static func mapping(existing: [Date: String], sync: SessionSync, updated: [Date: String], created: [Date: String]) -> [Date: String] {
        let deleted = Set(sync.delete)
        var out = existing.filter { e in !sync.update.contains { $0.from == e.key } && !deleted.contains(e.value) }
        out.merge(updated) { _, new in new }
        out.merge(created) { _, new in new }
        return out
    }

    /// Diff between the schedule's dates and the events TrackFlow wrote before. Past events are never touched.
    public static func syncPlan(wanted: Set<Date>, existing: [Date: String], today: Date) -> CalendarSyncPlan {
        let future = wanted.filter { $0 >= today }
        return CalendarSyncPlan(create: future.filter { existing[$0] == nil }.sorted(),
                                update: existing.filter { future.contains($0.key) },
                                delete: existing.filter { $0.key >= today && !future.contains($0.key) }.map(\.value).sorted())
    }
}
