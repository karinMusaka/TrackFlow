import Foundation
import Testing
@testable import TrackFlowCore

/// One app reload plans every project against a year of calendar events on the main thread.
/// With ~600 events and ~20 projects this took about 9 s in the app (UI frozen); it must stay well under a second.
@Suite(.serialized) struct PlannerPerformanceTests {
    let cal = Fixtures.tokyo

    /// A year shaped like the user's real calendars: weekday meetings, a daily lunch block, timed out-of-office
    /// entries (Google sends 不在 as 0:00–24:00), all-day holidays (free) and a few evening events.
    func yearOfEvents(from start: Date) -> [CalendarEvent] {
        var out: [CalendarEvent] = []
        for i in 0..<365 {
            let d = cal.date(byAdding: .day, value: i, to: start)!
            let wd = cal.component(.weekday, from: d)
            let at = { (h: Double) in d.addingTimeInterval(h * 3600) }
            out.append(CalendarEvent(start: at(13), end: at(14), isAllDay: false, isBusy: true, title: "🔁ランチ", calendar: "Work"))
            if (2...6).contains(wd) && i % 3 == 0 {
                out.append(CalendarEvent(start: at(15), end: at(16), isAllDay: false, isBusy: true, title: "定例ミーティング", calendar: "Work"))
            }
            if i % 23 == 0 {
                out.append(CalendarEvent(start: at(0), end: at(24), isAllDay: false, isBusy: true, title: "不在 / 有給", calendar: "Work"))
            }
            if i % 31 == 0 {
                out.append(CalendarEvent(start: at(0), end: at(24), isAllDay: true, isBusy: false, title: "祝日", calendar: "日本の祝日"))
            }
            if i % 9 == 0 {
                out.append(CalendarEvent(start: at(18), end: at(21), isAllDay: false, isBusy: true, title: "総会", calendar: "Work"))
            }
        }
        return out
    }

    @Test func reloadSizedPlanningIsFast() {
        let now = Fixtures.day("2026-10-12 09:00")
        let events = yearOfEvents(from: cal.startOfDay(for: now))
        #expect(events.count > 500)
        // Behind schedule (deadline too close) is the slowest case: capacity is recomputed for each adjustment.
        let input = PlannerInput(currentScore: 10, deadline: Fixtures.day("2026-11-10 00:00"), now: now, pointsPerHour: 0.6,
                                 workWeekdays: Set(1...7), tasks: [], events: events, skippedDays: [], settings: PlannerSettings(), beastUntil: nil)
        let clock = ContinuousClock()
        var sessions = 0
        let elapsed = clock.measure {
            for _ in 0..<20 { sessions += Planner.plan(input, calendar: cal).sessions.count }
        }
        #expect(sessions > 0)
        // ~140 ms in a debug build on this Mac (27.6 s before the fix); the limit leaves room for a loaded machine.
        #expect(elapsed < .milliseconds(500), "20 projects took \(elapsed)")
    }
}

/// reload() needs every project's prior velocity; computing them all from one read must give the same numbers.
@Suite struct PriorVelocityBatchTests {
    @Test func batchMatchesPerProject() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("tf-\(UUID().uuidString).sqlite")
        let store = try Store(path: url.path)
        var ids: [Int64] = []
        // Five projects with different daily gains; one too short to count.
        for (n, perDay) in [(1, 3.0), (2, 5.0), (3, 8.0), (4, 2.0), (5, 6.0)] {
            let pid = try store.upsertProject(path: "/x/P\(n) Project", name: "P\(n)", root: "/x")
            ids.append(pid)
            let days = n == 4 ? 2 : 6
            for d in 0..<days {
                try store.insertSnapshot(projectID: pid, filePath: "/x/P\(n) Project/P\(n).als",
                                         takenAt: Fixtures.day("2026-09-0\(d + 1) 22:00"), sha256: "\(n)-\(d)", source: .live,
                                         metrics: ALSMetrics(), score: Double(d) * perDay, stage: .sketch)
            }
        }
        let batch = try Analyzer.priorVelocities(store: store, projectIDs: ids, calendar: Fixtures.tokyo)
        for id in ids {
            let single = try Analyzer.priorVelocity(store: store, excluding: id, calendar: Fixtures.tokyo)
            #expect(batch[id] == single, "project \(id)")
        }
        #expect(batch.values.contains { $0 != nil })
    }
}
