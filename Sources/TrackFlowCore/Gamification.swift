import Foundation

/// A parody "where am I as a music maker" rank, from three habits: how often you work, how often you start
/// something new, and how fast you finish. Thresholds are a joke with some data behind them, not an assessment.
public enum CreatorRank: Int, CaseIterable, Comparable, Sendable {
    case amateur, hobbyist, dtmer, midP, pro, hitmaker

    public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }

    public var label: String {
        switch self {
        case .amateur: L("素人", "Newbie")
        case .hobbyist: L("趣味の人", "Weekend Tinkerer")
        case .dtmer: L("DTMer", "Bedroom Producer")
        case .midP: L("中堅ボカロP", "Seasoned Vocaloid Producer")
        case .pro: L("プロ", "Pro")
        case .hitmaker: L("売れっ子作家", "Hit Songwriter")
        }
    }

    public var flavor: String {
        switch self {
        case .amateur: L("DAW を開いた回数より、サンプルパックを買った回数のほうが多い。", "You've bought more sample packs than you've opened your DAW.")
        case .hobbyist: L("週末の夜にだけ現れる。完成より、いじっている時間そのものが楽しい。", "Only appears on weekend nights. Tinkering is more fun than finishing.")
        case .dtmer: L("ループは無限に作れる。8小節の先が、少しだけ遠い。", "Can make infinite loops. Bar 9 feels just a little far away.")
        case .midP: L("投稿のたびに「今回は自信作」と言っている。だいたい本当。", "Says \"this one's my best\" with every upload. Usually true.")
        case .pro: L("締切にも、クライアントの赤入れにも、もう驚かない。", "Deadlines and client revisions no longer faze you.")
        case .hitmaker: L("朝起きたら新しい依頼が3件届いている。寝た記憶はあまりない。", "Wake up to 3 new requests. You barely remember sleeping.")
        }
    }

    /// Lowest total score of this rank.
    var lowerBound: Double { [0, 15, 30, 45, 60, 78][rawValue] }
    var next: CreatorRank? { CreatorRank(rawValue: rawValue + 1) }
}

public struct CreatorStats: Equatable, Sendable {
    /// Work days per week over the last 8 weeks (05:00 work days).
    public var workDaysPerWeek: Double
    /// Projects started per month over the last 12 months.
    public var newProjectsPerMonth: Double
    /// Median days from start to finish of the projects completed in the last 12 months.
    public var medianDaysToFinish: Double?
    public var completedLastYear: Int
    public var startedLastYear: Int
    /// Share of work days with activity between 00:00 and 05:00.
    public var lateNightShare: Double

    public init(workDaysPerWeek: Double, newProjectsPerMonth: Double, medianDaysToFinish: Double?, completedLastYear: Int,
                startedLastYear: Int, lateNightShare: Double) {
        self.workDaysPerWeek = workDaysPerWeek; self.newProjectsPerMonth = newProjectsPerMonth
        self.medianDaysToFinish = medianDaysToFinish; self.completedLastYear = completedLastYear
        self.startedLastYear = startedLastYear; self.lateNightShare = lateNightShare
    }
}

public struct CreatorProject: Sendable {
    public var start: Date?
    /// Set for completed projects (their last save).
    public var completedAt: Date?
    public init(start: Date?, completedAt: Date?) { self.start = start; self.completedAt = completedAt }
}

public struct RankReport: Sendable {
    public var rank: CreatorRank
    public var next: CreatorRank?
    /// 0–100.
    public var score: Double
    /// Progress from this rank's threshold to the next one (1 at the top rank).
    public var progress: Double
    /// Axis scores 0–100.
    public var frequency: Double, creation: Double, speed: Double
    /// Set when the score would allow a higher rank but finished songs do not.
    public var capReason: String?
    public var hint: String
    public var nicknames: [String]
    public var stats: CreatorStats
}

public enum Gamification {
    static let weights = (frequency: 0.40, creation: 0.25, speed: 0.35)
    static let frequencyCurve: [(Double, Double)] = [(0, 0), (0.5, 15), (1, 30), (2, 50), (3, 65), (4, 80), (5, 90), (6, 100)]
    static let creationCurve: [(Double, Double)] = [(0, 0), (0.25, 20), (0.5, 35), (1, 55), (2, 75), (4, 100)]
    static let speedCurve: [(Double, Double)] = [(7, 100), (14, 90), (30, 75), (60, 55), (120, 35), (240, 15), (365, 5)]
    /// Finished songs in the last year needed for the top ranks.
    static let gates: [CreatorRank: (completed: Int, medianDays: Double?)] = [.pro: (3, nil), .hitmaker: (10, 30)]

    public static func stats(projects: [CreatorProject], activity: [Date], now: Date, calendar: Calendar = .current) -> CreatorStats {
        let today = Pacemaker.workDay(now, calendar: calendar)
        let windowStart = calendar.date(byAdding: .day, value: -55, to: today)!
        var days: Set<Date> = [], lateDays: Set<Date> = []
        for t in activity where t <= now {
            let d = Pacemaker.workDay(t, calendar: calendar)
            guard d >= windowStart else { continue }
            days.insert(d)
            if calendar.component(.hour, from: t) < Pacemaker.dayStartHour { lateDays.insert(d) }
        }
        let yearAgo = calendar.date(byAdding: .day, value: -365, to: now)!
        let started = projects.filter { ($0.start ?? .distantPast) >= yearAgo }.count
        let finished = projects.compactMap { p -> Double? in
            guard let end = p.completedAt, end >= yearAgo, let start = p.start else { return nil }
            return max(0, (calendar.dateComponents([.day], from: calendar.startOfDay(for: start), to: calendar.startOfDay(for: end)).day ?? 0).double)
        }.sorted()
        let median: Double? = finished.isEmpty ? nil
            : finished.count % 2 == 1 ? finished[finished.count / 2] : (finished[finished.count / 2 - 1] + finished[finished.count / 2]) / 2
        return CreatorStats(workDaysPerWeek: Double(days.count) / 8, newProjectsPerMonth: Double(started) / 12,
                            medianDaysToFinish: median, completedLastYear: finished.count, startedLastYear: started,
                            lateNightShare: days.isEmpty ? 0 : Double(lateDays.count) / Double(days.count))
    }

    public static func evaluate(_ s: CreatorStats) -> RankReport {
        let f = curve(frequencyCurve, s.workDaysPerWeek)
        let c = curve(creationCurve, s.newProjectsPerMonth)
        let v = s.medianDaysToFinish.map { curve(speedCurve, $0) } ?? 0
        let score = min(100, weights.frequency * f + weights.creation * c + weights.speed * v)
        let byScore = CreatorRank.allCases.last { score >= $0.lowerBound } ?? .amateur
        var rank = byScore
        var capReason: String?
        while let gate = gates[rank], !passes(gate, s) {
            capReason = L("点数は「\(byScore.label)」相当ですが、直近1年の完成が \(s.completedLastYear) 曲のため「\(CreatorRank(rawValue: rank.rawValue - 1)!.label)」止まりです", "Your score is worth \"\(byScore.label)\", but with only \(s.completedLastYear) \(s.completedLastYear == 1 ? "song" : "songs") finished in the last year you are held at \"\(CreatorRank(rawValue: rank.rawValue - 1)!.label)\"")
            rank = CreatorRank(rawValue: rank.rawValue - 1)!
        }
        let next = rank.next
        let progress: Double
        if let next { progress = min(1, max(0, (score - rank.lowerBound) / (next.lowerBound - rank.lowerBound))) } else { progress = 1 }
        return RankReport(rank: rank, next: next, score: score, progress: progress, frequency: f, creation: c, speed: v,
                          capReason: capReason, hint: hint(s, rank: rank, next: next, score: score, f: f, c: c, v: v),
                          nicknames: nicknames(s), stats: s)
    }

    static func passes(_ gate: (completed: Int, medianDays: Double?), _ s: CreatorStats) -> Bool {
        s.completedLastYear >= gate.completed && (gate.medianDays.map { (s.medianDaysToFinish ?? .infinity) <= $0 } ?? true)
    }

    static func hint(_ s: CreatorStats, rank: CreatorRank, next: CreatorRank?, score: Double, f: Double, c: Double, v: Double) -> String {
        guard let next else { return L("頂点です。あとは体を大事に。", "You're at the top. Take care of your body from here.") }
        if let gate = gates[next], score >= next.lowerBound, !passes(gate, s) {
            let more = max(0, gate.completed - s.completedLastYear)
            if more > 0 { return L("あと \(more) 曲完成させると「\(next.label)」", "Finish \(more) more \(more == 1 ? "song" : "songs") to reach \"\(next.label)\"") }
            return L("完成までの日数を \(Int(gate.medianDays ?? 0)) 日以内にすると「\(next.label)」", "Get your time to finish within \(Int(gate.medianDays ?? 0)) days to reach \"\(next.label)\"")
        }
        let need = next.lowerBound - score
        func one(_ x: Double) -> String { x == x.rounded() ? String(Int(x)) : String(format: "%.1f", x) }
        // Raise one habit alone, the cheapest first: work days, then finishing speed, then new projects.
        let fTarget = f + need / weights.frequency
        if fTarget <= 100, let days = inverse(frequencyCurve, fTarget) {
            let target = (days * 2).rounded(.up) / 2
            return L("作業日を週 \(one(s.workDaysPerWeek)) 日 → \(one(target)) 日にすると「\(next.label)」", "Go from \(one(s.workDaysPerWeek)) to \(one(target)) work days a week to reach \"\(next.label)\"")
        }
        if s.medianDaysToFinish == nil { return L("まず1曲完成させると、完成の速さにも点が付きます", "Finish one song first, and finishing speed will start earning points too") }
        let vTarget = v + need / weights.speed
        if vTarget <= 100, let target = inverse(speedCurve, vTarget) {
            return L("完成までを \(Int(s.medianDaysToFinish!)) 日 → \(Int(target.rounded(.down))) 日に縮めると「\(next.label)」", "Cut your time to finish from \(Int(s.medianDaysToFinish!)) to \(Int(target.rounded(.down))) days to reach \"\(next.label)\"")
        }
        let cTarget = c + need / weights.creation
        if cTarget <= 100, let perMonth = inverse(creationCurve, cTarget) {
            return L("新しいプロジェクトを月 \(one(s.newProjectsPerMonth)) → \(one((perMonth * 10).rounded(.up) / 10)) 件にすると「\(next.label)」", "Go from \(one(s.newProjectsPerMonth)) to \(one((perMonth * 10).rounded(.up) / 10)) new projects a month to reach \"\(next.label)\"")
        }
        return L("作業日と完成の両方を伸ばすと「\(next.label)」", "Raise both work days and finished songs to reach \"\(next.label)\"")
    }

    static func nicknames(_ s: CreatorStats) -> [String] {
        var out: [String] = []
        if s.startedLastYear >= 6 && s.completedLastYear == 0 { out.append(L("名曲のイントロ職人", "Master of Great Intros")) }
        if s.lateNightShare >= 0.5 && s.workDaysPerWeek > 0 { out.append(L("深夜の住人", "Night Owl Resident")) }
        if let m = s.medianDaysToFinish, m <= 14 { out.append(L("締切に強い人", "Deadline Slayer")) }
        if s.workDaysPerWeek >= 5 { out.append(L("DAW に住んでいる", "Lives in the DAW")) }
        if s.workDaysPerWeek == 0 && s.startedLastYear > 0 { out.append(L("充電期間中", "Recharging")) }
        return out
    }

    /// Piecewise-linear lookup; clamps outside the points.
    static func curve(_ pts: [(Double, Double)], _ x: Double) -> Double {
        guard let first = pts.first, let last = pts.last else { return 0 }
        if x <= first.0 { return first.1 }
        if x >= last.0 { return last.1 }
        for (a, b) in zip(pts, pts.dropFirst()) where x <= b.0 {
            return a.1 + (b.1 - a.1) * (x - a.0) / (b.0 - a.0)
        }
        return last.1
    }

    /// The x where the (monotonic) curve reaches y; nil when it never does.
    static func inverse(_ pts: [(Double, Double)], _ y: Double) -> Double? {
        for (a, b) in zip(pts, pts.dropFirst()) where (a.1 <= y && y <= b.1) || (b.1 <= y && y <= a.1) {
            return a.1 == b.1 ? a.0 : a.0 + (b.0 - a.0) * (y - a.1) / (b.1 - a.1)
        }
        if let first = pts.first, (pts.last!.1 < first.1 ? y >= first.1 : y <= first.1) { return first.0 }
        return nil
    }
}

private extension Int { var double: Double { Double(self) } }
