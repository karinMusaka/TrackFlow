import Foundation
import Testing
@testable import TrackFlowCore

@Suite struct PacemakerTests {
    let cal = Fixtures.tokyo

    /// One snapshot per day starting 2026-10-01, gaining `perDay` points each day.
    func steady(days: Int, perDay: Double, start: Double = 0) -> [ProgressPoint] {
        (0..<days).map { i in
            ProgressPoint(date: cal.date(byAdding: .day, value: i, to: Fixtures.day("2026-10-01"))!,
                          score: start + perDay * Double(i))
        }
    }

    @Test func deadlineFarAwayIsAhead() {
        let h = steady(days: 10, perDay: 5)          // score 45 on 10/10, 5 pt/day
        let r = Pacemaker.evaluate(PaceInput(history: h, startDate: Fixtures.day("2026-10-01"),
                                             deadline: Fixtures.day("2026-12-31"), now: Fixtures.day("2026-10-10 20:00")),
                                   calendar: cal)
        #expect(r.status == .ahead)
        #expect(abs(r.velocityPerActiveDay - 5) < 0.01)
        #expect(r.activeDayRate > 0.99)
        #expect(r.probabilityOnTime! > 0.95)
        #expect(r.deviationPoints > 5)
    }

    @Test func tightDeadlineIsBehind() {
        let h = steady(days: 10, perDay: 2)          // 18 points, 82 left at 2 pt/day ≈ 41 days
        let r = Pacemaker.evaluate(PaceInput(history: h, startDate: Fixtures.day("2026-10-01"),
                                             deadline: Fixtures.day("2026-10-20"), now: Fixtures.day("2026-10-10 20:00")),
                                   calendar: cal)
        #expect(r.status == .behind)
        #expect(r.probabilityOnTime! < 0.5)
        #expect(r.daysOfSlack! < 0)
    }

    @Test func roughlyOnPlanIsOnTrack() {
        // 10 days, 4 pt/day → 36 points; 64 left / 4 = 16 more days → finish ≈ 10/26. Deadline 10/28.
        let h = steady(days: 10, perDay: 4)
        let r = Pacemaker.evaluate(PaceInput(history: h, startDate: Fixtures.day("2026-10-01"),
                                             deadline: Fixtures.day("2026-10-28"), now: Fixtures.day("2026-10-10 20:00")),
                                   calendar: cal)
        #expect(r.status == .onTrack || r.status == .ahead)
        #expect(r.probabilityOnTime! >= 0.5)
        let p50 = r.projectedFinishP50!
        #expect(abs(p50.timeIntervalSince(Fixtures.day("2026-10-26")) / 86400) <= 2)
    }

    @Test func sparseActivityLowersPace() {
        // Active every other day.
        let h = (0..<6).map { i in
            ProgressPoint(date: cal.date(byAdding: .day, value: i * 2, to: Fixtures.day("2026-10-01"))!, score: Double(i) * 6)
        }
        let r = Pacemaker.evaluate(PaceInput(history: h, startDate: Fixtures.day("2026-10-01"),
                                             deadline: nil, now: Fixtures.day("2026-10-11 20:00")),
                                   calendar: cal)
        #expect(r.status == .noDeadline)
        #expect(abs(r.velocityPerActiveDay - 6) < 0.01)
        #expect(r.activeDayRate > 0.4 && r.activeDayRate < 0.7)
        #expect(r.pacePerCalendarDay < r.velocityPerActiveDay)
        #expect(r.projectedFinishP50 != nil)
    }

    @Test func insufficientDataWithoutPrior() {
        let h = [ProgressPoint(date: Fixtures.day("2026-10-01"), score: 10)]
        let r = Pacemaker.evaluate(PaceInput(history: h, startDate: nil, deadline: Fixtures.day("2026-11-01"),
                                             now: Fixtures.day("2026-10-02")), calendar: cal)
        #expect(r.status == .insufficientData)
        #expect(r.currentScore == 10)
    }

    @Test func priorFillsSparseHistory() {
        let h = [ProgressPoint(date: Fixtures.day("2026-10-01"), score: 10),
                 ProgressPoint(date: Fixtures.day("2026-10-02"), score: 15)]
        let r = Pacemaker.evaluate(PaceInput(history: h, startDate: nil, deadline: Fixtures.day("2026-12-01"),
                                             now: Fixtures.day("2026-10-02 20:00"), priorVelocity: 5), calendar: cal)
        #expect(r.status != .insufficientData)
        #expect(r.usedPrior)
    }

    @Test func completedProjectIsDone() {
        let h = steady(days: 5, perDay: 25)
        let r = Pacemaker.evaluate(PaceInput(history: h, startDate: nil, deadline: Fixtures.day("2026-12-01"),
                                             now: Fixtures.day("2026-10-06")), calendar: cal)
        #expect(r.status == .done)
    }

    @Test func multipleSavesPerDayUseLastOfDay() {
        let h = [ProgressPoint(date: Fixtures.day("2026-10-01 10:00"), score: 5),
                 ProgressPoint(date: Fixtures.day("2026-10-01 23:00"), score: 10),
                 ProgressPoint(date: Fixtures.day("2026-10-02 23:00"), score: 20),
                 ProgressPoint(date: Fixtures.day("2026-10-03 23:00"), score: 30)]
        let r = Pacemaker.evaluate(PaceInput(history: h, startDate: nil, deadline: nil, now: Fixtures.day("2026-10-03 23:30")),
                                   calendar: cal)
        #expect(abs(r.velocityPerActiveDay - 10) < 0.01)
        #expect(r.activeDaysTotal == 3)
    }

    @Test func deterministicAcrossRuns() {
        let h = steady(days: 8, perDay: 3)
        let input = PaceInput(history: h, startDate: nil, deadline: Fixtures.day("2026-11-15"), now: Fixtures.day("2026-10-08 20:00"))
        let a = Pacemaker.evaluate(input, calendar: cal)
        let b = Pacemaker.evaluate(input, calendar: cal)
        #expect(a.probabilityOnTime == b.probabilityOnTime)
        #expect(a.projectedFinishP90 == b.projectedFinishP90)
    }

    @Test func lateNightSessionCountsAsOneWorkDay() {
        // 23:12 and 02:45 the next morning are one session (work day starts at 05:00).
        let h = [ProgressPoint(date: Fixtures.day("2026-10-10 23:12"), score: 29),
                 ProgressPoint(date: Fixtures.day("2026-10-11 02:45"), score: 32.5),
                 ProgressPoint(date: Fixtures.day("2026-10-12 02:14"), score: 40)]
        let r = Pacemaker.evaluate(PaceInput(history: h, startDate: nil, deadline: nil, now: Fixtures.day("2026-10-12 12:00")),
                                   calendar: cal)
        #expect(r.activeDaysTotal == 2)
        #expect(abs(r.velocityPerActiveDay - 7.5) < 0.01)
        #expect(abs(r.activeDayRate - 2.0 / 3.0) < 0.01)   // work days 10/10, 10/11 over 10/10…10/12
        #expect(r.startDate == Fixtures.day("2026-10-10 00:00"))
    }

    @Test func planLineStartsFromInitialScore() {
        // A set saved from a template starts at 29 points; the plan must not credit that as progress.
        let h = [ProgressPoint(date: Fixtures.day("2026-10-10 23:12"), score: 29),
                 ProgressPoint(date: Fixtures.day("2026-10-12 02:14"), score: 32.5)]
        let r = Pacemaker.evaluate(PaceInput(history: h, startDate: Fixtures.day("2026-10-10 23:12"), deadline: Fixtures.day("2026-10-25"),
                                             now: Fixtures.day("2026-10-12 12:00"), priorVelocity: 3), calendar: cal)
        #expect(r.planStartScore == 29)
        #expect(r.expectedScoreNow! > 29)
        #expect(r.deviationPoints < 0)
        #expect(r.provisional)
    }

    @Test func enoughHistoryIsNotProvisional() {
        let h = steady(days: 8, perDay: 3)
        let r = Pacemaker.evaluate(PaceInput(history: h, startDate: nil, deadline: nil, now: Fixtures.day("2026-10-08 20:00")), calendar: cal)
        #expect(!r.provisional)
        #expect(r.planStartScore == 0)
    }
}
