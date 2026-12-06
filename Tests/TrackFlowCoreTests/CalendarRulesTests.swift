import Foundation
import Testing
@testable import TrackFlowCore

@Suite struct CalendarRulesTests {
    let cal = Fixtures.tokyo
    let window = WorkWindow(startHour: 21, endHour: 24)   // 3 hours, blocked when ≥ 1.5 h is taken

    func ev(_ s: String, _ e: String, allDay: Bool = false, busy: Bool = true) -> CalendarEvent {
        CalendarEvent(start: Fixtures.day(s), end: Fixtures.day(e), isAllDay: allDay, isBusy: busy)
    }

    @Test func blocksDaysWhoseWorkWindowIsMostlyTaken() {
        let events = [
            ev("2026-10-13 20:00", "2026-10-13 23:00"),            // 2 h inside 21–24 → blocked
            ev("2026-10-14 21:00", "2026-10-14 22:00"),            // 1 h → free
            ev("2026-10-15 10:00", "2026-10-15 18:00"),            // daytime → free
            ev("2026-10-16 00:00", "2026-10-17 00:00", allDay: true),                // busy all-day → blocked
            ev("2026-10-18 00:00", "2026-10-19 00:00", allDay: true, busy: false),   // holiday/birthday (free) → not blocked
            ev("2026-10-19 21:00", "2026-10-19 22:00"), ev("2026-10-19 22:00", "2026-10-19 23:00"), // 2 × 1 h → blocked
        ]
        let blocked = CalendarRules.blockedDays(events: events, window: window, calendar: cal)
        #expect(blocked == [Fixtures.day("2026-10-13 00:00"), Fixtures.day("2026-10-16 00:00"), Fixtures.day("2026-10-19 00:00")])
    }

    @Test func multiDayAllDayEventBlocksEveryDay() {
        let blocked = CalendarRules.blockedDays(events: [ev("2026-10-20 00:00", "2026-10-23 00:00", allDay: true)], window: window, calendar: cal)
        #expect(blocked.count == 3)
    }

    @Test func eventTitleAndNotes() {
        let block = ScheduleBlock(date: Fixtures.day("2026-10-13 00:00"), stage: .mix, targetScore: 62, taskIDs: [1], overDeadline: false)
        let task = TaskItem(id: 1, projectID: 1, title: "ボーカルのEQ", stage: .mix, done: false, source: .manual, createdAt: Date())
        let e = CalendarRules.event(for: block, project: "vocadeath01", tasks: [task], window: window, calendar: cal)
        #expect(e.title == "🎵 vocadeath01：ミックス（→62点）")
        #expect(e.notes.contains("ボーカルのEQ"))
        #expect(e.start == Fixtures.day("2026-10-13 21:00"))
        #expect(e.end == Fixtures.day("2026-10-14 00:00"))
    }

    @Test func syncPlanCreatesUpdatesAndDeletes() {
        let d1 = Fixtures.day("2026-10-13 00:00"), d2 = Fixtures.day("2026-10-14 00:00"), d3 = Fixtures.day("2026-10-15 00:00")
        let plan = CalendarRules.syncPlan(wanted: [d1, d2], existing: [d2: "E2", d3: "E3"], today: d1)
        #expect(plan.create == [d1])
        #expect(plan.update == [d2: "E2"])
        #expect(plan.delete == ["E3"])
        // Past events are left alone.
        let later = CalendarRules.syncPlan(wanted: [d3], existing: [d1: "E1", d3: "E3"], today: d2)
        #expect(later.delete.isEmpty)
    }
}

@Suite struct SchedulerBlockedDatesTests {
    @Test func blockedDatesAreSkipped() {
        let cal = Fixtures.tokyo
        let blocked: Set<Date> = [Fixtures.day("2026-10-12 00:00"), Fixtures.day("2026-10-13 00:00")]
        let plan = Scheduler.plan(ScheduleInput(currentScore: 80, deadline: Fixtures.day("2026-10-14"), now: Fixtures.day("2026-10-12 09:00"),
                                                velocityPerActiveDay: 10, workWeekdays: Set(1...7), tasks: [], blockedDates: blocked), calendar: cal)
        #expect(cal.isDate(plan.blocks[0].date, inSameDayAs: Fixtures.day("2026-10-14")))
        #expect(plan.availableDays == 1)
        #expect(!plan.feasible)
    }
}

/// X2 (second review): recovering an event whose identifier changed must not grab another session's event.
@Suite struct OwnEventRecoveryTests {
    @Test func reusesOnlyAnUnassignedEventAtTheSameStart() {
        let at20 = Fixtures.day("2026-10-14 20:00"), at22 = Fixtures.day("2026-10-14 22:00")
        let events = [CalendarRules.OwnEvent(id: "e1", title: "TrackFlow：A：ミックス（→60点）", start: at20),
                      CalendarRules.OwnEvent(id: "e2", title: "TrackFlow：A：ミックス（→70点）", start: at22),
                      CalendarRules.OwnEvent(id: "x", title: "TrackFlow：B：ミックス（→10点）", start: at22)]
        // A new session at 22:00 while e1 (20:00) is already assigned: only e2 qualifies.
        #expect(CalendarRules.ownEventToReuse(events, prefix: "TrackFlow：A：", start: at22, excluding: ["e1"]) == "e2")
        // e2 already assigned in this pass: nothing to reuse, a new event is created.
        #expect(CalendarRules.ownEventToReuse(events, prefix: "TrackFlow：A：", start: at22, excluding: ["e1", "e2"]) == nil)
        // A different start on the same day is never taken.
        #expect(CalendarRules.ownEventToReuse(events, prefix: "TrackFlow：A：", start: Fixtures.day("2026-10-14 21:00"), excluding: []) == nil)
    }
}
