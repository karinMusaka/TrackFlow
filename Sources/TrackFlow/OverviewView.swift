import Charts
import SwiftUI
import TrackFlowCore

struct OverviewView: View {
    @Environment(AppModel.self) private var model
    let a: ProjectAnalysis

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            kpis
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(L("タイムライン", "Timeline")).font(.headline)
                    if let l = a.latest { Text(L("\(Fmt.relative(l.takenAt))の保存・\(URL(fileURLWithPath: l.filePath).lastPathComponent)", "Saved \(Fmt.relative(l.takenAt)) · \(URL(fileURLWithPath: l.filePath).lastPathComponent)")).font(.caption).foregroundStyle(.secondary) }
                }
                TimelineThumbnail(timeline: model.timeline(a.latest), failed: a.latest.map { model.timelineFailures.contains($0.id) } ?? false).frame(height: 150)
            }
            PreviewSection(a: a)
            ProgressChart(a: a)
            HStack(alignment: .top, spacing: 28) {
                breakdown.frame(maxWidth: .infinity, alignment: .leading)
                paceDetail.frame(maxWidth: .infinity, alignment: .leading)
            }
            if !a.similar.isEmpty { similar }
        }
    }

    var kpis: some View {
        let p = a.pace
        return LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 12)], spacing: 12) {
            Tile(title: L("進捗スコア", "Progress score"), value: Fmt.num(p.currentScore, 0), unit: "/ 100", note: a.breakdown?.stage.label ?? "—")
            Tile(title: L("AI 工程判定", "AI stage"), value: a.latest?.aiStage?.label ?? "—", unit: "",
                 note: a.latest?.aiConfidence.map { L("EmbeddingGemma 2・確信度 \(Int($0 * 100))%", "EmbeddingGemma 2 · confidence \(Int($0 * 100))%") } ?? L("EmbeddingGemma 2 未判定", "EmbeddingGemma 2: not judged yet"))
            // Two different questions: when this project's own rhythm gets it to 100, and when the shared schedule does.
            Tile(title: L("作業リズムからの予測", "Forecast from your rhythm"), value: Fmt.date(p.projectedFinishP50), unit: "",
                 note: L("幅 \(Fmt.date(p.projectedFinishP10)) 〜 \(Fmt.date(p.projectedFinishP90))・計画上は \(a.planner.sessions.last.map { Fmt.date($0.day) } ?? "1年以内に収まらない")", "Range \(Fmt.date(p.projectedFinishP10)) – \(Fmt.date(p.projectedFinishP90)) · planned: \(a.planner.sessions.last.map { Fmt.date($0.day) } ?? "does not fit within a year")"))
            Tile(title: L("締切に間に合う確率", "Chance of meeting the deadline"), value: p.probabilityOnTime.map { "\(Int($0 * 100))" } ?? "—", unit: p.probabilityOnTime == nil ? "" : "%",
                 note: a.project.deadline.map { L("締切 \(Fmt.date($0))", "Deadline \(Fmt.date($0))") } ?? L("締切未設定（⌘D）", "No deadline (⌘D)"))
            Tile(title: L("余裕日数", "Days of slack"), value: p.daysOfSlack.map { ($0 >= 0 ? "+" : "") + Fmt.num($0, 0) } ?? "—", unit: p.daysOfSlack == nil ? "" : L("日", "days"),
                 note: p.expectedScoreNow.map { L("計画線との差 \(p.deviationPoints >= 0 ? "+" : "")\(Fmt.num(p.deviationPoints, 0)) 点（目標 \(Fmt.num($0, 0))）", "\(p.deviationPoints >= 0 ? "+" : "")\(Fmt.num(p.deviationPoints, 0)) pts vs. plan line (target \(Fmt.num($0, 0)))") } ?? "")
        }
    }

    var breakdown: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L("工程別の達成度", "Progress by stage")).font(.headline)
            if let b = a.breakdown {
                StageBar(stage: .sketch, value: b.sketch, weight: 25)
                StageBar(stage: .arrange, value: b.arrange, weight: 30)
                StageBar(stage: .mix, value: b.mix, weight: 30)
                StageBar(stage: .master, value: b.master, weight: 15)
            }
            if let m = a.latest?.metrics {
                Text(L("アレンジ長 \(TaskSuggester.mmss(m.arrangementSeconds))・\(Int(m.tempo)) BPM・トラック \(m.contentTracks)（配置済み \(m.tracksWithArrangementClips)）・オートメーション \(m.automationEnvelopes)・マスター: \(m.mainTrackDevices.isEmpty ? "なし" : m.mainTrackDevices.joined(separator: ", "))", "Arrangement length \(TaskSuggester.mmss(m.arrangementSeconds)) · \(Int(m.tempo)) BPM · tracks \(m.contentTracks) (\(m.tracksWithArrangementClips) with clips) · automation \(m.automationEnvelopes) · Master: \(m.mainTrackDevices.isEmpty ? "none" : m.mainTrackDevices.joined(separator: ", "))"))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if a.latest != nil {
                HStack(spacing: 6) {
                    Text(L("工程を確定:", "Set stage:")).font(.caption).foregroundStyle(.secondary)
                    ForEach(Stage.allCases, id: \.self) { s in
                        Button(s.label) { model.confirmStage(a.latest?.confirmedStage == s ? nil : s) }
                            .buttonStyle(.bordered).controlSize(.mini)
                            .tint(a.latest?.confirmedStage == s ? Theme.series : nil)
                    }
                }
                .help(L("確定した工程は EmbeddingGemma 2 の判定の手本として使われます", "The stage you set is used as an example for EmbeddingGemma 2's judgment"))
            }
        }
    }

    var paceDetail: some View {
        let p = a.pace
        return VStack(alignment: .leading, spacing: 8) {
            Text(L("ペースメーカー", "Pacemaker")).font(.headline)
            row(L("作業日あたりの進捗", "Progress per work day"), L("\(Fmt.num(p.velocityPerActiveDay)) 点", "\(Fmt.num(p.velocityPerActiveDay)) pts"))
            row(L("作業頻度（直近28日）", "Work frequency (last 28 days)"), L("\(p.activeDaysLast28) 日・稼働率 \(Int(p.activeDayRate * 100))%", "\(p.activeDaysLast28) days · \(Int(p.activeDayRate * 100))% active"))
            row(L("1日平均の進捗", "Average progress per day"), L("\(Fmt.num(p.pacePerCalendarDay)) 点", "\(Fmt.num(p.pacePerCalendarDay)) pts"))
            if let r = p.requiredPacePerDay { row(L("締切に必要な1日平均", "Daily average needed for the deadline"), L("\(Fmt.num(r)) 点", "\(Fmt.num(r)) pts")) }
            row(L("記録した作業日", "Work days recorded"), L("\(p.activeDaysTotal) 日", "\(p.activeDaysTotal) days"))
            if p.provisional {
                Text(L("作業日の記録が \(p.activeDaysTotal) 日分しかないため判定は暫定です\(p.usedPrior ? "（他プロジェクトの平均ペースで補正中）" : "")。Live で保存するたびに記録が増え、精度が上がります。", "Only \(p.activeDaysTotal) work days are recorded, so this verdict is provisional\(p.usedPrior ? " (adjusted with the average pace of your other projects)" : ""). Every save in Live adds to the record and improves accuracy."))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    var similar: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(L("似ているプロジェクト（EmbeddingGemma 2）", "Similar projects (EmbeddingGemma 2)")).font(.headline)
            ForEach(a.similar, id: \.name) { s in
                HStack {
                    Text(s.name)
                    Spacer()
                    if let d = s.daysToFinish { Text(L("この段階から完成まで \(Fmt.num(d, 0)) 日", "\(Fmt.num(d, 0)) days from this stage to done")).foregroundStyle(.secondary) }
                    Text(L("類似度 \(Fmt.num(s.similarity * 100, 0))", "Similarity \(Fmt.num(s.similarity * 100, 0))")).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
                .font(.callout)
            }
        }
    }

    func row(_ k: String, _ v: String) -> some View {
        HStack { Text(k).foregroundStyle(.secondary); Spacer(); Text(v).monospacedDigit() }.font(.callout)
    }
}

struct Tile: View {
    let title: String, value: String, unit: String, note: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value).font(.title2.weight(.semibold)).monospacedDigit()
                Text(unit).font(.caption).foregroundStyle(.secondary)
            }
            Text(note).font(.caption2).foregroundStyle(.secondary).lineLimit(2)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
    }
}

struct StageBar: View {
    let stage: Stage, value: Double, weight: Int

    var body: some View {
        HStack(spacing: 8) {
            Text(stage.label).font(.callout).frame(width: 64, alignment: .leading)
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 4).fill(.quaternary)
                    RoundedRectangle(cornerRadius: 4).fill(Theme.series).frame(width: max(0, g.size.width * value))
                }
            }
            .frame(height: 8)
            Text("\(Int(value * 100))%").font(.caption.monospacedDigit()).foregroundStyle(.secondary).frame(width: 40, alignment: .trailing)
            Text(L("配点 \(weight)", "Weight \(weight)")).font(.caption2).foregroundStyle(.tertiary).frame(width: 48, alignment: .trailing)
        }
    }
}

/// Actual score (solid), plan line (dashed gray), finish-date range at 100 (band), deadline (rule).
struct ProgressChart: View {
    let a: ProjectAnalysis
    @State private var hover: Date?

    var body: some View {
        let p = a.pace
        let now = Date()
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 14) {
                Text(L("進捗カーブ", "Progress curve")).font(.headline)
                legend(Theme.series, L("実績", "Actual"), dashed: false)
                if a.project.deadline != nil { legend(Theme.plan, L("計画線", "Plan"), dashed: true) }
                if p.projectedFinishP50 != nil { legend(Theme.series, L("予測", "Forecast"), dashed: true) }
            }
            Chart {
                ForEach(Array(a.history.enumerated()), id: \.offset) { _, pt in
                    LineMark(x: .value(L("日付", "Date"), pt.date), y: .value(L("スコア", "Score"), pt.score), series: .value("系列", "実績"))
                        .foregroundStyle(Theme.series)
                        .lineStyle(StrokeStyle(lineWidth: 2))
                        .interpolationMethod(.stepEnd)
                    PointMark(x: .value(L("日付", "Date"), pt.date), y: .value(L("スコア", "Score"), pt.score))
                        .foregroundStyle(Theme.series).symbolSize(24)
                }
                if let start = p.startDate, let dl = a.project.deadline {
                    LineMark(x: .value(L("日付", "Date"), start), y: .value(L("スコア", "Score"), p.planStartScore), series: .value("系列", "計画"))
                        .foregroundStyle(Theme.plan).lineStyle(StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                    LineMark(x: .value(L("日付", "Date"), dl), y: .value(L("スコア", "Score"), 100), series: .value("系列", "計画"))
                        .foregroundStyle(Theme.plan).lineStyle(StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                }
                if let p50 = p.projectedFinishP50, p.status != .done {
                    LineMark(x: .value(L("日付", "Date"), now), y: .value(L("スコア", "Score"), p.currentScore), series: .value("系列", "予測"))
                        .foregroundStyle(Theme.series.opacity(0.7)).lineStyle(StrokeStyle(lineWidth: 1.5, dash: [2, 3]))
                    LineMark(x: .value(L("日付", "Date"), p50), y: .value(L("スコア", "Score"), 100), series: .value("系列", "予測"))
                        .foregroundStyle(Theme.series.opacity(0.7)).lineStyle(StrokeStyle(lineWidth: 1.5, dash: [2, 3]))
                    if let lo = p.projectedFinishP10, let hi = p.projectedFinishP90 {
                        RectangleMark(xStart: .value(L("早", "Early"), lo), xEnd: .value(L("遅", "Late"), hi), yStart: .value("", 96), yEnd: .value("", 100))
                            .foregroundStyle(Theme.seriesSoft.opacity(0.8))
                            .annotation(position: .bottom, alignment: .center) {
                                Text(L("予測完成 \(Fmt.date(lo))〜\(Fmt.date(hi))", "Forecast finish \(Fmt.date(lo)) – \(Fmt.date(hi))")).font(.caption2).foregroundStyle(.secondary)
                            }
                    }
                }
                if let dl = a.project.deadline {
                    RuleMark(x: .value(L("締切", "Deadline"), dl))
                        .foregroundStyle(.secondary)
                        .lineStyle(StrokeStyle(lineWidth: 1))
                        .annotation(position: .trailing, alignment: .top, spacing: 4) { Text(L("締切 \(Fmt.date(dl))", "Deadline \(Fmt.date(dl))")).font(.caption2).foregroundStyle(.secondary) }
                }
                RuleMark(x: .value(L("今日", "Today"), now)).foregroundStyle(.tertiary).lineStyle(StrokeStyle(lineWidth: 1, dash: [1, 3]))
                if let h = hover, let pt = nearest(h) {
                    RuleMark(x: .value(L("選択", "Selected"), pt.date)).foregroundStyle(.secondary.opacity(0.5))
                        .annotation(position: .top, overflowResolution: .init(x: .fit, y: .disabled)) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(Fmt.date(pt.date)).font(.caption2).foregroundStyle(.secondary)
                                Text(L("\(Fmt.num(pt.score)) 点・\(Stage.forScore(pt.score).label)", "\(Fmt.num(pt.score)) pts · \(Stage.forScore(pt.score).label)")).font(.caption.weight(.semibold))
                            }
                            .padding(6)
                            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6))
                        }
                }
            }
            .chartYScale(domain: 0...100)
            .chartYAxis {
                AxisMarks(values: [0, 25, 55, 85, 100]) { v in
                    AxisGridLine().foregroundStyle(.quaternary)
                    AxisValueLabel { if let s = v.as(Double.self) { Text(s == 100 ? L("完成", "Done") : "\(Int(s)) \(Stage.forScore(s).label)") } }
                }
            }
            .chartXSelection(value: $hover)
            .frame(height: 260)
            if a.history.isEmpty {
                Text(L("まだスナップショットがありません。Live で保存すると記録されます。", "No snapshots yet. They are recorded when you save in Live.")).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    func nearest(_ d: Date) -> ProgressPoint? {
        a.history.min { abs($0.date.timeIntervalSince(d)) < abs($1.date.timeIntervalSince(d)) }
    }

    func legend(_ c: Color, _ t: String, dashed: Bool) -> some View {
        HStack(spacing: 4) {
            Path { p in p.move(to: .init(x: 0, y: 4)); p.addLine(to: .init(x: 16, y: 4)) }
                .stroke(c, style: StrokeStyle(lineWidth: 2, dash: dashed ? [4, 3] : []))
                .frame(width: 16, height: 8)
            Text(t).font(.caption).foregroundStyle(.secondary)
        }
    }
}
