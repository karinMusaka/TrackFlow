import Foundation

/// Health limits for planning. Defaults are editable in Settings.
public struct HealthPolicy: Codable, Equatable, Sendable {
    public var dailyMaxMinutes: Int
    public var latestEndHour: Int          // may exceed 24 (past midnight), ≤ 28 so the 05:00 work-day boundary holds
    public var maxConsecutiveDays: Int?    // nil = no rest-day rule

    public static let normal = HealthPolicy(dailyMaxMinutes: 180, latestEndHour: 24, maxConsecutiveDays: 6)
    public static let beast = HealthPolicy(dailyMaxMinutes: 600, latestEndHour: 28, maxConsecutiveDays: nil)
}

/// Weekday job including the commute: never schedulable. Late work events push the end out by the commute.
public struct WorkHours: Codable, Equatable, Sendable {
    public var enabled = true
    /// Calendar weekdays (1 = Sunday … 7 = Saturday).
    public var weekdays: Set<Int> = [2, 3, 4, 5, 6]
    /// Minutes after midnight: leaving home / getting home.
    public var leaveMinute = 9 * 60
    public var homeMinute = 20 * 60
    /// Travel home after a work event that runs past the usual end.
    public var commuteMinutes = 60
    /// Holidays and leave (all-day 祝日・不在・有給 …) are days without work.
    public var holidaysOff = true
    public init() {}

    /// The blocked interval of `day`, or nil when it is not a work day.
    public func block(day: Date, events: [CalendarEvent], calendar: Calendar) -> TimeSlot? {
        let d = calendar.startOfDay(for: day)
        guard enabled, weekdays.contains(calendar.component(.weekday, from: d)) else { return nil }
        let next = calendar.date(byAdding: .day, value: 1, to: d)!
        let commute = Double(commuteMinutes) * 60
        var start = d.addingTimeInterval(Double(leaveMinute) * 60)
        var end = d.addingTimeInterval(Double(homeMinute) * 60)
        // Core hours at the office, excluding the commute on both ends.
        let coreStart = start.addingTimeInterval(commute), coreEnd = end.addingTimeInterval(-commute)
        if holidaysOff {
            if events.contains(where: { $0.isDayOff && $0.start < next && $0.end > d }) { return nil }
            for a in events where a.isAbsence && !a.isAllDay && a.start < coreEnd && a.end > coreStart {
                switch (a.start <= coreStart.addingTimeInterval(commute), a.end >= coreEnd) {
                case (true, true): return nil                                         // absent for the whole working day
                case (false, true): end = min(end, a.start.addingTimeInterval(commute))   // leaves early
                case (true, false): start = max(start, a.end.addingTimeInterval(-commute)) // comes in late
                case (false, false): break                                            // a gap in the middle: still at work
                }
            }
        }
        // Anything that starts before getting home is still at the office: it pushes the way home back.
        for e in events.sorted(by: { $0.start < $1.start }) where e.isBusy && !e.isAllDay && !e.isAbsence && e.start >= start && e.start < end.addingTimeInterval(-commute) + 1 {
            end = max(end, e.end.addingTimeInterval(commute))
        }
        return end > start ? TimeSlot(start: start, end: end) : nil
    }
}

public struct PlannerSettings: Codable, Equatable, Sendable {
    public var activeStartHour = 10
    public var preferredStartHour = 20
    public var minFreeMinutes = 60
    public var bufferMinutes = 15
    public var normal = HealthPolicy.normal
    public var beast = HealthPolicy.beast
    /// Used until enough work days are recorded to measure the real session length.
    public var defaultSessionMinutes = 180
    public var workHours = WorkHours()
    public init() {}

    // Settings saved by older builds lack newer keys; keep what is there and default the rest.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = PlannerSettings()
        activeStartHour = try c.decodeIfPresent(Int.self, forKey: .activeStartHour) ?? d.activeStartHour
        preferredStartHour = try c.decodeIfPresent(Int.self, forKey: .preferredStartHour) ?? d.preferredStartHour
        minFreeMinutes = try c.decodeIfPresent(Int.self, forKey: .minFreeMinutes) ?? d.minFreeMinutes
        bufferMinutes = try c.decodeIfPresent(Int.self, forKey: .bufferMinutes) ?? d.bufferMinutes
        normal = try c.decodeIfPresent(HealthPolicy.self, forKey: .normal) ?? d.normal
        beast = try c.decodeIfPresent(HealthPolicy.self, forKey: .beast) ?? d.beast
        defaultSessionMinutes = try c.decodeIfPresent(Int.self, forKey: .defaultSessionMinutes) ?? d.defaultSessionMinutes
        workHours = try c.decodeIfPresent(WorkHours.self, forKey: .workHours) ?? d.workHours
    }
}

public struct TimeSlot: Equatable, Sendable {
    public var start: Date
    public var end: Date
    public var minutes: Int { Int(end.timeIntervalSince(start) / 60) }
}

public struct WorkSession: Equatable, Sendable {
    /// Work day (start of day) the session belongs to.
    public var day: Date
    public var start: Date
    public var end: Date
    public var stage: Stage
    public var targetScore: Double
    public var taskIDs: [Int64]
    public var overDeadline: Bool
    public var beast: Bool
    public var minutes: Int { Int(end.timeIntervalSince(start) / 60) }
}

public enum PlannerAdjustment: Equatable, Sendable {
    case extendDeadline(Date)
    case beastMode(until: Date)
    case addWeekdays(Set<Int>)
}

/// Time already given to another project's session (shared planning): not available to the next project.
public struct ReservedSlot: Equatable, Sendable {
    public var start: Date
    public var end: Date
    public var project: String
    public init(start: Date, end: Date, project: String) { self.start = start; self.end = end; self.project = project }
}

public struct PlannerInput: Sendable {
    public var currentScore: Double
    public var deadline: Date?
    public var now: Date
    public var pointsPerHour: Double
    public var workWeekdays: Set<Int>
    public var tasks: [TaskItem]
    public var events: [CalendarEvent]
    public var skippedDays: Set<Date>
    public var settings: PlannerSettings
    public var beastUntil: Date?
    /// Other projects' sessions, planned before this one.
    public var reserved: [ReservedSlot] = []
    /// Minutes other projects already use per work day; the daily health cap is per person.
    public var usedMinutes: [Date: Int] = [:]
    /// Days other projects already work; the rest-day rule counts days in a row per person.
    public var workedDays: Set<Date> = []

    public init(currentScore: Double, deadline: Date?, now: Date, pointsPerHour: Double, workWeekdays: Set<Int>, tasks: [TaskItem],
                events: [CalendarEvent], skippedDays: Set<Date>, settings: PlannerSettings, beastUntil: Date?) {
        self.currentScore = currentScore; self.deadline = deadline; self.now = now; self.pointsPerHour = pointsPerHour
        self.workWeekdays = workWeekdays; self.tasks = tasks; self.events = events; self.skippedDays = skippedDays
        self.settings = settings; self.beastUntil = beastUntil
    }
}

public struct PlannerResult: Sendable {
    public var sessions: [WorkSession]
    public var restDays: [Date]
    public var requiredMinutes: Int
    /// Minutes schedulable up to the deadline under the current policy (nil without a deadline).
    public var availableMinutes: Int?
    public var feasible: Bool
    public var adjustments: [PlannerAdjustment]
}

public enum Availability {
    /// Free intervals of one day inside [activeStart, latestEnd], minus busy events padded by `bufferMinutes`,
    /// keeping only intervals of at least `minFreeMinutes`.
    public static func freeSlots(day: Date, events: [CalendarEvent], activeStartHour: Int, latestEndHour: Int, bufferMinutes: Int,
                                 minFreeMinutes: Int, notBefore: Date?, blocked: TimeSlot? = nil, reserved: [TimeSlot] = [],
                                 calendar: Calendar) -> [TimeSlot] {
        let d = calendar.startOfDay(for: day)
        var free = [TimeSlot(start: max(d.addingTimeInterval(Double(activeStartHour) * 3600), notBefore ?? .distantPast),
                             end: d.addingTimeInterval(Double(latestEndHour) * 3600))]
        let pad = Double(bufferMinutes) * 60
        var spans = events.filter { $0.isBusy && !$0.isDayOff && !$0.isAbsence }
            .map { e in e.isAllDay ? (e.start, e.end) : (e.start.addingTimeInterval(-pad), e.end.addingTimeInterval(pad)) }
        if let b = blocked { spans.append((b.start, b.end)) }
        spans += reserved.map { ($0.start, $0.end) }   // back-to-back with another project's session is fine
        for (bs, be) in spans {
            free = free.flatMap { s -> [TimeSlot] in
                guard bs < s.end, be > s.start else { return [s] }
                return [TimeSlot(start: s.start, end: bs), TimeSlot(start: be, end: s.end)].filter { $0.end > $0.start }
            }
        }
        return free.filter { $0.minutes >= minFreeMinutes }
    }
}

public enum Planner {
    static let horizonDays = 365

    public static func plan(_ input: PlannerInput, calendar: Calendar = .current) -> PlannerResult {
        let remaining = 100 - input.currentScore
        guard remaining > 0 else { return PlannerResult(sessions: [], restDays: [], requiredMinutes: 0, availableMinutes: 0, feasible: true, adjustments: []) }
        let pph = max(0.5, input.pointsPerHour)
        let required = Int((remaining / pph * 60).rounded(.up))
        var result = allocate(input, required: required, pph: pph, calendar: calendar)
        result.requiredMinutes = required

        if let deadline = input.deadline {
            let available = capacity(input, until: deadline, beastUntil: input.beastUntil, calendar: calendar)
            result.availableMinutes = available
            result.feasible = required <= available
            if !result.feasible {
                if let last = result.sessions.last { result.adjustments.append(.extendDeadline(last.day)) }
                if input.beastUntil == nil, capacity(input, until: deadline, beastUntil: deadline, calendar: calendar) >= required {
                    result.adjustments.append(.beastMode(until: deadline))
                }
                let missing = Set(1...7).subtracting(input.workWeekdays)
                if !missing.isEmpty {
                    var more = input; more.workWeekdays = Set(1...7)
                    if capacity(more, until: deadline, beastUntil: input.beastUntil, calendar: calendar) >= required {
                        result.adjustments.append(.addWeekdays(missing))
                    }
                }
            }
        }
        return result
    }

    /// Typical session length: median of (last save − first save) over work days with ≥ 2 saves; nil below 3 such days.
    public static func measuredSessionMinutes(_ history: [ProgressPoint], calendar: Calendar) -> Int? {
        let byDay = Dictionary(grouping: history, by: { Pacemaker.workDay($0.date, calendar: calendar) })
        let spans = byDay.values.compactMap { pts -> Double? in
            guard pts.count >= 2, let a = pts.map(\.date).min(), let b = pts.map(\.date).max() else { return nil }
            return b.timeIntervalSince(a) / 60
        }.sorted()
        guard spans.count >= 3 else { return nil }
        return max(30, Int(spans[spans.count / 2].rounded()))
    }

    // MARK: Internals

    static func policy(for day: Date, _ input: PlannerInput, beastUntil: Date?, calendar: Calendar) -> (HealthPolicy, Bool) {
        if let b = beastUntil, day <= calendar.startOfDay(for: b) { return (input.settings.beast, true) }
        return (input.settings.normal, false)
    }

    /// Slots for one day with the session placed as close to the preferred start as the slot allows.
    static func daySessions(day: Date, minutes budget: Int, _ input: PlannerInput, policy: HealthPolicy, calendar: Calendar) -> [TimeSlot] {
        let s = input.settings
        // Only events touching this day matter (sessions end by 28:00 at the latest); the full list is a year long.
        let d = calendar.startOfDay(for: day)
        let horizon = calendar.date(byAdding: .day, value: 2, to: d)!
        let near = input.events.filter { $0.start < horizon && $0.end > d }
        let slots = Availability.freeSlots(day: day, events: near, activeStartHour: s.activeStartHour,
                                           latestEndHour: policy.latestEndHour, bufferMinutes: s.bufferMinutes,
                                           minFreeMinutes: s.minFreeMinutes, notBefore: input.now,
                                           blocked: s.workHours.block(day: day, events: near, calendar: calendar),
                                           reserved: input.reserved.filter { $0.start < horizon && $0.end > d }.map { TimeSlot(start: $0.start, end: $0.end) },
                                           calendar: calendar)
        let preferred = day.addingTimeInterval(Double(s.preferredStartHour) * 3600)
        var left = min(budget, policy.dailyMaxMinutes - input.usedMinutes[d, default: 0])
        guard left > 0 else { return [] }
        var out: [TimeSlot] = []
        // Slots containing the preferred start first, then by distance from it (a strict ordering).
        func distance(_ t: TimeSlot) -> TimeInterval {
            if t.start <= preferred && preferred < t.end { return 0 }
            return t.end <= preferred ? preferred.timeIntervalSince(t.end) : t.start.timeIntervalSince(preferred)
        }
        for slot in slots.sorted(by: { (distance($0), $0.start) < (distance($1), $1.start) }) {
            guard left > 0 else { break }
            let len = min(left, slot.minutes)
            if len < s.minFreeMinutes && len < budget { continue }   // too short unless it finishes the work
            // Start at the preferred time when the slot allows, otherwise as late as fits (evening habit), else at slot start.
            var start = max(slot.start, min(preferred, slot.end.addingTimeInterval(-Double(len) * 60)))
            if start < slot.start { start = slot.start }
            out.append(TimeSlot(start: start, end: start.addingTimeInterval(Double(len) * 60)))
            left -= len
        }
        return out.sorted { $0.start < $1.start }
    }

    static func allocate(_ input: PlannerInput, required: Int, pph: Double, calendar: Calendar, through lastDay: Date? = nil) -> PlannerResult {
        // The 05:00 work day (as in Pacemaker): before 05:00 the previous day's late window (beast mode: to 28:00) still counts.
        let today = Pacemaker.workDay(input.now, calendar: calendar)
        var left = required
        var score = input.currentScore
        var sessions: [WorkSession] = []
        var rest: [Date] = []
        var consecutive = 0
        var day = today
        for _ in 0..<horizonDays where left > 0 && (lastDay.map { day <= $0 } ?? true) {
            defer { day = calendar.date(byAdding: .day, value: 1, to: day)! }
            let (policy, beast) = policy(for: day, input, beastUntil: input.beastUntil, calendar: calendar)
            // A day another project works still counts toward the person's run of work days.
            let othersWork = input.workedDays.contains(day)
            guard input.workWeekdays.contains(calendar.component(.weekday, from: day)), !input.skippedDays.contains(day) else {
                consecutive = othersWork ? consecutive + 1 : 0; continue
            }
            if let maxRun = policy.maxConsecutiveDays, consecutive >= maxRun {
                if othersWork { consecutive += 1 } else { rest.append(day); consecutive = 0 }
                continue
            }
            let slots = daySessions(day: day, minutes: left, input, policy: policy, calendar: calendar)
            guard !slots.isEmpty else { consecutive = othersWork ? consecutive + 1 : 0; continue }
            for slot in slots {
                let stage = Stage.forScore(score)
                score = min(100, score + Double(slot.minutes) / 60 * pph)
                sessions.append(WorkSession(day: day, start: slot.start, end: slot.end, stage: stage, targetScore: score.rounded(toPlaces: 1),
                                            taskIDs: [], overDeadline: input.deadline.map { day > calendar.startOfDay(for: $0) } ?? false, beast: beast))
                left -= slot.minutes
            }
            consecutive += 1
        }
        if left <= 0, !sessions.isEmpty { sessions[sessions.count - 1].targetScore = 100 }
        assignTasks(input.tasks.filter { !$0.done }, to: &sessions, currentStage: Stage.forScore(input.currentScore))
        return PlannerResult(sessions: sessions, restDays: rest, requiredMinutes: required, availableMinutes: nil, feasible: true, adjustments: [])
    }

    /// Schedulable minutes from today through the deadline.
    static func capacity(_ input: PlannerInput, until deadline: Date, beastUntil: Date?, calendar: Calendar) -> Int {
        var copy = input
        copy.beastUntil = beastUntil
        copy.deadline = nil
        let end = calendar.startOfDay(for: deadline)
        // Ask for far more work than fits, then count what lands on or before the deadline.
        return allocate(copy, required: 100_000, pph: 1, calendar: calendar, through: end).sessions.reduce(0) { $0 + $1.minutes }
    }

    /// Fill each session with open tasks of its stage, shortest first; earlier-stage leftovers go to the first sessions.
    static func assignTasks(_ tasks: [TaskItem], to sessions: inout [WorkSession], currentStage: Stage) {
        var pool = tasks.sorted { ($0.minutes, $0.createdAt) < ($1.minutes, $1.createdAt) }
        for i in sessions.indices {
            var room = sessions[i].minutes
            let stage = sessions[i].stage
            for t in pool where room > 0 {
                let fits = t.stage == stage || (t.stage < currentStage && i == 0) || (t.stage < stage && t.stage < currentStage)
                guard fits, t.minutes <= room || sessions[i].taskIDs.isEmpty && t.minutes > sessions[i].minutes else { continue }
                sessions[i].taskIDs.append(t.id)
                room -= t.minutes
                pool.removeAll { $0.id == t.id }
            }
        }
    }
}


// MARK: Shared planning (one person, many projects)

extension Planner {
    public struct SharedItem: Sendable {
        public var id: Int64
        public var name: String
        public var status: ProjectStatus
        public var kind: ProjectKind
        public var lastActivity: Date?
        public var input: PlannerInput
        /// When the observed rhythm reaches 100 with 90 % odds (moves the "extend the deadline" suggestion later).
        public var finishP90: Date?
        public init(id: Int64, name: String, status: ProjectStatus, kind: ProjectKind, lastActivity: Date?, input: PlannerInput, finishP90: Date? = nil) {
            self.id = id; self.name = name; self.status = status; self.kind = kind; self.lastActivity = lastActivity; self.input = input; self.finishP90 = finishP90
        }
    }

    static func kindRank(_ k: ProjectKind) -> Int {
        switch k { case .work: 0; case .demo: 1; case .idea: 2; case .unclassified: 3 }
    }

    /// Active first; then nearest deadline (none last) → 作品 › デモ › アイデア › 未分類 → most recently worked on.
    public static func sharedOrder(_ items: [SharedItem]) -> [SharedItem] {
        items.sorted { a, b in
            if (a.status == .active) != (b.status == .active) { return a.status == .active }
            switch (a.input.deadline, b.input.deadline) {
            case let (x?, y?) where x != y: return x < y
            case (.some, nil): return true
            case (nil, .some): return false
            default: break
            }
            if kindRank(a.kind) != kindRank(b.kind) { return kindRank(a.kind) < kindRank(b.kind) }
            let la = a.lastActivity ?? .distantPast, lb = b.lastActivity ?? .distantPast
            return la != lb ? la > lb : a.id < b.id
        }
    }

    /// Plans every project in priority order; each one only gets the time the earlier ones left free.
    public static func planShared(_ items: [SharedItem], calendar: Calendar = .current) -> [Int64: PlannerResult] {
        var out: [Int64: PlannerResult] = [:]
        var reserved: [ReservedSlot] = []
        var used: [Date: Int] = [:]
        for item in sharedOrder(items) {
            var input = item.input
            input.reserved = reserved
            input.usedMinutes = used
            input.workedDays = Set(used.keys)
            var result = plan(input, calendar: calendar)
            if let p90 = item.finishP90 {
                result.adjustments = result.adjustments.map { adj in
                    if case .extendDeadline(let d) = adj, p90 > d { return .extendDeadline(p90) }
                    return adj
                }
            }
            for s in result.sessions {
                reserved.append(ReservedSlot(start: s.start, end: s.end, project: item.name))
                used[s.day, default: 0] += s.minutes
            }
            out[item.id] = result
        }
        return out
    }
}
