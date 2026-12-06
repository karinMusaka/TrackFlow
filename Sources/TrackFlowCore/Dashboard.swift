import Foundation

/// Cross-project numbers for the dashboard. Work days use the pacemaker's 05:00 boundary.
public struct DashboardData: Sendable {
    public var activeWorks: Int
    public var workDaysThisWeek: Int
    public var pointsThisWeek: Double
    public var behind: [ProjectAnalysis]
    public var upcoming: [ProjectAnalysis]
    /// Work day → number of projects saved that day.
    public var heatmap: [Date: Int]
    public var stageCounts: [Stage: Int]
    public var weekStart: Date
}

public enum Dashboard {
    public static func compute(_ analyses: [ProjectAnalysis], now: Date = Date(), calendar: Calendar = .current) -> DashboardData {
        let today = Pacemaker.workDay(now, calendar: calendar)
        var monday = calendar
        monday.firstWeekday = 2
        let weekStart = monday.dateInterval(of: .weekOfYear, for: today)?.start ?? today

        var heatmap: [Date: Int] = [:]
        var points = 0.0
        for a in analyses {
            let days = Set(a.history.filter { $0.date <= now }.map { Pacemaker.workDay($0.date, calendar: calendar) })
            for d in days { heatmap[d, default: 0] += 1 }
            let before = a.history.last { Pacemaker.workDay($0.date, calendar: calendar) < weekStart }
            let inWeek = a.history.filter { let d = Pacemaker.workDay($0.date, calendar: calendar); return d >= weekStart && $0.date <= now }
            if let last = inWeek.last, let base = before ?? inWeek.first { points += last.score - base.score }
        }
        let thisWeek = heatmap.filter { $0.key >= weekStart && $0.key <= today && $0.value > 0 }.count

        let active = analyses.filter { $0.project.status == .active }
        let limit = calendar.date(byAdding: .day, value: 30, to: today)!
        let upcoming = active.filter { a in a.project.deadline.map { $0 >= today && $0 <= limit } ?? false }
            .sorted { $0.project.deadline! < $1.project.deadline! }
        let behind = active.filter { $0.pace.status == .behind }
            .sorted { ($0.pace.daysOfSlack ?? 0) < ($1.pace.daysOfSlack ?? 0) }
        var stages: [Stage: Int] = [:]
        for a in active { stages[Stage.forScore(a.pace.currentScore), default: 0] += 1 }

        return DashboardData(activeWorks: active.filter { $0.project.kind == .work }.count, workDaysThisWeek: thisWeek,
                             pointsThisWeek: points.rounded(toPlaces: 1), behind: behind, upcoming: upcoming,
                             heatmap: heatmap, stageCounts: stages, weekStart: weekStart)
    }
}
