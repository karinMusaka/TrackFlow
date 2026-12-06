import Foundation
import Testing
@testable import TrackFlowCore

@Suite struct ActivityTrackerTests {
    let cal = Fixtures.tokyo
    func t(_ s: String) -> Date { Fixtures.day(s) }
    func sample(_ s: String, live: Bool = true, idle: Double = 0) -> ActivitySample { ActivitySample(date: t(s), liveFrontmost: live, idleSeconds: idle) }

    @Test func activeSamplesOpenAndExtendAnInterval() {
        var tr = ActivityTracker(maxGap: 1800)
        #expect(tr.ingest(sample("2026-10-12 20:00")) == .opened(t("2026-10-12 20:00")))
        #expect(tr.ingest(sample("2026-10-12 20:01")) == .extended(DateInterval(start: t("2026-10-12 20:00"), end: t("2026-10-12 20:01"))))
        let e = tr.ingest(sample("2026-10-12 20:30"))
        #expect(e == .extended(DateInterval(start: t("2026-10-12 20:00"), end: t("2026-10-12 20:30"))))
    }

    @Test func idleOrOtherAppClosesTheInterval() {
        var tr = ActivityTracker(maxGap: 1800)
        _ = tr.ingest(sample("2026-10-12 20:00"))
        _ = tr.ingest(sample("2026-10-12 20:10"))
        // Idle for 6 minutes (threshold 5): work ended when the last input happened.
        let closed = tr.ingest(sample("2026-10-12 20:16", idle: 360))
        #expect(closed == .closed(DateInterval(start: t("2026-10-12 20:00"), end: t("2026-10-12 20:10"))))
        #expect(tr.ingest(sample("2026-10-12 20:17", live: false)) == nil)
        // Switching apps closes at the switch.
        var b = ActivityTracker(maxGap: 1800)
        _ = b.ingest(sample("2026-10-12 21:00"))
        _ = b.ingest(sample("2026-10-12 21:20"))
        #expect(b.ingest(sample("2026-10-12 21:21", live: false)) == .closed(DateInterval(start: t("2026-10-12 21:00"), end: t("2026-10-12 21:21"))))
    }

    @Test func aSleepGapClosesAtTheLastSample() {
        var tr = ActivityTracker(maxGap: 1800)
        _ = tr.ingest(sample("2026-10-12 22:00"))
        _ = tr.ingest(sample("2026-10-12 22:05"))
        // The Mac slept: next sample an hour later. The interval ends at 22:05, a new one starts.
        #expect(tr.ingest(sample("2026-10-12 23:05")) == .closedAndOpened(DateInterval(start: t("2026-10-12 22:00"), end: t("2026-10-12 22:05")), t("2026-10-12 23:05")))
    }

    @Test func splitsAtTheFiveOClockWorkDayBoundary() {
        let parts = ActivityTracker.splitByWorkDay(DateInterval(start: t("2026-10-13 03:00"), end: t("2026-10-13 06:00")), calendar: cal)
        #expect(parts.map(\.duration) == [7200, 3600])
    }
}

@Suite struct AttributionTests {
    func t(_ s: String) -> Date { Fixtures.day(s) }

    @Test func pomodoroProjectWins() {
        let r = WorkStats.attribute(DateInterval(start: t("2026-10-12 20:00"), end: t("2026-10-12 21:00")),
                                    pomodoroProject: 7, saves: [(1, t("2026-10-12 20:30"))])
        #expect(r == 7)
    }

    @Test func savesDuringOrJustAfterDecide() {
        let i = DateInterval(start: t("2026-10-12 20:00"), end: t("2026-10-12 21:00"))
        #expect(WorkStats.attribute(i, pomodoroProject: nil, saves: [(1, t("2026-10-12 20:10")), (2, t("2026-10-12 20:40")), (2, t("2026-10-12 20:50"))]) == 2)
        #expect(WorkStats.attribute(i, pomodoroProject: nil, saves: [(3, t("2026-10-12 21:08"))]) == 3)     // saved on the way out
        #expect(WorkStats.attribute(i, pomodoroProject: nil, saves: [(3, t("2026-10-12 21:30")), (4, t("2026-10-12 19:00"))]) == nil)
    }

    @Test func totalsDoNotDoubleCountOverlaps() {
        let recs = [
            WorkRecord(id: 1, projectID: 1, taskID: nil, start: t("2026-10-12 20:00"), end: t("2026-10-12 21:00"), source: .auto),
            WorkRecord(id: 2, projectID: 1, taskID: nil, start: t("2026-10-12 20:30"), end: t("2026-10-12 20:55"), source: .pomodoro),
            WorkRecord(id: 3, projectID: 2, taskID: nil, start: t("2026-10-12 22:00"), end: t("2026-10-12 22:30"), source: .manual),
            WorkRecord(id: 4, projectID: 1, taskID: nil, start: t("2026-10-13 21:00"), end: t("2026-10-13 22:00"), source: .auto),
        ]
        let cal = Fixtures.tokyo
        #expect(WorkStats.minutes(recs) == 150)
        #expect(WorkStats.minutesByProject(recs) == [1: 120, 2: 30])
        #expect(WorkStats.minutesByWorkDay(recs, calendar: cal) == [t("2026-10-12 00:00"): 90, t("2026-10-13 00:00"): 60])
        // Median of the project's daily totals → measured session length.
        #expect(WorkStats.sessionMinutes(recs.filter { $0.projectID == 1 }, calendar: cal, minDays: 2) == 60)
        #expect(WorkStats.sessionMinutes(recs.filter { $0.projectID == 2 }, calendar: cal, minDays: 2) == nil)
    }
}

@Suite struct PomodoroTests {
    func t(_ s: String) -> Date { Fixtures.day(s) }
    let cfg = PomodoroConfig()   // 25 / 5 / 15, long break every 4

    @Test func workPhaseCompletesIntoBreakAndRecords() {
        var p = PomodoroState.idle
        p.start(projectID: 3, taskID: nil, now: t("2026-10-12 20:00"), config: cfg)
        #expect(p.remaining(at: t("2026-10-12 20:10")) == 15 * 60)
        let done = p.advance(to: t("2026-10-12 20:26"), config: cfg)
        #expect(done == [DateInterval(start: t("2026-10-12 20:00"), end: t("2026-10-12 20:25"))])
        #expect(p.phase == .shortBreak && p.phaseStart == t("2026-10-12 20:25"))
        // Break over → back to work automatically, still on project 3.
        _ = p.advance(to: t("2026-10-12 20:31"), config: cfg)
        #expect(p.phase == .work && p.projectID == 3 && p.completedWork == 1)
    }

    @Test func everyFourthBreakIsLong() {
        var p = PomodoroState.idle
        p.start(projectID: nil, taskID: nil, now: t("2026-10-12 20:00"), config: cfg)
        let done = p.advance(to: t("2026-10-12 22:00"), config: cfg)   // long catch-up after sleep
        #expect(done.count == 4)
        #expect(p.phase == .longBreak)
    }

    @Test func pauseFreezesTheClock() {
        var p = PomodoroState.idle
        p.start(projectID: 1, taskID: nil, now: t("2026-10-12 20:00"), config: cfg)
        p.pause(at: t("2026-10-12 20:10"))
        #expect(p.advance(to: t("2026-10-12 21:00"), config: cfg).isEmpty)
        #expect(p.remaining(at: t("2026-10-12 21:00")) == 15 * 60)
        p.resume(at: t("2026-10-12 21:00"))
        let done = p.advance(to: t("2026-10-12 21:16"), config: cfg)
        // Recorded work is the 25 minutes actually worked, split around the pause.
        #expect(done.reduce(0) { $0 + $1.duration } == 25 * 60)
    }

    @Test func stopRecordsThePartialWorkPhase() {
        var p = PomodoroState.idle
        p.start(projectID: 1, taskID: nil, now: t("2026-10-12 20:00"), config: cfg)
        let partial = p.stop(at: t("2026-10-12 20:12"))
        #expect(partial == [DateInterval(start: t("2026-10-12 20:00"), end: t("2026-10-12 20:12"))])
        #expect(p.phase == .idle)
    }

    @Test func stateRoundTripsThroughJSON() throws {
        var p = PomodoroState.idle
        p.start(projectID: 9, taskID: 4, now: t("2026-10-12 20:00"), config: cfg)
        let back = try JSONDecoder().decode(PomodoroState.self, from: JSONEncoder().encode(p))
        #expect(back == p)
    }
}

@Suite struct WorkRecordStoreTests {
    @Test func recordsAssignAndAttribute() throws {
        let store = try Store(path: FileManager.default.temporaryDirectory.appendingPathComponent("tf-\(UUID()).sqlite").path)
        let p = try store.upsertProject(path: "/x/a Project", name: "a", root: "/x")
        let t0 = Fixtures.day("2026-10-12 20:00")
        let id = try store.addWorkRecord(projectID: nil, taskID: nil, start: t0, end: t0.addingTimeInterval(1800), source: .auto)
        try store.updateWorkRecordEnd(id, t0.addingTimeInterval(3600))
        #expect(try store.workRecords(from: t0.addingTimeInterval(-60), to: t0.addingTimeInterval(7200)).first?.end == t0.addingTimeInterval(3600))
        // A save during the interval attributes the unassigned record.
        _ = try store.insertSnapshot(projectID: p, filePath: "/x/a Project/a.als", takenAt: t0.addingTimeInterval(1200), sha256: "h", source: .live,
                                     metrics: ALSMetrics(), score: 10, stage: .sketch)
        #expect(try store.attributeUnassignedWork(now: t0.addingTimeInterval(7200)) == 1)
        #expect(try store.workRecords(from: t0, to: t0.addingTimeInterval(7200)).first?.projectID == p)
        let stub = try store.addWorkRecord(projectID: nil, taskID: nil, start: t0, end: t0.addingTimeInterval(20), source: .auto)
        #expect(try store.pruneShortAutoRecords(before: t0.addingTimeInterval(60)) == 1)
        #expect(try !store.workRecords(from: t0, to: t0.addingTimeInterval(7200)).contains { $0.id == stub })
        try store.setWorkRecordProject(id, nil)
        try store.deleteWorkRecord(id)
        #expect(try store.workRecords(from: t0, to: t0.addingTimeInterval(7200)).isEmpty)
    }
}
