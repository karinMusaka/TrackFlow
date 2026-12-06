import SwiftUI
import TrackFlowCore

struct ContentView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        NavigationSplitView {
            SidebarView()
                .navigationSplitViewColumnWidth(min: 260, ideal: 300)
        } detail: {
            VStack(spacing: 0) {
                RequestsBanner()
                Group {
                    if model.showArchive {
                        ArchiveView()
                    } else if model.showPlugins {
                        PluginsView()
                    } else if model.showWorkLog {
                        WorkLogView()
                    } else if model.showOrganize {
                        OrganizeView()
                    } else if model.showDashboard {
                        DashboardView()
                    } else if let a = model.selected {
                        ProjectDetailView(analysis: a)
                    } else {
                        ContentUnavailableView(L("プロジェクトがありません", "No Projects"), systemImage: "music.note.list",
                                               description: Text(L("設定（⌘,）で Ableton プロジェクトのフォルダを追加し、⌘R で再スキャンしてください。", "Add your Ableton project folders in Settings (⌘,), then rescan with ⌘R.")))
                    }
                }
                .frame(maxHeight: .infinity)
            }
        }
        .safeAreaInset(edge: .bottom) { StatusBar().coachMark("status") }
        .overlay { if model.tourActive { CoachOverlay() } }
        .sheet(isPresented: Binding(get: { model.showRequests }, set: { model.showRequests = $0 })) { RequestsSheet().environment(model) }
        .sheet(isPresented: Binding(get: { model.pendingTrash != nil }, set: { if !$0 { model.pendingTrash = nil } })) {
            let list = model.pendingTrash ?? []
            ConfirmTrashSheet(projects: list) { ex in model.pendingTrash = nil; model.trash(list, exports: ex) } cancel: { model.pendingTrash = nil }.environment(model)
        }
        .sheet(isPresented: Binding(get: { model.showTutorial }, set: { if !$0, !model.tourActive { model.finishTutorial() } })) { TutorialSheet().environment(model) }
        .sheet(isPresented: Binding(get: { model.showNewProject }, set: { model.showNewProject = $0 })) { NewProjectSheet().environment(model) }
        .alert(L("うまくいきませんでした", "Something Went Wrong"), isPresented: Binding(get: { model.lastError != nil }, set: { if !$0 { model.lastError = nil } })) {
            Button("OK") { model.lastError = nil }
            Button(L("内容をコピー", "Copy Details")) {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(model.lastError ?? "", forType: .string)
                model.lastError = nil
            }
        } message: {
            Text(model.lastError ?? "")
        }
    }
}

struct StatusBar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 12) {
            if model.scanning { ProgressView().controlSize(.small) }
            if model.archiving {
                // Archiving runs for minutes; keep it visible from every screen (G17).
                Button { model.globalView = .archive } label: {
                    HStack(spacing: 6) { ProgressView().controlSize(.small); Text(model.archiveProgress.isEmpty ? L("退避しています…", "Archiving…") : model.archiveProgress) }
                }
                .buttonStyle(.plain).help(L("退避の画面を開く", "Open the Archive screen"))
            }
            // Older messages fade so a past result doesn't read as news (G18).
            Text(model.statusMessage).lineLimit(1).help(model.statusMessage)
                .opacity(model.clock.timeIntervalSince(model.statusChangedAt) > 15 ? 0.55 : 1)
            Spacer()
            if model.aiOnline, !model.aiEmbedReady {
                SettingsLink { Text(L("AI モデルが未取得です（設定でダウンロード）", "AI model not downloaded (download in Settings)")) }.font(.caption)
            }
            aiDot(model.aiEmbedReady, "EmbeddingGemma 2")
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .background(.bar)
    }

    func aiDot(_ ok: Bool, _ name: String) -> some View {
        Label(name, systemImage: ok ? "circle.fill" : "circle")
            .foregroundStyle(ok ? Theme.good : .secondary)
            .help(ok ? L("\(name) 使用可能", "\(name) is available") : model.aiOnline ? L("\(name) のモデルが未取得です", "\(name) model not downloaded") : L("Ollama が起動していません（TrackFlow が自動で起動を試みます）", "Ollama is not running (TrackFlow will try to start it automatically)"))
    }
}

struct SidebarView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        List(selection: Binding<SidebarItem?>(
            get: { model.globalView.map(SidebarItem.global) ?? model.selectedID.map(SidebarItem.project) },
            set: { item in
                switch item {
                case .global(let g)?: model.globalView = g
                case .project(let id)?: model.select(id)
                case nil: break
                }
            })) {
            Section {
                ForEach(GlobalView.allCases) { g in
                    Label(g.label, systemImage: g.icon).tag(SidebarItem.global(g)).coachMark("nav.\(g)")
                        .help("\(g.label)（⌃⌘\(String(g.shortcut))）")
                }
            }
            Section { FilterBar() }
            ForEach(ProjectStatus.allCases, id: \.self) { status in
                let items = model.sortedProjects(status)
                if !items.isEmpty {
                    Section("\(status.label)（\(items.count)）") {
                        ForEach(items) { p in
                            ProjectRow(project: p, analysis: model.analyses[p.id]).tag(SidebarItem.project(p.id))
                                .help(model.planConcepts[p.id].map { L("どういう曲にしたいか：", "What kind of song: ") + $0 } ?? "").coachMark("proj.\(p.id)")
                                .contextMenu { ProjectActions(project: p) }
                        }
                    }
                }
            }
            if !model.projectSearch.isEmpty && ProjectStatus.allCases.allSatisfy({ model.sortedProjects($0).isEmpty }) {
                Text(L("「\(model.projectSearch)」に一致するプロジェクトはありません", "No projects match “\(model.projectSearch)”")).font(.callout).foregroundStyle(.secondary)
            }
        }
        .listStyle(.sidebar)
        .modifier(SidebarSearch(text: $model.projectSearch, focus: $model.focusSearch))
        .toolbar {
            ToolbarItem {
                Button { model.showNewProject = true } label: { Label(L("新規プロジェクト", "New Project"), systemImage: "plus") }
                    .help(L("新規プロジェクト（⌘N）", "New Project (⌘N)"))
            }
        }
    }
}

/// Sidebar search; ⌘F focuses it (macOS 15+ can move focus into the field programmatically).
struct SidebarSearch: ViewModifier {
    @Binding var text: String
    @Binding var focus: Bool
    @FocusState private var focused: Bool

    func body(content: Content) -> some View {
        if #available(macOS 15.0, *) {
            content
                .searchable(text: $text, placement: .sidebar, prompt: L("プロジェクトを検索（⌘F）", "Search Projects (⌘F)"))
                .searchFocused($focused)
                .onChange(of: focus) { _, on in if on { focused = true; focus = false } }
        } else {
            content.searchable(text: $text, placement: .sidebar, prompt: L("プロジェクトを検索", "Search Projects"))
        }
    }
}

struct ProjectRow: View {
    let project: Project
    let analysis: ProjectAnalysis?

    var body: some View {
        let score = min(100, analysis?.pace.currentScore ?? 0)
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text(project.displayName).font(.body.weight(.medium)).lineLimit(1)
                if project.title != nil {
                    Text(project.name).font(.caption).foregroundStyle(.secondary).lineLimit(1).layoutPriority(-1)
                }
                Spacer(minLength: 4)
                if let a = analysis, project.status == .active, ![.noDeadline, .insufficientData].contains(a.pace.status) {
                    PaceBadge(status: a.pace.status, compact: true)
                }
                Text(Fmt.num(analysis?.pace.currentScore, 0)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            // Thin progress line instead of a full progress bar row.
            GeometryReader { g in
                Capsule().fill(.quaternary).overlay(alignment: .leading) {
                    Capsule().fill(Theme.series).frame(width: g.size.width * score / 100)
                }
            }
            .frame(height: 3)
            HStack(spacing: 4) {
                Text([project.isArchivedAway ? L("退避済み", "Archived") : nil, project.kind == .unclassified ? nil : project.kind.label,
                      analysis?.breakdown?.stage.label ?? "—", Fmt.relative(analysis?.lastActivity)].compactMap { $0 }.joined(separator: "・"))
                    .lineLimit(1)
                ForEach(project.tags.prefix(2), id: \.self) { t in
                    Text("#\(t)").lineLimit(1).padding(.horizontal, 4).background(.quaternary, in: Capsule())
                }
            }
            .font(.caption).foregroundStyle(.secondary)
        }
        .padding(.vertical, 1)
    }
}

struct ProjectDetailView: View {
    @Environment(AppModel.self) private var model
    let analysis: ProjectAnalysis

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 0) {
            ProjectHeader(analysis: analysis)
                .padding([.horizontal, .top], 20)
                .padding(.bottom, 12)
            // Left-aligned with the header; each tab names its shortcut (G5).
            Picker("", selection: $model.tab) {
                ForEach(Array(DetailTab.allCases.enumerated()), id: \.element) { i, t in
                    Text(t.label).tag(t).help("\(t.label)（⌘\(i + 1)）")
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(maxWidth: 620)
            .coachMark("tabs")
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20)
            .padding(.bottom, 12)
            Divider()
            ScrollView {
                Group {
                    switch model.tab {
                    case .overview: OverviewView(a: analysis)
                    case .tasks: TasksView(a: analysis)
                    case .schedule: ScheduleView(a: analysis)
                    case .report: ReportView(a: analysis)
                    case .files: FilesView(a: analysis)
                    case .plan: PlanView(a: analysis)
                    case .plugins: ProjectPluginsView(a: analysis)
                    }
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

/// Per-project actions shared by the header's … menu and the sidebar's context menu.
struct ProjectActions: View {
    @Environment(AppModel.self) private var model
    let project: Project

    var body: some View {
        Button(L("Finder で表示", "Show in Finder")) { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: project.path)]) }
            .disabled(!FileManager.default.fileExists(atPath: project.path))
        Divider()
        Button(L("プロジェクトを削除…", "Delete Project…")) { model.requestDelete(project) }
            .disabled(model.deleteBlocker(project) != nil)
        if let why = model.deleteBlocker(project) { Text(why) }
    }
}

/// Song title, separate from the folder name. Saved on Return or when the field loses focus.
struct SongTitleField: View {
    @Environment(AppModel.self) private var model
    let project: Project
    @State private var draft = ""
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 6) {
            Text(L("曲名", "Song title"))
            TextField(L("未設定（\(project.name)）", "Not set (\(project.name))"), text: $draft)
                .textFieldStyle(.roundedBorder).frame(maxWidth: 320)
                .focused($focused)
                .onSubmit(save)
        }
        .font(.callout)
        .onAppear { draft = project.title ?? "" }
        .onChange(of: project.id) { oldID, _ in
            // Another project was selected while typing: keep what was typed for the project it was typed for.
            let typed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
            if typed != (model.projects.first { $0.id == oldID }?.title ?? "") { model.setTitle(typed, projectID: oldID) }
            draft = project.title ?? ""
        }
        .onChange(of: project.title) { if !focused { draft = project.title ?? "" } }
        .onChange(of: focused) { if !focused { save() } }
    }

    func save() {
        let t = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t != (project.title ?? "") else { return }
        model.setTitle(t, projectID: project.id)
    }
}

struct ProjectHeader: View {
    @Environment(AppModel.self) private var model
    let analysis: ProjectAnalysis

    var body: some View {
        let p = analysis.project
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(p.displayName).font(.title.weight(.semibold))
                if p.title != nil { Text(p.name).font(.callout).foregroundStyle(.secondary).help(L("プロジェクト（フォルダ）名", "Project name (folder)")) }
                if p.deadline == nil {
                    // Not just a label: sets a deadline 30 days out (same as ⌘D), editable next to 締切 below (G6).
                    Button { model.toggleDeadline() } label: { PaceBadge(status: analysis.pace.status) }
                        .buttonStyle(.plain).help(L("押すと締切を30日後に設定します（⌘D）。日付は下の「締切」で変えられます", "Click to set the deadline 30 days from now (⌘D). You can change the date under “Deadline” below"))
                } else {
                    PaceBadge(status: analysis.pace.status)
                }
                if analysis.pace.provisional, ![.done, .insufficientData].contains(analysis.pace.status) {
                    Text(L("暫定", "Provisional")).font(.caption).foregroundStyle(.secondary).help(L("作業日の記録が少ないため、統計の信頼度は低めです", "There are few work-day records, so the statistics are less reliable"))
                }
                Spacer()
                if let ar = p.archive {
                    Text(ar.mode == .move ? L("退避済み（\(ar.volumeName)）", "Archived (\(ar.volumeName))") : L("\(ar.volumeName) にコピーあり", "Copy on \(ar.volumeName)"))
                        .font(.caption).padding(.horizontal, 8).padding(.vertical, 3)
                        .background(Theme.series.opacity(0.12), in: Capsule())
                        .help("\(ar.volumeName)/\(ar.relativePath)・\(Fmt.date(ar.archivedAt))")
                }
                Button {
                    NSWorkspace.shared.open(model.openTarget(analysis))
                } label: { Label(L("Live で開く", "Open in Live"), systemImage: "arrow.up.forward.app") }
                    .disabled(p.isArchivedAway && model.archivedFolder(p) == nil)
                    .help(model.openTarget(analysis).path)
                Menu { ProjectActions(project: p) } label: { Image(systemName: "ellipsis.circle") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .help(L("そのほかの操作（Finder で表示・プロジェクトを削除）", "More actions (Show in Finder, Delete Project)"))
                    .accessibilityLabel(L("そのほかの操作", "More actions"))
            }
            .coachMark("header")
            SongTitleField(project: p)
            HStack(spacing: 18) {
                Picker(L("種別", "Type"), selection: Binding(get: { p.kind }, set: { model.setKind($0) })) {
                    ForEach(ProjectKind.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                .fixedSize()
                Picker(L("状態", "Status"), selection: Binding(get: { p.status }, set: { model.setStatus($0) })) {
                    ForEach(ProjectStatus.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                .fixedSize()
                HStack(spacing: 6) {
                    Toggle(L("締切", "Deadline"), isOn: Binding(get: { p.deadline != nil }, set: { on in
                        model.setDeadline(on ? Calendar.current.date(byAdding: .day, value: 30, to: Date()) : nil)
                    }))
                    if let d = p.deadline {
                        DatePicker("", selection: Binding(get: { d }, set: { model.setDeadline($0) }), displayedComponents: .date)
                            .labelsHidden().fixedSize()
                    }
                }
                .coachMark("deadline")
                HStack(spacing: 6) {
                    Text(L("開始", "Start"))
                    DatePicker("", selection: Binding(get: { p.startDate ?? analysis.pace.startDate ?? Date() },
                                                      set: { model.setStartDate($0) }), displayedComponents: .date)
                        .labelsHidden().fixedSize()
                    if let source = analysis.startSource, source != .manual {
                        Text("（\(source.label)）").font(.caption).foregroundStyle(.secondary)
                            .help(source == .folder ? L("Live がプロジェクトフォルダを作った日（最初に保存した日）です。日付を選ぶと手入力に変わります", "The day Live created the project folder (the day it was first saved). Picking a date switches to manual entry")
                                                    : L("TrackFlow が最初に記録した保存の日です。日付を選ぶと手入力に変わります", "The day TrackFlow first recorded a save. Picking a date switches to manual entry"))
                    } else if p.startDate != nil {
                        Button(L("自動に戻す", "Reset to Automatic")) { model.setStartDate(nil) }.buttonStyle(.link).font(.caption)
                            .help(L("フォルダの作成日（または最初の保存）を開始日にします", "Uses the folder creation date (or first save) as the start date"))
                    }
                }
                Stepper(value: Binding(get: { p.targetSeconds }, set: { model.setTargetSeconds($0) }), in: 30...900, step: 15) {
                    Text(L("目標尺 \(TaskSuggester.mmss(p.targetSeconds))", "Target length \(TaskSuggester.mmss(p.targetSeconds))")).monospacedDigit()
                }
                .fixedSize()
            }
            .font(.callout)
            TagEditor(tags: p.tags)
        }
    }
}

struct TagEditor: View {
    @Environment(AppModel.self) private var model
    let tags: [String]
    @State private var draft = ""

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "tag").foregroundStyle(.secondary)
            ForEach(tags, id: \.self) { t in
                HStack(spacing: 3) {
                    Text(t)
                    Button { model.removeTag(t) } label: { Image(systemName: "xmark").font(.caption2) }.buttonStyle(.plain)
                }
                .font(.caption)
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background(.quaternary, in: Capsule())
            }
            TextField(L("タグを追加", "Add tag"), text: $draft)
                .textFieldStyle(.plain).font(.caption).frame(width: 110)
                .onSubmit { model.addTag(draft); draft = "" }
            let suggestions = model.allTags.filter { !tags.contains($0) }
            if !suggestions.isEmpty {
                Menu(L("既存のタグ", "Existing Tags")) { ForEach(suggestions, id: \.self) { t in Button(t) { model.addTag(t) } } }
                    .menuStyle(.borderlessButton).fixedSize().font(.caption)
            }
        }
    }
}

struct FilterBar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "line.3.horizontal.decrease.circle").foregroundStyle(.secondary)
            Menu(L("種別：\(model.kindFilter?.label ?? "すべて")", "Type: \(model.kindFilter?.label ?? "All")")) {
                Button(L("すべて", "All")) { model.kindFilter = nil }
                ForEach(ProjectKind.allCases, id: \.self) { k in Button(k.label) { model.kindFilter = k } }
            }
            .fixedSize()
            .foregroundStyle(model.kindFilter == nil ? Color.secondary : Theme.series)
            Menu(L("タグ：\(model.tagFilter.map { "#\($0)" } ?? "すべて")", "Tags: \(model.tagFilter.map { "#\($0)" } ?? "All")")) {
                Button(L("すべて", "All")) { model.tagFilter = nil }
                ForEach(model.allTags, id: \.self) { t in Button("#\(t)") { model.tagFilter = t } }
            }
            .fixedSize()
            .foregroundStyle(model.tagFilter == nil ? Color.secondary : Theme.series)
            .disabled(model.allTags.isEmpty)
            if model.kindFilter != nil || model.tagFilter != nil {
                Button { model.kindFilter = nil; model.tagFilter = nil } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).foregroundStyle(.secondary).help(L("絞り込みを解除", "Clear filter"))
            }
        }
        .menuStyle(.button).buttonStyle(.bordered).controlSize(.small)
        .font(.caption)
    }
}
