import Foundation

/// Progress report assembled in code from the measurements (instant, no generative model).
/// Four Markdown sections: status / pace / next steps / schedule adjustment.
public enum ProgressReport {
    public static func build(_ a: ProjectAnalysis, now: Date = Date()) -> String {
        let df = DateFormatter()
        df.locale = L10n.current.locale
        df.dateFormat = L("M/d(E)", "MMM d (EEE)")
        let tf = DateFormatter()
        tf.locale = L10n.current.locale
        tf.dateFormat = L("M/d(E) H:mm", "MMM d (EEE) H:mm")
        func d(_ x: Date?) -> String { x.map(df.string) ?? L("不明", "unknown") }
        let p = a.pace
        var out: [String] = []

        // Status
        out.append(L("## 現状", "## Status"))
        if let b = a.breakdown {
            out.append(L("- 進捗 \(Int(b.total.rounded())) / 100（工程: \(b.stage.label)）", "- Progress \(Int(b.total.rounded())) / 100 (stage: \(b.stage.label))"))
        } else {
            out.append(L("- まだ保存の記録がありません", "- No saves recorded yet"))
        }
        if let m = a.latest?.metrics {
            out.append(L("- アレンジ \(TaskSuggester.mmss(m.arrangementSeconds)) / 目標 \(TaskSuggester.mmss(a.project.targetSeconds))、トラック \(m.audioTracks + m.midiTracks) 本",
                         "- Arrangement \(TaskSuggester.mmss(m.arrangementSeconds)) / target \(TaskSuggester.mmss(a.project.targetSeconds)), \(m.audioTracks + m.midiTracks) tracks"))
        }
        if let last = a.lastActivity {
            let days = Int(now.timeIntervalSince(last) / 86400)
            out.append(L("- 最終保存: \(d(last))（\(days == 0 ? "今日" : "\(days) 日前")）", "- Last saved: \(d(last)) (\(days == 0 ? "today" : days == 1 ? "1 day ago" : "\(days) days ago"))"))
        }
        if a.trackedMinutes > 0 {
            out.append(L("- 記録した作業時間: \(a.trackedMinutes / 60) 時間 \(a.trackedMinutes % 60) 分", "- Tracked work time: \(a.trackedMinutes / 60) h \(a.trackedMinutes % 60) min"))
        }

        // Pace
        out.append("")
        out.append(L("## ペース", "## Pace"))
        out.append(L("- 判定: \(p.status.label)", "- Verdict: \(p.status.label)") + (p.provisional ? L("（暫定：作業日の記録が \(p.activeDaysTotal) 日分）", " (provisional: \(p.activeDaysTotal) work days recorded)") : ""))
        if let prob = p.probabilityOnTime {
            let slack = p.daysOfSlack.map { Int($0.rounded()) }
            out.append(L("- 締切 \(d(a.project.deadline)) に間に合う確率 \(Int((prob * 100).rounded()))%", "- Chance of meeting the deadline (\(d(a.project.deadline))): \(Int((prob * 100).rounded()))%")
                       + (slack.map { L("、余裕 \($0) 日", ", \($0) days of slack") } ?? ""))
        }
        if p.status != .done {
            if let f = p.projectedFinishP50 { out.append(L("- 作業リズムからの予測完成: \(d(f))", "- Projected finish from your work rhythm: \(d(f))")) }
            if let last = a.planner.sessions.last {
                out.append(L("- 計画上の完成: \(d(last.day))（ほかのプロジェクトと時間を分け合った場合）", "- Planned finish: \(d(last.day)) (sharing time with your other projects)"))
            } else if a.planner.requiredMinutes > 0 {
                out.append(L("- 計画上の完成: 1年以内に収まりません", "- Planned finish: doesn't fit within a year"))
            }
            out.append(L("- 直近28日の作業日: \(p.activeDaysLast28) 日", "- Work days in the last 28: \(p.activeDaysLast28)"))
        }

        // Next steps
        out.append("")
        out.append(L("## 次にやること", "## Next steps"))
        let current = a.breakdown?.stage ?? .sketch
        let open = a.tasks.filter { !$0.done }.sorted {
            ($0.stage == current ? 0 : 1, $0.stage, $0.minutes) < ($1.stage == current ? 0 : 1, $1.stage, $1.minutes)
        }
        var steps = open.prefix(3).map { "- [\($0.stage.label)] \($0.title)" }
        let taken = Set(open.map(\.title))
        for s in a.suggestions where steps.count < 3 && !taken.contains(s.title) { steps.append("- [\(s.stage.label)] \(s.title)") }
        out.append(contentsOf: steps.isEmpty ? [L("- 特になし", "- Nothing pending")] : steps)
        if let next = a.planner.sessions.first(where: { $0.end > now }) {
            out.append(L("- 次の作業枠: \(tf.string(from: next.start))〜（\(next.minutes) 分）", "- Next work slot: \(tf.string(from: next.start)) (\(next.minutes) min)"))
        }

        // Schedule adjustment
        out.append("")
        out.append(L("## スケジュール調整", "## Schedule adjustment"))
        switch p.status {
        case .behind:
            let ranked = a.planner.adjustments.sorted { rank($0) < rank($1) }
            if let best = ranked.first {
                out.append(L("- おすすめ：", "- Recommended: ") + describe(best, d))
                let rest = ranked.dropFirst().map { describe($0, d) }
                if !rest.isEmpty { out.append(L("- ほかの案：", "- Other options: ") + rest.joined(separator: L(" ／ ", " / "))) }
                out.append(L("- スケジュールタブの調整案から適用できます", "- Apply it from the adjustments in the Schedule tab"))
            } else {
                out.append(L("- 今の設定では調整案がありません。締切か作業時間の設定を見直してください", "- No adjustment fits the current settings. Review the deadline or your work hours"))
            }
        case .ahead:
            let next = Stage.allCases.first { $0 > current }
            out.append(L("- 余裕があります", "- You're ahead") + (p.daysOfSlack.map { L("（\(Int($0.rounded())) 日）", " (\(Int($0.rounded())) days)") } ?? "")
                       + (next.map { L("。\($0.label)に前倒しで進めます", ". You can move on to \($0.label) early") } ?? ""))
        case .onTrack:
            out.append(L("- 今のペースを保てば間に合います。作業日を空けすぎないようにしてください", "- Keep this pace and you'll make it. Try not to leave long gaps between work days"))
        case .noDeadline:
            out.append(L("- 締切を設定すると、間に合うかを判定します（⌘D）", "- Set a deadline to check whether you'll make it (⌘D)"))
        case .insufficientData:
            out.append(L("- 保存の記録が足りないため判定できません。Live で保存を重ねると判定します", "- Not enough saves to judge yet. Keep saving in Live and the verdict will appear"))
        case .done:
            out.append(L("- 完成済みです", "- Finished"))
        }
        return out.joined(separator: "\n")
    }

    /// Gentlest first: one more work day, then a later deadline, then dropping the health limits.
    static func rank(_ x: PlannerAdjustment) -> Int {
        switch x { case .addWeekdays: 0; case .extendDeadline: 1; case .beastMode: 2 }
    }

    static func describe(_ x: PlannerAdjustment, _ d: (Date?) -> String) -> String {
        switch x {
        case .addWeekdays(let w): L("作業曜日に \(w.sorted().map(ReportPrompt.weekdayLabel).joined(separator: "・")) を追加する", "add \(w.sorted().map(ReportPrompt.weekdayLabel).joined(separator: ", ")) to your work days")
        case .extendDeadline(let x): L("締切を \(d(x)) に延ばす", "move the deadline to \(d(x))")
        case .beastMode(let u): L("\(d(u)) までビーストモード（健康上の上限を外す）", "Beast Mode until \(d(u)) (removes the health limits)")
        }
    }
}
