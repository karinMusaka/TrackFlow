import Foundation
import Testing
@testable import TrackFlowCore

@Suite struct DashboardTests {
    let cal = Fixtures.tokyo

    func analysis(_ id: Int64, kind: ProjectKind = .work, status: ProjectStatus = .active, deadline: Date? = nil,
                  history: [ProgressPoint], pace: PaceStatus = .onTrack) -> ProjectAnalysis {
        let p = Project(id: id, path: "/p\(id)", name: "P\(id)", root: "/", startDate: nil, deadline: deadline, status: status,
                        targetSeconds: 180, createdAt: Date(), kind: kind, tags: [])
        var r = Pacemaker.evaluate(PaceInput(history: history, startDate: nil, deadline: deadline, now: Fixtures.day("2026-10-14 20:00")), calendar: cal)
        r.status = pace
        return ProjectAnalysis(project: p, history: history, latest: nil, breakdown: nil, pace: r,
                               plan: SchedulePlan(blocks: [], requiredDays: 0, availableDays: 0, feasible: true, adjustments: []),
                               tasks: [], suggestions: [], similar: [], lastActivity: history.last?.date, latestLive: nil)
    }

    @Test func weeklyNumbersAndHeatmap() {
        // Week of Mon 2026-10-12. P1: 40 before the week, 50 on Tue → +10. P2: new this week 20 → 30 → +10.
        // P2's 01:30 save on Wed belongs to the Tue work day.
        let a1 = analysis(1, history: [ProgressPoint(date: Fixtures.day("2026-10-09 22:00"), score: 40),
                                       ProgressPoint(date: Fixtures.day("2026-10-13 22:00"), score: 50)])
        let a2 = analysis(2, kind: .idea, history: [ProgressPoint(date: Fixtures.day("2026-10-12 21:00"), score: 20),
                                                    ProgressPoint(date: Fixtures.day("2026-10-14 01:30"), score: 30)],
                          pace: .behind)
        let d = Dashboard.compute([a1, a2], now: Fixtures.day("2026-10-14 20:00"), calendar: cal)
        #expect(d.workDaysThisWeek == 2)                 // Mon (P2) and Tue (P1, P2)
        #expect(d.pointsThisWeek == 20)
        #expect(d.activeWorks == 1)
        #expect(d.behind.map(\.project.id) == [2])
        #expect(d.heatmap[Fixtures.day("2026-10-13 00:00")] == 2)
        #expect(d.heatmap[Fixtures.day("2026-10-12 00:00")] == 1)
        #expect(d.heatmap[Fixtures.day("2026-10-09 00:00")] == 1)
        #expect(d.stageCounts[.arrange] == 2)   // 50 and 30 points
    }

    @Test func upcomingDeadlinesWithin30DaysSorted() {
        let h = [ProgressPoint(date: Fixtures.day("2026-10-10"), score: 10)]
        let a = analysis(1, deadline: Fixtures.day("2026-11-30"), history: h)
        let b = analysis(2, deadline: Fixtures.day("2026-10-20"), history: h)
        let c = analysis(3, deadline: Fixtures.day("2026-10-25"), history: h)
        let done = analysis(4, status: .completed, deadline: Fixtures.day("2026-10-18"), history: h)
        let d = Dashboard.compute([a, b, c, done], now: Fixtures.day("2026-10-14 20:00"), calendar: cal)
        #expect(d.upcoming.map(\.project.id) == [2, 3])
    }
}
