import Foundation
import Testing
@testable import TrackFlowCore

@Suite struct GamificationTests {
    let cal = Fixtures.tokyo
    let now = Fixtures.day("2026-10-12 21:00")

    func stats(perWeek: Double, perMonth: Double, median: Double?, completed: Int, started: Int, late: Double = 0) -> CreatorStats {
        CreatorStats(workDaysPerWeek: perWeek, newProjectsPerMonth: perMonth, medianDaysToFinish: median,
                     completedLastYear: completed, startedLastYear: started, lateNightShare: late)
    }

    @Test func nothingYetIsAmateur() {
        let r = Gamification.evaluate(stats(perWeek: 0, perMonth: 0, median: nil, completed: 0, started: 0))
        #expect(r.rank == .amateur)
        #expect(r.next == .hobbyist)
        #expect(!r.hint.isEmpty)
    }

    @Test func busyButNeverFinishingIsCappedAndNicknamed() {
        // Works most days and starts many songs, but finished nothing: the score alone would be high.
        let r = Gamification.evaluate(stats(perWeek: 6, perMonth: 3, median: nil, completed: 0, started: 30))
        #expect(r.rank == .midP)
        #expect(r.capReason != nil)
        #expect(r.nicknames.contains("名曲のイントロ職人"))
        #expect(r.hint.contains("完成"))
    }

    @Test func steadyFinisherIsPro() {
        let r = Gamification.evaluate(stats(perWeek: 4, perMonth: 1.5, median: 30, completed: 5, started: 18))
        #expect(r.rank == .pro)
    }

    @Test func hitmakerNeedsManyQuickFinishes() {
        let fast = Gamification.evaluate(stats(perWeek: 6, perMonth: 3, median: 10, completed: 14, started: 36, late: 0.6))
        #expect(fast.rank == .hitmaker)
        #expect(fast.next == nil)
        #expect(fast.nicknames.contains("深夜の住人"))
        let fewer = Gamification.evaluate(stats(perWeek: 6, perMonth: 3, median: 10, completed: 6, started: 36))
        #expect(fewer.rank == .pro)
    }

    @Test func progressTowardTheNextRankIsBetweenZeroAndOne() {
        for w in stride(from: 0.0, through: 7, by: 0.5) {
            let r = Gamification.evaluate(stats(perWeek: w, perMonth: w / 2, median: w > 0 ? 300 / w : nil, completed: Int(w * 2), started: Int(w * 4)))
            #expect((0...1).contains(r.progress))
            #expect((0...100).contains(r.score))
        }
    }

    @Test func statsFromActivityAndProjects() {
        // Two work days a week for the last 8 weeks, one of them past midnight; 3 projects started this year, 1 finished in 20 days.
        var activity: [Date] = []
        for w in 0..<8 {
            activity.append(cal.date(byAdding: .day, value: -7 * w - 1, to: Fixtures.day("2026-10-12 21:00"))!)
            activity.append(cal.date(byAdding: .day, value: -7 * w - 3, to: Fixtures.day("2026-10-13 01:30"))!)   // 01:30 → previous work day
        }
        let projects = [
            CreatorProject(start: Fixtures.day("2026-03-01"), completedAt: Fixtures.day("2026-03-21")),
            CreatorProject(start: Fixtures.day("2026-08-01"), completedAt: nil),
            CreatorProject(start: Fixtures.day("2026-09-15"), completedAt: nil),
            CreatorProject(start: Fixtures.day("2024-01-01"), completedAt: nil)]                  // older than a year
        let s = Gamification.stats(projects: projects, activity: activity, now: now, calendar: cal)
        #expect(abs(s.workDaysPerWeek - 2) < 0.01)
        #expect(s.startedLastYear == 3)
        #expect(abs(s.newProjectsPerMonth - 0.25) < 0.01)
        #expect(s.completedLastYear == 1)
        #expect(s.medianDaysToFinish == 20)
        #expect(abs(s.lateNightShare - 0.5) < 0.01)
    }
}
