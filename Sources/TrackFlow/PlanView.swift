import AppKit
import SwiftUI
import TrackFlowCore

// MARK: Model

extension AppModel {
    var localRoots: [String] { roots.filter { !Organizer.isCloud($0) } }

    func loadPlan(_ id: Int64) {
        plans[id] = (try? store.plan(projectID: id)) ?? ProjectPlan()
        planItems[id] = (try? store.planItems(projectID: id)) ?? []
    }

    func savePlan(_ id: Int64, _ plan: ProjectPlan) {
        plans[id] = plan
        let c = plan.concept.trimmingCharacters(in: .whitespacesAndNewlines)
        planConcepts[id] = c.isEmpty ? nil : c
        perform { try store.savePlan(projectID: id, plan) }
    }

    func addPlanItem(_ id: Int64, _ title: String) {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        perform { try store.addPlanItem(projectID: id, title: t) }
        loadPlan(id)
    }

    func setPlanItemDone(_ item: PlanItem, _ done: Bool) {
        perform {
            try store.setPlanItemDone(item.id, done)   // also updates the linked task
        }
        loadPlan(item.projectID); reloadProject(item.projectID)
    }

    func deletePlanItem(_ item: PlanItem) {
        perform { try store.deletePlanItem(item.id) }
        loadPlan(item.projectID)
    }

    func promotePlanItem(_ item: PlanItem) {
        perform { try store.promotePlanItem(item.id) }
        loadPlan(item.projectID); reloadProject(item.projectID)
        statusMessage = L("タスクにしました：\(item.title)", "Added as a task: \(item.title)")
    }


    /// Creates the folder and set, selects the project and opens the planning tab.
    func createProject(_ r: NewProjectRequest, title: String = "") -> Bool {
        guard !organizing else { lastError = L("整理の実行中です。終わってから作成してください。", "Organize is running. Create the project after it finishes."); return false }
        organizing = true   // keeps the 2-minute rescan out while the folder appears
        defer { organizing = false }
        do {
            let id = try ProjectCreator.create(r, store: store)
            if !title.trimmingCharacters(in: .whitespaces).isEmpty { try store.setTitle(projectID: id, title) }
            reload()
            selectedID = id
            showDashboard = false; showOrganize = false; showWorkLog = false; showPlugins = false; showArchive = false
            loadPlan(id)
            tab = .plan
            statusMessage = L("「\(r.name)」を作成しました", "Created \"\(r.name)\"")
            return true
        } catch {
            lastError = error.localizedDescription
            return false
        }
    }

    /// The set to open: latest snapshot, else `<name>.als` in the folder, else the folder itself.
    func openTarget(_ a: ProjectAnalysis) -> URL {
        let folder: URL
        if a.project.isArchivedAway {
            // On the external disk: resolve through its UUID, then open the newest set there.
            guard let f = archivedFolder(a.project) else { return URL(fileURLWithPath: a.project.path) }
            folder = f
        } else {
            if let f = a.latest?.filePath { return URL(fileURLWithPath: f) }
            folder = URL(fileURLWithPath: a.project.path)
        }
        let als = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [])
            .filter { $0.pathExtension.lowercased() == "als" }
            .max { ((try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast)
                < ((try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) }
        return als ?? folder
    }
}

// MARK: New project

struct NewProjectSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var title = ""
    @State private var kind: ProjectKind = .idea
    @State private var hasDeadline = false
    @State private var deadline = Calendar.current.date(byAdding: .day, value: 30, to: Date())!
    @State private var root = ""
    @State private var template = ""
    @State private var templates: [TemplateOption] = []
    @State private var openInLive = true

    var body: some View {
        let request = NewProjectRequest(name: name, kind: kind, deadline: hasDeadline ? deadline : nil, root: root,
                                        template: template.isEmpty ? nil : template)
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        VStack(alignment: .leading, spacing: 14) {
            Text(L("新しいプロジェクト", "New Project")).font(.title2.weight(.semibold))
            Form {
                VStack(alignment: .leading, spacing: 3) {
                    TextField(L("プロジェクト名（フォルダ名）", "Project name (folder)"), text: $name).textFieldStyle(.roundedBorder)
                    if trimmed.isEmpty { Text(L("プロジェクト名を入力すると作成できます", "Enter a project name to create it")).font(.caption).foregroundStyle(.secondary) }
                }
                TextField(L("曲名（あとで決めてもよい）", "Song title (can be decided later)"), text: $title).textFieldStyle(.roundedBorder)
                Picker(L("制作目的", "Purpose"), selection: $kind) {
                    ForEach([ProjectKind.work, .demo, .idea, .unclassified], id: \.self) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                HStack {
                    Toggle(L("完成予定（納期）", "Target completion (deadline)"), isOn: $hasDeadline)
                    if hasDeadline { DatePicker("", selection: $deadline, displayedComponents: .date).labelsHidden().fixedSize() }
                }
                Picker(L("作る場所", "Location"), selection: $root) {
                    ForEach(model.localRoots, id: \.self) { Text(($0 as NSString).abbreviatingWithTildeInPath).lineLimit(1).truncationMode(.middle).tag($0) }
                }
                Picker(L("テンプレート", "Template"), selection: $template) {
                    Text(L("フォルダだけ作る（セットは Live で保存）", "Create the folder only (save the set in Live)")).tag("")
                    ForEach(Dictionary(grouping: templates, by: \.group).sorted { $0.key == "User Library" ? true : $1.key == "User Library" ? false : $0.key < $1.key }, id: \.key) { group, items in
                        Section(group) { ForEach(items) { Text($0.name).tag($0.path) } }
                    }
                }
                Toggle(L("作成後に Live で開く", "Open in Live after creating"), isOn: $openInLive).disabled(template.isEmpty)
            }
            if !trimmed.isEmpty, !root.isEmpty {
                let folder = ProjectCreator.folder(for: request, name: trimmed)
                Text(L("作成先：\((folder.path as NSString).abbreviatingWithTildeInPath)", "Location: \((folder.path as NSString).abbreviatingWithTildeInPath)")).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                Text(L("初期の準備リスト：\(PlanDefaults.checklist(for: kind).joined(separator: "・"))", "Initial checklist: \(PlanDefaults.checklist(for: kind).joined(separator: ", "))")).font(.caption).foregroundStyle(.secondary)
            }
            if model.localRoots.isEmpty {
                Text(L("ローカルの追跡フォルダがありません。設定（⌘,）で追加してください。", "There are no local tracked folders. Add one in Settings (⌘,).")).foregroundStyle(Theme.critical)
            }
            HStack {
                Spacer()
                Button(L("キャンセル", "Cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(L("作成", "Create")) {
                    if model.createProject(request, title: title) {
                        model.perform {
                            try model.store.setSetting("newProject.kind", kind.rawValue)
                            try model.store.setSetting("newProject.deadline", hasDeadline ? "1" : "0")
                        }
                        if openInLive, !template.isEmpty, let a = model.selected { NSWorkspace.shared.open(model.openTarget(a)) }
                        dismiss()
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(trimmed.isEmpty || root.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 560)
        .onAppear {
            if let k = (try? model.store.setting("newProject.kind")).flatMap({ $0 }).flatMap(ProjectKind.init(rawValue:)) { kind = k }
            hasDeadline = ((try? model.store.setting("newProject.deadline")).flatMap { $0 }) == "1"
            templates = ProjectCreator.templates()
            root = model.localRoots.first ?? ""
            template = templates.first?.path ?? ""
        }
    }
}

// MARK: Planning tab

struct PlanView: View {
    @Environment(AppModel.self) private var model
    let a: ProjectAnalysis
    @State private var newItem = ""
    @State private var newURL = ""

    var body: some View {
        let id = a.project.id
        let plan = model.plans[id] ?? ProjectPlan()
        let items = model.planItems[id] ?? []
        VStack(alignment: .leading, spacing: 22) {
            concept(plan)
            references(plan)
            AudioCompareSection(analysis: a)
            PastWorksSection(projectID: id)
            checklist(items)
        }
        .onAppear { if model.plans[id] == nil { model.loadPlan(id) } }
        .onChange(of: id) { _, new in if model.plans[new] == nil { model.loadPlan(new) } }
    }

    func binding<T>(_ key: WritableKeyPath<ProjectPlan, T>) -> Binding<T> {
        let id = a.project.id
        return Binding(get: { (model.plans[id] ?? ProjectPlan())[keyPath: key] },
                       set: { var p = model.plans[id] ?? ProjectPlan(); p[keyPath: key] = $0; model.savePlan(id, p) })
    }

    func concept(_ plan: ProjectPlan) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L("どういう曲にしたいか", "What kind of song do you want?")).font(.headline)
            TextEditor(text: binding(\.concept))
                .font(.body).frame(minHeight: 90)
                .overlay(alignment: .topLeading) {
                    if plan.concept.isEmpty {
                        Text(L("例：切ないボカロロック。サビで一気に開ける", "e.g. Bittersweet Vocaloid rock that opens up in the chorus"))
                            .foregroundStyle(.tertiary).padding(.horizontal, 5).padding(.vertical, 8)
                            .allowsHitTesting(false)
                    }
                }
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(.secondary.opacity(0.5)))
            HStack(spacing: 14) {
                LabeledContent(L("ジャンル", "Genre")) { TextField(L("例：Lo-fi", "e.g. Lo-fi"), text: binding(\.genre)).frame(width: 150) }
                LabeledContent("BPM") {
                    TextField(L("例：128", "e.g. 128"), value: binding(\.bpm), format: .number).frame(width: 60)
                }
                LabeledContent(L("キー", "Key")) { TextField(L("例：Am", "e.g. Am"), text: binding(\.key)).frame(width: 70) }
                LabeledContent(L("ムード", "Mood")) { TextField(L("例：切ない・疾走感", "e.g. Bittersweet, driving"), text: binding(\.mood)).frame(width: 180) }
            }
            .textFieldStyle(.roundedBorder)
            Text(L("目標の長さは上部の「目標尺」、完成予定は「締切」で設定します。", "Set the target length with \"Target length\" at the top, and the target completion with \"Deadline\".")).font(.caption).foregroundStyle(.secondary)
        }
    }

    func references(_ plan: ProjectPlan) -> some View {
        let id = a.project.id
        return VStack(alignment: .leading, spacing: 8) {
            Text(L("リファレンス", "References")).font(.headline)
            if plan.references.isEmpty { Text(L("まだありません。URL か手元の音声ファイルを追加してください。", "None yet. Add a URL or a local audio file.")).foregroundStyle(.secondary) }
            ForEach(plan.references) { r in
                HStack(spacing: 10) {
                    Image(systemName: r.kind == .url ? "link" : "waveform").foregroundStyle(.secondary)
                    if r.kind == .url {
                        Button(r.value) { if let u = URL(string: r.value) { NSWorkspace.shared.open(u) } }.buttonStyle(.link).lineLimit(1)
                    } else {
                        Text(URL(fileURLWithPath: r.value).lastPathComponent).lineLimit(1)
                        let u = URL(fileURLWithPath: r.value)
                        Button { model.preview.toggle(u) } label: {
                            Image(systemName: model.preview.url == u && model.preview.playing ? "pause.fill" : "play.fill")
                        }
                            .buttonStyle(.borderless).help(L("試聴", "Preview"))
                            .disabled(!FileManager.default.fileExists(atPath: r.value))
                    }
                    TextField(L("メモ（どこを参考にするか）", "Note (what to take from it)"), text: Binding(get: { r.note }, set: { note in
                        var p = model.plans[id] ?? ProjectPlan()
                        if let i = p.references.firstIndex(where: { $0.id == r.id }) { p.references[i].note = note; model.savePlan(id, p) }
                    })).textFieldStyle(.roundedBorder)
                    Button { var p = plan; p.references.removeAll { $0.id == r.id }; model.savePlan(id, p) } label: { Image(systemName: "xmark") }
                        .buttonStyle(.borderless).help(L("削除", "Delete"))
                }
            }
            HStack {
                TextField("https://…", text: $newURL).textFieldStyle(.roundedBorder).frame(maxWidth: 360)
                    .onSubmit(addURL)
                Button(L("URL を追加", "Add URL"), action: addURL).disabled(URL(string: newURL)?.scheme?.hasPrefix("http") != true)
                Button(L("音声ファイルを追加…", "Add Audio File…")) {
                    let panel = NSOpenPanel()
                    panel.allowedContentTypes = [.audio]
                    panel.allowsMultipleSelection = true
                    if panel.runModal() == .OK {
                        var p = model.plans[id] ?? ProjectPlan()
                        p.references += panel.urls.map { PlanReference(kind: .file, value: $0.path) }
                        model.savePlan(id, p)
                    }
                }
            }
        }
    }

    func addURL() {
        let v = newURL.trimmingCharacters(in: .whitespaces)
        guard URL(string: v)?.scheme?.hasPrefix("http") == true else { return }
        var p = model.plans[a.project.id] ?? ProjectPlan()
        p.references.append(PlanReference(kind: .url, value: v))
        model.savePlan(a.project.id, p)
        newURL = ""
    }

    func checklist(_ items: [PlanItem]) -> some View {
        let id = a.project.id
        let done = items.filter(\.done).count
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(L("必要な要素", "Required items")).font(.headline)
                Text(items.isEmpty ? L("まだ項目がありません", "No items yet") : L("\(done) / \(items.count) 完了", "\(done) / \(items.count) done")).foregroundStyle(.secondary).monospacedDigit()
            }
            ForEach(items) { item in
                HStack(spacing: 10) {
                    Toggle(isOn: Binding(get: { item.done }, set: { model.setPlanItemDone(item, $0) })) {
                        Text(item.title).strikethrough(item.done).foregroundStyle(item.done ? .secondary : .primary)
                    }
                    Spacer()
                    if item.taskID != nil {
                        Text(L("タスク化済み", "Added as task")).font(.caption).foregroundStyle(.secondary)
                    } else if !item.done {
                        Button(L("タスクにする", "Make Task")) { model.promotePlanItem(item) }.controlSize(.small)
                    }
                    Button { model.deletePlanItem(item) } label: { Image(systemName: "trash") }.buttonStyle(.borderless).help(L("削除", "Delete"))
                }
            }
            HStack {
                TextField(L("要素を追加（例：作詞、ギター録音を依頼）", "Add an item (e.g. lyrics, request guitar recording)"), text: $newItem).textFieldStyle(.roundedBorder)
                    .onSubmit { model.addPlanItem(id, newItem); newItem = "" }
                Button(L("追加", "Add")) { model.addPlanItem(id, newItem); newItem = "" }.disabled(newItem.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
    }
}
