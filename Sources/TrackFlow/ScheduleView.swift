import SwiftUI
import TrackFlowCore

/// Session plan: free calendar slots, health limits, beast mode, per-slot task suggestions, skip days, reschedule preview.
struct ScheduleView: View {
    @Environment(AppModel.self) private var model
    let a: ProjectAnalysis

    var body: some View {
        let plan = a.planner
        let beastOn = a.project.beastUntil.map { $0 >= Calendar.current.startOfDay(for: Date()) } ?? false
        VStack(alignment: .leading, spacing: 20) {
            if beastOn, let until = a.project.beastUntil {
                Label(L("ビーストモード中（\(Fmt.date(until)) まで）：健康上の上限を外して作業時間を組んでいます。睡眠と休みが削られます。", "Beast Mode is on (until \(Fmt.date(until))): work time is planned without the health limits. Sleep and days off will suffer."),
                      systemImage: "flame.fill")
                    .font(.callout).foregroundStyle(Theme.critical)
                    .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.critical.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
            }

            LazyVGrid(columns: [GridItem(.adaptive(minimum: 170), spacing: 12)], spacing: 12) {
                Tile(title: L("必要な作業時間", "Work time needed"), value: hours(plan.requiredMinutes), unit: L("時間", "h"), note: L("残り \(Fmt.num(100 - a.pace.currentScore, 0)) 点", "\(Fmt.num(100 - a.pace.currentScore, 0)) points left"))
                Tile(title: L("締切までに作業できる時間", "Time available before the deadline"), value: plan.availableMinutes.map(hours) ?? "—", unit: plan.availableMinutes == nil ? "" : L("時間", "h"),
                     note: a.project.deadline.map { L("締切 \(Fmt.date($0))・予定と健康上限を考慮", "Deadline \(Fmt.date($0)) · accounts for your calendar and health limits") } ?? L("締切未設定", "No deadline"))
                if a.project.deadline == nil {
                    // Without a deadline there is nothing to "make"; show when the shared plan finishes instead (G8).
                    Tile(title: L("計画上の完成", "Planned finish"), value: plan.sessions.last.map { Fmt.date($0.day) } ?? "—", unit: "",
                         note: plan.sessions.isEmpty && plan.requiredMinutes > 0 ? L("1年以内の空き時間に収まりません", "Does not fit in the free time within a year") : L("締切未設定・ほかのプロジェクトと時間を分け合った計画", "No deadline · plan shares time with other projects"))
                } else {
                    Tile(title: L("判定", "Verdict"), value: plan.feasible ? L("収まる", "Fits") : L("収まらない", "Does not fit"), unit: "",
                         note: plan.feasible ? L("計画上の完成 \(plan.sessions.last.map { Fmt.date($0.day) } ?? "—")・締切に間に合う", "Planned finish \(plan.sessions.last.map { Fmt.date($0.day) } ?? "—") · meets the deadline") : L("下の調整案から選んでください", "Pick one of the adjustments below"))
                }
                Tile(title: L("1回の作業時間", "Session length"), value: "\(a.sessionMinutes)", unit: L("分", "min"), note: a.sessionTracked ? L("作業トラッカーの実測（作業日ごとの中央値）", "Measured by the work tracker (median per work day)") : a.sessionMeasured ? L("保存の間隔から推定", "Estimated from save intervals") : L("既定値（記録が増えると実測に切替）", "Default (switches to measured values as data accumulates)"))
                Tile(title: L("1時間あたりの進捗", "Progress per hour"), value: Fmt.num(a.pointsPerHour), unit: L("点", "pts"), note: L("作業日あたり \(Fmt.num(a.pace.velocityPerActiveDay)) 点 ÷ 作業時間", "\(Fmt.num(a.pace.velocityPerActiveDay)) points per work day ÷ work time"))
            }
            .coachMark("scheduleTiles")

            HStack(alignment: .top, spacing: 28) {
                weekdays
                beast(beastOn)
            }

            if !plan.adjustments.isEmpty { adjustments(plan) }

            CalendarPanel(a: a)

            sessions(plan)
        }
    }

    func hours(_ m: Int) -> String { Fmt.num(Double(m) / 60) }

    /// Busy events touching the day's active window (shown so the user can see what the plan avoided).
    /// Sessions given to higher-priority projects on this work day (shared planning).
    func otherProjects(on day: Date) -> [(name: String, start: Date, end: Date)] {
        model.analyses.values.filter { $0.project.id != a.project.id }.flatMap { o in
            o.planner.sessions.filter { $0.day == day }.map { (o.project.displayName, $0.start, $0.end) }
        }.sorted { $0.start < $1.start }
    }

    func busy(on day: Date) -> [CalendarEvent] {
        let s = day.addingTimeInterval(Double(model.plannerSettings.activeStartHour) * 3600)
        let e = day.addingTimeInterval(Double(model.plannerSettings.beast.latestEndHour) * 3600)
        // Meetings inside the job + commute block are already covered by the 勤務・通勤 line.
        let work = model.plannerSettings.workHours.block(day: day, events: model.calendarEvents, calendar: .current)
        return model.calendarEvents.filter { ev in
            ev.isBusy && !ev.isDayOff && !ev.isAbsence && ev.start < e && ev.end > s && !(work.map { ev.start >= $0.start && ev.end <= $0.end } ?? false)
        }.sorted { $0.start < $1.start }
    }

    /// Job + commute on this day, or the holiday/leave that cancels it.
    func workNote(on day: Date) -> String? {
        let wh = model.plannerSettings.workHours
        guard wh.enabled, wh.weekdays.contains(Calendar.current.component(.weekday, from: day)) else { return nil }
        let f: DateFormatter = { let f = DateFormatter(); f.dateFormat = "HH:mm"; return f }()
        if let b = wh.block(day: day, events: model.calendarEvents, calendar: .current) {
            return L("勤務・通勤 \(f.string(from: b.start))〜\(f.string(from: b.end))", "Work & commute \(f.string(from: b.start))–\(f.string(from: b.end))")
        }
        let next = Calendar.current.date(byAdding: .day, value: 1, to: day)!
        let off = model.calendarEvents.first { ($0.isDayOff || $0.isAbsence) && $0.start < next && $0.end > day }
        return L("勤務なし（\(off?.title ?? "休日")）", "No work (\(off?.title ?? "day off"))")
    }

    var weekdays: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L("作業する曜日", "Work days")).font(.headline)
            HStack {
                ForEach([2, 3, 4, 5, 6, 7, 1], id: \.self) { w in
                    Toggle(ReportPrompt.weekdayLabel(w), isOn: Binding(
                        get: { model.workWeekdays.contains(w) },
                        set: { on in
                            var s = model.workWeekdays
                            if on { s.insert(w) } else { s.remove(w) }
                            model.setWorkWeekdays(s)
                        }))
                    .toggleStyle(.button)
                }
            }
        }
    }

    func beast(_ on: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L("ビーストモード", "Beast Mode")).font(.headline)
            HStack {
                Toggle(L("健康上の上限を外す", "Remove health limits"), isOn: Binding(get: { on }, set: { v in
                    model.setBeast(v ? (a.project.deadline ?? Calendar.current.date(byAdding: .day, value: 7, to: Date())) : nil)
                }))
                if on, let u = a.project.beastUntil {
                    DatePicker(L("期限", "Until"), selection: Binding(get: { u }, set: { model.setBeast($0) }), displayedComponents: .date).fixedSize()
                }
            }
            let n = model.plannerSettings.normal, b = model.plannerSettings.beast
            Text(L("通常：1日 \(n.dailyMaxMinutes / 60) 時間・\(n.latestEndHour % 24):00 まで・\(n.maxConsecutiveDays.map { "\($0) 日続いたら休み" } ?? "休みなし")　ビースト：1日 \(b.dailyMaxMinutes / 60) 時間・翌 \(b.latestEndHour % 24):00 まで・休みなし", "Normal: \(n.dailyMaxMinutes / 60) h/day · until \(n.latestEndHour % 24):00 · \(n.maxConsecutiveDays.map { "rest after \($0) days in a row" } ?? "no rest days")   Beast: \(b.dailyMaxMinutes / 60) h/day · until \(b.latestEndHour % 24):00 the next day · no rest days"))
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    func adjustments(_ plan: PlannerResult) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(L("スケジュール調整案", "Schedule adjustments"), systemImage: "exclamationmark.triangle.fill").font(.headline).foregroundStyle(Theme.critical)
            ForEach(Array(plan.adjustments.enumerated()), id: \.offset) { _, adj in
                HStack {
                    Text(describe(adj))
                    Spacer()
                    Button(L("適用", "Apply")) { model.apply(adj) }
                }
            }
        }
        .padding(12)
        .background(Theme.critical.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
    }

    func describe(_ adj: PlannerAdjustment) -> String {
        switch adj {
        case .extendDeadline(let d): L("締切を \(Fmt.date(d)) に延ばす", "Extend the deadline to \(Fmt.date(d))")
        case .beastMode(let u): L("\(Fmt.date(u)) までビーストモードにする（健康上の上限を外す）", "Use Beast Mode until \(Fmt.date(u)) (removes the health limits)")
        case .addWeekdays(let w): L("作業曜日に \(w.sorted().map(ReportPrompt.weekdayLabel).joined(separator: "・")) を追加する", "Add \(w.sorted().map(ReportPrompt.weekdayLabel).joined(separator: ", ")) to the work days")
        }
    }

    /// Day-by-day list: sessions with times and suggested tasks, health rest days, and user-skipped days.
    func sessions(_ plan: PlannerResult) -> some View {
        let byDay = Dictionary(grouping: plan.sessions, by: \.day)
        let today = Calendar.current.startOfDay(for: Date())
        let skipped = a.skippedDays.filter { $0 >= today }
        let days = Set(byDay.keys).union(plan.restDays).union(skipped).sorted()
        let dayFmt: DateFormatter = { let f = DateFormatter(); f.locale = L10n.current.locale; f.dateFormat = "HH:mm"; return f }()
        var cal = Calendar.current
        cal.firstWeekday = 2   // weeks start on Monday
        let weeks = Dictionary(grouping: days) { cal.dateInterval(of: .weekOfYear, for: $0)?.start ?? $0 }.sorted { $0.key < $1.key }
        let md: DateFormatter = { let f = DateFormatter(); f.locale = L10n.current.locale; f.dateFormat = "M/d"; return f }()
        return VStack(alignment: .leading, spacing: 0) {
            Text(L("作業スケジュール", "Work schedule")).font(.headline)
            Text((model.calendarEnabled && model.calendarAuthorized
                 ? L("カレンダーの予定（\(model.calendarEvents.filter(\.isBusy).count) 件・全アカウント）の前後\(model.plannerSettings.bufferMinutes)分を避け、\(model.plannerSettings.minFreeMinutes)分以上の空き時間に割り当てています。",
                     "Sessions avoid \(model.plannerSettings.bufferMinutes) min around calendar events (\(model.calendarEvents.filter(\.isBusy).count) events, all accounts) and go into free slots of \(model.plannerSettings.minFreeMinutes) min or more.")
                 : L("カレンダーの予定は考慮していません（設定でオンにできます）。", "Calendar events are not taken into account (you can turn this on in Settings)."))
                 + (model.plannerSettings.workHours.enabled ? L("平日の勤務・通勤時間と、遅くまで仕事があった日の帰宅時間は使いません。", " Weekday work and commute hours, and the trip home after late work days, are not used.") : ""))
                .font(.caption).foregroundStyle(.secondary).padding(.bottom, 4)
            let order = Planner.sharedOrder(model.analyses.values.compactMap(\.sharedItem))
            if let rank = order.firstIndex(where: { $0.id == a.project.id }), order.count > 1 {
                Text(L("ほかのプロジェクトと作業時間を分け合っています。優先順は \(order.count) 件中 \(rank + 1) 番目（締切が近い順 → 作品・デモ・アイデア・未分類 → 最近作業した順）で、上位のプロジェクトに割り当てた時間はここでは使いません。", "Work time is shared with other projects. This one is priority \(rank + 1) of \(order.count) (nearest deadline first → Work, Demo, Idea, Unsorted → most recently worked on). Time given to higher-priority projects is not used here."))
                    .font(.caption).foregroundStyle(.secondary).padding(.bottom, 8)
            }
            if days.isEmpty { Text(L("残り作業はありません。", "No work left.")).foregroundStyle(.secondary) }
            if let next = plan.sessions.filter({ $0.start >= Date() }).min(by: { $0.start < $1.start }) {
                Text(L("次の作業：\(Fmt.date(next.day)) \(dayFmt.string(from: next.start))〜\(dayFmt.string(from: next.end))（\(next.stage.label)）", "Next session: \(Fmt.date(next.day)) \(dayFmt.string(from: next.start))–\(dayFmt.string(from: next.end)) (\(next.stage.label))"))
                    .font(.callout.weight(.semibold)).padding(.bottom, 8)
            }
            ForEach(Array(weeks.enumerated()), id: \.element.key) { index, week in
                let minutes = week.value.reduce(0) { $0 + (byDay[$1] ?? []).reduce(0) { $0 + $1.minutes } }
                let last = cal.date(byAdding: .day, value: 6, to: week.key) ?? week.key
                let title = L("\(md.string(from: week.key))〜\(md.string(from: last))の週　\(hours(minutes)) 時間", "Week of \(md.string(from: week.key))–\(md.string(from: last))   \(hours(minutes)) h")
                if index < 2 {
                    Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                        .padding(.top, index == 0 ? 0 : 10).padding(.bottom, 2)
                    ForEach(week.value, id: \.self) { day in dayRow(day, plan: plan, byDay: byDay, skipped: skipped, dayFmt: dayFmt) }
                } else {
                    DisclosureGroup {
                        ForEach(week.value, id: \.self) { day in dayRow(day, plan: plan, byDay: byDay, skipped: skipped, dayFmt: dayFmt) }
                    } label: {
                        Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)
                }
            }
        }
    }

    func dayRow(_ day: Date, plan: PlannerResult, byDay: [Date: [WorkSession]], skipped: Set<Date>, dayFmt: DateFormatter) -> some View {
        HoverRow { hovering in
            HStack(alignment: .top, spacing: 12) {
                Text(Fmt.date(day)).monospacedDigit().frame(width: 70, alignment: .leading)
                    .foregroundStyle((byDay[day]?.first?.overDeadline ?? false) ? Theme.critical : .primary)
                VStack(alignment: .leading, spacing: 6) {
                    if skipped.contains(day) {
                        HStack { Text(L("休む（指定）", "Skipped (by you)")).foregroundStyle(.secondary); Button(L("取り消す", "Undo")) { model.toggleSkip(day) }.controlSize(.small) }
                    } else if plan.restDays.contains(day) {
                        Text(L("このプロジェクトは休み（\(model.plannerSettings.normal.maxConsecutiveDays ?? 0)日続けた後の休養日）", "Rest day for this project (after \(model.plannerSettings.normal.maxConsecutiveDays ?? 0) days in a row)")).foregroundStyle(.secondary)
                    }
                    if let w = workNote(on: day) { Text(w).font(.caption).foregroundStyle(.secondary) }
                    ForEach(Array(otherProjects(on: day).enumerated()), id: \.offset) { _, o in
                        Text(L("ほかのプロジェクト \(dayFmt.string(from: o.start))〜\(dayFmt.string(from: o.end))　\(o.name)", "Other project \(dayFmt.string(from: o.start))–\(dayFmt.string(from: o.end))   \(o.name)"))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    ForEach(Array(busy(on: day).enumerated()), id: \.offset) { _, e in
                        Text(e.isAllDay ? L("予定 終日　\(e.title)", "Event, all day   \(e.title)") : L("予定 \(dayFmt.string(from: e.start))〜\(dayFmt.string(from: e.end))　\(e.title)", "Event \(dayFmt.string(from: e.start))–\(dayFmt.string(from: e.end))   \(e.title)"))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    ForEach(Array((byDay[day] ?? []).enumerated()), id: \.offset) { _, s in
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 10) {
                                Text("\(dayFmt.string(from: s.start))〜\(dayFmt.string(from: s.end))").monospacedDigit()
                                Text(L("\(s.minutes)分", "\(s.minutes) min")).foregroundStyle(.secondary).monospacedDigit()
                                Text(s.stage.label).foregroundStyle(.secondary)
                                Text(L("→ \(Fmt.num(s.targetScore, 0)) 点", "→ \(Fmt.num(s.targetScore, 0)) pts")).monospacedDigit()
                                if s.beast { Image(systemName: "flame.fill").foregroundStyle(Theme.critical).help(L("ビーストモード", "Beast Mode")) }
                                if s.overDeadline { Text(L("締切超過", "Past deadline")).font(.caption).foregroundStyle(Theme.critical) }
                            }
                            let tasks = s.taskIDs.compactMap { id in a.tasks.first { $0.id == id } }
                            if tasks.isEmpty {
                                if let idea = a.suggestions.first(where: { $0.stage == s.stage }) {
                                    Text(L("提案：\(idea.title)", "Suggestion: \(idea.title)")).font(.caption).foregroundStyle(.secondary)
                                }
                            } else {
                                ForEach(tasks) { t in Text(L("・\(t.title)（\(t.minutes)分）", "• \(t.title) (\(t.minutes) min)")).font(.caption) }
                            }
                        }
                    }
                }
                Spacer()
                if byDay[day] != nil && !skipped.contains(day) {
                    // Always in the view (keyboard/VoiceOver reachable); only visible while the row is hovered.
                    Button(L("この日は休む", "Skip This Day")) { model.toggleSkip(day) }.controlSize(.small)
                        .opacity(hovering ? 1 : 0)
                }
            }
            .font(.callout)
            .padding(.vertical, 6)
            Divider()
        }
    }
}

/// Row wrapper that reports whether the pointer is over it.
struct HoverRow<Content: View>: View {
    @ViewBuilder let content: (Bool) -> Content
    @State private var hovering = false

    var body: some View {
        VStack(spacing: 0) { content(hovering) }
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
    }
}

struct CalendarPanel: View {
    @Environment(AppModel.self) private var model
    let a: ProjectAnalysis

    var body: some View {
        let registered = model.registeredEventCount(a.project.id)
        VStack(alignment: .leading, spacing: 8) {
            Text(L("カレンダー", "Calendar")).font(.headline)
            if !model.calendarAuthorized {
                HStack {
                    Text(L("Mac のカレンダー（Google カレンダーと同期）を使うと、全アカウントの予定を避けて組み、作業予定を登録できます。", "Using the Mac Calendar (synced with Google Calendar) lets the plan avoid events from all accounts and register work sessions.")).foregroundStyle(.secondary)
                    Button(L("アクセスを許可", "Allow Access")) { model.requestCalendarAccess() }
                }
            } else {
                HStack(spacing: 10) {
                    Button { model.previewReschedule(a) } label: {
                        Label(registered > 0 ? L("リスケジュール…", "Reschedule…") : L("カレンダーに登録…", "Add to Calendar…"), systemImage: "calendar.badge.clock")
                    }
                    .disabled(model.targetCalendarID == nil || model.calendarSyncing)
                    if registered > 0 { Button(L("登録を解除", "Remove from Calendar")) { model.unsyncCalendar(a) } }
                    Spacer()
                    Text(L("登録先：\(model.calendarService.calendars.first { $0.calendarIdentifier == model.targetCalendarID }?.title ?? "未選択")・登録済み \(registered) 件", "Calendar: \(model.calendarService.calendars.first { $0.calendarIdentifier == model.targetCalendarID }?.title ?? "none selected") · \(registered) registered"))
                        .font(.caption).foregroundStyle(.secondary)
                }
                if !model.calendarEnabled {
                    Text(L("カレンダーの予定を避ける設定がオフです（設定 ⌘,）", "Avoiding calendar events is turned off (Settings ⌘,)")).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .sheet(isPresented: Binding(get: { model.reschedulePreview?.projectID == a.project.id }, set: { if !$0 { model.reschedulePreview = nil } })) {
            if let p = model.reschedulePreview { ReschedulePreviewSheet(a: a, sync: p.sync) }
        }
    }
}

struct ReschedulePreviewSheet: View {
    @Environment(AppModel.self) private var model
    let a: ProjectAnalysis
    let sync: CalendarRules.SessionSync

    var body: some View {
        let f: DateFormatter = { let f = DateFormatter(); f.locale = L10n.current.locale; f.dateFormat = "M/d(E) HH:mm"; return f }()
        let session = Dictionary(a.planner.sessions.map { ($0.start, $0) }, uniquingKeysWith: { x, _ in x })
        let moved = sync.update.filter { $0.from != $0.to }
        let same = sync.update.count - moved.count
        VStack(alignment: .leading, spacing: 12) {
            Text(model.registeredEventCount(a.project.id) > 0 ? L("リスケジュール", "Reschedule") : L("カレンダーに登録", "Add to Calendar")).font(.title2.weight(.semibold))
            Text(L("登録先：\(model.calendarService.calendars.first { $0.calendarIdentifier == model.targetCalendarID }?.title ?? "")", "Calendar: \(model.calendarService.calendars.first { $0.calendarIdentifier == model.targetCalendarID }?.title ?? "")")).foregroundStyle(.secondary)
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    if !sync.create.isEmpty {
                        Text(L("追加（\(sync.create.count)）", "Add (\(sync.create.count))")).font(.headline)
                        ForEach(sync.create, id: \.self) { d in
                            Text(L("＋ \(f.string(from: d))〜 \(session[d].map { "\($0.minutes)分・\($0.stage.label)" } ?? "")", "+ \(f.string(from: d)) \(session[d].map { "· \($0.minutes) min · \($0.stage.label)" } ?? "")")).monospacedDigit()
                        }
                    }
                    if !moved.isEmpty {
                        Text(L("移動（\(moved.count)）", "Move (\(moved.count))")).font(.headline)
                        ForEach(moved, id: \.id) { m in Text(L("→ \(f.string(from: m.from)) から \(f.string(from: m.to)) へ", "→ from \(f.string(from: m.from)) to \(f.string(from: m.to))")).monospacedDigit() }
                    }
                    if !sync.delete.isEmpty {
                        Text(L("削除（\(sync.delete.count)）", "Delete (\(sync.delete.count))")).font(.headline)
                        Text(L("今後の作業予定 \(sync.delete.count) 件をカレンダーから消します", sync.delete.count == 1 ? "Removes 1 upcoming work session from the calendar" : "Removes \(sync.delete.count) upcoming work sessions from the calendar")).foregroundStyle(.secondary)
                    }
                    if same > 0 { Text(L("変更なし（内容のみ更新）：\(same) 件", "Unchanged (details updated only): \(same)")).foregroundStyle(.secondary) }
                    if sync.create.isEmpty && moved.isEmpty && sync.delete.isEmpty && same == 0 {
                        Text(L("変更はありません", "No changes")).foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 320)
            Text(L("過去の予定は変更しません。Google カレンダーにも同期されます。", "Past events are not changed. Changes sync to Google Calendar too.")).font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button(L("キャンセル", "Cancel")) { model.reschedulePreview = nil }.keyboardShortcut(.cancelAction)
                Button(L("適用", "Apply"), role: .destructive) { model.applyReschedule(a) }
                    .buttonStyle(.borderedProminent).tint(Theme.critical)
                    .disabled(sync.create.isEmpty && sync.update.isEmpty && sync.delete.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 520)
    }
}
