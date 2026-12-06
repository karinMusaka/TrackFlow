import Foundation

/// EmbeddingGemma 2 for stage judgement, similarity and task stage. Reports are assembled in code (`ProgressReport`).
public actor AIService {
    public let client: OllamaClient
    public var embedModel: String
    private var prototypeVectors: [Stage: [Float]]?
    /// Labels (confirmed, else score stage) the last classification was based on; unchanged + nothing new = nothing to do.
    private var classifiedLabels: [Int64: Stage]?

    public init(client: OllamaClient = OllamaClient(), embedModel: String = "embeddinggemma-2:270m") {
        self.client = client; self.embedModel = embedModel
    }

    public func setModels(embed: String) {
        if embed != embedModel { prototypeVectors = nil; classifiedLabels = nil; phraseCache = [:] }   // vectors of one model never mix with another
        embedModel = embed
    }

    public func status() async -> (online: Bool, embed: Bool) {
        guard let models = try? await client.installedModels() else { return (false, false) }
        func has(_ m: String) -> Bool { models.contains(m) || models.contains(m + ":latest") }
        return (true, has(embedModel))
    }

    func prototypes() async throws -> [Stage: [Float]] {
        if let p = prototypeVectors { return p }
        let stages = Stage.allCases
        let vecs = try await client.embed(model: embedModel, inputs: stages.map { StageClassifier.prototypes[$0]! })
        let p = Dictionary(uniqueKeysWithValues: zip(stages, vecs))
        prototypeVectors = p
        return p
    }

    /// Embeds snapshots that have no vector yet, then re-classifies every snapshot by kNN over other projects'
    /// snapshots (centered vectors; label = confirmed stage, else score stage). Returns the number embedded.
    @discardableResult
    public func embedAndClassify(store: Store) async throws -> Int {
        let pending = try store.snapshotsMissingEmbedding(model: embedModel)
        for chunk in stride(from: 0, to: pending.count, by: 16).map({ Array(pending[$0..<min($0 + 16, pending.count)]) }) {
            let vecs = try await client.embed(model: embedModel, inputs: chunk.map { SnapshotSummarizer.summary($0.metrics) })
            for (s, v) in zip(chunk, vecs) { try store.saveEmbedding(snapshotID: s.id, model: embedModel, vector: v) }
        }
        let all = try store.allSnapshots()
        // Every snapshot is judged against all others (N²): only redo it when a vector or a label changed.
        let labels = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0.confirmedStage ?? $0.stage) })
        if pending.isEmpty, labels == classifiedLabels { return 0 }
        let raw = try store.embeddings(model: embedModel)
        let centered = Self.centered(raw)
        let labelled: [(project: Int64, stage: Stage, vector: [Float])] = all.compactMap { s in
            centered[s.id].map { (s.projectID, s.confirmedStage ?? s.stage, $0) }
        }
        for s in all {
            guard let v = centered[s.id], let rv = raw[s.id] else { continue }
            let others = labelled.filter { $0.project != s.projectID }.map { ($0.stage, $0.vector) }
            let r = others.count >= StageClassifier.minNeighbours
                ? StageClassifier.classify(vector: v, prototypes: [:], exemplars: others)
                : StageClassifier.classify(vector: rv, prototypes: try await prototypes(), exemplars: [])
            // Write only what changed.
            if s.aiStage != r.stage || abs((s.aiConfidence ?? -1) - r.confidence) > 1e-9 {
                try store.setAIStage(snapshotID: s.id, stage: r.stage, confidence: r.confidence)
            }
        }
        classifiedLabels = labels
        return pending.count
    }

    /// Mean-centered snapshot vectors (used for kNN and similar-project search).
    public func embeddings(store: Store) throws -> [Int64: [Float]] {
        Self.centered(try store.embeddings(model: embedModel))
    }

    static func centered(_ raw: [Int64: [Float]]) -> [Int64: [Float]] {
        let mean = VectorMath.mean(Array(raw.values))
        return raw.mapValues { VectorMath.center($0, mean) }
    }

    /// 似た過去作: projects whose profile (plan + what the set contains) is closest to this one's.
    /// Only profiles whose text changed are re-embedded; vectors are centered because every profile shares one layout.
    public func pastWorks(store: Store, projectID: Int64, limit: Int = 3) async throws -> [PastWork] {
        var texts: [Int64: (text: String, hash: String)] = [:]
        for p in try store.projects() {
            let t = ProjectProfile.text(project: p, plan: try store.plan(projectID: p.id), metrics: try store.snapshots(projectID: p.id).last?.metrics)
            texts[p.id] = (t, ProjectProfile.hash(t))
        }
        var vecs: [Int64: [Float]] = [:]
        var missing: [Int64] = []
        for (id, t) in texts {
            if let v = try store.profileEmbedding(projectID: id, model: embedModel, textHash: t.hash) { vecs[id] = v } else { missing.append(id) }
        }
        for chunk in stride(from: 0, to: missing.count, by: 16).map({ Array(missing[$0..<min($0 + 16, missing.count)]) }) {
            let out = try await client.embed(model: embedModel, inputs: chunk.map { texts[$0]!.text })
            for (id, v) in zip(chunk, out) {
                try store.saveProfileEmbedding(projectID: id, model: embedModel, textHash: texts[id]!.hash, vector: v)
                vecs[id] = v
            }
        }
        let centered = Self.centered(vecs)
        guard let me = centered[projectID] else { return [] }
        return Array(centered.filter { $0.key != projectID }
            .map { PastWork(projectID: $0.key, similarity: VectorMath.cosine(me, $0.value)) }
            .sorted { $0.similarity > $1.similarity }.prefix(limit))
    }

    private var phraseCache: [String: [Float]] = [:]

    private func vectors(for texts: [String]) async throws -> [[Float]] {
        let missing = Array(Set(texts.filter { phraseCache[$0] == nil }))
        if !missing.isEmpty {
            let vecs = try await client.embed(model: embedModel, inputs: missing)
            for (t, v) in zip(missing, vecs) { phraseCache[t] = v }
        }
        return texts.map { phraseCache[$0] ?? [] }
    }

    /// Stage for a task title: kNN over per-stage example phrases plus the user's existing tasks.
    public func inferStage(for title: String, knownTasks: [TaskItem] = []) async throws -> Stage {
        var labelled: [(Stage, String)] = StageClassifier.taskExamples.flatMap { st, xs in xs.map { (st, $0) } }
        labelled += knownTasks.map { ($0.stage, $0.title) }
        let vecs = try await vectors(for: labelled.map(\.1) + [title])
        let exemplars = zip(labelled.map(\.0), vecs.dropLast()).map { ($0, $1) }
        return StageClassifier.classify(vector: vecs.last!, prototypes: [:], exemplars: exemplars, k: 5).stage
    }
}

/// Measurement facts as plain text (shown in the report tab and returned over MCP for an outside AI to write prose from).
public enum ReportPrompt {
    public static func facts(_ a: ProjectAnalysis) -> String {
        let df = DateFormatter()
        df.locale = L10n.current.locale
        df.dateFormat = "yyyy-MM-dd(E)"
        func d(_ x: Date?) -> String { x.map(df.string) ?? L("不明", "unknown") }
        func n(_ x: Double?, _ p: Int = 1) -> String { x.map { String(format: "%.\(p)f", $0) } ?? L("不明", "unknown") }

        var lines: [String] = []
        lines.append(L("# プロジェクト: \(a.project.name)（状態: \(a.project.status.label)）", "# Project: \(a.project.name) (status: \(a.project.status.label))"))
        lines.append(L("今日: \(d(Date()))  締切: \(d(a.project.deadline))  開始: \(d(a.pace.startDate))  最終保存: \(d(a.lastActivity))", "Today: \(d(Date()))  Deadline: \(d(a.project.deadline))  Start: \(d(a.pace.startDate))  Last saved: \(d(a.lastActivity))"))
        if let b = a.breakdown {
            lines.append(L("進捗スコア: \(n(b.total)) / 100（工程: \(b.stage.label)）", "Progress score: \(n(b.total)) / 100 (stage: \(b.stage.label))"))
            lines.append(L("内訳: スケッチ \(Int(b.sketch * 100))% / アレンジ \(Int(b.arrange * 100))% / ミックス \(Int(b.mix * 100))% / マスター \(Int(b.master * 100))%", "Breakdown: Sketch \(Int(b.sketch * 100))% / Arrangement \(Int(b.arrange * 100))% / Mix \(Int(b.mix * 100))% / Master \(Int(b.master * 100))%"))
        }
        if let ai = a.latest?.aiStage {
            lines.append(L("EmbeddingGemma 2 の工程判定: \(ai.label)（確信度 \(n((a.latest?.aiConfidence ?? 0) * 100, 0))%）", "EmbeddingGemma 2 stage estimate: \(ai.label) (confidence \(n((a.latest?.aiConfidence ?? 0) * 100, 0))%)"))
        }
        if let m = a.latest?.metrics {
            lines.append(L("アレンジ長: \(TaskSuggester.mmss(m.arrangementSeconds))（目標 \(TaskSuggester.mmss(a.project.targetSeconds))）、テンポ \(Int(m.tempo))", "Arrangement length: \(TaskSuggester.mmss(m.arrangementSeconds)) (target \(TaskSuggester.mmss(a.project.targetSeconds))), tempo \(Int(m.tempo))"))
            lines.append(L("トラック: オーディオ \(m.audioTracks) / MIDI \(m.midiTracks) / リターン \(m.returnTracks)、クリップのあるトラック \(m.tracksWithAnyClips)、アレンジ配置済み \(m.tracksWithArrangementClips)", "Tracks: audio \(m.audioTracks) / MIDI \(m.midiTracks) / return \(m.returnTracks), tracks with clips \(m.tracksWithAnyClips), tracks placed in arrangement \(m.tracksWithArrangementClips)"))
            lines.append(L("EQ・コンプ処理済みトラック: \(m.tracksWithMixDevices)、オートメーション: \(m.automationEnvelopes) 本、マスターチェーン: \(m.mainTrackDevices.isEmpty ? "なし" : m.mainTrackDevices.joined(separator: ", "))", "Tracks with EQ/compression: \(m.tracksWithMixDevices), automation envelopes: \(m.automationEnvelopes), master chain: \(m.mainTrackDevices.isEmpty ? "none" : m.mainTrackDevices.joined(separator: ", "))"))
        }
        let p = a.pace
        lines.append(L("ペース判定: \(p.status.label)\(p.provisional ? "（暫定: 作業日の記録が\(p.activeDaysTotal)日分しかなく、統計の信頼度は低い）" : "")", "Pace verdict: \(p.status.label)\(p.provisional ? " (provisional: only \(p.activeDaysTotal) work days recorded, so the statistics are unreliable)" : "")"))
        lines.append(L("作業日あたりの進捗: \(n(p.velocityPerActiveDay)) 点、作業頻度: 直近 \(p.activeDaysLast28) 日稼働（稼働率 \(n(p.activeDayRate * 100, 0))%）、1日平均 \(n(p.pacePerCalendarDay)) 点\(p.usedPrior ? "（履歴が少ないため他プロジェクトの平均で補正）" : "")", "Progress per work day: \(n(p.velocityPerActiveDay)) points, work frequency: \(p.activeDaysLast28) active days in the last 28 (\(n(p.activeDayRate * 100, 0))% active rate), \(n(p.pacePerCalendarDay)) points per calendar day\(p.usedPrior ? " (adjusted by the average of other projects because there is little history)" : "")"))
        if let e = p.expectedScoreNow { lines.append(L("計画線上の今日の目標: \(n(e)) 点、差: \(p.deviationPoints >= 0 ? "+" : "")\(n(p.deviationPoints)) 点", "Today's target on the plan line: \(n(e)) points, difference: \(p.deviationPoints >= 0 ? "+" : "")\(n(p.deviationPoints)) points")) }
        lines.append(L("予測完成日: 早ければ \(d(p.projectedFinishP10))、中央 \(d(p.projectedFinishP50))、遅ければ \(d(p.projectedFinishP90))", "Projected finish: earliest \(d(p.projectedFinishP10)), median \(d(p.projectedFinishP50)), latest \(d(p.projectedFinishP90))"))
        if let prob = p.probabilityOnTime { lines.append(L("締切に間に合う確率: \(n(prob * 100, 0))%、余裕日数: \(n(p.daysOfSlack, 0)) 日", "Probability of meeting the deadline: \(n(prob * 100, 0))%, days of slack: \(n(p.daysOfSlack, 0))")) }
        if let r = p.requiredPacePerDay { lines.append(L("締切に必要な1日あたり進捗: \(n(r)) 点", "Progress needed per day to meet the deadline: \(n(r)) points")) }
        let pl = a.planner
        lines.append(L("1回の作業時間: \(a.sessionMinutes) 分\(a.sessionMeasured ? "（保存記録から実測）" : "（既定値）")、1時間あたりの進捗: \(n(a.pointsPerHour)) 点", "Work session length: \(a.sessionMinutes) min\(a.sessionMeasured ? " (measured from save history)" : " (default)"), progress per hour: \(n(a.pointsPerHour)) points"))
        lines.append(L("必要な作業時間: \(n(Double(pl.requiredMinutes) / 60)) 時間", "Required work time: \(n(Double(pl.requiredMinutes) / 60)) hours") + (pl.availableMinutes.map { L("、締切までに作業できる時間: \(n(Double($0) / 60)) 時間（カレンダーの予定と健康上の上限を考慮）", ", time available before the deadline: \(n(Double($0) / 60)) hours (taking calendar events and the health cap into account)") } ?? ""))
        if let b = a.project.beastUntil, b >= Calendar.current.startOfDay(for: Date()) { lines.append(L("ビーストモード: \(d(b)) まで有効（健康上の上限なし）", "Beast Mode: active until \(d(b)) (no health cap)")) }
        if !pl.restDays.isEmpty { lines.append(L("健康のための休み: ", "Rest days for health: ") + pl.restDays.prefix(5).map(d).joined(separator: L("・", ", "))) }
        for adj in pl.adjustments {
            switch adj {
            case .extendDeadline(let x): lines.append(L("調整案A: 締切を \(d(x)) に延ばす", "Option A: extend the deadline to \(d(x))"))
            case .beastMode(let u): lines.append(L("調整案B: \(d(u)) までビーストモード（健康上の上限を外して作業時間を増やす）", "Option B: Beast Mode until \(d(u)) (remove the health cap to add work time)"))
            case .addWeekdays(let w): lines.append(L("調整案C: 作業曜日に \(w.sorted().map(weekdayLabel).joined(separator: "・")) を追加する", "Option C: add \(w.sorted().map(weekdayLabel).joined(separator: ", ")) to the work days"))
            }
        }
        let open = a.tasks.filter { !$0.done }
        lines.append(L("未完了タスク: ", "Open tasks: ") + (open.isEmpty ? L("なし", "none") : open.map { "[\($0.stage.label)] \($0.title)" }.joined(separator: " / ")))
        if !a.suggestions.isEmpty { lines.append(L("不足指標: ", "Missing indicators: ") + a.suggestions.map(\.title).joined(separator: " / ")) }
        let sims = a.similar.filter { $0.daysToFinish != nil }
        if !sims.isEmpty {
            lines.append(L("似た完成済みプロジェクト: ", "Similar finished projects: ") + sims.map { L("\($0.name)（この段階から完成まで \(n($0.daysToFinish, 0)) 日）", "\($0.name) (\(n($0.daysToFinish, 0)) days from this stage to done)") }.joined(separator: " / "))
        }
        return lines.joined(separator: "\n")
    }

    public static func weekdayLabel(_ w: Int) -> String { [L("日", "Sun"), L("月", "Mon"), L("火", "Tue"), L("水", "Wed"), L("木", "Thu"), L("金", "Fri"), L("土", "Sat")][(w - 1) % 7] }
}
