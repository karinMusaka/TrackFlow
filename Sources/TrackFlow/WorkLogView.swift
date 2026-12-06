import AppKit
import CoreGraphics
import SwiftUI
import TrackFlowCore
import UserNotifications

// MARK: Model

extension AppModel {
    /// Bundle id prefix of the app whose use counts as work (overridable for testing).
    static let liveBundlePrefix = ProcessInfo.processInfo.environment["TRACKFLOW_TRACK_BUNDLE"] ?? "com.ableton.live"

    func startWorkTracking() {
        trackerEnabled = (try? store.setting("tracker.enabled")) != "0"
        pomodoro = (try? store.pomodoro()) ?? .idle
        pomodoroConfig = (try? store.pomodoroConfig()) ?? PomodoroConfig()
        if let m = try? store.setting("manual.start"), let t = Double(m) {
            manualStart = Date(timeIntervalSince1970: t)
            manualProjectID = (try? store.setting("manual.project")).flatMap { Int64($0) }
        }
        _ = try? store.pruneShortAutoRecords(before: Date())
        loadRecentWork()
        tickPomodoro()   // a timer left running while the app was closed ends where it was last seen
        // App Nap would stretch the 30-second sampling while TrackFlow is in the background.
        appNapGuard = ProcessInfo.processInfo.beginActivity(options: [.userInitiatedAllowingIdleSystemSleep], reason: "Live の作業時間を計測")
        sampleTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.sampleActivity() }
        }
        tickTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.clock = Date(); self?.tickPomodoro() }
        }
    }

    func loadRecentWork() {
        let from = Calendar.current.date(byAdding: .day, value: -28, to: Date())!
        recentWork = (try? store.workRecords(from: from, to: Date().addingTimeInterval(60))) ?? []
    }

    // MARK: Automatic tracking

    func setTrackerEnabled(_ on: Bool) {
        trackerEnabled = on
        perform { try store.setSetting("tracker.enabled", on ? "1" : "0") }
        if !on {
            closeAutoRecord(at: Date())
            tracker = ActivityTracker()   // otherwise it would still think an interval is open when turned back on
        }
    }

    func sampleActivity() {
        guard trackerEnabled else { return }
        let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? ""
        // Seconds since any keyboard/mouse input; needs no permission.
        let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
        let sample = ActivitySample(date: Date(), liveFrontmost: front.hasPrefix(Self.liveBundlePrefix), idleSeconds: idle)
        let event = tracker.ingest(sample)
        if ProcessInfo.processInfo.environment["TRACKFLOW_DEBUG"] != nil {
            FileHandle.standardError.write(Data("tracker \(sample.date) front=\(front) idle=\(Int(idle)) -> \(String(describing: event)) record=\(String(describing: currentAutoRecord))\n".utf8))
        }
        switch event {
        case .opened(let t): openAutoRecord(at: t)
        case .extended(let i): if let id = currentAutoRecord { perform { try store.updateWorkRecordEnd(id, i.end) } }
        case .closed(let i): closeAutoRecord(at: i.end)
        case .closedAndOpened(let i, let t): closeAutoRecord(at: i.end); openAutoRecord(at: t)
        case nil: break
        }
        trackerOpenSince = tracker.open?.start
    }

    func openAutoRecord(at t: Date) {
        let project = pomodoro.phase == .work ? pomodoro.projectID : nil
        do { currentAutoRecord = try store.addWorkRecord(projectID: project, taskID: nil, start: t, end: t, source: .auto) }
        catch { currentAutoRecord = nil; lastError = L("作業時間を記録できませんでした: \(error.localizedDescription)", "Could not record work time: \(error.localizedDescription)") }
        if currentAutoRecord == nil { tracker = ActivityTracker() }   // keep the tracker and the database in step
    }

    func closeAutoRecord(at end: Date) {
        guard let id = currentAutoRecord else { return }
        currentAutoRecord = nil
        if let r = recentWorkRecord(id), end.timeIntervalSince(r.start) < 60 {
            perform { try store.deleteWorkRecord(id) }   // a glance at Live is not work
        } else {
            perform { try store.updateWorkRecordEnd(id, end) }
            _ = try? store.attributeUnassignedWork(now: Date())
        }
        loadRecentWork()
        trackerOpenSince = nil
    }

    private func recentWorkRecord(_ id: Int64) -> WorkRecord? {
        (try? store.workRecords(from: Date().addingTimeInterval(-2 * 86400), to: Date().addingTimeInterval(60)))?.first { $0.id == id }
    }

    // MARK: Pomodoro

    func startPomodoro(projectID: Int64?, taskID: Int64? = nil) {
        requestNotificationPermission()
        let now = Date()
        mutatePomodoro { s in
            let done = s.stop(at: now)
            s.start(projectID: projectID, taskID: taskID, now: now, config: pomodoroConfig)
            s.markSeen(now)
            return done
        }
    }

    func pausePomodoro() { mutatePomodoro { $0.pause(at: Date()); return [] } }
    func resumePomodoro() { mutatePomodoro { $0.resume(at: Date()); $0.markSeen(Date()); return [] } }
    func stopPomodoro() { mutatePomodoro { $0.stop(at: Date()) } }

    /// Applies a change to the timer and saves it compare-and-swap (the MCP helper writes the same state).
    /// Work is recorded for the project/task the timer had before the change.
    func mutatePomodoro(save force: Bool = true, _ change: (inout PomodoroState) -> [DateInterval]) {
        for _ in 0..<3 {
            var s = pomodoro
            let project = s.projectID, task = s.taskID, base = s.revision
            let before = s.phase
            let done = change(&s)
            let phaseChanged = s.phase != before
            guard force || phaseChanged || !done.isEmpty || Date().timeIntervalSince(lastPomodoroSave) > 30 else {
                pomodoro = s   // only lastSeen moved; persisted every 30 s
                return
            }
            if (try? store.savePomodoro(s, expecting: base)) == true {
                s.revision = base + 1
                pomodoro = s
                lastPomodoroSave = Date()
                record(done, project: project, task: task)
                if phaseChanged { announce(s) }
                return
            }
            pomodoro = (try? store.pomodoro()) ?? pomodoro   // changed elsewhere: retry on the fresh state
        }
    }

    func tickPomodoro() {
        guard pomodoro.isRunning else { return }
        let now = Date()
        mutatePomodoro(save: false) { s in
            let done = s.advance(to: now, config: pomodoroConfig)
            s.markSeen(now)
            return done
        }
    }

    func announce(_ s: PomodoroState) {
        let c = pomodoroConfig
        switch s.phase {
        case .work: notify(L("休憩終わり", "Break over"), L("次の \(c.workMinutes) 分を始めます", "Starting the next \(c.workMinutes) minutes"))
        case .shortBreak: notify(L("作業 \(c.workMinutes) 分おつかれさまでした", "Nice work: \(c.workMinutes) minutes done"), L("休憩（\(c.shortBreakMinutes) 分）", "Break (\(c.shortBreakMinutes) min)"))
        case .longBreak: notify(L("作業 \(c.workMinutes) 分おつかれさまでした", "Nice work: \(c.workMinutes) minutes done"), L("長い休憩（\(c.longBreakMinutes) 分）", "Long break (\(c.longBreakMinutes) min)"))
        case .idle:
            if let at = s.interruptedAt, Date().timeIntervalSince(at) < 24 * 3600 {
                notify(L("ポモドーロを終了しました", "Pomodoro ended"), L("Mac のスリープなどで \(Clock.time.string(from: at)) から止まっていたため、そこまでを記録しました", "It had been stopped since \(Clock.time.string(from: at)) (e.g. the Mac went to sleep), so the time up to then was recorded"))
            } else {
                notify(L("ポモドーロ 1 セット終了", "Pomodoro set finished"), L("長い休憩が終わりました。続けるときは開始してください", "The long break is over. Press Start to continue"))
            }
        }
    }

    func setPomodoroConfig(_ c: PomodoroConfig) { pomodoroConfig = c; perform { try store.savePomodoroConfig(c) } }

    private func record(_ intervals: [DateInterval], project: Int64?, task: Int64?) {
        for i in intervals where i.duration >= 60 {
            perform { try store.addWorkRecord(projectID: project, taskID: task, start: i.start, end: i.end, source: .pomodoro) }
        }
        if !intervals.isEmpty { loadRecentWork(); if let p = project { reloadProject(p) } }
    }

    // MARK: Manual timer

    func startManual(projectID: Int64?) {
        manualStart = Date(); manualProjectID = projectID
        // Persisted so a restart does not lose a running manual timer; a failure must be visible.
        perform {
            try store.setSetting("manual.start", String(manualStart!.timeIntervalSince1970))
            try store.setSetting("manual.project", projectID.map(String.init) ?? "")
        }
    }

    func stopManual() {
        guard let s = manualStart else { return }
        if Date().timeIntervalSince(s) >= 60 {
            perform { try store.addWorkRecord(projectID: manualProjectID, taskID: nil, start: s, end: Date(), source: .manual) }
        }
        manualStart = nil
        perform { try store.setSetting("manual.start", "") }
        loadRecentWork()
        if let p = manualProjectID { reloadProject(p) }
    }

    func assignWork(_ r: WorkRecord, to project: Int64?) {
        perform { try store.setWorkRecordProject(r.id, project) }
        loadRecentWork()
        for p in [r.projectID, project].compactMap({ $0 }) { reloadProject(p) }
    }

    func deleteWork(_ r: WorkRecord) {
        perform { try store.deleteWorkRecord(r.id) }
        loadRecentWork()
        if let p = r.projectID { reloadProject(p) }
    }

    // MARK: Notifications

    func requestNotificationPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    func notify(_ title: String, _ body: String) {
        let c = UNMutableNotificationContent()
        c.title = title; c.body = body; c.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil))
    }
}

enum Clock {
    static func mmss(_ s: TimeInterval) -> String { String(format: "%d:%02d", Int(s) / 60, Int(s) % 60) }
    static func hm(_ minutes: Int) -> String {
        minutes >= 60 ? L("\(minutes / 60)時間\(minutes % 60)分", "\(minutes / 60) h \(minutes % 60) min") : L("\(minutes)分", "\(minutes) min")
    }
    static let time: DateFormatter = { let f = DateFormatter(); f.dateFormat = "HH:mm"; return f }()
    private static let dayJa: DateFormatter = { let f = DateFormatter(); f.locale = Locale(identifier: "ja_JP"); f.dateFormat = "M/d(E)"; return f }()
    private static let dayEn: DateFormatter = { let f = DateFormatter(); f.locale = Locale(identifier: "en_US"); f.dateFormat = "M/d (EEE)"; return f }()
    /// Day label ("M/d(E)"); the weekday part starts at "(" in both languages.
    static var day: DateFormatter { L10n.current == .ja ? dayJa : dayEn }
}

extension PomodoroState.Phase {
    var label: String {
        switch self {
        case .idle: L("停止中", "Stopped")
        case .work: L("作業", "Work")
        case .shortBreak: L("休憩", "Break")
        case .longBreak: L("長い休憩", "Long break")
        }
    }
}

// MARK: Menu bar

struct PomodoroMenuLabel: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        let p = model.pomodoro
        if p.phase == .idle {
            Image(systemName: model.manualStart != nil || model.trackerOpenSince != nil ? "record.circle" : "timer")
        } else {
            Text("\(p.phase == .work ? "●" : "☕︎") \(Clock.mmss(p.remaining(at: model.clock, config: model.pomodoroConfig)))")
                .monospacedDigit()
        }
    }
}

struct PomodoroMenu: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            PomodoroPanel(compact: true)
            Divider()
            Button(L("TrackFlow を開く", "Open TrackFlow")) { NSApp.activate(ignoringOtherApps: true); model.showPlugins = false; model.showArchive = false; model.showWorkLog = true }
        }
        .padding(14)
        .frame(width: 320)
    }
}

// MARK: Panels

struct PomodoroPanel: View {
    @Environment(AppModel.self) private var model
    var compact = false
    /// When set, the project is chosen elsewhere (the shared picker on the work log) and this panel shows no picker of its own.
    var sharedProject: Binding<Int64?>? = nil
    @State private var ownProjectID: Int64?

    private var projectID: Binding<Int64?> { sharedProject ?? $ownProjectID }

    var body: some View {
        let p = model.pomodoro
        let active = model.projects.filter { $0.status == .active }
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(L("ポモドーロ", "Pomodoro")).font(.headline)
                Spacer()
                Text(p.phase.label + (p.pausedAt != nil ? L("（一時停止）", " (paused)") : "")).foregroundStyle(p.phase == .work ? Theme.series : .secondary)
            }
            Text(p.phase == .idle ? Clock.mmss(Double(model.pomodoroConfig.workMinutes) * 60) : Clock.mmss(p.remaining(at: model.clock, config: model.pomodoroConfig)))
                .font(.system(size: compact ? 34 : 52, weight: .medium, design: .rounded)).monospacedDigit()
            if p.phase == .idle {
                if sharedProject == nil {
                    Picker(L("プロジェクト", "Project"), selection: $ownProjectID) {
                        Text(L("指定しない", "None")).tag(Int64?.none)
                        ForEach(active) { Text($0.name).tag(Int64?.some($0.id)) }
                    }
                }
                Button { model.startPomodoro(projectID: projectID.wrappedValue) } label: { Label(L("開始", "Start"), systemImage: "play.fill") }
                    .keyboardShortcut(compact ? nil : KeyboardShortcut("p", modifiers: [.command, .shift]))
            } else {
                Text(p.projectID.flatMap { id in model.projects.first { $0.id == id }?.name } ?? L("プロジェクト指定なし", "No project"))
                    .foregroundStyle(.secondary)
                HStack {
                    if p.pausedAt == nil {
                        Button { model.pausePomodoro() } label: { Label(L("一時停止", "Pause"), systemImage: "pause.fill") }
                    } else {
                        Button { model.resumePomodoro() } label: { Label(L("再開", "Resume"), systemImage: "play.fill") }
                    }
                    Button(role: .destructive) { model.stopPomodoro() } label: { Label(L("終了", "Stop"), systemImage: "stop.fill") }
                }
                Text(L("完了 \(p.completedWork) 回・\(model.pomodoroConfig.longBreakEvery) 回ごとに長い休憩", "Completed: \(p.completedWork) · long break every \(model.pomodoroConfig.longBreakEvery)")).font(.caption).foregroundStyle(.secondary)
            }
        }
        .onAppear { ownProjectID = ownProjectID ?? model.selectedID }
    }
}

struct WorkLogView: View {
    @Environment(AppModel.self) private var model
    @State private var manualProject: Int64?

    var body: some View {
        let cal = Calendar.current
        let recs = model.recentWork
        let byDay = WorkStats.minutesByWorkDay(recs, calendar: cal)
        let today = Pacemaker.workDay(model.clock, calendar: cal)
        let weekStart = cal.date(byAdding: .day, value: -6, to: today)!
        let week = recs.filter { $0.end > weekStart }
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                Text(L("作業記録", "Work Log")).font(.title.weight(.semibold))
                HStack(spacing: 12) {
                    WorkTile(title: L("今日", "Today"), value: Clock.hm(byDay[today] ?? 0), note: L("朝5時で日付を区切ります", "The day rolls over at 5 AM"))
                    WorkTile(title: L("直近7日", "Last 7 days"), value: Clock.hm(WorkStats.minutes(week)), note: L("重なった記録は1回分として数えます", "Overlapping records count once"))
                    WorkTile(title: L("未割り当て", "Unassigned"), value: Clock.hm(WorkStats.minutes(recs.filter { $0.projectID == nil })),
                             note: L("どのプロジェクトか分からなかった時間（下の一覧で選べます）", "Time that could not be matched to a project (choose one in the list below)"))
                }
                .frame(height: 96)
                HStack {
                    Picker(L("対象プロジェクト", "Target project"), selection: $manualProject) {
                        Text(L("指定しない", "None")).tag(Int64?.none)
                        ForEach(model.projects.filter { $0.status == .active }) { Text($0.name).tag(Int64?.some($0.id)) }
                    }
                    .frame(maxWidth: 380)
                    Text(L("ポモドーロの開始と手動記録の両方に使います", "Used for both starting a Pomodoro and manual records")).font(.caption).foregroundStyle(.secondary)
                }
                HStack(alignment: .top, spacing: 24) {
                    PomodoroPanel(sharedProject: $manualProject).frame(maxWidth: 340)
                    VStack(alignment: .leading, spacing: 10) {
                        Text(L("自動計測と手動記録", "Automatic tracking and manual records")).font(.headline)
                        Toggle(L("Live を操作している時間を自動で記録", "Automatically record time spent in Live"), isOn: Binding(get: { model.trackerEnabled }, set: { model.setTrackerEnabled($0) }))
                        Text(model.trackerOpenSince.map { L("計測中：\(Clock.time.string(from: $0)) から", "Tracking since \(Clock.time.string(from: $0))") } ?? L("Live が最前面で、操作が続いている間を記録します（5分操作がなければ休止）。どのプロジェクトかは、その時間に保存したセットから判断します。", "Records while Live is in front and you keep working (pauses after 5 minutes without activity). The project is determined from the sets saved during that time."))
                            .font(.caption).foregroundStyle(.secondary)
                        Divider()
                        if let s = model.manualStart {
                            Text(L("手動記録中：\(Clock.time.string(from: s)) から \(Clock.mmss(model.clock.timeIntervalSince(s)))", "Recording manually since \(Clock.time.string(from: s)): \(Clock.mmss(model.clock.timeIntervalSince(s)))")).monospacedDigit()
                            Button { model.stopManual() } label: { Label(L("記録を止める", "Stop Recording"), systemImage: "stop.fill") }
                        } else {
                            Button { model.startManual(projectID: manualProject) } label: { Label(L("手動で記録を始める", "Start Manual Recording"), systemImage: "record.circle") }
                        }
                    }
                }
                byProject(week)
                dailyBars(byDay, today: today)
                records(recs)
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onAppear { manualProject = model.selectedID; model.loadRecentWork() }
    }

    func byProject(_ week: [WorkRecord]) -> some View {
        let rows = WorkStats.minutesByProject(week).sorted { $0.value > $1.value }
        let maxV = Double(rows.first?.value ?? 1)
        return VStack(alignment: .leading, spacing: 6) {
            Text(L("直近7日のプロジェクト別", "Last 7 days by project")).font(.headline)
            if rows.isEmpty { Text(L("まだ記録がありません。", "No records yet.")).foregroundStyle(.secondary) }
            ForEach(rows, id: \.key) { id, m in
                HStack {
                    Text(model.projects.first { $0.id == id }?.name ?? L("（削除済み）", "(deleted)")).frame(width: 180, alignment: .leading).lineLimit(1)
                    GeometryReader { g in
                        RoundedRectangle(cornerRadius: 3).fill(Theme.series).frame(width: max(2, g.size.width * Double(m) / maxV))
                    }
                    .frame(height: 12)
                    Text(Clock.hm(m)).monospacedDigit().frame(width: 90, alignment: .trailing)
                }
            }
        }
    }

    func dailyBars(_ byDay: [Date: Int], today: Date) -> some View {
        let cal = Calendar.current
        let days = (0..<14).reversed().map { cal.date(byAdding: .day, value: -$0, to: today)! }
        let maxV = Double(max(60, byDay.values.max() ?? 60))
        return VStack(alignment: .leading, spacing: 6) {
            Text(L("直近14日", "Last 14 days")).font(.headline)
            if byDay.values.allSatisfy({ $0 == 0 }) {
                Text(L("まだ記録がありません。Live を操作すると自動で記録されます（TrackFlow の起動中）", "No records yet. Working in Live is recorded automatically while TrackFlow is running."))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 60, alignment: .center)
            } else {
            HStack(alignment: .bottom, spacing: 6) {
                ForEach(days, id: \.self) { d in
                    let m = byDay[d] ?? 0
                    VStack(spacing: 3) {
                        RoundedRectangle(cornerRadius: 3).fill(m > 0 ? Theme.series : Color.secondary.opacity(0.15))
                            .frame(width: 22, height: max(3, 90 * Double(m) / maxV))
                            .help("\(Clock.day.string(from: d))：\(Clock.hm(m))")
                        Text(Clock.day.string(from: d).components(separatedBy: "(").first ?? "").font(.caption2).foregroundStyle(.secondary)
                    }
                }
            }
            }
        }
    }

    func records(_ recs: [WorkRecord]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(L("記録（直近28日）", "Records (last 28 days)")).font(.headline).padding(.bottom, 6)
            if recs.isEmpty { Text(L("まだ記録がありません。", "No records yet.")).foregroundStyle(.secondary) }
            ForEach(recs.reversed()) { r in
                HStack(spacing: 12) {
                    Text(Clock.day.string(from: r.start)).frame(width: 70, alignment: .leading)
                    Text("\(Clock.time.string(from: r.start))\(L("〜", "–"))\(Clock.time.string(from: r.end))").monospacedDigit().frame(width: 100, alignment: .leading)
                    Text(Clock.hm(r.minutes)).monospacedDigit().frame(width: 80, alignment: .leading)
                    Text(r.source == .auto ? L("自動", "Auto") : r.source == .pomodoro ? L("ポモドーロ", "Pomodoro") : L("手動", "Manual")).foregroundStyle(.secondary).frame(width: 70, alignment: .leading)
                    Picker("", selection: Binding(get: { r.projectID }, set: { model.assignWork(r, to: $0) })) {
                        Text(L("未割り当て", "Unassigned")).tag(Int64?.none)
                        ForEach(model.projects) { Text($0.name).tag(Int64?.some($0.id)) }
                    }
                    .labelsHidden().frame(maxWidth: 240)
                    Spacer()
                    Button { model.deleteWork(r) } label: { Image(systemName: "trash") }.buttonStyle(.borderless).help(L("この記録を削除", "Delete this record"))
                }
                .font(.callout)
                .padding(.vertical, 5)
                Divider()
            }
        }
    }
}

/// Summary tile for the work log; fills the height of its row so the three tiles match.
private struct WorkTile: View {
    let title: String, value: String, note: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.title2.weight(.semibold)).monospacedDigit()
            Text(note).font(.caption2).foregroundStyle(.secondary).lineLimit(2)
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
    }
}
