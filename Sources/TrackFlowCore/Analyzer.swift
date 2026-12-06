import Foundation

public struct TaskSuggestion: Equatable, Hashable, Sendable {
    public var title: String
    public var stage: Stage
    public var source: TaskSource
    public init(title: String, stage: Stage, source: TaskSource) { self.title = title; self.stage = stage; self.source = source }
}

public struct SimilarProject: Equatable, Sendable {
    public var name: String
    public var similarity: Double
    /// Days the similar (completed) project took from its most similar snapshot to its last one.
    public var daysToFinish: Double?
}

public struct ProjectAnalysis: Sendable {
    public var project: Project
    public var history: [ProgressPoint]
    public var latest: Snapshot?
    public var breakdown: ProgressScorer.Breakdown?
    public var pace: PaceReport
    public var plan: SchedulePlan
    public var tasks: [TaskItem]
    public var suggestions: [TaskSuggestion]
    public var similar: [SimilarProject]
    public var lastActivity: Date?
    /// Latest snapshot of a set in the project folder itself (not a Backup copy).
    public var latestLive: Snapshot?
    /// Session-based plan (free slots, health limits, beast mode).
    public var planner: PlannerResult = PlannerResult(sessions: [], restDays: [], requiredMinutes: 0, availableMinutes: nil, feasible: true, adjustments: [])
    public var sessionMinutes: Int = 180
    public var sessionMeasured = false
    /// True when the session length comes from tracked work time (not save timestamps).
    public var sessionTracked = false
    /// Tracked minutes for this project (all time).
    public var trackedMinutes = 0
    public var pointsPerHour: Double = 0
    public var skippedDays: Set<Date> = []
    /// What `planner` was computed from; shared planning re-plans every project from these.
    public var plannerInput: PlannerInput?
    /// Where `pace.startDate` came from.
    public var startSource: StartSource?

    public var sharedItem: Planner.SharedItem? {
        plannerInput.map { Planner.SharedItem(id: project.id, name: project.displayName, status: project.status, kind: project.kind,
                                              lastActivity: lastActivity, input: $0, finishP90: pace.projectedFinishP90) }
    }
}

public enum Analyzer {
    public static func analyze(store: Store, project: Project, workWeekdays: Set<Int>, now: Date = Date(),
                               calendar: Calendar = .current, embeddings: [Int64: [Float]] = [:],
                               priorVelocity: Double? = nil, allProjects: [Project] = [], blockedDates: Set<Date> = [],
                               events: [CalendarEvent] = [], settings: PlannerSettings = PlannerSettings()) throws -> ProjectAnalysis {
        let snaps = try store.snapshots(projectID: project.id)
        let history = snaps.map { ProgressPoint(date: $0.takenAt, score: $0.score) }
        let latest = snaps.last
        let breakdown = latest.map { ProgressScorer.score($0.metrics, targetSeconds: project.targetSeconds) }
        let start = project.start(firstSnapshot: snaps.first?.takenAt)
        var pace = Pacemaker.evaluate(PaceInput(history: history, startDate: start?.date, deadline: project.deadline,
                                                now: now, priorVelocity: priorVelocity), calendar: calendar)
        if project.status == .completed { pace.status = .done }
        let tasks = try store.tasks(projectID: project.id)
        var plan = Scheduler.plan(ScheduleInput(currentScore: project.status == .completed ? 100 : pace.currentScore,
                                                deadline: project.deadline, now: now,
                                                velocityPerActiveDay: pace.velocityPerActiveDay > 0 ? pace.velocityPerActiveDay : (priorVelocity ?? 5),
                                                workWeekdays: workWeekdays, tasks: tasks, blockedDates: blockedDates), calendar: calendar)
        // The scheduler assumes every chosen weekday is worked; extend to the date the observed rhythm reaches 100 with 90 % odds.
        if let p90 = pace.projectedFinishP90 {
            plan.adjustments = plan.adjustments.map { adj in
                if case .extendDeadline(let d) = adj, p90 > d { return .extendDeadline(p90) }
                return adj
            }
        }
        let suggestions = latest.map { TaskSuggester.suggest(metrics: $0.metrics, targetSeconds: project.targetSeconds, existing: tasks) } ?? []
        let similar = latest.flatMap { l in embeddings[l.id].map { similarProjects(to: $0, excluding: project.id, store: store, embeddings: embeddings, projects: allProjects) } } ?? []
        var a = ProjectAnalysis(project: project, history: history, latest: latest, breakdown: breakdown, pace: pace, plan: plan,
                                tasks: tasks, suggestions: suggestions, similar: similar, lastActivity: latest?.takenAt,
                                latestLive: snaps.last { $0.source == .live })
        a.startSource = start?.source

        // Session-based plan: velocity per work day ÷ measured session length = points per hour.
        let records = try store.workRecords(projectID: project.id)
        a.trackedMinutes = WorkStats.minutes(records)
        let tracked = WorkStats.sessionMinutes(records, calendar: calendar)
        let measured = tracked ?? Planner.measuredSessionMinutes(history, calendar: calendar)
        a.sessionMinutes = measured ?? settings.defaultSessionMinutes
        a.sessionMeasured = measured != nil
        a.sessionTracked = tracked != nil
        let perDay = pace.velocityPerActiveDay > 0 ? pace.velocityPerActiveDay : (priorVelocity ?? 5)
        a.pointsPerHour = perDay / (Double(a.sessionMinutes) / 60)
        a.skippedDays = try store.skippedDays(projectID: project.id)
        let input = PlannerInput(currentScore: project.status == .completed ? 100 : pace.currentScore, deadline: project.deadline,
                                 now: now, pointsPerHour: a.pointsPerHour, workWeekdays: workWeekdays, tasks: tasks,
                                 events: events, skippedDays: a.skippedDays.union(blockedDates), settings: settings,
                                 beastUntil: project.beastUntil)
        a.plannerInput = input
        // Stand-alone plan; the app replaces it with the shared one (Analyzer.shareTime) once every project is analysed.
        var planner = Planner.plan(input, calendar: calendar)
        // Extend to the date the observed rhythm reaches 100 with 90 % odds when that is later than the plan's last session.
        if let p90 = pace.projectedFinishP90 {
            planner.adjustments = planner.adjustments.map { adj in
                if case .extendDeadline(let d) = adj, p90 > d { return .extendDeadline(p90) }
                return adj
            }
        }
        a.planner = planner
        return a
    }

    /// Re-plans all projects together so they share one person's free time (see SPEC「複数プロジェクトでの作業時間の分け合い」).
    public static func shareTime(_ analyses: inout [Int64: ProjectAnalysis], calendar: Calendar = .current) {
        let plans = Planner.planShared(analyses.values.compactMap(\.sharedItem), calendar: calendar)
        for (id, p) in plans { analyses[id]?.planner = p }
    }

    /// Median velocity (points per active day) across other projects with enough history.
    public static func priorVelocity(store: Store, excluding projectID: Int64?, calendar: Calendar = .current) throws -> Double? {
        let own = projectVelocities(try store.allSnapshots(), calendar: calendar)
        return median(own.filter { $0.key != projectID }.map(\.value))
    }

    /// `priorVelocity` for many projects from a single read of the snapshots (reload asks for every project).
    public static func priorVelocities(store: Store, projectIDs: [Int64], calendar: Calendar = .current) throws -> [Int64: Double?] {
        let own = projectVelocities(try store.allSnapshots(), calendar: calendar)
        return Dictionary(uniqueKeysWithValues: projectIDs.map { id in (id, median(own.filter { $0.key != id }.map(\.value))) })
    }

    /// Each project's own velocity, for projects with at least three day-to-day gains and a positive mean.
    static func projectVelocities(_ snapshots: [Snapshot], calendar: Calendar) -> [Int64: Double] {
        Dictionary(grouping: snapshots, by: \.projectID).compactMapValues { snaps in
            let daily = Pacemaker.dailyLast(snaps.map { ProgressPoint(date: $0.takenAt, score: $0.score) }, calendar: calendar)
            let deltas = zip(daily.dropFirst(), daily).map { $0.score - $1.score }
            guard deltas.count >= 3 else { return nil }
            let v = Pacemaker.trimmedMean(deltas)
            return v > 0 ? v : nil
        }
    }

    static func median(_ xs: [Double]) -> Double? {
        let s = xs.sorted()
        return s.isEmpty ? nil : s[s.count / 2]
    }

    static func similarProjects(to vector: [Float], excluding projectID: Int64, store: Store,
                                embeddings: [Int64: [Float]], projects: [Project]) -> [SimilarProject] {
        guard let all = try? store.allSnapshots() else { return [] }
        let byProject = Dictionary(grouping: all.filter { $0.projectID != projectID }, by: \.projectID)
        let info = Dictionary(uniqueKeysWithValues: projects.map { ($0.id, $0) })
        var out: [SimilarProject] = []
        for (pid, snaps) in byProject {
            let scored = snaps.compactMap { s in embeddings[s.id].map { (s, VectorMath.cosine(vector, $0)) } }
            guard let best = scored.max(by: { $0.1 < $1.1 }), let p = info[pid] else { continue }
            let finish = p.status == .completed ? snaps.last!.takenAt.timeIntervalSince(best.0.takenAt) / 86400 : nil
            out.append(SimilarProject(name: p.name, similarity: best.1, daysToFinish: finish))
        }
        return Array(out.sorted { $0.similarity > $1.similarity }.prefix(5))
    }
}

/// Rule-based task suggestions from what the set is still missing.
public enum TaskSuggester {
    /// Suggestions not covered by an existing task. A task counts as the same suggestion in either language, so a
    /// task added in Japanese is not suggested again in English (and the other way round).
    public static func suggest(metrics m: ALSMetrics, targetSeconds: Double, existing: [TaskItem]) -> [TaskSuggestion] {
        let current = build(metrics: m, targetSeconds: targetSeconds)
        let ja = L10n.$scoped.withValue(.ja) { build(metrics: m, targetSeconds: targetSeconds) }
        let en = L10n.$scoped.withValue(.en) { build(metrics: m, targetSeconds: targetSeconds) }
        let taken = Set(existing.map { normalize($0.title) })
        return current.indices.filter { !taken.contains(normalize(ja[$0].title)) && !taken.contains(normalize(en[$0].title)) }.map { current[$0] }
    }

    static func build(metrics m: ALSMetrics, targetSeconds: Double) -> [TaskSuggestion] {
        var out: [TaskSuggestion] = []
        let content = m.tracksWithAnyClips
        if content < 6 { out.append(.init(title: L("アイデアを広げる（中身のあるトラック6本が目安・現在\(content)本）", "Develop the idea further (aim for 6 tracks with content; currently \(content))"), stage: .sketch, source: .auto)) }
        if m.arrangementSeconds < targetSeconds * 0.9 {
            out.append(.init(title: L("アレンジを目標尺 \(mmss(targetSeconds)) まで伸ばす（現在 \(mmss(m.arrangementSeconds))）", "Extend the arrangement to the target length \(mmss(targetSeconds)) (currently \(mmss(m.arrangementSeconds)))"), stage: .arrange, source: .auto))
        }
        let unplaced = content - m.tracksWithArrangementClips
        if content > 0, unplaced > 0, Double(unplaced) / Double(content) > 0.2 {
            out.append(.init(title: L("セッションのクリップをアレンジに配置する（未配置 \(unplaced) トラック）", "Place the Session clips in the arrangement (\(unplaced) tracks not placed yet)"), stage: .arrange, source: .auto))
        }
        if m.locators.isEmpty, m.arrangementSeconds > targetSeconds * 0.5 {
            out.append(.init(title: L("ロケーターでセクション（イントロ・サビ等）を区切る", "Mark sections (intro, chorus, etc.) with locators"), stage: .arrange, source: .auto))
        }
        let unmixed = content - m.tracksWithMixDevices
        if content > 0, Double(m.tracksWithMixDevices) / Double(content) < 0.6 {
            out.append(.init(title: L("EQ・コンプで各トラックを整える（未処理 \(unmixed) トラック）", "Shape each track with EQ and compression (\(unmixed) tracks untreated)"), stage: .mix, source: .auto))
        }
        if Double(m.automationEnvelopes) < max(4, Double(content) * 0.3) {
            out.append(.init(title: L("オートメーションで展開に動きをつける（現在 \(m.automationEnvelopes) 本）", "Add movement with automation (currently \(m.automationEnvelopes) envelopes)"), stage: .mix, source: .auto))
        }
        if !m.mainTrackDevices.contains(where: ProgressScorer.isMasteringDevice) {
            out.append(.init(title: L("マスターにリミッターを入れて音圧を確認する", "Add a limiter on the master and check the loudness"), stage: .master, source: .auto))
        }
        out.append(.init(title: L("2mix を書き出してリファレンス曲と聴き比べる", "Export a 2mix and compare it with the reference tracks"), stage: .master, source: .auto))
        return out
    }

    static func normalize(_ s: String) -> String {
        // Compare on the part before the "（現在…）" / " (currently …)" detail so a changed count does not re-suggest a task.
        let head = s.range(of: "（").map { String(s[..<$0.lowerBound]) } ?? s
        return (head.range(of: " (").map { String(head[..<$0.lowerBound]) } ?? head).trimmingCharacters(in: .whitespaces)
    }

    public static func mmss(_ seconds: Double) -> String {
        let s = Int(seconds.rounded())
        return "\(s / 60):\(String(format: "%02d", s % 60))"
    }
}
