import AppKit
import Foundation
import Observation
import SwiftUI
import TrackFlowCore

/// Screens that are not about one project, in sidebar order (⌃⌘1–5).
enum GlobalView: String, CaseIterable, Identifiable, Hashable {
    case dashboard, organize, workLog, plugins, archive
    var id: String { rawValue }
    var label: String {
        switch self {
        case .dashboard: L("ダッシュボード", "Dashboard")
        case .organize: L("整理", "Organize")
        case .workLog: L("作業記録", "Work Log")
        case .plugins: L("プラグイン", "Plug-ins")
        case .archive: L("退避", "Archive")
        }
    }
    var icon: String {
        switch self {
        case .dashboard: "square.grid.2x2"
        case .organize: "folder.badge.gearshape"
        case .workLog: "stopwatch"
        case .plugins: "puzzlepiece.extension"
        case .archive: "externaldrive"
        }
    }
    var shortcut: Character { Character("\((GlobalView.allCases.firstIndex(of: self) ?? 0) + 1)") }
}

/// One sidebar selection for both kinds of rows, so ↑↓ moves across global screens and projects alike.
enum SidebarItem: Hashable {
    case global(GlobalView)
    case project(Int64)
}

enum DetailTab: String, CaseIterable, Identifiable {
    case overview, tasks, schedule, report, files, plan, plugins
    var id: String { rawValue }
    var label: String {
        switch self {
        case .overview: L("概要", "Overview")
        case .tasks: L("タスク", "Tasks")
        case .schedule: L("スケジュール", "Schedule")
        case .report: L("レポート", "Report")
        case .files: L("ファイル", "Files")
        case .plan: L("企画", "Plan")
        case .plugins: L("プラグイン", "Plug-ins")
        }
    }
}

@MainActor @Observable
final class AppModel {
    let store: Store
    let ai = AIService()
    let preview = AudioPreview()

    var projects: [Project] = []
    var analyses: [Int64: ProjectAnalysis] = [:]
    var selectedID: Int64?
    var tab: DetailTab = .overview
    /// The global screen shown instead of a project (nil = the selected project's detail). One value, so two screens
    /// can never be "on" at once.
    var globalView: GlobalView?
    var showDashboard: Bool { get { globalView == .dashboard } set { setGlobal(.dashboard, newValue) } }
    var showOrganize: Bool { get { globalView == .organize } set { setGlobal(.organize, newValue) } }
    var showWorkLog: Bool { get { globalView == .workLog } set { setGlobal(.workLog, newValue) } }
    var showPlugins: Bool { get { globalView == .plugins } set { setGlobal(.plugins, newValue) } }
    var showArchive: Bool { get { globalView == .archive } set { setGlobal(.archive, newValue) } }
    private func setGlobal(_ g: GlobalView, _ on: Bool) { if on { globalView = g } else if globalView == g { globalView = nil } }
    /// Project search in the sidebar (⌘F).
    var projectSearch = ""
    var focusSearch = false
    var organizing = false
    var organizeSelection: Set<Int64> = []
    var organizeRemovedTags: [Int64: Set<String>] = [:]
    var lastOrganizeLog: URL?
    var cleanupIdleDays = 90 { didSet { perform { try store.setSetting("cleanup.idleDays", String(cleanupIdleDays)) } } }
    var cleanupMaxScore = 40.0 { didSet { perform { try store.setSetting("cleanup.maxScore", String(cleanupMaxScore)) } } }
    var folderSizes: [Int64: Int64] = [:]
    var kindFilter: ProjectKind?
    var tagFilter: String?
    var allTags: [String] = []
    var timelines: [Int64: Timeline] = [:]
    var collectPlans: [String: CollectPlan] = [:]
    /// Every set (.als) in each project folder, filled by `scanAllCollect`.
    /// Parody rank shown on the dashboard (see Gamification).
    var creatorRank: RankReport?
    var liveSets: [Int64: [String]] = [:]
    @ObservationIgnored private var organizePlanGeneration = 0
    var collectErrors: [String: String] = [:]
    var collectResults: [String: CollectResult] = [:]
    var undoManifests: [String: URL] = [:]
    var collecting = false

    // Calendar (macOS Calendar → Google)
    let calendarService = CalendarService()
    /// Avoid busy time from every calendar on this Mac (all accounts) except the excluded ones.
    var calendarEnabled = true
    var calendarAuthorized = false
    var targetCalendarID: String?
    var excludedCalendarIDs: Set<String> = []
    var calendarEvents: [CalendarEvent] = []
    var plannerSettings = PlannerSettings()
    var reschedulePreview: (projectID: Int64, sync: CalendarRules.SessionSync)?
    var calendarSyncing = false
    var calendarSynced: [Int64: Int] = [:]
    /// Result of Settings' calendar connection test (colour follows `ok`, not the text, so both languages work).
    var calendarTestResult: (ok: Bool, message: String)?
    var installedModels: [String] = []
    var pulls: [String: (done: Int64, total: Int64, status: String)] = [:]
    @ObservationIgnored private var collectScanning: Set<String> = []
    @ObservationIgnored private var timelineMisses: Set<Int64> = []
    /// Snapshots whose timeline could not be read; retried on the next reload.
    var timelineFailures: Set<Int64> = []

    var roots: [String] = []
    var workWeekdays: Set<Int> = Set(1...7)
    var embedModel = "embeddinggemma-2:270m"

    var scanning = false
    var aiOnline = false
    var aiEmbedReady = false

    var focusNewTask = false
    var showNewProject = false
    var showTutorial = false
    var tutorialStep = 0
    var tourActive = false
    /// EmbeddingGemma 2 extras: duplicate-looking ideas (Organize), similar past works (Plan), and the sidebar tooltip.
    var ideaPairs: [IdeaPair] = []
    var pastWorks: [Int64: [PastWork]] = [:]
    var pastWorksLoading: Set<Int64> = []
    var planConcepts: [Int64: String] = [:]
    var audioComparisons: [Int64: AudioComparison] = [:]
    var audioComparing: Set<Int64> = []
    var tourIndex = 0
    // Work tracker + pomodoro
    var archiveVolumeUUID: String?
    var archiveVolumeName: String?
    var archiveIdleDays = 60
    var archiving = false
    var archiveProgress = ""
    var dataMessage: String?
    var restoreStaged = false
    var pluginsLoading = false
    var pluginProgress = ""
    var installedPlugins: [InstalledPlugin] = []
    var pluginUses: [PluginUse] = []
    var pluginProducts: [PluginProduct] = []
    var otherDAWs: [String] = []
    var pluginSizes: [String: Int64] = [:]
    var externalRequests: [ExternalRequest] = []
    var showRequests = false
    var pendingTrash: [Project]?
    var pomodoro = PomodoroState.idle
    var pomodoroConfig = PomodoroConfig()
    var trackerEnabled = true
    var trackerOpenSince: Date?
    var manualStart: Date?
    var manualProjectID: Int64?
    var recentWork: [WorkRecord] = []
    var clock = Date()
    @ObservationIgnored var tracker = ActivityTracker()
    @ObservationIgnored var currentAutoRecord: Int64?
    @ObservationIgnored var sampleTimer: Timer?
    @ObservationIgnored var tickTimer: Timer?
    @ObservationIgnored var appNapGuard: NSObjectProtocol?
    @ObservationIgnored var lastPomodoroSave = Date.distantPast
    /// When the analyses were last rebuilt; a quiet rescan that found nothing new skips the rebuild until this is 10 minutes old.
    var organizePlanCache: [ProjectMove] = []
    var organizePlanLoading = false
    var unknownPluginCount = 0
    var unknownPluginLatestProjects: Set<Int64> = []
    var mountedArchiveDestination: ArchiveDestination?
    var archiveFreeSpace: Int64?
    @ObservationIgnored var lastReload = Date.distantPast
    @ObservationIgnored var externalReloadTask: Task<Void, Never>?
    /// Deadlines cleared with ⌘D this session, so the next ⌘D restores them.
    @ObservationIgnored var clearedDeadlines: [Int64: Date] = [:]
    var plans: [Int64: ProjectPlan] = [:]
    var planItems: [Int64: [PlanItem]] = [:]
    var lastError: String?
    /// When the status line last changed; older messages are dimmed so a stale result doesn't read as news.
    var statusMessage = "" { didSet { statusChangedAt = Date() } }
    @ObservationIgnored var statusChangedAt = Date.distantPast

    /// Prior velocity per project, computed from the *other* projects (same as the CLI).
    private var priors: [Int64: Double?] = [:]
    private(set) var embeddings: [Int64: [Float]] = [:]
    private var timer: Timer?
    private var triedLaunchingOllama = false

    init() {
        // A restore chosen last time replaces the database before it is opened.
        var restoreError: String?
        do { try DataExporter.applyStagedRestore(database: URL(fileURLWithPath: Store.defaultPath)) } catch { restoreError = L("復元できませんでした：\(error.localizedDescription)", "Couldn't restore: \(error.localizedDescription)") }
        do { store = try Store() } catch { fatalError("データベースを開けません: \(error)") }
        lastError = restoreError
        loadSettings()
    }

    var selected: ProjectAnalysis? { selectedID.flatMap { analyses[$0] } }

    // MARK: Lifecycle

    /// Bump when the tutorial gains steps worth showing to people who have already seen it.
    static let tutorialVersion = "1"

    func start() {
        if (try? store.setting("tutorial.version")) ?? nil == nil { openTutorial() }
        reload()
        rescan()
        startWorkTracking()
        listenForExternalChanges()
        loadRequests()
        refreshArchiveDestination()
        refreshUnknownPlugins()
        // The archive disk's state follows mounts/unmounts instead of being queried while drawing.
        let nc = NSWorkspace.shared.notificationCenter
        for n in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification] {
            nc.addObserver(forName: n, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.refreshArchiveDestination() } }
        }
        timer = Timer.scheduledTimer(withTimeInterval: 120, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.rescan(quiet: true) }
        }
    }

    func openTutorial() { tutorialStep = 0; showTutorial = true }

    /// The setup pages hand over to the on-screen tour (CoachOverlay).
    func startTour() { tourIndex = 0; tourActive = true; showTutorial = false }

    func finishTutorial() {
        showTutorial = false
        tourActive = false
        perform { try store.setSetting("tutorial.version", Self.tutorialVersion) }
    }

    func rescan(quiet: Bool = false) {
        guard !scanning, !organizing, !archiving else { return }   // never scan while folders are being moved or archived
        scanning = true
        if !quiet { statusMessage = L("スキャン中…", "Scanning…") }
        let store = store
        let urls = roots.map { URL(fileURLWithPath: $0) }
        Task {
            let result = await Task.detached { () -> Result<IngestSummary, Error> in
                Result {
                    try Ingestor.ingest(store: store, roots: urls) { msg in
                        Task { @MainActor in if !quiet { self.statusMessage = msg } }
                    }
                }
            }.value
            switch result {
            case .success(let s):
                var msg = L("\(s.projects) 件のプロジェクトを確認（新しい保存 \(s.newSnapshots) 件）", "Checked \(s.projects) \(s.projects == 1 ? "project" : "projects") (\(s.newSnapshots) new \(s.newSnapshots == 1 ? "snapshot" : "snapshots"))")
                if s.skippedCloudOnly > 0 { msg += L("・Google Drive 上だけにある \(s.skippedCloudOnly) 件は未取得のため除外", " · \(s.skippedCloudOnly) on Google Drive only (not downloaded) skipped") }
                if s.failed.count + s.unreadable > 0 { msg += L("・読めないファイル \(s.failed.count + s.unreadable) 件", " · \(s.failed.count + s.unreadable) unreadable \(s.failed.count + s.unreadable == 1 ? "file" : "files")") }
                if !quiet || s.newSnapshots > 0 { statusMessage = msg }
                if s.newSnapshots > 0, !pluginProducts.isEmpty { loadPlugins(force: true) }   // new saves may use other plug-ins
            case .failure(let e):
                statusMessage = L("スキャン失敗: \(e.localizedDescription)", "Scan failed: \(e.localizedDescription)")
            }
            let relabeled = await refreshAI()
            // New saves may tell which project the Live time belonged to.
            let attributed = (try? store.attributeUnassignedWork(now: Date())) ?? 0
            if attributed > 0 { loadRecentWork() }
            // The 2-minute quiet scan usually finds nothing; rebuilding every project's schedule then is wasted work.
            let changed = if case .success(let s) = result { s.newSnapshots > 0 } else { false }
            if !quiet || changed || relabeled || attributed > 0 || Date().timeIntervalSince(lastReload) > 600 { reload() }
            scanning = false
        }
    }

    /// Returns true when EmbeddingGemma 2 judged new snapshots (their stage labels changed).
    @discardableResult
    func refreshAI() async -> Bool {
        await ai.setModels(embed: embedModel)
        var st = await ai.status()
        if !st.online, !triedLaunchingOllama, let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.electron.ollama") {
            // Ollama is not a login item on this Mac; start it in the background instead of asking the user to.
            triedLaunchingOllama = true
            let config = NSWorkspace.OpenConfiguration()
            config.activates = false
            config.hides = true
            _ = try? await NSWorkspace.shared.openApplication(at: app, configuration: config)
            for _ in 0..<10 where !st.online {
                try? await Task.sleep(for: .seconds(1))
                st = await ai.status()
            }
            if st.online { statusMessage += L("・Ollama を起動しました", " · Started Ollama") }
        }
        aiOnline = st.online; aiEmbedReady = st.embed
        installedModels = (try? await ai.client.installedModels()) ?? []
        guard st.embed else { return false }
        do {
            let n = try await ai.embedAndClassify(store: store)
            if n > 0 { statusMessage += L("・EmbeddingGemma 2 で \(n) 件を判定", " · Classified \(n) with EmbeddingGemma 2") }
            embeddings = try await ai.embeddings(store: store)
            return n > 0
        } catch {
            lastError = "EmbeddingGemma 2: \(error.localizedDescription)"
            return false
        }
    }

    func reload() {
        lastReload = Date()
        do {
            projects = try store.projects()
            allTags = try store.allTags()
            planConcepts = (try? store.planConcepts()) ?? planConcepts
            refreshBlockedDates()
            timelineMisses.subtract(timelineFailures)
            timelineFailures.removeAll()
            var next: [Int64: ProjectAnalysis] = [:]
            priors = try Analyzer.priorVelocities(store: store, projectIDs: projects.map(\.id))
            for p in projects {
                next[p.id] = try Analyzer.analyze(store: store, project: p, workWeekdays: workWeekdays,
                                                  embeddings: p.id == selectedID ? embeddings : [:],
                                                  priorVelocity: priors[p.id] ?? nil, allProjects: projects, events: calendarEvents, settings: plannerSettings)
            }
            Analyzer.shareTime(&next)   // one person's evenings, shared by priority
            analyses = next
            cacheSchedules()
            refreshCreatorRank()
            if globalView == .organize { refreshOrganizePlan() }   // kind/tag changes move the planned targets
            if selectedID == nil { selectedID = sortedProjects(.active).first?.id ?? projects.first?.id }
        } catch {
            lastError = L("読み込み失敗: \(error.localizedDescription)", "Couldn't load: \(error.localizedDescription)")
        }
    }

    func select(_ id: Int64?) {
        selectedID = id
        if id != nil { globalView = nil }
        guard let id, let p = projects.first(where: { $0.id == id }) else { return }
        // Refreshes the similar-project list (needs embeddings); the schedule stays the shared one.
        guard var a = try? Analyzer.analyze(store: store, project: p, workWeekdays: workWeekdays, embeddings: embeddings,
                                            priorVelocity: priors[p.id] ?? nil, allProjects: projects, events: calendarEvents, settings: plannerSettings) else { return }
        if let shared = analyses[id]?.planner { a.planner = shared }
        analyses[id] = a
    }

    func sortedProjects(_ status: ProjectStatus) -> [Project] {
        projects.filter { $0.status == status && matchesFilter($0) }.sorted {
            (analyses[$0.id]?.lastActivity ?? .distantPast) > (analyses[$1.id]?.lastActivity ?? .distantPast)
        }
    }

    /// Cached timeline of a snapshot; loads it in the background on first request.
    func timeline(_ snapshot: Snapshot?) -> Timeline? {
        guard let s = snapshot else { return nil }
        if let t = timelines[s.id] { return t }
        if !timelineMisses.contains(s.id) {
            timelineMisses.insert(s.id)
            let store = store
            Task {
                let result = await Task.detached { Result { try Ingestor.timeline(store: store, snapshot: s) } }.value
                switch result {
                case .success(let t?): timelines[s.id] = t
                case .success(nil):
                    FileHandle.standardError.write(Data("timeline \(s.id): file missing, cloud-only or changed: \(s.filePath)\n".utf8))
                    timelineFailures.insert(s.id)
                case .failure(let e):
                    FileHandle.standardError.write(Data("timeline \(s.id) \(s.filePath): \(e)\n".utf8))
                    timelineFailures.insert(s.id)
                }
            }
        }
        return nil
    }

    // MARK: Calendar

    func refreshBlockedDates() {
        calendarAuthorized = calendarService.authorized
        guard calendarAuthorized else { calendarEvents = []; return }
        let today = Calendar.current.startOfDay(for: Date())
        let ids = Set(calendarService.calendars.map(\.calendarIdentifier)).subtracting(excludedCalendarIDs)
        let events = calendarService.busyEvents(calendarIDs: ids, from: today,
                                                to: Calendar.current.date(byAdding: .day, value: 365, to: today)!,
                                                ownIDs: (try? store.allCalendarEventIDs()) ?? [])
        // With avoidance off, events still mark holidays and leave (days without the commute) but block nothing.
        calendarEvents = calendarEnabled ? events : events.filter(\.isAllDay).map { var e = $0; e.isBusy = false; return e }
    }

    func repairCalendarPermission() {
        CalendarService.resetPermission()
        requestCalendarAccess()
    }

    func testCalendarConnection() {
        guard let target = targetCalendarID else { calendarTestResult = (false, L("登録先のカレンダーを選んでください", "Choose a calendar to write to")); return }
        calendarTestResult = calendarService.connectionTest(calendarID: target)
    }

    func hasModel(_ name: String) -> Bool { installedModels.contains(name) || installedModels.contains(name + ":latest") }

    /// Downloads an Ollama model from inside the app (no terminal).
    func pullModel(_ name: String) {
        guard pulls[name] == nil else { return }
        pulls[name] = (0, 0, L("開始中", "Starting…"))
        Task {
            do {
                try await ai.client.pull(model: name) { done, total, status in
                    Task { @MainActor in self.pulls[name] = (done, total, status) }
                }
                pulls[name] = nil
                statusMessage = L("\(name) のダウンロードが完了しました", "Finished downloading \(name)")
                await refreshAI()
                reload()
            } catch {
                pulls[name] = nil
                lastError = L("\(name) をダウンロードできませんでした: \(error.localizedDescription)", "Couldn't download \(name): \(error.localizedDescription)")
            }
        }
    }

    func requestCalendarAccess() {
        Task {
            calendarAuthorized = await calendarService.requestAccess()
            if calendarAuthorized, targetCalendarID == nil {
                targetCalendarID = calendarService.store.defaultCalendarForNewEvents?.calendarIdentifier
            }
            saveCalendarSettings()
        }
    }

    func saveCalendarSettings() {
        perform {
            try store.setSetting("calendar.enabled", calendarEnabled ? "1" : "0")
            try store.setSetting("calendar.target", targetCalendarID ?? "")
            try store.setSetting("calendar.excluded", excludedCalendarIDs.sorted().joined(separator: "\n"))
            try store.setSetting("planner", String(decoding: try JSONEncoder().encode(plannerSettings), as: UTF8.self))
        }
        reload()
    }

    /// Diff between the plan's sessions and the events already in the calendar (shown before anything is written).
    func previewReschedule(_ a: ProjectAnalysis) {
        guard calendarAuthorized, targetCalendarID != nil else {
            lastError = L("設定（⌘,）でカレンダーへのアクセスを許可し、登録先のカレンダーを選んでください。", "Allow calendar access in Settings (⌘,) and choose a calendar to write to."); return
        }
        let existing = (try? store.calendarEvents(projectID: a.project.id)) ?? [:]
        let sync = CalendarRules.syncSessions(wanted: a.planner.sessions.map(\.start), existing: existing, now: Date(), calendar: .current)
        reschedulePreview = (a.project.id, sync)
    }

    /// Applies the previewed diff: creates, moves (same event, new time) and deletes TrackFlow's work events.
    func applyReschedule(_ a: ProjectAnalysis) {
        guard let preview = reschedulePreview, preview.projectID == a.project.id, let target = targetCalendarID else { return }
        calendarSyncing = true
        defer { calendarSyncing = false; reschedulePreview = nil }
        let cal = Calendar.current
        let byStart = Dictionary(a.planner.sessions.map { ($0.start, $0) }, uniquingKeysWith: { x, _ in x })
        func event(_ s: WorkSession) -> WorkEvent {
            let names = s.taskIDs.compactMap { id in a.tasks.first { $0.id == id }.map { "・\($0.title)" + L("（\($0.minutes)分）", " (\($0.minutes) min)") } }
            return WorkEvent(title: "\(CalendarService.titlePrefix)\(a.project.name)：" + L("\(s.stage.label)（→\(Int(s.targetScore.rounded()))点）", "\(s.stage.label) (→ \(Int(s.targetScore.rounded())) pts)"),
                             notes: ([L("TrackFlow の作業予定（\(s.minutes)分\(s.beast ? "・ビーストモード" : "")）", "TrackFlow work session (\(s.minutes) min\(s.beast ? " · Beast Mode" : ""))")] + names).joined(separator: "\n"),
                             start: s.start, end: s.end)
        }
        do {
            let existing = try store.calendarEvents(projectID: a.project.id)
            var updated: [Date: String] = [:], created: [Date: String] = [:]
            // Calendar first (nothing is saved until commit); TrackFlow's table only after the calendar accepted it all.
            do {
                // Events mapped to a session (before or during this pass) are never taken over by another session.
                var assigned = Set(existing.values)
                for m in preview.sync.update {
                    guard let s = byStart[m.to] else { continue }
                    let id = try calendarService.upsert(event(s), existingID: m.id, calendarID: target, project: a.project.name, assigned: assigned)
                    updated[m.to] = id; assigned.insert(id)
                }
                for start in preview.sync.create {
                    guard let s = byStart[start] else { continue }
                    let id = try calendarService.upsert(event(s), existingID: nil, calendarID: target, project: a.project.name, assigned: assigned)
                    created[start] = id; assigned.insert(id)
                }
                for id in preview.sync.delete { try calendarService.delete(id) }
                try calendarService.commit()
            } catch {
                calendarService.store.reset()   // drop the uncommitted half so a later commit cannot write it
                throw error
            }
            let mapping = CalendarRules.mapping(existing: existing, sync: preview.sync, updated: updated, created: created)
            let touched = Set(preview.sync.update.map(\.from)).union(existing.filter { preview.sync.delete.contains($0.value) }.keys)
            try store.replaceCalendarEvents(projectID: a.project.id, removing: touched, adding: mapping.filter { touched.contains($0.key) || updated[$0.key] != nil || created[$0.key] != nil })
            _ = cal
            statusMessage = L("\(a.project.name): 追加 \(preview.sync.create.count)・移動 \(preview.sync.update.filter { $0.from != $0.to }.count)・削除 \(preview.sync.delete.count) 件をカレンダーに反映しました", "\(a.project.name): Updated the calendar (added \(preview.sync.create.count) · moved \(preview.sync.update.filter { $0.from != $0.to }.count) · deleted \(preview.sync.delete.count))")
            reload()
        } catch {
            lastError = L("カレンダー登録に失敗: \(error.localizedDescription)", "Couldn't add to the calendar: \(error.localizedDescription)")
        }
    }

    func setBeast(_ until: Date?) {
        guard let id = selectedID else { return }
        perform { try store.setBeastUntil(projectID: id, until) }
        reloadProject(id)
    }

    func toggleSkip(_ day: Date) {
        guard let id = selectedID else { return }
        let skipped = (try? store.skippedDays(projectID: id))?.contains(day) ?? false
        perform { try store.setSkipped(projectID: id, day: day, !skipped) }
        reloadProject(id)
    }

    func setTaskEstimate(_ t: TaskItem, _ minutes: Int?) {
        perform { try store.setTaskEstimate(t.id, minutes: minutes) }
        reloadProject(t.projectID)
    }

    func savePlannerSettings() { saveCalendarSettings() }

    /// Removes this project's future work events from the calendar.
    @discardableResult
    func unsyncCalendar(_ a: ProjectAnalysis) -> Bool {
        let today = Calendar.current.startOfDay(for: Date())
        do {
            let future = try store.calendarEvents(projectID: a.project.id).filter { $0.key >= today }
            do {
                for id in future.values { try calendarService.delete(id) }
                try calendarService.commit()
            } catch {
                calendarService.store.reset()
                throw error
            }
            try store.replaceCalendarEvents(projectID: a.project.id, removing: Set(future.keys), adding: [:])
            calendarSynced[a.project.id] = nil
            statusMessage = L("\(a.project.name): カレンダーの作業予定を削除しました", "\(a.project.name): Removed work sessions from the calendar")
            return true
        } catch {
            lastError = L("カレンダーから削除できませんでした: \(error.localizedDescription)", "Couldn't remove from the calendar: \(error.localizedDescription)")
            return false
        }
    }

    func registeredEventCount(_ projectID: Int64) -> Int {
        let today = Calendar.current.startOfDay(for: Date())
        return ((try? store.calendarEvents(projectID: projectID)) ?? [:]).keys.filter { $0 >= today }.count
    }

    // MARK: Organize & clean up

    var liveRunning: Bool { !NSRunningApplication.runningApplications(withBundleIdentifier: "com.ableton.live").isEmpty }

    nonisolated static var organizeLogDir: URL {
        URL(fileURLWithPath: Store.defaultPath).deletingLastPathComponent().appendingPathComponent("organize-logs", isDirectory: true)
    }

    func organizePlan() -> [ProjectMove] {
        let first = Dictionary(uniqueKeysWithValues: projects.map { ($0.id, analyses[$0.id]?.history.first?.date ?? $0.createdAt) })
        return Organizer.plan(projects.filter { !$0.isArchivedAway }, firstSnapshot: first)   // moved to an external disk: not ours to rearrange
    }

    /// The organize plan touches the file system for every project (folder dates, sibling files): computed in the
    /// background and kept in `organizePlanCache`, never inside a view's body (C2).
    func refreshOrganizePlan() {
        let first = Dictionary(uniqueKeysWithValues: projects.map { ($0.id, analyses[$0.id]?.history.first?.date ?? $0.createdAt) })
        let list = projects.filter { !$0.isArchivedAway }
        organizePlanLoading = true
        organizePlanGeneration += 1
        let generation = organizePlanGeneration
        Task {
            let plan = await Task.detached { Organizer.plan(list, firstSnapshot: first) }.value
            // An older computation finishing last must not replace a newer plan (paths may have moved since).
            guard generation == organizePlanGeneration else { return }
            organizePlanCache = plan
            organizePlanLoading = false
        }
    }

    /// Snapshots whose plug-ins could not be read (C15: loaded off the main thread, read by the views).
    func refreshUnknownPlugins() {
        let store = store
        Task {
            let list = await Task.detached { (try? store.unknownPluginSnapshots()) ?? [] }.value
            unknownPluginCount = list.count
            unknownPluginLatestProjects = Set(list.filter(\.latest).map(\.projectID))
        }
    }

    /// The archive disk's mount state and free space (C16: volume queries can hang on a sleeping disk, so not in a body).
    func refreshArchiveDestination() {
        let uuid = archiveVolumeUUID, name = archiveVolumeName
        Task {
            let r = await Task.detached { () -> (ArchiveDestination?, Int64?) in
                guard let uuid, let root = Archiver.mountedVolume(uuid: uuid) else { return (nil, nil) }
                return (ArchiveDestination(volumeRoot: root, volumeUUID: uuid, volumeName: name ?? root.lastPathComponent), Archiver.freeSpace(root))
            }.value
            mountedArchiveDestination = r.0
            archiveFreeSpace = r.1
        }
    }

    /// Other sets that reference files inside this folder by absolute path (moving it would break their audio).
    /// Every set in each other project's folder is checked, not only the latest; a set not checked yet is listed as
    /// 確認中, so a move waits for it instead of treating it as safe.
    func crossReferences(into folder: URL, excluding projectID: Int64) -> [String] {
        let k = Organizer.key(folder.path) + "/"
        var out: [String] = []
        for a in analyses.values where a.project.id != projectID && !a.project.isArchivedAway && !Organizer.isCloud(a.project.path) {
            let sets = liveSets[a.project.id] ?? a.latestLive.map { [$0.filePath] } ?? []
            if sets.contains(where: { collectPlans[$0] == nil }) { out.append(L("\(a.project.displayName)（確認中）", "\(a.project.displayName) (checking)")); continue }
            if sets.contains(where: { s in collectPlans[s]!.refs.contains { $0.category != .project && Organizer.key($0.path).hasPrefix(k) } }) {
                out.append(a.project.displayName)
            }
        }
        return out.sorted()
    }

    func executeOrganize(_ moves: [ProjectMove]) {
        guard !organizing, !archiving, !liveRunning else { return }
        organizing = true
        let store = store
        let edited = moves.map { m -> ProjectMove in
            var m = m
            m.tags.removeAll { organizeRemovedTags[m.projectID]?.contains($0) ?? false }
            return m
        }
        Task {
            // Wait for a running scan to finish so it cannot race the move.
            while scanning { try? await Task.sleep(for: .milliseconds(200)) }
            let logDir = AppModel.organizeLogDir
            let result = await Task.detached { Result { try Organizer.execute(edited, store: store, logDir: logDir) } }.value
            switch result {
            case .success(let log):
                lastOrganizeLog = log
                perform { try store.setSetting("organize.lastLog", log.path) }
                statusMessage = L("\(edited.count) 件のフォルダを整理しました", "Organized \(edited.count) \(edited.count == 1 ? "folder" : "folders")")
            case .failure(let e):
                // Only this run's log can be undone; an older run must never be offered by mistake.
                if case OrganizerError.interrupted(let log?, _) = e {
                    lastOrganizeLog = log
                    perform { try store.setSetting("organize.lastLog", log.path) }
                    lastError = L("整理を途中で止めました: \(e.localizedDescription)（ここまで移動した分は「直前の整理を元に戻す」で戻せます）", "Organizing stopped partway: \(e.localizedDescription) (use \"Undo Last Organize\" to put back what was moved so far)")
                } else {
                    lastError = L("整理できませんでした（何も移動していません）: \(e.localizedDescription)", "Couldn't organize (nothing was moved): \(e.localizedDescription)")
                }
            }
            organizeSelection = []
            organizeRemovedTags = [:]
            collectPlans = [:]; timelines = [:]; undoManifests = [:]; collectResults = [:]
            organizing = false
            reload()
        }
    }

    func undoOrganize() {
        guard let log = lastOrganizeLog, !organizing, !liveRunning else { return }
        organizing = true
        let store = store
        Task {
            while scanning { try? await Task.sleep(for: .milliseconds(200)) }
            let r = await Task.detached { Result { try Organizer.undo(log, store: store) } }.value
            if case .failure(let e) = r {
                // The log now lists only what is still moved; keep it so the rest can be undone after fixing the cause.
                lastError = L("途中までしか元に戻せませんでした: \(e.localizedDescription)（原因を取り除いてから、もう一度「元に戻す」を押してください）", "Only partly undone: \(e.localizedDescription) (fix the cause, then press \"Undo\" again)")
                if !FileManager.default.fileExists(atPath: log.path) { lastOrganizeLog = nil; perform { try store.setSetting("organize.lastLog", "") } }
            } else {
                statusMessage = L("整理を元に戻しました", "Undid the organize")
                lastOrganizeLog = nil
                perform { try store.setSetting("organize.lastLog", "") }
            }
            collectPlans = [:]; timelines = [:]; undoManifests = [:]
            organizing = false
            reload()
        }
    }

    func cleanupCandidates() -> [Project] {
        Organizer.cleanupCandidates(projects.filter { !$0.isArchivedAway }.map { ($0, analyses[$0.id]?.lastActivity, analyses[$0.id]?.pace.currentScore ?? 0) },
                                    now: Date(), idleDays: cleanupIdleDays, maxScore: cleanupMaxScore)
    }

    func loadSize(_ p: Project) {
        guard folderSizes[p.id] == nil else { return }
        folderSizes[p.id] = -1
        Task {
            let n = await Task.detached { Organizer.size(of: URL(fileURLWithPath: p.path)) }.value
            folderSizes[p.id] = n
        }
    }

    /// The dashboard's parody rank, from saves and tracked work of every project (computed here, not in a view body).
    func refreshCreatorRank() {
        let now = Date()
        let projects = analyses.values.map { a in
            CreatorProject(start: a.pace.startDate ?? a.history.first?.date,
                           completedAt: a.project.status == .completed ? (a.lastActivity ?? a.project.createdAt) : nil)
        }
        var activity = analyses.values.flatMap { $0.history.map(\.date) }
        if let records = try? store.workRecords(from: now.addingTimeInterval(-60 * 86400), to: now) { activity += records.map(\.start) }
        creatorRank = Gamification.evaluate(Gamification.stats(projects: projects, activity: activity, now: now))
    }

    /// Why a project cannot be deleted from TrackFlow right now (nil when it can).
    func deleteBlocker(_ p: Project) -> String? {
        if Organizer.isCloud(p.path) { return L("Google Drive 上のプロジェクトは削除できません（Drive 側で削除してください）", "Projects on Google Drive can't be deleted here (delete them in Drive)") }
        if p.isArchivedAway { return L("外付けディスクに退避済みです（メインに戻してから削除できます）", "Archived to the external disk (restore it to the main disk before deleting)") }
        return nil
    }

    /// Opens the delete confirmation for one project (the same sheet as other deletes).
    func requestDelete(_ p: Project) {
        if let why = deleteBlocker(p) { lastError = why; return }
        pendingTrash = [p]
    }

    /// Clears the project's future calendar events, then moves its folder (and the chosen exports beside it) to the
    /// Trash and drops it from TrackFlow.
    func trash(_ list: [Project], exports: [Int64: [URL]] = [:]) {
        if liveRunning { lastError = L("Live の起動中は削除できません。Live を終了してからもう一度実行してください", "Can't delete while Live is running. Quit Live and try again."); return }
        if organizing || archiving { lastError = L("整理または退避の実行中です。終わってからもう一度実行してください", "Organize or archive is in progress. Try again when it finishes."); return }
        organizing = true
        var done = 0
        for p in list where !Organizer.isCloud(p.path) && !p.isArchivedAway {
            // Folder first: if it cannot be trashed, the project and its calendar events stay as they are.
            // A folder already in the Trash (an earlier attempt whose calendar cleanup failed) is not touched again.
            if FileManager.default.fileExists(atPath: p.path) {
                do { try Organizer.trashFolder(p, alsoTrash: exports[p.id] ?? []) } catch { lastError = L("\(p.name) をゴミ箱に移せませんでした: \(error.localizedDescription)", "Couldn't move \(p.name) to the Trash: \(error.localizedDescription)"); continue }
            }
            // The calendar events are only reachable through the project's records: keep them until the events are gone.
            if let a = analyses[p.id], registeredEventCount(p.id) > 0, !unsyncCalendar(a) {
                lastError = L("\(p.displayName) のフォルダはゴミ箱に移しましたが、カレンダーの作業予定を消せませんでした。予定を消せるように TrackFlow の記録は残しています。カレンダーの許可を確かめてから、もう一度ゴミ箱へ移してください。", "The folder for \(p.displayName) was moved to the Trash, but its work sessions couldn't be removed from the calendar. TrackFlow kept its records so they can still be removed. Check the calendar permission, then move it to the Trash again.")
                continue
            }
            perform { try store.deleteProject(p.id) }
            done += 1
        }
        statusMessage = L("\(done) 件のプロジェクトをゴミ箱に移しました（Finder のゴミ箱から戻せます）", "Moved \(done) \(done == 1 ? "project" : "projects") to the Trash (you can put back from the Trash in Finder)")
        if let id = selectedID, list.contains(where: { $0.id == id }) { selectedID = nil }
        organizing = false
        reload()
    }

    // MARK: Collect all

    /// Dry-run breakdown of a set's samples (cached per path; `force` re-reads).
    func scanCollect(_ url: URL, force: Bool = false) {
        guard force || (collectPlans[url.path] == nil && !collectScanning.contains(url.path)) else { return }
        collectScanning.insert(url.path)
        let backups = Collector.defaultBackupRoot
        Task {
            let result = await Task.detached { Result { try Collector.scan(setURL: url) } }.value
            collectScanning.remove(url.path)
            switch result {
            case .success(let plan): collectPlans[url.path] = plan; collectErrors[url.path] = nil
            case .failure(let e): collectErrors[url.path] = e.localizedDescription
            }
            undoManifests[url.path] = Collector.latestManifest(for: url, backupRoot: backups)
        }
    }

    func collect(_ plan: CollectPlan, categories: Set<RefCategory>) {
        guard !collecting else { return }
        collecting = true
        let path = plan.setURL.path
        Task {
            let result = await Task.detached { Result { try Collector.collect(plan: plan, categories: categories, backupRoot: Collector.defaultBackupRoot) } }.value
            switch result {
            case .success(let r):
                collectResults[path] = r
                statusMessage = L("\(plan.setURL.lastPathComponent): \(r.copied.count) 件を集めて保存しました", "\(plan.setURL.lastPathComponent): Collected and saved \(r.copied.count) \(r.copied.count == 1 ? "file" : "files")")
            case .failure(let e):
                lastError = L("すべてを集めて保存できませんでした（元のセットはそのままです）：\(e.localizedDescription)", "Couldn't collect all and save (the original set is untouched): \(e.localizedDescription)")
            }
            collecting = false
            scanCollect(plan.setURL, force: true)
            rescan(quiet: true)
        }
    }

    func undoCollect(_ manifest: URL, set: URL) {
        guard !collecting else { return }
        do {
            try Collector.undo(manifest)
            collectResults[set.path] = nil
            statusMessage = L("\(set.lastPathComponent) を集める前の状態に戻しました", "Restored \(set.lastPathComponent) to its state before collecting")
        } catch {
            lastError = L("集める前の状態に戻せませんでした：\(error.localizedDescription)", "Couldn't restore the state before collecting: \(error.localizedDescription)")
        }
        scanCollect(set, force: true)
        rescan(quiet: true)
    }

    /// Background dry runs of every set in every project on the main disk: the dashboard "未収集" list and the
    /// cross-reference check before a folder is moved.
    func scanAllCollect() {
        let projects = analyses.values.map(\.project).filter { !$0.isArchivedAway && !Organizer.isCloud($0.path) }
        Task {
            let found = await Task.detached { () -> [Int64: [String]] in
                var out: [Int64: [String]] = [:]
                for p in projects {
                    let names = (try? FileManager.default.contentsOfDirectory(atPath: p.path)) ?? []
                    out[p.id] = names.filter { $0.lowercased().hasSuffix(".als") && !$0.hasPrefix(".") }.sorted().map { p.path + "/" + $0 }
                }
                return out
            }.value
            for (id, sets) in found {
                // Keep the scanner's spelling of the latest set so collectPlans keys match analyses.
                let latest = analyses[id]?.latestLive?.filePath
                liveSets[id] = sets.map { s in latest.map { Organizer.key($0) == Organizer.key(s) ? $0 : s } ?? s }
                for s in liveSets[id] ?? [] { scanCollect(URL(fileURLWithPath: s)) }
            }
        }
    }

    func matchesFilter(_ p: Project) -> Bool {
        let q = projectSearch.trimmingCharacters(in: .whitespaces)
        return (kindFilter == nil || p.kind == kindFilter) && (tagFilter == nil || p.tags.contains(tagFilter!))
            && (q.isEmpty || p.name.localizedCaseInsensitiveContains(q) || (p.title?.localizedCaseInsensitiveContains(q) ?? false) || p.tags.contains { $0.localizedCaseInsensitiveContains(q) })
    }

    /// A project's detail is on screen (project-only commands such as ⌘G need one).
    var projectDetailShown: Bool { globalView == nil && selected != nil }

    func setKind(_ kind: ProjectKind) {
        guard let id = selectedID else { return }
        perform { try store.setKind(projectID: id, kind) }
        reloadProject(id)
    }

    func addTag(_ tag: String) {
        guard let id = selectedID else { return }
        perform { try store.addTag(projectID: id, tag) }
        reloadProject(id)
    }

    func removeTag(_ tag: String) {
        guard let id = selectedID else { return }
        perform { try store.removeTag(projectID: id, tag) }
        reloadProject(id)
    }

    private func refreshSelected() {
        if let id = selectedID { select(id) }
    }

    // MARK: Project edits

    /// ⌘D: clears the deadline (remembering it) or sets it back — the remembered one first, otherwise 30 days out.
    func toggleDeadline() {
        guard let p = selected?.project else { return }
        if let d = p.deadline {
            clearedDeadlines[p.id] = d
            setDeadline(nil)
            statusMessage = L("\(p.displayName)：締切（\(Fmt.date(d))）を解除しました。もう一度 ⌘D で元に戻せます", "\(p.displayName): Cleared the deadline (\(Fmt.date(d))). Press ⌘D again to undo.")
        } else {
            let d = clearedDeadlines.removeValue(forKey: p.id) ?? Calendar.current.date(byAdding: .day, value: 30, to: Date())!
            setDeadline(d)
            statusMessage = L("\(p.displayName)：締切を \(Fmt.date(d)) に設定しました", "\(p.displayName): Set the deadline to \(Fmt.date(d))")
        }
    }

    func setDeadline(_ date: Date?) {
        guard let id = selectedID else { return }
        perform { try store.setDeadline(projectID: id, date) }
        reloadProject(id)
    }

    func setTitle(_ title: String, projectID id: Int64) {
        perform { try store.setTitle(projectID: id, title) }
        reloadProject(id)
    }

    func setStartDate(_ date: Date?) {
        guard let id = selectedID else { return }
        perform { try store.setStartDate(projectID: id, date) }
        reloadProject(id)
    }

    func setStatus(_ status: ProjectStatus) {
        guard let id = selectedID else { return }
        perform { try store.setStatus(projectID: id, status) }
        reloadProject(id)
    }

    func setTargetSeconds(_ seconds: Double) {
        guard let id = selectedID else { return }
        perform {
            try store.setTargetSeconds(projectID: id, seconds)
            try Ingestor.rescore(store: store, projectID: id, targetSeconds: seconds)
        }
        reloadProject(id)
    }

    func confirmStage(_ stage: Stage?) {
        guard let snap = selected?.latest else { return }
        perform { try store.confirmStage(snapshotID: snap.id, stage) }
        Task {
            if aiEmbedReady { _ = try? await ai.embedAndClassify(store: store) }
            refreshSelected()
        }
    }

    func reloadProject(_ id: Int64) {
        projects = (try? store.projects()) ?? projects
        allTags = (try? store.allTags()) ?? allTags
        if let p = projects.first(where: { $0.id == id }) {
            var all = analyses
            all[id] = try? Analyzer.analyze(store: store, project: p, workWeekdays: workWeekdays, embeddings: embeddings,
                                            priorVelocity: priors[p.id] ?? nil, allProjects: projects, events: calendarEvents, settings: plannerSettings)
            // A change to one project (deadline, skipped day, estimate…) can move every lower-priority project's time.
            Analyzer.shareTime(&all)
            analyses = all
            cacheSchedules()
        }
    }

    // MARK: Tasks

    func addTask(_ title: String, stage explicit: Stage? = nil, source: TaskSource = .manual) {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let id = selectedID, !title.isEmpty else { return }
        let fallback = selected?.breakdown?.stage ?? .sketch
        Task {
            var stage = explicit ?? fallback
            if explicit == nil, aiEmbedReady, let s = try? await ai.inferStage(for: title, knownTasks: (try? store.allTasks()) ?? []) { stage = s }
            perform { try store.addTask(projectID: id, title: title, stage: stage, source: source) }
            reloadProject(id)
        }
    }

    func toggleTask(_ t: TaskItem) {
        perform { try store.setTaskDone(t.id, !t.done) }
        reloadProject(t.projectID)
    }

    func setTaskStage(_ t: TaskItem, _ stage: Stage) {
        perform { try store.setTaskStage(t.id, stage) }
        reloadProject(t.projectID)
    }

    func deleteTask(_ t: TaskItem) {
        perform { try store.deleteTask(t.id) }
        reloadProject(t.projectID)
    }

    // MARK: Schedule

    func apply(_ adj: ScheduleAdjustment) {
        switch adj {
        case .extendDeadline(let d): setDeadline(d)
        case .addWeekdays(let w): setWorkWeekdays(workWeekdays.union(w))
        case .increasePace: break
        }
    }

    func apply(_ adj: PlannerAdjustment) {
        switch adj {
        case .extendDeadline(let d): setDeadline(d)
        case .beastMode(let until): setBeast(until)
        case .addWeekdays(let w): setWorkWeekdays(workWeekdays.union(w))
        }
    }

    func setWorkWeekdays(_ w: Set<Int>) {
        workWeekdays = w.isEmpty ? Set(1...7) : w
        perform { try store.setSetting("workWeekdays", workWeekdays.sorted().map(String.init).joined(separator: ",")) }
        reload()
    }

    // MARK: AI

    /// Opens the progress report of the selected project (assembled instantly from the measurements).
    func openReport() {
        guard selected != nil else { return }
        tab = .report
    }

    func copyReport(_ a: ProjectAnalysis) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(ProgressReport.build(a), forType: .string)
        statusMessage = L("レポートをコピーしました", "Report copied")
    }

    // MARK: Settings

    func addRoot(_ path: String) {
        guard !roots.contains(path) else { return }
        roots.append(path); saveRoots(); rescan()
    }

    func removeRoot(_ path: String) {
        roots.removeAll { $0 == path }; saveRoots()
    }

    func saveModels() {
        perform {
            try store.setSetting("embedModel", embedModel)
        }
        Task { await refreshAI(); reload() }
    }

    private func saveRoots() {
        perform { try store.setSetting("roots", String(decoding: try JSONEncoder().encode(roots), as: UTF8.self)) }
    }

    /// "system", "ja" or "en" (Settings > 一般 > 言語).
    var languageSetting = "system"
    /// Bumped when the language changes; the window's root view uses it as its identity so every string is redrawn.
    var languageRevision = 0

    func setLanguage(_ value: String) {
        languageSetting = value
        perform { try store.setSetting(L10n.settingKey, value) }
        L10n.apply(setting: value)
        // The app's own strings switch now; the system menus (Edit, Window…) follow the per-app language from the next launch.
        if value == "system" { UserDefaults.standard.removeObject(forKey: "AppleLanguages") }
        else { UserDefaults.standard.set([value], forKey: "AppleLanguages") }
        languageRevision += 1
        refreshCreatorRank()
    }

    private func loadSettings() {
        languageSetting = ((try? store.setting(L10n.settingKey)) ?? nil) ?? "system"
        L10n.apply(setting: languageSetting)
        if let json = try? store.setting("roots"), let r = try? JSONDecoder().decode([String].self, from: Data(json.utf8)) {
            roots = r
        } else {
            let home = NSHomeDirectory()
            roots = [home + "/Documents/Ableton Projects"]
                .filter { FileManager.default.fileExists(atPath: $0) }
            saveRoots()
        }
        if let w = try? store.setting("workWeekdays") {
            let s = Set(w.split(separator: ",").compactMap { Int($0) })
            if !s.isEmpty { workWeekdays = s }
        }
        if let m = try? store.setting("embedModel") { embedModel = m }
        if let v = (try? store.setting("cleanup.idleDays")).flatMap({ $0.flatMap(Int.init) }) { cleanupIdleDays = v }
        if let v = (try? store.setting("cleanup.maxScore")).flatMap({ $0.flatMap(Double.init) }) { cleanupMaxScore = v }
        if let l = try? store.setting("organize.lastLog"), !l.isEmpty, FileManager.default.fileExists(atPath: l) { lastOrganizeLog = URL(fileURLWithPath: l) }
        calendarEnabled = (try? store.setting("calendar.enabled")) != "0"
        if let t = try? store.setting("calendar.target"), !t.isEmpty { targetCalendarID = t }
        if let b = try? store.setting("calendar.excluded") { excludedCalendarIDs = Set(b.split(separator: "\n").map(String.init)) }
        loadArchiveSettings()
        if let j = try? store.setting("planner"), let ps = try? JSONDecoder().decode(PlannerSettings.self, from: Data(j.utf8)) { plannerSettings = ps }
    }

    func perform(_ body: () throws -> Void) {
        do { try body() } catch { lastError = L("保存できませんでした：\(error.localizedDescription)", "Couldn't save: \(error.localizedDescription)") }
    }
}
