import SwiftUI
import TrackFlowCore

/// Folder layout (Works/Demos/Ideas/Unsorted/<year>) with a per-project checklist, and Trash candidates.
struct OrganizeView: View {
    @Environment(AppModel.self) private var model
    @State private var confirmMove = false
    @State private var confirmTrash = false
    @State private var trashSelection: Set<Int64> = []

    var body: some View {
        let plan = model.organizePlanCache
        let selected = plan.filter { model.organizeSelection.contains($0.projectID) && !Organizer.isCloud($0.from.path) }
        let live = model.liveRunning
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                Text(L("整理", "Organize")).font(.title.weight(.semibold))
                if live {
                    Label(L("Live が起動しています。フォルダの移動とゴミ箱への移動は、Live を終了してから行えます（開いているセットの保存先が壊れるのを防ぐため）。", "Live is running. You can move folders or send them to the Trash after quitting Live (to avoid breaking the save location of open sets)."),
                          systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(Theme.critical).font(.callout)
                }
                movePlan(plan, selected: selected, live: live)
                Divider()
                SimilarIdeasSection()
                Divider()
                cleanup(live: live)
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .task { model.scanAllCollect() }
        .onAppear { model.refreshOrganizePlan() }
        // The plan changes when a move / undo / trash finishes.
        .onChange(of: model.organizing) { model.refreshOrganizePlan() }
        .sheet(isPresented: $confirmMove) { ConfirmMoveSheet(moves: selected) { confirmMove = false; model.executeOrganize(selected) } cancel: { confirmMove = false } }
        .sheet(isPresented: $confirmTrash) {
            let list = model.projects.filter { trashSelection.contains($0.id) }
            ConfirmTrashSheet(projects: list) { ex in confirmTrash = false; model.trash(list, exports: ex); trashSelection = []; model.refreshOrganizePlan() } cancel: { confirmTrash = false }
        }
    }

    func movePlan(_ plan: [ProjectMove], selected: [ProjectMove], live: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L("フォルダの整理", "Organize Folders")).font(.headline)
            Text(L("追跡フォルダごとに `Works`（作品）・`Demos`・`Ideas`・`Unsorted`（未分類）／`Completed`・`OnHold` と年で並べます。移動するものにチェックを入れてください。", "Within each tracked folder, projects are arranged into `Works`, `Demos`, `Ideas`, `Unsorted` / `Completed`, `OnHold` and by year. Check the ones to move."))
                .font(.caption).foregroundStyle(.secondary)
            if plan.isEmpty {
                if model.organizePlanLoading { ProgressView().controlSize(.small) }
                else { Text(L("すべて整理済みです。", "Everything is already organized.")).foregroundStyle(.secondary) }
            } else {
                let movable = plan.filter { !Organizer.isCloud($0.from.path) }.map(\.projectID)
                HStack(spacing: 12) {
                    Button(L("すべて選択", "Select All")) { model.organizeSelection.formUnion(movable) }
                        .disabled(movable.isEmpty)
                    Button(L("選択を解除", "Deselect All")) { model.organizeSelection.subtract(movable) }
                        .disabled(!movable.contains { model.organizeSelection.contains($0) })
                    if model.organizePlanLoading { ProgressView().controlSize(.small) }
                }
                .controlSize(.small)
            }
            ForEach(plan, id: \.projectID) { m in MoveRow(m: m) }
            HStack {
                Button(L("選んだ \(selected.count) 件を移動…", "Move \(selected.count) Selected…")) { confirmMove = true }
                    .disabled(selected.isEmpty || live || model.organizing)
                if model.organizing { ProgressView().controlSize(.small) }
                Spacer()
                if model.lastOrganizeLog != nil {
                    Button(L("直前の整理を元に戻す", "Undo Last Organize")) { model.undoOrganize() }.disabled(live || model.organizing)
                }
            }
        }
    }

    func cleanup(live: Bool) -> some View {
        let candidates = model.cleanupCandidates()
        return VStack(alignment: .leading, spacing: 10) {
            Text(L("不要候補", "Cleanup Candidates")).font(.headline)
            HStack(spacing: 18) {
                Stepper(L("\(model.cleanupIdleDays) 日以上保存していない", "Not saved for \(model.cleanupIdleDays)+ days"), value: Binding(get: { model.cleanupIdleDays }, set: { model.cleanupIdleDays = $0 }), in: 30...720, step: 30)
                Stepper(L("スコア \(Int(model.cleanupMaxScore)) 点未満", "Score below \(Int(model.cleanupMaxScore))"), value: Binding(get: { model.cleanupMaxScore }, set: { model.cleanupMaxScore = $0 }), in: 10...90, step: 5)
            }
            .font(.callout).fixedSize()
            Text(L("ゴミ箱へ移すと TrackFlow の記録（履歴・タスク）も削除されます", "Moving to the Trash also deletes TrackFlow's records (history, tasks)"))
                .font(.caption.weight(.medium)).foregroundStyle(Theme.critical)
            Text(L("種別が「アイデア」か「未分類」のものだけが候補になります（作品・デモ・完成は出しません）。選んだものだけをゴミ箱へ移し、Finder のゴミ箱から戻せます。", "Only projects with type \"Idea\" or \"Unsorted\" are candidates (Works, Demos and Done are never listed). Only the ones you select are moved to the Trash, and you can restore them from the Finder Trash."))
                .font(.caption).foregroundStyle(.secondary)
            if candidates.isEmpty { Text(L("条件に合うプロジェクトはありません。", "No projects match the criteria.")).foregroundStyle(.secondary) }
            ForEach(candidates) { p in
                let a = model.analyses[p.id]
                HStack {
                    Toggle("", isOn: Binding(get: { trashSelection.contains(p.id) }, set: { on in
                        if on { trashSelection.insert(p.id) } else { trashSelection.remove(p.id) } }))
                        .labelsHidden().disabled(Organizer.isCloud(p.path)).accessibilityLabel(p.displayName)
                    Text(p.name)
                    Text(L("\(p.kind.label)・\(Fmt.num(a?.pace.currentScore, 0)) 点・最終保存 \(Fmt.relative(a?.lastActivity))", "\(p.kind.label) · \(Fmt.num(a?.pace.currentScore, 0)) pts · last saved \(Fmt.relative(a?.lastActivity))")).font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    if Organizer.isCloud(p.path) { Text(L("Google Drive 上は対象外", "Not eligible (on Google Drive)")).font(.caption).foregroundStyle(.secondary) }
                    let size = model.folderSizes[p.id]
                    Text(size.map { $0 < 0 ? L("計算中…", "Calculating…") : ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "").font(.caption.monospacedDigit())
                        .onAppear { model.loadSize(p) }
                }
            }
            Button(L("選んだ \(trashSelection.count) 件をゴミ箱へ…", "Move \(trashSelection.count) Selected to Trash…"), role: .destructive) { confirmTrash = true }
                .tint(Theme.critical)
                .disabled(trashSelection.isEmpty || live || model.organizing)
        }
    }
}

struct MoveRow: View {
    @Environment(AppModel.self) private var model
    let m: ProjectMove

    var body: some View {
        let cloud = Organizer.isCloud(m.from.path)
        let root = model.projects.first { $0.id == m.projectID }?.root ?? ""
        let refs = model.crossReferences(into: m.from, excluding: m.projectID)
        HStack(alignment: .top) {
            Toggle("", isOn: Binding(get: { model.organizeSelection.contains(m.projectID) }, set: { on in
                if on { model.organizeSelection.insert(m.projectID) } else { model.organizeSelection.remove(m.projectID) } }))
                .labelsHidden().disabled(cloud).accessibilityLabel(m.name)
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(m.name).font(.body.weight(.medium))
                    if let k = m.inferredKind { Text(L("種別を「\(k.label)」に（フォルダ名から推定）", "Set type to \"\(k.label)\" (inferred from folder name)")).font(.caption2).foregroundStyle(Theme.series)
                            .padding(.horizontal, 6).padding(.vertical, 2).background(Theme.series.opacity(0.15), in: Capsule()) }
                    if cloud { Text(L("Google Drive 上は対象外（同期への影響を避けるため）", "Not eligible (on Google Drive; avoids affecting sync)")).font(.caption).foregroundStyle(.secondary) }
                }
                Text("\(relative(m.from.path, root)) → \(relative(m.to.path, root))").font(.caption.monospaced()).foregroundStyle(.secondary)
                    .textSelection(.enabled)
                if !m.related.isEmpty {
                    Text(L("一緒に移動：\(m.related.map(\.lastPathComponent).joined(separator: "・"))", "Moves with it: \(m.related.map(\.lastPathComponent).joined(separator: ", "))")).font(.caption).foregroundStyle(.secondary)
                }
                if !m.tags.isEmpty {
                    HStack(spacing: 4) {
                        Text(L("タグとして残す：", "Kept as tags:")).font(.caption).foregroundStyle(.secondary)
                        ForEach(m.tags, id: \.self) { t in
                            let removed = model.organizeRemovedTags[m.projectID]?.contains(t) ?? false
                            Button { var s = model.organizeRemovedTags[m.projectID] ?? []; if removed { s.remove(t) } else { s.insert(t) }; model.organizeRemovedTags[m.projectID] = s } label: {
                                HStack(spacing: 2) { Text(t).strikethrough(removed); Image(systemName: removed ? "plus" : "xmark").font(.caption2) }
                            }
                            .buttonStyle(.plain).font(.caption)
                            .padding(.horizontal, 6).padding(.vertical, 2).background(.quaternary, in: Capsule())
                        }
                    }
                }
                if !refs.isEmpty {
                    Label(L("\(refs.joined(separator: "・")) がこのフォルダ内の音源を参照しています。移動するとその音源が見つからなくなります。", "\(refs.joined(separator: ", ")) reference audio inside this folder. Moving it will make that audio go missing."), systemImage: "exclamationmark.triangle.fill")
                        .font(.caption).foregroundStyle(Theme.critical)
                }
            }
        }
    }

    func relative(_ path: String, _ root: String) -> String {
        let k = Organizer.key(path), r = Organizer.key(root)
        return k.hasPrefix(r + "/") ? String(k.dropFirst(r.count + 1)) : path
    }
}

struct ConfirmMoveSheet: View {
    let moves: [ProjectMove]
    let run: () -> Void
    let cancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L("\(moves.count) 件のフォルダを移動", moves.count == 1 ? "Move 1 folder" : "Move \(moves.count) folders")).font(.title2.weight(.semibold))
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(moves, id: \.projectID) { m in
                        VStack(alignment: .leading, spacing: 1) {
                            Text(m.name).font(.callout.weight(.medium))
                            Text(m.from.path).font(.caption.monospaced()).foregroundStyle(.secondary)
                            Text("→ \(m.to.path)").font(.caption.monospaced())
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 300)
            VStack(alignment: .leading, spacing: 3) {
                Text(L("・同じディスク内でフォルダごと移動します（コピーや削除はしません）", "• Folders are moved as a whole within the same disk (nothing is copied or deleted)"))
                Text(L("・TrackFlow の履歴・タスク・カレンダー登録は移動先に引き継ぎます", "• TrackFlow history, tasks and calendar entries carry over to the new location"))
                Text(L("・空になった元のフォルダは片付けます。「直前の整理を元に戻す」で元の場所に戻せます", "• Emptied original folders are cleaned up. \"Undo Last Organize\" puts everything back"))
                Text(L("・Live の「最近使ったセット」からは開けなくなります。移動後は TrackFlow の「Live で開く」から開いてください", "• Sets can no longer be opened from Live's \"Recent Sets\". After moving, open them with \"Open in Live\" in TrackFlow"))
            }
            .font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button(L("キャンセル", "Cancel"), action: cancel).keyboardShortcut(.cancelAction)
                Button(L("移動", "Move"), role: .destructive, action: run)
                    .buttonStyle(.borderedProminent).tint(Theme.critical)
            }
        }
        .padding(20)
        .frame(width: 620)
    }
}

struct ConfirmTrashSheet: View {
    @Environment(AppModel.self) private var model
    let projects: [Project]
    let run: ([Int64: [URL]]) -> Void
    let cancel: () -> Void
    @State private var exports: [Int64: [URL]] = [:]
    @State private var includeExports = false

    var body: some View {
        let events = projects.reduce(0) { $0 + model.registeredEventCount($1.id) }
        let exportCount = exports.values.reduce(0) { $0 + $1.count }
        let live = model.liveRunning
        VStack(alignment: .leading, spacing: 12) {
            Text(projects.count == 1 ? L("「\(projects[0].displayName)」を削除", "Delete \"\(projects[0].displayName)\"") : L("\(projects.count) 件を削除", "Delete \(projects.count) Projects")).font(.title2.weight(.semibold))
            ForEach(projects) { p in
                VStack(alignment: .leading, spacing: 1) {
                    Text(p.title == nil ? p.name : "\(p.displayName)（\(p.name)）").font(.callout.weight(.medium))
                    Text(p.path).font(.caption.monospaced()).foregroundStyle(.secondary)
                    if includeExports {
                        ForEach(exports[p.id] ?? [], id: \.self) { f in
                            Text("＋ \(f.lastPathComponent)").font(.caption.monospaced()).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            if exportCount > 0 {
                Toggle(L("隣にある書き出し音源 \(exportCount) 件も一緒にゴミ箱へ移す", exportCount == 1 ? "Also move the 1 exported audio file next to it to the Trash" : "Also move the \(exportCount) exported audio files next to it to the Trash"), isOn: $includeExports)
                    .help(L("フォルダの外にある、このプロジェクト名で始まるファイル（例：曲名_mix.wav）", "Files outside the folder whose names start with this project name (e.g. SongTitle_mix.wav)"))
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(L("・フォルダを Finder のゴミ箱へ移します（ゴミ箱を空にするまでは戻せます）", "• The folder is moved to the Finder Trash (restorable until you empty the Trash)"))
                Text(L("・TrackFlow の記録（履歴・タスク・企画・作業記録）も削除されます。ゴミ箱から戻した場合、履歴は残っている保存から読み直します", "• TrackFlow's records (history, tasks, plan, work log) are also deleted. If you restore from the Trash, history is rebuilt from the remaining saves"))
                if events > 0 { Text(L("・カレンダーの今後の作業予定 \(events) 件も削除します", events == 1 ? "• 1 upcoming work session in the calendar will also be deleted" : "• \(events) upcoming work sessions in the calendar will also be deleted")) }
            }
            .font(.caption).foregroundStyle(.secondary)
            if live {
                Label(L("Live が起動しています。Live を終了してから削除してください（開いているセットが保存されると、ゴミ箱の中に書き込まれます）。", "Live is running. Quit Live before deleting (if an open set is saved, it will be written inside the Trash)."),
                      systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(Theme.warning)
            }
            HStack {
                Spacer()
                Button(L("キャンセル", "Cancel"), action: cancel).keyboardShortcut(.cancelAction)
                Button(L("ゴミ箱へ移す", "Move to Trash"), role: .destructive) { run(includeExports ? exports : [:]) }
                    .buttonStyle(.borderedProminent).tint(Theme.critical)
                    .disabled(live)
            }
        }
        .padding(20)
        .frame(width: 560)
        .task {
            let list = projects
            exports = await Task.detached { Dictionary(uniqueKeysWithValues: list.map { ($0.id, Organizer.exports(of: $0)) }) }.value
        }
    }
}
