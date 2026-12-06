import Foundation
import Testing
@testable import TrackFlowCore

@Suite struct AvailabilityTests {
    let cal = Fixtures.tokyo

    func ev(_ s: String, _ e: String, allDay: Bool = false, busy: Bool = true) -> CalendarEvent {
        CalendarEvent(start: Fixtures.day(s), end: Fixtures.day(e), isAllDay: allDay, isBusy: busy)
    }

    @Test func freeSlotsAvoidEventsWithBuffer() {
        // Active 10:00–24:00, event 18:00–20:00 with 15 min buffer → 10:00–17:45 and 20:15–24:00.
        let slots = Availability.freeSlots(day: Fixtures.day("2026-10-13 00:00"), events: [ev("2026-10-13 18:00", "2026-10-13 20:00")],
                                           activeStartHour: 10, latestEndHour: 24, bufferMinutes: 15, minFreeMinutes: 60,
                                           notBefore: nil, calendar: cal)
        #expect(slots.map { $0.start } == [Fixtures.day("2026-10-13 10:00"), Fixtures.day("2026-10-13 20:15")])
        #expect(slots.map { $0.end } == [Fixtures.day("2026-10-13 17:45"), Fixtures.day("2026-10-14 00:00")])
    }

    @Test func shortGapsAreDropped() {
        // Two events leave a 40-minute gap → dropped with minFree 60.
        let slots = Availability.freeSlots(day: Fixtures.day("2026-10-13 00:00"),
                                           events: [ev("2026-10-13 10:00", "2026-10-13 21:00"), ev("2026-10-13 21:40", "2026-10-14 00:00")],
                                           activeStartHour: 10, latestEndHour: 24, bufferMinutes: 0, minFreeMinutes: 60, notBefore: nil, calendar: cal)
        #expect(slots.isEmpty)
    }

    @Test func busyAllDayBlocksButFreeAllDayDoesNot() {
        let day = Fixtures.day("2026-10-13 00:00")
        let blocked = Availability.freeSlots(day: day, events: [ev("2026-10-13 00:00", "2026-10-14 00:00", allDay: true)],
                                             activeStartHour: 10, latestEndHour: 24, bufferMinutes: 15, minFreeMinutes: 60, notBefore: nil, calendar: cal)
        let holiday = Availability.freeSlots(day: day, events: [ev("2026-10-13 00:00", "2026-10-14 00:00", allDay: true, busy: false)],
                                             activeStartHour: 10, latestEndHour: 24, bufferMinutes: 15, minFreeMinutes: 60, notBefore: nil, calendar: cal)
        #expect(blocked.isEmpty)
        #expect(holiday.count == 1)
    }

    @Test func notBeforeTrimsToday() {
        let slots = Availability.freeSlots(day: Fixtures.day("2026-10-13 00:00"), events: [], activeStartHour: 10, latestEndHour: 24,
                                           bufferMinutes: 0, minFreeMinutes: 60, notBefore: Fixtures.day("2026-10-13 22:30"), calendar: cal)
        #expect(slots.count == 1 && slots[0].start == Fixtures.day("2026-10-13 22:30"))
    }
}

@Suite struct PlannerTests {
    let cal = Fixtures.tokyo

    func input(score: Double = 40, deadline: String? = nil, pph: Double = 5, events: [CalendarEvent] = [], skipped: Set<Date> = [],
               beastUntil: Date? = nil, tasks: [TaskItem] = [], now: String = "2026-10-12 09:00") -> PlannerInput {
        PlannerInput(currentScore: score, deadline: deadline.map { Fixtures.day($0) }, now: Fixtures.day(now), pointsPerHour: pph,
                     workWeekdays: Set(1...7), tasks: tasks, events: events, skippedDays: skipped,
                     settings: PlannerSettings(), beastUntil: beastUntil)
    }

    @Test func healthCapLimitsDailyMinutesAndEndTime() {
        // 60 points at 5 pt/h = 12 h. Normal cap 3 h/day → 4 work days.
        let plan = Planner.plan(input(score: 40), calendar: cal)
        #expect(plan.requiredMinutes == 720)
        let byDay = Dictionary(grouping: plan.sessions, by: \.day).mapValues { $0.reduce(0) { $0 + $1.minutes } }
        #expect(byDay.values.allSatisfy { $0 <= 180 })
        #expect(plan.sessions.allSatisfy { $0.end <= cal.startOfDay(for: $0.day).addingTimeInterval(24 * 3600) })
        #expect(byDay.count == 4)
        #expect(plan.sessions.last!.targetScore == 100)
    }

    @Test func restDayAfterSixConsecutiveDays() {
        // 100 points at 5 pt/h = 20 h → 7 days of 3 h; the 7th consecutive day must be a rest day.
        let plan = Planner.plan(input(score: 0), calendar: cal)
        let days = Set(plan.sessions.map(\.day)).sorted()
        #expect(plan.restDays.contains(Fixtures.day("2026-10-18 00:00")))   // 12th–17th worked, 18th rest
        #expect(!days.contains(Fixtures.day("2026-10-18 00:00")))
    }

    @Test func beastModeRemovesHealthLimits() {
        let beast = Planner.plan(input(score: 0, beastUntil: Fixtures.day("2026-10-31")), calendar: cal)
        let byDay = Dictionary(grouping: beast.sessions, by: \.day).mapValues { $0.reduce(0) { $0 + $1.minutes } }
        #expect(byDay.values.contains { $0 > 180 })
        #expect(beast.restDays.isEmpty)
        #expect(Set(beast.sessions.map(\.day)).count < Set(Planner.plan(input(score: 0), calendar: cal).sessions.map(\.day)).count)
    }

    @Test func eventsAndSkippedDaysAreAvoided() {
        let events = [CalendarEvent(start: Fixtures.day("2026-10-12 10:00"), end: Fixtures.day("2026-10-13 00:00"), isAllDay: false, isBusy: true)]
        let plan = Planner.plan(input(score: 85, events: events, skipped: [Fixtures.day("2026-10-13 00:00")]), calendar: cal)
        #expect(plan.sessions.first!.day == Fixtures.day("2026-10-14 00:00"))
    }

    @Test func infeasibleDeadlineOffersBeastMode() {
        // 12 h needed by 10/14 (3 days × 3 h = 9 h) → infeasible normally, feasible in beast mode.
        let plan = Planner.plan(input(score: 40, deadline: "2026-10-14"), calendar: cal)
        #expect(!plan.feasible)
        #expect(plan.adjustments.contains { if case .beastMode = $0 { true } else { false } })
        let beast = Planner.plan(input(score: 40, deadline: "2026-10-14", beastUntil: Fixtures.day("2026-10-14")), calendar: cal)
        #expect(beast.feasible)
    }

    @Test func tasksAreSuggestedToFitSessions() {
        func t(_ id: Int64, _ stage: Stage, _ minutes: Int) -> TaskItem {
            TaskItem(id: id, projectID: 1, title: "t\(id)", stage: stage, done: false, source: .manual, createdAt: Date(), estimateMinutes: minutes)
        }
        let plan = Planner.plan(input(score: 30, tasks: [t(1, .arrange, 120), t(2, .arrange, 45), t(3, .arrange, 30), t(4, .mix, 60)]), calendar: cal)
        let first = plan.sessions[0]
        #expect(first.stage == .arrange)
        let ids = first.taskIDs
        #expect(ids.contains(2) && ids.contains(3))                 // shortest first
        #expect(plan.sessions.flatMap(\.taskIDs).filter { $0 == 2 }.count == 1)   // each task once
        #expect(plan.sessions.first { $0.taskIDs.contains(4) }?.stage == .mix)
    }

    @Test func sessionLengthIsMeasuredFromSaves() {
        let h = [ProgressPoint(date: Fixtures.day("2026-10-01 20:00"), score: 1), ProgressPoint(date: Fixtures.day("2026-10-01 22:00"), score: 2),
                 ProgressPoint(date: Fixtures.day("2026-10-02 21:00"), score: 3), ProgressPoint(date: Fixtures.day("2026-10-03 01:00"), score: 4),
                 ProgressPoint(date: Fixtures.day("2026-10-04 21:00"), score: 5), ProgressPoint(date: Fixtures.day("2026-10-04 22:30"), score: 6)]
        #expect(Planner.measuredSessionMinutes(h, calendar: cal) == 120)   // spans 120, 240, 90 → median 120
        #expect(Planner.measuredSessionMinutes(Array(h.prefix(2)), calendar: cal) == nil)   // fewer than 3 days
    }
}

@Suite struct SessionSyncTests {
    let cal = Fixtures.tokyo

    @Test func sameDayTimeChangeIsAnUpdate() {
        let now = Fixtures.day("2026-10-12 09:00")
        let existing = [Fixtures.day("2026-10-13 21:00"): "A", Fixtures.day("2026-10-14 21:00"): "B", Fixtures.day("2026-10-11 21:00"): "PAST"]
        let wanted = [Fixtures.day("2026-10-13 19:00"), Fixtures.day("2026-10-15 21:00")]
        let p = CalendarRules.syncSessions(wanted: wanted, existing: existing, now: now, calendar: cal)
        #expect(p.update.map(\.id) == ["A"])
        #expect(p.update[0].to == Fixtures.day("2026-10-13 19:00"))
        #expect(p.create == [Fixtures.day("2026-10-15 21:00")])
        #expect(p.delete == ["B"])                                   // past event untouched
    }
}

@Suite struct WorkHoursTests {
    let cal = Fixtures.tokyo
    let wh = WorkHours()   // Mon–Fri, leave 9:00, home 20:00, 60 min commute after late work

    func ev(_ s: String, _ e: String, allDay: Bool = false, busy: Bool = true, title: String = "", calendar: String = "") -> CalendarEvent {
        CalendarEvent(start: Fixtures.day(s), end: Fixtures.day(e), isAllDay: allDay, isBusy: busy, title: title, calendar: calendar)
    }

    @Test func weekdayIsBlockedFromLeavingUntilHome() {
        let b = wh.block(day: Fixtures.day("2026-10-13 00:00"), events: [], calendar: cal)   // Tuesday
        #expect(b == TimeSlot(start: Fixtures.day("2026-10-13 09:00"), end: Fixtures.day("2026-10-13 20:00")))
        #expect(wh.block(day: Fixtures.day("2026-10-17 00:00"), events: [], calendar: cal) == nil)   // Saturday
    }

    @Test func lateWorkEventExtendsByCommute() {
        // Work meeting until 21:15 → home at 22:15.
        let b = wh.block(day: Fixtures.day("2026-10-13 00:00"), events: [ev("2026-10-13 18:00", "2026-10-13 21:15")], calendar: cal)
        #expect(b?.end == Fixtures.day("2026-10-13 22:15"))
    }

    @Test func eveningPrivateEventDoesNotExtendWork() {
        // Starts after getting home → not work; it is avoided as a normal event instead.
        let b = wh.block(day: Fixtures.day("2026-10-13 00:00"), events: [ev("2026-10-13 21:00", "2026-10-13 22:00")], calendar: cal)
        #expect(b?.end == Fixtures.day("2026-10-13 20:00"))
    }

    @Test func holidayAndLeaveAreDaysOff() {
        let holiday = ev("2026-10-12 00:00", "2026-10-13 00:00", allDay: true, busy: false, title: "スポーツの日", calendar: "日本の祝日")
        #expect(wh.block(day: Fixtures.day("2026-10-12 00:00"), events: [holiday], calendar: cal) == nil)
        let leave = ev("2026-10-14 00:00", "2026-10-15 00:00", allDay: true, title: "不在 / 有給", calendar: "work@example.com")
        #expect(wh.block(day: Fixtures.day("2026-10-14 00:00"), events: [leave], calendar: cal) == nil)
        // A day off frees the day instead of blocking it as a busy all-day event.
        let slots = Availability.freeSlots(day: Fixtures.day("2026-10-14 00:00"), events: [leave], activeStartHour: 10, latestEndHour: 24,
                                           bufferMinutes: 15, minFreeMinutes: 60, notBefore: nil, calendar: cal)
        #expect(slots.count == 1)
        // A busy all-day event that is not a day off still blocks.
        let trip = ev("2026-10-14 00:00", "2026-10-15 00:00", allDay: true, title: "出張")
        #expect(Availability.freeSlots(day: Fixtures.day("2026-10-14 00:00"), events: [trip], activeStartHour: 10, latestEndHour: 24,
                                       bufferMinutes: 15, minFreeMinutes: 60, notBefore: nil, calendar: cal).isEmpty)
        #expect(wh.block(day: Fixtures.day("2026-10-15 00:00"), events: [leave], calendar: cal) != nil)   // only that day
    }

    @Test func timedAbsenceFromGoogleIsADayOff() {
        // Google out-of-office arrives in EventKit as a timed 00:00–24:00 busy event, not all-day.
        let leave = ev("2026-10-09 00:00", "2026-10-10 00:00", title: "不在 / 有給（Work）", calendar: "Work")
        #expect(wh.block(day: Fixtures.day("2026-10-09 00:00"), events: [leave], calendar: cal) == nil)
        let slots = Availability.freeSlots(day: Fixtures.day("2026-10-09 00:00"), events: [leave], activeStartHour: 10, latestEndHour: 24,
                                           bufferMinutes: 15, minFreeMinutes: 60, notBefore: nil, calendar: cal)
        #expect(slots.count == 1 && slots[0].minutes == 14 * 60)
        // "祝日のため不在" from 10:00 still covers the whole working day.
        let holiday = ev("2026-10-13 10:00", "2026-10-14 00:00", title: "祝日のため不在")
        #expect(wh.block(day: Fixtures.day("2026-10-13 00:00"), events: [holiday], calendar: cal) == nil)
    }

    @Test func partialAbsenceShortensTheWorkDay() {
        // Flex from 17:00 → home at 18:00; the absence itself blocks nothing.
        let flex = ev("2026-10-13 17:00", "2026-10-14 00:00", title: "不在 / フレックス")
        #expect(wh.block(day: Fixtures.day("2026-10-13 00:00"), events: [flex], calendar: cal)?.end == Fixtures.day("2026-10-13 18:00"))
        // Morning off until 14:00 → leave home at 13:00.
        let am = ev("2026-10-13 00:00", "2026-10-13 14:00", title: "不在 / 午前休")
        #expect(wh.block(day: Fixtures.day("2026-10-13 00:00"), events: [am], calendar: cal)?.start == Fixtures.day("2026-10-13 13:00"))
    }

    @Test func chainedLateWorkEvents() {
        // 18:15–19:15 and 19:15–19:45 at the office → home 20:45.
        let b = wh.block(day: Fixtures.day("2026-10-08 00:00"),
                         events: [ev("2026-10-08 18:15", "2026-10-08 19:15"), ev("2026-10-08 19:15", "2026-10-08 19:45")], calendar: cal)
        #expect(b?.end == Fixtures.day("2026-10-08 20:45"))
    }

    @Test func disabledMeansNoBlock() {
        var off = wh; off.enabled = false
        #expect(off.block(day: Fixtures.day("2026-10-13 00:00"), events: [], calendar: cal) == nil)
    }

    @Test func plannerKeepsWeekdaySessionsOutsideWork() {
        var s = PlannerSettings(); s.preferredStartHour = 12
        let input = PlannerInput(currentScore: 40, deadline: nil, now: Fixtures.day("2026-10-12 09:00"), pointsPerHour: 5,
                                 workWeekdays: Set(1...7), tasks: [], events: [], skippedDays: [], settings: s, beastUntil: nil)
        let plan = Planner.plan(input, calendar: cal)
        for x in plan.sessions where (2...6).contains(cal.component(.weekday, from: x.day)) {
            let d = cal.startOfDay(for: x.day)
            #expect(x.end <= d.addingTimeInterval(9 * 3600) || x.start >= d.addingTimeInterval(20 * 3600))
        }
        // Monday 10/12 has no holiday event here, so it is a work day too; the first session is after 20:00.
        #expect(plan.sessions.first!.start >= Fixtures.day("2026-10-12 20:00"))
    }

    @Test func legacySettingsWithoutWorkHoursStillDecode() throws {
        let json = #"{"activeStartHour":11,"preferredStartHour":21,"minFreeMinutes":60,"bufferMinutes":15,"normal":{"dailyMaxMinutes":120,"latestEndHour":24,"maxConsecutiveDays":6},"beast":{"dailyMaxMinutes":600,"latestEndHour":28},"defaultSessionMinutes":180}"#
        let s = try JSONDecoder().decode(PlannerSettings.self, from: Data(json.utf8))
        #expect(s.activeStartHour == 11 && s.preferredStartHour == 21 && s.normal.dailyMaxMinutes == 120)
        #expect(s.workHours == WorkHours())
    }
}
