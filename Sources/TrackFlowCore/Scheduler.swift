import Foundation

public struct ScheduleInput: Sendable {
    public var currentScore: Double
    public var deadline: Date?
    public var now: Date
    public var velocityPerActiveDay: Double
    /// Calendar weekdays (1 = Sunday … 7 = Saturday) the user works on.
    public var workWeekdays: Set<Int>
    public var tasks: [TaskItem]
    /// Days taken by calendar events (start of day); never scheduled.
    public var blockedDates: Set<Date>

    public init(currentScore: Double, deadline: Date?, now: Date, velocityPerActiveDay: Double,
                workWeekdays: Set<Int>, tasks: [TaskItem], blockedDates: Set<Date> = []) {
        self.currentScore = currentScore; self.deadline = deadline; self.now = now
        self.velocityPerActiveDay = velocityPerActiveDay; self.workWeekdays = workWeekdays; self.tasks = tasks
        self.blockedDates = blockedDates
    }
}

public struct ScheduleBlock: Equatable, Sendable {
    public var date: Date
    public var stage: Stage
    public var targetScore: Double
    public var taskIDs: [Int64]
    public var overDeadline: Bool
}

public enum ScheduleAdjustment: Equatable, Sendable {
    case extendDeadline(Date)
    case addWeekdays(Set<Int>)
    case increasePace(Double)
}

public struct SchedulePlan: Sendable {
    public var blocks: [ScheduleBlock]
    public var requiredDays: Int
    public var availableDays: Int
    public var feasible: Bool
    public var adjustments: [ScheduleAdjustment]
}

/// Lays the remaining work onto the user's work days, one stage target per day, and proposes fixes when it does not fit.
public enum Scheduler {
    static let maxDays = 365

    public static func plan(_ input: ScheduleInput, calendar: Calendar = .current) -> SchedulePlan {
        let remaining = 100 - input.currentScore
        guard remaining > 0 else { return SchedulePlan(blocks: [], requiredDays: 0, availableDays: 0, feasible: true, adjustments: []) }
        let velocity = max(0.5, input.velocityPerActiveDay)
        let required = Int((remaining / velocity).rounded(.up))
        let weekdays = input.workWeekdays.isEmpty ? Set(1...7) : input.workWeekdays

        let today = calendar.startOfDay(for: input.now)
        let deadline = input.deadline.map { calendar.startOfDay(for: $0) }
        let blocked = input.blockedDates
        let dates = workDates(from: today, count: required, weekdays: weekdays, blocked: blocked, calendar: calendar)
        let available = deadline.map { countWorkDates(from: today, through: $0, weekdays: weekdays, blocked: blocked, calendar: calendar) } ?? required

        var blocks: [ScheduleBlock] = []
        var score = input.currentScore
        for date in dates {
            let stage = Stage.forScore(score)
            score = min(100, score + velocity)
            blocks.append(ScheduleBlock(date: date, stage: stage, targetScore: score.rounded(toPlaces: 1), taskIDs: [],
                                        overDeadline: deadline.map { date > $0 } ?? false))
        }
        assignTasks(input.tasks.filter { !$0.done }, to: &blocks, currentStage: Stage.forScore(input.currentScore))

        let feasible = required <= available
        var adjustments: [ScheduleAdjustment] = []
        if !feasible, let deadline, let last = blocks.last {
            adjustments.append(.extendDeadline(last.date))
            if let extra = extraWeekdays(needed: required, today: today, deadline: deadline, current: weekdays, blocked: blocked, calendar: calendar) {
                adjustments.append(.addWeekdays(extra))
            }
            if available > 0 { adjustments.append(.increasePace((remaining / Double(available)).rounded(toPlaces: 1))) }
        }
        return SchedulePlan(blocks: blocks, requiredDays: required, availableDays: available, feasible: feasible, adjustments: adjustments)
    }

    static func assignTasks(_ tasks: [TaskItem], to blocks: inout [ScheduleBlock], currentStage: Stage) {
        guard !blocks.isEmpty else { return }
        var cursor: [Stage: Int] = [:]
        for task in tasks.sorted(by: { ($0.stage, $0.createdAt) < ($1.stage, $1.createdAt) }) {
            let candidates = task.stage <= currentStage ? [] : blocks.indices.filter { blocks[$0].stage == task.stage }
            let index: Int
            if candidates.isEmpty {
                index = task.stage <= currentStage ? 0 : blocks.indices.last!
            } else {
                let c = cursor[task.stage, default: 0]
                index = candidates[c % candidates.count]
                cursor[task.stage] = c + 1
            }
            blocks[index].taskIDs.append(task.id)
        }
    }

    static func isWorkDay(_ d: Date, _ weekdays: Set<Int>, _ blocked: Set<Date>, _ calendar: Calendar) -> Bool {
        weekdays.contains(calendar.component(.weekday, from: d)) && !blocked.contains(d)
    }

    static func workDates(from start: Date, count: Int, weekdays: Set<Int>, blocked: Set<Date> = [], calendar: Calendar) -> [Date] {
        var out: [Date] = []
        var d = start
        var guardDays = 0
        while out.count < count && guardDays < maxDays * 2 {
            if isWorkDay(d, weekdays, blocked, calendar) { out.append(d) }
            d = calendar.date(byAdding: .day, value: 1, to: d)!
            guardDays += 1
        }
        return out
    }

    static func countWorkDates(from start: Date, through end: Date, weekdays: Set<Int>, blocked: Set<Date> = [], calendar: Calendar) -> Int {
        guard start <= end else { return 0 }
        var n = 0, d = start
        while d <= end {
            if isWorkDay(d, weekdays, blocked, calendar) { n += 1 }
            d = calendar.date(byAdding: .day, value: 1, to: d)!
        }
        return n
    }

    /// Greedily adds the weekdays that contribute the most dates before the deadline until the work fits.
    static func extraWeekdays(needed: Int, today: Date, deadline: Date, current: Set<Int>, blocked: Set<Date> = [], calendar: Calendar) -> Set<Int>? {
        var chosen = current
        var added: Set<Int> = []
        while countWorkDates(from: today, through: deadline, weekdays: chosen, blocked: blocked, calendar: calendar) < needed {
            let gains = (1...7).filter { !chosen.contains($0) }.map { w in
                (w, countWorkDates(from: today, through: deadline, weekdays: [w], blocked: blocked, calendar: calendar))
            }
            // Prefer weekdays (Mon=2 … Fri=6) on ties, so weekends stay free when possible.
            guard let best = gains.filter({ $0.1 > 0 }).max(by: { a, b in a.1 != b.1 ? a.1 < b.1 : a.0 > b.0 }) else { return nil }
            chosen.insert(best.0); added.insert(best.0)
        }
        return added.isEmpty ? nil : added
    }
}
