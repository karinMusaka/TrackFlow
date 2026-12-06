import Foundation
import SQLite3

// MARK: Activity tracking (Live frontmost + recent input)

public struct ActivitySample: Equatable, Sendable {
    public var date: Date
    public var liveFrontmost: Bool
    /// Seconds since the last keyboard/mouse input anywhere.
    public var idleSeconds: Double
    public init(date: Date, liveFrontmost: Bool, idleSeconds: Double) {
        self.date = date; self.liveFrontmost = liveFrontmost; self.idleSeconds = idleSeconds
    }
}

public enum TrackerEvent: Equatable, Sendable {
    case opened(Date)
    case extended(DateInterval)
    case closed(DateInterval)
    case closedAndOpened(DateInterval, Date)
}

/// Turns periodic samples into work intervals. Pure: the app feeds samples, stores what comes out.
public struct ActivityTracker: Sendable {
    public var idleThreshold: Double
    /// A longer silence between samples means the Mac slept: the interval ends at the last sample.
    public var maxGap: Double
    public private(set) var open: (start: Date, last: Date)?

    /// Samples come every 30 s, so a silence of 90 s means the Mac slept or the app was stopped.
    public init(idleThreshold: Double = 300, maxGap: Double = 90) { self.idleThreshold = idleThreshold; self.maxGap = maxGap }

    public mutating func ingest(_ s: ActivitySample) -> TrackerEvent? {
        let active = s.liveFrontmost && s.idleSeconds < idleThreshold
        guard let o = open else {
            if active { open = (s.date, s.date); return .opened(s.date) }
            return nil
        }
        if s.date.timeIntervalSince(o.last) > maxGap {
            let closed = DateInterval(start: o.start, end: o.last)
            if active { open = (s.date, s.date); return .closedAndOpened(closed, s.date) }
            open = nil
            return .closed(closed)
        }
        if active {
            open = (o.start, s.date)
            return .extended(DateInterval(start: o.start, end: s.date))
        }
        // Idle: work stopped at the last input. Another app: work stopped at the switch (≈ this sample).
        let end = s.idleSeconds >= idleThreshold ? max(o.last, s.date.addingTimeInterval(-s.idleSeconds)) : s.date
        open = nil
        return .closed(DateInterval(start: o.start, end: max(end, o.start)))
    }

    /// Splits at the 05:00 work-day boundary so late-night work counts for the evening it started.
    public static func splitByWorkDay(_ i: DateInterval, calendar: Calendar) -> [DateInterval] {
        var out: [DateInterval] = []
        var start = i.start
        while start < i.end {
            let day = Pacemaker.workDay(start, calendar: calendar)
            let boundary = calendar.date(byAdding: .day, value: 1, to: day)!.addingTimeInterval(Double(Pacemaker.dayStartHour) * 3600)
            let end = min(i.end, boundary)
            out.append(DateInterval(start: start, end: end))
            start = end
        }
        return out
    }
}

// MARK: Records and statistics

public enum WorkSource: String, Codable, Sendable { case auto, pomodoro, manual }

public struct WorkRecord: Identifiable, Equatable, Sendable {
    public var id: Int64
    public var projectID: Int64?
    public var taskID: Int64?
    public var start: Date
    public var end: Date
    public var source: WorkSource
    public var minutes: Int { Int(end.timeIntervalSince(start) / 60) }
    public init(id: Int64, projectID: Int64?, taskID: Int64?, start: Date, end: Date, source: WorkSource) {
        self.id = id; self.projectID = projectID; self.taskID = taskID; self.start = start; self.end = end; self.source = source
    }
}

public enum WorkStats {
    /// Which project an automatically tracked interval belongs to: the running pomodoro's, else the project saved most
    /// during the interval or within `after` seconds of its end (latest save breaks ties), else unknown.
    public static func attribute(_ i: DateInterval, pomodoroProject: Int64?, saves: [(Int64, Date)], after: TimeInterval = 600) -> Int64? {
        if let p = pomodoroProject { return p }
        let hits = saves.filter { $0.1 >= i.start && $0.1 <= i.end.addingTimeInterval(after) }
        let byProject = Dictionary(grouping: hits, by: \.0)
        return byProject.max { a, b in
            (a.value.count, a.value.map(\.1).max()!) < (b.value.count, b.value.map(\.1).max()!)
        }?.key
    }

    /// Total of the union of the intervals (overlapping auto/pomodoro/manual records count once).
    static func unionSeconds(_ intervals: [DateInterval]) -> TimeInterval {
        var total: TimeInterval = 0
        var current: DateInterval?
        for i in intervals.sorted(by: { $0.start < $1.start }) {
            if let c = current, i.start <= c.end {
                current = DateInterval(start: c.start, end: max(c.end, i.end))
            } else {
                if let c = current { total += c.duration }
                current = i
            }
        }
        return total + (current?.duration ?? 0)
    }

    static func intervals(_ recs: [WorkRecord]) -> [DateInterval] {
        recs.filter { $0.end > $0.start }.map { DateInterval(start: $0.start, end: $0.end) }
    }

    public static func minutes(_ recs: [WorkRecord]) -> Int { Int(unionSeconds(intervals(recs)) / 60) }

    public static func minutesByProject(_ recs: [WorkRecord]) -> [Int64: Int] {
        Dictionary(grouping: recs.filter { $0.projectID != nil }, by: { $0.projectID! }).mapValues(minutes)
    }

    public static func minutesByWorkDay(_ recs: [WorkRecord], calendar: Calendar) -> [Date: Int] {
        let parts = intervals(recs).flatMap { ActivityTracker.splitByWorkDay($0, calendar: calendar) }
        return Dictionary(grouping: parts, by: { Pacemaker.workDay($0.start, calendar: calendar) })
            .mapValues { Int(unionSeconds($0) / 60) }
    }

    /// Median minutes per work day, once at least `minDays` days are recorded.
    public static func sessionMinutes(_ recs: [WorkRecord], calendar: Calendar, minDays: Int = 3) -> Int? {
        let days = minutesByWorkDay(recs, calendar: calendar).values.filter { $0 > 0 }.sorted()
        guard days.count >= minDays else { return nil }
        return max(15, days[days.count / 2])
    }
}

// MARK: Pomodoro

public struct PomodoroConfig: Codable, Equatable, Sendable {
    public var workMinutes = 25
    public var shortBreakMinutes = 5
    public var longBreakMinutes = 15
    public var longBreakEvery = 4
    public init() {}
}

public struct PomodoroState: Codable, Equatable, Sendable {
    public enum Phase: String, Codable, Sendable { case idle, work, shortBreak, longBreak }
    public var phase: Phase = .idle
    public var phaseStart: Date?
    public var pausedAt: Date?
    /// Paused time within the current phase.
    public var pausedTotal: TimeInterval = 0
    public var completedWork = 0
    public var projectID: Int64?
    public var taskID: Int64?
    /// Work already done in this phase before a pause, and the start of the running stretch.
    public var pendingSegments: [DateInterval] = []
    public var segmentStart: Date?
    /// Last time the running app saw the timer. A longer silence (sleep, app closed) ends the timer there.
    public var lastSeen: Date?
    /// Set when the timer was ended by such a silence.
    public var interruptedAt: Date?
    /// Incremented on every save; writers compare-and-swap on it (the app and the MCP helper share the state).
    public var revision = 0

    public static let interruptionGap: TimeInterval = 120

    public init(phase: Phase = .idle, phaseStart: Date? = nil, projectID: Int64? = nil, taskID: Int64? = nil, segmentStart: Date? = nil) {
        self.phase = phase; self.phaseStart = phaseStart; self.projectID = projectID; self.taskID = taskID; self.segmentStart = segmentStart
    }

    // States saved by older builds lack newer keys.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        phase = try c.decodeIfPresent(Phase.self, forKey: .phase) ?? .idle
        phaseStart = try c.decodeIfPresent(Date.self, forKey: .phaseStart)
        pausedAt = try c.decodeIfPresent(Date.self, forKey: .pausedAt)
        pausedTotal = try c.decodeIfPresent(TimeInterval.self, forKey: .pausedTotal) ?? 0
        completedWork = try c.decodeIfPresent(Int.self, forKey: .completedWork) ?? 0
        projectID = try c.decodeIfPresent(Int64.self, forKey: .projectID)
        taskID = try c.decodeIfPresent(Int64.self, forKey: .taskID)
        pendingSegments = try c.decodeIfPresent([DateInterval].self, forKey: .pendingSegments) ?? []
        segmentStart = try c.decodeIfPresent(Date.self, forKey: .segmentStart)
        lastSeen = try c.decodeIfPresent(Date.self, forKey: .lastSeen)
        interruptedAt = try c.decodeIfPresent(Date.self, forKey: .interruptedAt)
        revision = try c.decodeIfPresent(Int.self, forKey: .revision) ?? 0
    }

    public mutating func markSeen(_ now: Date) { if isRunning { lastSeen = now } }

    public static let idle = PomodoroState()
    public var isRunning: Bool { phase != .idle && pausedAt == nil }

    public func length(_ c: PomodoroConfig) -> TimeInterval {
        switch phase {
        case .idle: 0
        case .work: Double(c.workMinutes) * 60
        case .shortBreak: Double(c.shortBreakMinutes) * 60
        case .longBreak: Double(c.longBreakMinutes) * 60
        }
    }

    public func remaining(at now: Date, config c: PomodoroConfig = PomodoroConfig()) -> TimeInterval {
        guard let s = phaseStart else { return 0 }
        let elapsed = (pausedAt ?? now).timeIntervalSince(s) - pausedTotal
        return max(0, (length(c) - elapsed).rounded())
    }

    public mutating func start(projectID: Int64?, taskID: Int64?, now: Date, config: PomodoroConfig) {
        let rev = revision
        self = PomodoroState(phase: .work, phaseStart: now, projectID: projectID, taskID: taskID, segmentStart: now)
        revision = rev
    }

    public mutating func pause(at now: Date) {
        guard isRunning else { return }
        pausedAt = now
        lastSeen = nil
        if phase == .work, let s = segmentStart { pendingSegments.append(DateInterval(start: s, end: max(s, now))); segmentStart = nil }
    }

    public mutating func resume(at now: Date) {
        guard let p = pausedAt else { return }
        pausedTotal += now.timeIntervalSince(p)
        pausedAt = nil
        lastSeen = nil
        if phase == .work { segmentStart = now }
    }

    /// Moves through every phase that ended by `now`; returns the work actually done in completed work phases.
    /// If the running app has not seen the timer for a while (sleep, app closed), the timer ends where it was last seen.
    /// After the long break the timer stops and waits for the next start.
    public mutating func advance(to now: Date, config c: PomodoroConfig) -> [DateInterval] {
        if isRunning, let seen = lastSeen, now.timeIntervalSince(seen) > Self.interruptionGap {
            var done = advancePhases(to: seen, c)
            if phase != .idle { done += stop(at: seen) }
            interruptedAt = seen
            return done
        }
        return advancePhases(to: now, c)
    }

    private mutating func advancePhases(to now: Date, _ c: PomodoroConfig) -> [DateInterval] {
        var done: [DateInterval] = []
        while isRunning, let s = phaseStart {
            let end = s.addingTimeInterval(pausedTotal + length(c))
            guard end <= now else { break }
            let next: Phase
            if phase == .work {
                done += pendingSegments + (segmentStart.map { [DateInterval(start: $0, end: max($0, end))] } ?? [])
                completedWork += 1
                next = completedWork % max(1, c.longBreakEvery) == 0 ? .longBreak : .shortBreak
            } else if phase == .longBreak {
                next = .idle
            } else {
                next = .work
            }
            phase = next; phaseStart = next == .idle ? nil : end; pausedTotal = 0; pendingSegments = []
            segmentStart = next == .work ? end : nil
            if next == .idle { lastSeen = nil }
        }
        return done.filter { $0.duration > 0 }
    }

    /// Ends the timer; a work phase in progress is recorded up to now.
    public mutating func stop(at now: Date) -> [DateInterval] {
        var done: [DateInterval] = []
        if phase == .work {
            done = pendingSegments + (segmentStart.map { [DateInterval(start: $0, end: max($0, now))] } ?? [])
        }
        let keepProject = projectID, keepTask = taskID, rev = revision
        self = .idle
        projectID = keepProject; taskID = keepTask; revision = rev
        return done.filter { $0.duration > 0 }
    }
}

// MARK: Store

extension Store {
    func createWorkTables() throws {
        try exec("""
        CREATE TABLE IF NOT EXISTS work_records(
          id INTEGER PRIMARY KEY, project_id INTEGER REFERENCES projects(id) ON DELETE SET NULL, task_id INTEGER,
          start REAL NOT NULL, end REAL NOT NULL, source TEXT NOT NULL);
        CREATE INDEX IF NOT EXISTS work_records_start ON work_records(start);
        """)
    }

    @discardableResult
    public func addWorkRecord(projectID: Int64?, taskID: Int64?, start: Date, end: Date, source: WorkSource) throws -> Int64 {
        try sync {
            try run("INSERT INTO work_records(project_id, task_id, start, end, source) VALUES(?,?,?,?,?)",
                    [projectID, taskID, start.timeIntervalSince1970, end.timeIntervalSince1970, source.rawValue])
            return sqlite3_last_insert_rowid(db)
        }
    }

    /// Automatic records left open by a crash or quit that never reached a minute.
    @discardableResult
    public func pruneShortAutoRecords(before: Date) throws -> Int {
        try sync {
            try run("DELETE FROM work_records WHERE source='auto' AND end - start < 60 AND start < ?", [before.timeIntervalSince1970])
            return Int(sqlite3_changes(db))
        }
    }

    public func updateWorkRecordEnd(_ id: Int64, _ end: Date) throws {
        try sync { try run("UPDATE work_records SET end=? WHERE id=?", [end.timeIntervalSince1970, id]) }
    }

    public func setWorkRecordProject(_ id: Int64, _ projectID: Int64?) throws {
        try sync { try run("UPDATE work_records SET project_id=? WHERE id=?", [projectID, id]) }
    }

    public func deleteWorkRecord(_ id: Int64) throws {
        try sync { try run("DELETE FROM work_records WHERE id=?", [id]) }
    }

    /// Records overlapping [from, to).
    public func workRecords(from: Date, to: Date) throws -> [WorkRecord] {
        try sync {
            try query("SELECT id, project_id, task_id, start, end, source FROM work_records WHERE start < ? AND end > ? ORDER BY start",
                      [to.timeIntervalSince1970, from.timeIntervalSince1970], Self.workRecord)
        }
    }

    public func workRecords(projectID: Int64) throws -> [WorkRecord] {
        try sync {
            try query("SELECT id, project_id, task_id, start, end, source FROM work_records WHERE project_id=? ORDER BY start",
                      [projectID], Self.workRecord)
        }
    }

    static func workRecord(_ r: Row) -> WorkRecord {
        WorkRecord(id: r.int64(0), projectID: r.isNull(1) ? nil : r.int64(1), taskID: r.isNull(2) ? nil : r.int64(2),
                   start: r.date(3)!, end: r.date(4)!, source: WorkSource(rawValue: r.text(5)) ?? .manual)
    }

    /// Assigns unassigned automatic records using the saves around them. Returns how many were assigned.
    @discardableResult
    public func attributeUnassignedWork(now: Date, after: TimeInterval = 600) throws -> Int {
        let open = try sync {
            try query("SELECT id, project_id, task_id, start, end, source FROM work_records WHERE project_id IS NULL AND source='auto' AND start > ?",
                      [now.addingTimeInterval(-30 * 86400).timeIntervalSince1970], Self.workRecord)
        }
        var n = 0
        for r in open {
            let saves = try sync {
                try query("SELECT project_id, taken_at FROM snapshots WHERE taken_at BETWEEN ? AND ?",
                          [r.start.timeIntervalSince1970, r.end.addingTimeInterval(after).timeIntervalSince1970]) { ($0.int64(0), $0.date(1)!) }
            }
            if let p = WorkStats.attribute(DateInterval(start: r.start, end: r.end), pomodoroProject: nil, saves: saves, after: after) {
                try setWorkRecordProject(r.id, p); n += 1
            }
        }
        return n
    }

    public func pomodoro() throws -> PomodoroState {
        try setting("pomodoro.state").flatMap { try? JSONDecoder().decode(PomodoroState.self, from: Data($0.utf8)) } ?? .idle
    }

    /// Saves `s` only if the stored revision is still `expecting` (the app and the MCP helper both write the timer).
    /// Returns false when someone else saved in between; the caller should reload instead.
    @discardableResult
    public func savePomodoro(_ s: PomodoroState, expecting: Int) throws -> Bool {
        var next = s
        next.revision = expecting + 1
        let json = String(decoding: try JSONEncoder().encode(next), as: UTF8.self)
        return try sync {
            if expecting == 0 {
                try run("INSERT INTO settings(key, value) SELECT 'pomodoro.state', ? WHERE NOT EXISTS (SELECT 1 FROM settings WHERE key='pomodoro.state')", [json])
                if sqlite3_changes(db) > 0 { return true }
            }
            try run("UPDATE settings SET value=? WHERE key='pomodoro.state' AND COALESCE(json_extract(value, '$.revision'), 0)=?", [json, expecting])
            return sqlite3_changes(db) > 0
        }
    }

    public func pomodoroConfig() throws -> PomodoroConfig {
        try setting("pomodoro.config").flatMap { try? JSONDecoder().decode(PomodoroConfig.self, from: Data($0.utf8)) } ?? PomodoroConfig()
    }

    public func savePomodoroConfig(_ c: PomodoroConfig) throws {
        try setSetting("pomodoro.config", String(decoding: try JSONEncoder().encode(c), as: UTF8.self))
    }
}
