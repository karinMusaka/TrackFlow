import Foundation

public enum PaceStatus: String, Sendable {
    case ahead, onTrack, behind, noDeadline, insufficientData, done

    public var label: String {
        switch self {
        case .ahead: L("余裕", "Ahead")
        case .onTrack: L("順調", "On track")
        case .behind: L("遅れ", "Behind")
        case .noDeadline: L("締切未設定", "No deadline")
        case .insufficientData: L("データ不足", "Not enough data")
        case .done: L("完成", "Done")
        }
    }
}

public struct PaceInput: Sendable {
    public var history: [ProgressPoint]
    public var startDate: Date?
    public var deadline: Date?
    public var now: Date
    /// Median velocity (points per active day) of other projects; fills in while this one has little history.
    public var priorVelocity: Double?
    public var target: Double

    public init(history: [ProgressPoint], startDate: Date?, deadline: Date?, now: Date,
                priorVelocity: Double? = nil, target: Double = 100) {
        self.history = history; self.startDate = startDate; self.deadline = deadline
        self.now = now; self.priorVelocity = priorVelocity; self.target = target
    }
}

public struct PaceReport: Sendable {
    public var status: PaceStatus
    public var currentScore: Double
    /// Score the straight plan line (start → deadline) expects today.
    public var expectedScoreNow: Double?
    public var deviationPoints: Double
    public var velocityPerActiveDay: Double
    public var activeDayRate: Double
    public var pacePerCalendarDay: Double
    public var activeDaysTotal: Int
    public var activeDaysLast28: Int
    public var projectedFinishP10: Date?
    public var projectedFinishP50: Date?
    public var projectedFinishP90: Date?
    public var probabilityOnTime: Double?
    /// Calendar days between the median finish and the deadline (negative = late).
    public var daysOfSlack: Double?
    /// Points per calendar day needed from today to hit the deadline.
    public var requiredPacePerDay: Double?
    public var usedPrior: Bool
    public var startDate: Date?
    /// Score the plan line starts from (the first observed score when history begins at the start date).
    public var planStartScore: Double
    /// Fewer than `minDeltas` real work-day deltas: the judgement leans on the prior and is shown as provisional.
    public var provisional: Bool
}

/// Statistical pacemaker: per-active-day velocity × activity rate, bootstrapped into a finish-date distribution.
public enum Pacemaker {
    static let window = 14         // deltas used for velocity
    static let activityWindow = 28 // days used for activity rate
    static let minDeltas = 5       // below this, blend in the prior
    static let simulations = 1000
    static let horizon = 730
    /// Work days start at 05:00 so a session running past midnight counts as one day.
    public static let dayStartHour = 5

    public static func evaluate(_ input: PaceInput, calendar: Calendar = .current) -> PaceReport {
        let today = workDay(input.now, calendar: calendar)
        let daily = dailyLast(input.history.filter { $0.date <= input.now }, calendar: calendar)
        let current = daily.last?.score ?? 0
        let start = input.startDate.map { workDay($0, calendar: calendar) } ?? daily.first?.date ?? today
        let planStart = daily.first.map { calendar.dateComponents([.day], from: start, to: $0.date).day ?? 99 <= 1 ? $0.score : 0 } ?? 0

        var deltas: [Double] = zip(daily.dropFirst(), daily).map { $0.score - $1.score }
        deltas = Array(deltas.suffix(window))

        let sinceStart = (calendar.dateComponents([.day], from: start, to: today).day ?? 0) + 1
        let windowDays = max(1, min(activityWindow, sinceStart))
        let windowStart = calendar.date(byAdding: .day, value: -(windowDays - 1), to: today)!
        let activeRecent = daily.filter { $0.date >= windowStart }.count
        var activeRate = min(1, Double(activeRecent) / Double(windowDays))

        let provisional = deltas.count < minDeltas
        var usedPrior = false
        if deltas.count < minDeltas, let prior = input.priorVelocity, prior > 0 {
            deltas += Array(repeating: prior, count: minDeltas - deltas.count)
            usedPrior = true
            if activeRate == 0 { activeRate = 0.5 }
        }

        let velocity = trimmedMean(deltas)
        let pace = velocity * activeRate

        var report = PaceReport(status: .insufficientData, currentScore: current, expectedScoreNow: nil, deviationPoints: 0,
                                velocityPerActiveDay: velocity, activeDayRate: activeRate, pacePerCalendarDay: pace,
                                activeDaysTotal: daily.count, activeDaysLast28: activeRecent,
                                projectedFinishP10: nil, projectedFinishP50: nil, projectedFinishP90: nil,
                                probabilityOnTime: nil, daysOfSlack: nil, requiredPacePerDay: nil,
                                usedPrior: usedPrior, startDate: start, planStartScore: planStart, provisional: provisional)

        let remaining = input.target - current
        var daysToDeadline: Int?
        if let deadline = input.deadline {
            let dl = calendar.startOfDay(for: deadline)
            daysToDeadline = calendar.dateComponents([.day], from: today, to: dl).day ?? 0
            let total = Double(max(1, calendar.dateComponents([.day], from: start, to: dl).day ?? 1))
            let elapsed = input.now.timeIntervalSince(start) / 86400
            let expected = min(input.target, planStart + (input.target - planStart) * max(0, elapsed) / total)
            report.expectedScoreNow = expected
            report.deviationPoints = current - expected
            report.requiredPacePerDay = remaining / Double(max(1, daysToDeadline!))
        }

        if remaining <= 0 { report.status = .done; return report }
        guard deltas.count >= 2 || usedPrior else { return report }

        // Bootstrap: each future day is active with p = activeRate, and an active day adds a resampled delta.
        var rng = SplitMix64(seed: seed(input))
        var finishes: [Int] = []
        finishes.reserveCapacity(simulations)
        for _ in 0..<simulations {
            var acc = 0.0, day = 0
            while acc < remaining && day < horizon {
                day += 1
                if rng.nextUnit() < activeRate { acc += deltas[Int(rng.next() % UInt64(deltas.count))] }
            }
            finishes.append(acc >= remaining ? day : Int.max)
        }
        finishes.sort()
        func dateAt(_ q: Double) -> Date? {
            let d = finishes[min(finishes.count - 1, Int(Double(finishes.count) * q))]
            return d == Int.max ? nil : calendar.date(byAdding: .day, value: d, to: today)
        }
        report.projectedFinishP10 = dateAt(0.1)
        report.projectedFinishP50 = dateAt(0.5)
        report.projectedFinishP90 = dateAt(0.9)

        guard let dtd = daysToDeadline else { report.status = .noDeadline; return report }

        let p = Double(finishes.filter { $0 <= dtd }.count) / Double(finishes.count)
        report.probabilityOnTime = p
        let p50 = finishes[finishes.count / 2]
        report.daysOfSlack = p50 == Int.max ? -Double(horizon) : Double(dtd - p50)
        report.status = p >= 0.8 && report.deviationPoints >= 5 ? .ahead : (p >= 0.5 ? .onTrack : .behind)
        return report
    }

    /// Last score of each work day, ordered by day.
    static func dailyLast(_ points: [ProgressPoint], calendar: Calendar) -> [ProgressPoint] {
        var byDay: [Date: ProgressPoint] = [:]
        for p in points.sorted(by: { $0.date < $1.date }) {
            let d = workDay(p.date, calendar: calendar)
            byDay[d] = ProgressPoint(date: d, score: p.score)
        }
        return byDay.values.sorted { $0.date < $1.date }
    }

    public static func workDay(_ date: Date, calendar: Calendar) -> Date {
        calendar.startOfDay(for: date.addingTimeInterval(-Double(dayStartHour) * 3600))
    }

    static func trimmedMean(_ xs: [Double]) -> Double {
        guard !xs.isEmpty else { return 0 }
        let s = xs.sorted()
        let cut = s.count >= 10 ? s.count / 10 : 0
        let core = s[cut..<(s.count - cut)]
        return core.reduce(0, +) / Double(core.count)
    }

    static func seed(_ input: PaceInput) -> UInt64 {
        var h: UInt64 = 1469598103934665603
        for p in input.history {
            h = (h ^ UInt64(bitPattern: Int64(p.date.timeIntervalSince1970))) &* 1099511628211
            h = (h ^ UInt64(bitPattern: Int64(p.score * 10))) &* 1099511628211
        }
        return h
    }
}

struct SplitMix64 {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
    mutating func nextUnit() -> Double { Double(next() >> 11) / Double(1 << 53) }
}
