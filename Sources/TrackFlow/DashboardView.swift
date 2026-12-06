import SwiftUI
import TrackFlowCore

struct DashboardView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let all = model.projects.compactMap { model.analyses[$0.id] }
        let visible = all.filter { model.matchesFilter($0.project) }
        let d = Dashboard.compute(visible)
        let active = visible.filter { $0.project.status == .active }
        let noDeadline = active.filter { $0.project.deadline == nil }.count
        let noneHaveDeadline = !active.isEmpty && noDeadline == active.count
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                HStack(alignment: .firstTextBaseline) {
                    Text(L("ダッシュボード", "Dashboard")).font(.title.weight(.semibold))
                    if model.kindFilter != nil || model.tagFilter != nil {
                        Text([model.kindFilter?.label, model.tagFilter.map { "#\($0)" }].compactMap { $0 }.joined(separator: "・") + L(" で絞り込み中", " (filtered)"))
                            .font(.callout).foregroundStyle(.secondary)
                    }
                }
                if let r = model.creatorRank, model.kindFilter == nil, model.tagFilter == nil { RankCard(report: r).coachMark("rank") }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 12)], spacing: 12) {
                    Tile(title: L("制作中", "In progress"), value: "\(active.count)", unit: L("件", "projects"), note: L("うち作品 \(d.activeWorks) 件", "\(d.activeWorks) of them Works"))
                    if noneHaveDeadline {
                        Tile(title: L("締切未設定", "No deadline"), value: "\(noDeadline)", unit: L("件", "projects"), note: L("締切がないため判定していません（⌘D で設定）", "Not evaluated because there is no deadline (set one with ⌘D)"))
                    } else {
                        Tile(title: L("遅れ", "Behind"), value: "\(d.behind.count)", unit: L("件", "projects"),
                             note: noDeadline > 0 ? L("締切に間に合う確率 50% 未満（締切未設定 \(noDeadline) 件は対象外）", "Under 50% chance of meeting the deadline (\(noDeadline) with no deadline excluded)") : L("締切に間に合う確率 50% 未満", "Under 50% chance of meeting the deadline"))
                    }
                    Tile(title: L("今週の作業日", "Work days this week"), value: "\(d.workDaysThisWeek)", unit: L("日", d.workDaysThisWeek == 1 ? "day" : "days"), note: L("月曜から（朝5時区切り）", "Since Monday (day starts at 5 am)"))
                    Tile(title: L("今週の進捗", "Progress this week"), value: "\(d.pointsThisWeek >= 0 ? "+" : "")\(Fmt.num(d.pointsThisWeek, 0))", unit: L("点", "pts"), note: L("全プロジェクトの合計", "Total across all projects"))
                    Tile(title: L("締切が近い", "Deadline soon"), value: "\(d.upcoming.count)", unit: L("件", "projects"), note: L("30日以内", "Within 30 days"))
                }

                HStack(alignment: .top, spacing: 28) {
                    ProjectList(title: L("要注意（遅れ）", "Needs attention (Behind)"), items: d.behind, empty: noneHaveDeadline ? L("締切が設定されていないため、遅れは判定していません", "Behind is not evaluated because no deadlines are set") : L("遅れているプロジェクトはありません", "No projects are behind")) { a in
                        L("余裕 \(Fmt.num(a.pace.daysOfSlack, 0)) 日・確率 \(Int((a.pace.probabilityOnTime ?? 0) * 100))%", "Slack \(Fmt.num(a.pace.daysOfSlack, 0)) days・\(Int((a.pace.probabilityOnTime ?? 0) * 100))% chance")
                    }
                    ProjectList(title: L("締切が近い", "Deadline soon"), items: d.upcoming, empty: L("30日以内の締切はありません", "No deadlines within 30 days")) { a in
                        L("締切 \(Fmt.date(a.project.deadline))・\(a.pace.status.label)", "Deadline \(Fmt.date(a.project.deadline))・\(a.pace.status.label)")
                    }
                }

                HStack(alignment: .top, spacing: 28) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(L("作業日（直近20週）", "Work days (last 20 weeks)")).font(.headline)
                        ActivityHeatmap(counts: d.heatmap)
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        Text(L("工程別（制作中）", "By stage (in progress)")).font(.headline)
                        let maxCount = max(1, d.stageCounts.values.max() ?? 1)
                        ForEach(Stage.allCases, id: \.self) { s in
                            HStack(spacing: 8) {
                                Text(s.label).font(.callout).frame(width: 64, alignment: .leading)
                                GeometryReader { g in
                                    RoundedRectangle(cornerRadius: 4).fill(Theme.series)
                                        .frame(width: max(2, g.size.width * CGFloat(d.stageCounts[s] ?? 0) / CGFloat(maxCount)))
                                }
                                .frame(height: 10)
                                Text("\(d.stageCounts[s] ?? 0)").font(.callout.monospacedDigit()).frame(width: 28, alignment: .trailing)
                            }
                        }
                    }
                    .frame(maxWidth: 360)
                }

                PortabilityList(analyses: visible.filter { $0.project.status == .active })

                VStack(alignment: .leading, spacing: 10) {
                    Text(L("プロジェクト", "Projects")).font(.headline)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 250), spacing: 14)], spacing: 14) {
                        ForEach(visible.filter { $0.project.status == .active }
                            .sorted { ($0.lastActivity ?? .distantPast) > ($1.lastActivity ?? .distantPast) }, id: \.project.id) { a in
                            ProjectCard(a: a)
                        }
                    }
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .task { model.scanAllCollect() }
    }
}

/// Projects whose set still references samples outside the project (not portable yet) or missing files.
struct PortabilityList: View {
    @Environment(AppModel.self) private var model
    let analyses: [ProjectAnalysis]

    var body: some View {
        let rows: [(ProjectAnalysis, Int, Int)] = analyses.compactMap { a in
            guard let s = a.latestLive, let plan = model.collectPlans[s.filePath] else { return nil }
            let n = plan.collectable(Collector.defaultCategories).count, miss = plan.missing.count
            return n + miss > 0 ? (a, n, miss) : nil
        }.sorted { $0.1 + $0.2 > $1.1 + $1.2 }
        VStack(alignment: .leading, spacing: 6) {
            Text(L("未収集の音源", "Uncollected exported audio")).font(.headline)
            if rows.isEmpty {
                Text(L("すべてのプロジェクトで音源がプロジェクト内に集まっています", "Exported audio is collected inside the project for every project")).font(.callout).foregroundStyle(.secondary)
            }
            ForEach(rows, id: \.0.project.id) { a, n, miss in
                Button { model.select(a.project.id); model.tab = .files } label: {
                    HStack {
                        Image(systemName: miss > 0 ? "exclamationmark.triangle.fill" : "tray.and.arrow.down")
                            .foregroundStyle(miss > 0 ? Theme.critical : Theme.series)
                        Text(a.project.displayName)
                        Spacer()
                        if n > 0 { Text(L("未収集 \(n)", "\(n) not collected")).font(.caption).foregroundStyle(.secondary) }
                        if miss > 0 { Text(L("見つからない \(miss)", "\(miss) missing")).font(.caption).foregroundStyle(Theme.critical) }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }
}

struct ProjectList: View {
    @Environment(AppModel.self) private var model
    let title: String
    let items: [ProjectAnalysis]
    let empty: String
    let detail: (ProjectAnalysis) -> String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.headline)
            if items.isEmpty { Text(empty).font(.callout).foregroundStyle(.secondary) }
            ForEach(items, id: \.project.id) { a in
                Button { model.select(a.project.id) } label: {
                    HStack {
                        PaceBadge(status: a.pace.status, compact: true)
                        Text(a.project.displayName).lineLimit(1)
                        Spacer()
                        Text(detail(a)).font(.caption).foregroundStyle(.secondary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct ProjectCard: View {
    @Environment(AppModel.self) private var model
    let a: ProjectAnalysis

    var body: some View {
        Button { model.select(a.project.id) } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(a.project.displayName).font(.body.weight(.medium)).lineLimit(1)
                    Spacer()
                    if ![.noDeadline, .insufficientData].contains(a.pace.status) { PaceBadge(status: a.pace.status, compact: true) }
                }
                // Clip colors mirror Live's; dimmed here so progress and score read first.
                TimelineThumbnail(timeline: model.timeline(a.latest), failed: a.latest.map { model.timelineFailures.contains($0.id) } ?? false, compact: true).frame(height: 54)
                    .opacity(0.75)
                HStack(spacing: 6) {
                    ProgressView(value: min(100, a.pace.currentScore), total: 100).tint(Theme.series)
                    Text(Fmt.num(a.pace.currentScore, 0)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
                Text(([a.project.kind == .unclassified ? nil : a.project.kind.label, a.breakdown?.stage.label, Fmt.relative(a.lastActivity)]
                      + a.project.tags.map { "#\($0)" }).compactMap { $0 }.joined(separator: " ・ "))
                    .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
            .padding(10)
            .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 10))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// GitHub-style grid: columns = weeks (Mon-start), rows = Mon…Sun; colour = projects saved that work day.
struct ActivityHeatmap: View {
    let counts: [Date: Int]
    var weeks = 20
    @State private var hover: (Date, Int)?

    static let ramp = [Theme.dynamic(light: 0xCDE2FB, dark: 0x184F95), Theme.dynamic(light: 0x86B6EF, dark: 0x256ABF),
                       Theme.dynamic(light: 0x3987E5, dark: 0x3987E5), Theme.dynamic(light: 0x1C5CAB, dark: 0x86B6EF)]

    var body: some View {
        var cal = Calendar.current
        cal.firstWeekday = 2
        let today = cal.startOfDay(for: Date().addingTimeInterval(-5 * 3600))
        let thisWeek = cal.dateInterval(of: .weekOfYear, for: today)!.start
        let start = cal.date(byAdding: .weekOfYear, value: -(weeks - 1), to: thisWeek)!
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 3) {
                VStack(spacing: 3) {
                    ForEach([L("月", "M"), "", L("水", "W"), "", L("金", "F"), "", L("日", "S")], id: \.self) { Text($0).font(.system(size: 8)).foregroundStyle(.secondary).frame(width: 12, height: 12) }
                }
                ForEach(0..<weeks, id: \.self) { w in
                    VStack(spacing: 3) {
                        ForEach(0..<7, id: \.self) { d in
                            let day = cal.date(byAdding: .day, value: w * 7 + d, to: start)!
                            let n = counts[day] ?? 0
                            RoundedRectangle(cornerRadius: 2)
                                .fill(day > today ? Color.clear : n == 0 ? Color.secondary.opacity(0.12) : Self.ramp[min(3, n - 1)])
                                .frame(width: 12, height: 12)
                                .onHover { $0 ? (hover = (day, n)) : (hover = nil) }
                        }
                    }
                }
            }
            HStack(spacing: 4) {
                Text(hover.map { L("\(Fmt.date($0.0))：\($0.1) プロジェクト", "\(Fmt.date($0.0))：\($0.1) \($0.1 == 1 ? "project" : "projects")") } ?? L("少", "Less")).font(.caption2).foregroundStyle(.secondary)
                if hover == nil {
                    ForEach(0..<4, id: \.self) { RoundedRectangle(cornerRadius: 2).fill(Self.ramp[$0]).frame(width: 10, height: 10) }
                    Text(L("多（4以上）", "More (4+)")).font(.caption2).foregroundStyle(.secondary)
                }
            }
        }
    }
}

/// "現在地" (Your Rank): a parody rank from work frequency, new projects and time to finish (see Gamification).
struct RankCard: View {
    let report: RankReport

    var body: some View {
        let s = report.stats
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 28) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(L("現在地", "Your Rank")).font(.caption).foregroundStyle(.secondary)
                    Text(report.rank.label).font(.system(size: 34, weight: .bold))
                    Text(report.rank.flavor).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    if !report.nicknames.isEmpty {
                        HStack(spacing: 6) {
                            ForEach(report.nicknames, id: \.self) { n in
                                Text(L("二つ名：\(n)", "Nickname: \(n)")).font(.caption).padding(.horizontal, 8).padding(.vertical, 3)
                                    .background(Theme.series.opacity(0.15), in: Capsule())
                            }
                        }
                    }
                }
                .frame(minWidth: 220, maxWidth: 320, alignment: .leading)
                VStack(alignment: .leading, spacing: 10) {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 84), spacing: 6)], alignment: .leading, spacing: 6) {
                        ForEach(CreatorRank.allCases, id: \.self) { r in
                            Text(r.label).font(.caption.weight(r == report.rank ? .bold : .regular))
                                .lineLimit(1).minimumScaleFactor(0.8)
                                .frame(maxWidth: .infinity).padding(.vertical, 4)
                                .background(r == report.rank ? AnyShapeStyle(Theme.series) : AnyShapeStyle(.quaternary), in: Capsule())
                                .foregroundStyle(r == report.rank ? AnyShapeStyle(.white) : r < report.rank ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                        }
                    }
                    if let next = report.next {
                        VStack(alignment: .leading, spacing: 3) {
                            ProgressView(value: report.progress).tint(Theme.series)
                            Text(L("次の「\(next.label)」まで \(Int((report.progress * 100).rounded()))%", "\(Int((report.progress * 100).rounded()))% to \(next.label)")).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Label(report.hint, systemImage: "arrow.up.right").font(.callout)
                    if let cap = report.capReason { Text(cap).font(.caption).foregroundStyle(Theme.warning) }
                    VStack(alignment: .leading, spacing: 4) {
                        Meter(title: L("作業頻度", "Work frequency"), value: report.frequency, text: L("週 \(Fmt.num(s.workDaysPerWeek, 1)) 日（直近8週）", "\(Fmt.num(s.workDaysPerWeek, 1)) days/week (last 8 weeks)"))
                        Meter(title: L("完成の速さ", "Finishing speed"), value: report.speed,
                              text: s.medianDaysToFinish.map { L("完成まで 中央値 \(Int($0)) 日・\(s.completedLastYear) 曲完成（直近1年）", "Median \(Int($0)) days to finish・\(s.completedLastYear) finished (last year)") } ?? L("直近1年の完成なし", "Nothing finished in the last year"))
                        Meter(title: L("新規作成", "New projects"), value: report.creation, text: L("月 \(Fmt.num(s.newProjectsPerMonth, 1)) 件（直近1年で \(s.startedLastYear) 件）", "\(Fmt.num(s.newProjectsPerMonth, 1)) per month (\(s.startedLastYear) in the last year)"))
                    }
                }
            }
            Text(L("パロディです。作業した日・新しく始めたプロジェクト・完成までの日数から、それっぽく決めています（作業日 40%・完成の速さ 35%・新規作成 25%。プロ以上は完成した曲数も必要）。", "It's a parody. The rank is decided plausibly from the days you worked, projects you started and days to finish (work days 40%, finishing speed 35%, new projects 25%; Pro and above also need finished songs)."))
                .font(.caption2).foregroundStyle(.secondary)
        }
        .padding(16)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
    }

    struct Meter: View {
        let title: String
        let value: Double
        let text: String
        var body: some View {
            HStack(spacing: 8) {
                Text(title).font(.caption).frame(width: 64, alignment: .leading)
                ProgressView(value: value, total: 100).tint(Theme.series).frame(width: 120)
                Text(text).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        }
    }
}
