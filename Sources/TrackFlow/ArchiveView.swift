import AppKit
import SwiftUI
import TrackFlowCore

// MARK: Model

extension AppModel {
    /// The chosen archive folder's disk, if it is connected.
    var archiveDestination: ArchiveDestination? {
        guard let uuid = archiveVolumeUUID, let root = Archiver.mountedVolume(uuid: uuid) else { return nil }
        return ArchiveDestination(volumeRoot: root, volumeUUID: uuid, volumeName: archiveVolumeName ?? root.lastPathComponent)
    }

    func chooseArchiveDisk(_ folder: URL) {
        guard let d = Archiver.destination(for: folder), !d.volumeUUID.isEmpty else { lastError = L("このディスクを識別できませんでした（ID がありません）", "Couldn't identify this disk (it has no ID)"); return }
        guard d.volumeRoot.path != "/" else { lastError = L("外付けディスクを選んでください（この Mac の内蔵ストレージは選べません）", "Choose an external disk (this Mac's internal storage can't be used)"); return }
        archiveVolumeUUID = d.volumeUUID; archiveVolumeName = d.volumeName
        perform {
            try store.setSetting("archive.volumeUUID", d.volumeUUID)
            try store.setSetting("archive.volumeName", d.volumeName)
        }
        refreshArchiveDestination()   // already mounted: no mount notification will come
    }

    func loadArchiveSettings() {
        archiveVolumeUUID = (try? store.setting("archive.volumeUUID")) ?? nil
        archiveVolumeName = (try? store.setting("archive.volumeName")) ?? nil
        if let d = (try? store.setting("archive.idleDays")).flatMap({ $0.flatMap(Int.init) }) { archiveIdleDays = d }
    }

    /// Where a moved project's folder is now: found through the disk's UUID, so another disk with the same name is never used.
    func archivedFolder(_ p: Project) -> URL? {
        guard let a = p.archive, a.mode == .move, let root = Archiver.mountedVolume(uuid: a.volumeUUID) else { return nil }
        let u = root.appendingPathComponent(a.relativePath)
        return FileManager.default.fileExists(atPath: u.path) ? u : nil
    }

    /// Completed projects and projects not saved for a while, still on the main storage.
    func archiveCandidates() -> [Project] {
        let limit = Calendar.current.date(byAdding: .day, value: -archiveIdleDays, to: Date())!
        return projects.filter { p in
            !p.isArchivedAway && !Organizer.isCloud(p.path)
                && (p.status == .completed || (analyses[p.id]?.lastActivity ?? p.createdAt) < limit)
        }
    }

    /// Reasons a project must not be *moved* off the main disk (copying stays allowed): the archive would not play
    /// back on its own, or another set would lose samples it uses from this folder.
    func archiveMoveBlockers(_ p: Project) -> [String] {
        guard let s = analyses[p.id]?.latestLive else { return [] }
        guard let plan = collectPlans[s.filePath] else { return [L("使っている音源を確認しています", "Checking the audio in use")] }
        var out: [String] = []
        let external = plan.refs.filter { $0.exists && [.elsewhere, .userLibrary, .other].contains($0.category) }.count
        if external > 0 || !plan.missing.isEmpty {
            out.append(L("外部の音源 \(external) 件\(plan.missing.isEmpty ? "" : "・見つからない \(plan.missing.count) 件")（先に「すべてを集めて保存」を）", "External audio: \(external)\(plan.missing.isEmpty ? "" : ", missing: \(plan.missing.count)") (run \"Collect All and Save\" first)"))
        }
        let users = crossReferences(into: URL(fileURLWithPath: p.path), excluding: p.id)
        if !users.isEmpty { out.append(L("ほかのセット（\(users.joined(separator: "、"))）がこのフォルダの音源を使っています", "Other sets (\(users.joined(separator: ", "))) use audio from this folder")) }
        return out
    }

    /// Runs the chosen archives one by one in the background (copying can take long).
    func runArchive(_ jobs: [(Project, ArchiveMode)]) {
        guard let dest = archiveDestination else { lastError = L("退避先のディスクが接続されていません", "The archive disk isn't connected"); return }
        guard !archiving, !organizing else { return }
        if let blocked = jobs.first(where: { $0.1 == .move && !archiveMoveBlockers($0.0).isEmpty }) {
            lastError = L("「\(blocked.0.name)」は移動できません：\(archiveMoveBlockers(blocked.0).joined(separator: "／"))。コピーで退避してください。", "\"\(blocked.0.name)\" can't be moved: \(archiveMoveBlockers(blocked.0).joined(separator: " / ")). Archive it as a copy instead.")
            return
        }
        archiving = true
        let store = store
        Task {
            var done: [String] = [], failed: [String] = []
            // Scans are held off while archiving (rescan checks `archiving`); wait for one already running.
            while scanning { try? await Task.sleep(for: .milliseconds(200)) }
            for (i, (p, mode)) in jobs.enumerated() {
                let live = liveRunning   // checked again for every project: Live may have been opened meanwhile
                archiveProgress = L("\(i + 1)/\(jobs.count)：\(p.name) を\(mode == .move ? "移動" : "コピー")しています…", "\(i + 1)/\(jobs.count): \(mode == .move ? "Moving" : "Copying") \(p.name)…")
                let result = await Task.detached { () -> Error? in
                    do {
                        let plan = try Archiver.plan(p, mode: mode, destination: dest, store: store)
                        try Archiver.execute(plan, store: store, liveRunning: live)
                        return nil
                    } catch { return error }
                }.value
                if let e = result { failed.append("\(p.name)：\(e.localizedDescription)") } else { done.append(p.name) }
                if mode == .move, result == nil, let a = analyses[p.id], registeredEventCount(p.id) > 0 { unsyncCalendar(a) }
            }
            archiving = false
            archiveProgress = ""
            statusMessage = L("退避：\(done.count) 件完了" + (failed.isEmpty ? "" : "・\(failed.count) 件は中止"), "Archive: \(done.count) done" + (failed.isEmpty ? "" : ", \(failed.count) canceled"))
            if !failed.isEmpty { lastError = failed.joined(separator: "\n\n") }
            reload()
        }
    }

    func restoreArchived(_ p: Project) {
        guard let info = p.archive, let root = Archiver.mountedVolume(uuid: info.volumeUUID) else {
            lastError = L("退避先のディスク「\(p.archive?.volumeName ?? "")」を接続してください", "Connect the archive disk \"\(p.archive?.volumeName ?? "")\""); return
        }
        guard !archiving, !organizing else { return }
        archiving = true
        archiveProgress = L("\(p.name) を戻しています…", "Restoring \(p.name)…")
        let store = store
        Task {
            while scanning { try? await Task.sleep(for: .milliseconds(200)) }
            let err = await Task.detached { () -> Error? in
                do { try Archiver.restore(projectID: p.id, store: store, volumeRoot: root); return nil } catch { return error }
            }.value
            archiving = false
            archiveProgress = ""
            if let err { lastError = err.localizedDescription } else { statusMessage = L("\(p.name) をメインのストレージに戻しました（外付けディスクのコピーは残しています）", "Restored \(p.name) to main storage (the copy on the external disk is kept)") }
            reload()
        }
    }

    // MARK: Data export / restore

    func exportData(to dir: URL) {
        let store = store
        let support = URL(fileURLWithPath: Store.defaultPath).deletingLastPathComponent()
        statusMessage = L("データを書き出しています…", "Exporting data…")
        Task {
            let r = await Task.detached { Result { try DataExporter.export(store: store, supportDirectory: support, to: dir) } }.value
            switch r {
            case .success(let u): statusMessage = L("書き出しました：\(u.path)", "Exported: \(u.path)"); dataMessage = L("書き出しました：\(u.path)", "Exported: \(u.path)")
            case .failure(let e): lastError = L("書き出せませんでした：\(e.localizedDescription)", "Couldn't export: \(e.localizedDescription)")
            }
        }
    }

    func stageRestore(from folder: URL) {
        let store = store
        dataMessage = L("復元の準備をしています（今のデータを書き出しています）…", "Preparing to restore (exporting your current data)…")
        // VACUUM INTO and the copies can take a while on a big database or a slow disk: not on the main thread (C19).
        Task {
            let r = await Task.detached { Result { try DataExporter.stageRestore(from: folder, store: store, database: URL(fileURLWithPath: Store.defaultPath)) } }.value
            switch r {
            case .success:
                restoreStaged = true
                dataMessage = L("復元の準備ができました。TrackFlow を再起動すると入れ替わります（今のデータは自動で書き出し済みです）。", "Ready to restore. The data will be swapped when you restart TrackFlow (your current data has been exported automatically).")
            case .failure(let e):
                dataMessage = ""
                lastError = L("復元の準備ができませんでした（今のデータはそのままです）：\(e.localizedDescription)", "Couldn't prepare the restore (your current data is unchanged): \(e.localizedDescription)")
            }
        }
    }

    /// Quits first, then starts again once this process is gone, so the new instance swaps in the restored database
    /// while nothing else of TrackFlow's has it open.
    func relaunch() {
        let pid = ProcessInfo.processInfo.processIdentifier
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        // A test database (TRACKFLOW_DB) is carried over, so a relaunch never switches to the real one.
        let env = ProcessInfo.processInfo.environment["TRACKFLOW_DB"].map { ["--env", "TRACKFLOW_DB=\($0)"] } ?? []
        p.arguments = ["-c", "while /bin/kill -0 \(pid) 2>/dev/null; do /bin/sleep 0.2; done; exec /usr/bin/open \"$@\"", "sh"] + env + [Bundle.main.bundleURL.path]
        do { try p.run() } catch { lastError = L("再起動できませんでした。TrackFlow を手動で開き直してください：\(error.localizedDescription)", "Couldn't restart. Please reopen TrackFlow manually: \(error.localizedDescription)"); return }
        NSApp.terminate(nil)
    }
}

// MARK: View

struct ArchiveView: View {
    @Environment(AppModel.self) private var model
    @State private var modes: [Int64: ArchiveMode] = [:]
    @State private var selected: Set<Int64> = []
    @State private var confirm = false

    var body: some View {
        let dest = model.mountedArchiveDestination
        let candidates = model.archiveCandidates()
        let archived = model.projects.filter { $0.archive != nil }
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text(L("外付けディスクへの退避", "Archive to an External Disk")).font(.title.weight(.semibold))
                destination(dest)
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(L("退避の候補", "Archive Candidates")).font(.headline)
                        Stepper(value: Binding(get: { model.archiveIdleDays }, set: { model.archiveIdleDays = $0; try? model.store.setSetting("archive.idleDays", String($0)) }),
                                in: 14...730, step: 7) { Text(L("完成したもの、または \(model.archiveIdleDays) 日以上保存していないもの", "Done, or not saved for \(model.archiveIdleDays)+ days")).font(.callout) }
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L("・コピー：メインのストレージにも残します", "• Copy: also keeps it on main storage"))
                        Text(L("・移動：コピーして中身が一致したことを確かめてから、元をゴミ箱へ移します", "• Move: copies, verifies the contents match, then moves the original to the Trash"))
                        Text(L("・Live の起動中は移動できません", "• Moving isn't available while Live is running"))
                    }
                    .font(.caption).foregroundStyle(.secondary)
                    if candidates.isEmpty { Text(L("候補はありません。", "No candidates.")).foregroundStyle(.secondary) }
                    ForEach(candidates) { p in candidateRow(p) }
                    HStack {
                        Button(L("選んだ \(selected.count) 件を退避…", "Archive \(selected.count) Selected…")) { confirm = true }
                            .disabled(selected.isEmpty || dest == nil || model.archiving)
                        if model.archiving { ProgressView().controlSize(.small); Text(model.archiveProgress).font(.caption) }
                    }
                    if model.archiving {
                        Text(L("コピーと照合が終わるまで数分かかることがあります。ほかの画面に移っても続きます。", "Copying and verifying can take a few minutes. It continues if you switch to another screen."))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                if !archived.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(L("退避済み", "Archived")).font(.headline)
                        ForEach(archived) { p in archivedRow(p) }
                    }
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onAppear {
            model.refreshArchiveDestination()
            for p in candidates { model.loadSize(p) }
            // Every set's sample list, so a move can be refused when another set uses this folder's files.
            model.scanAllCollect()
        }
        .sheet(isPresented: $confirm) {
            let jobs = candidates.filter { selected.contains($0.id) }.map { ($0, model.archiveMoveBlockers($0).isEmpty ? (modes[$0.id] ?? .copy) : .copy) }
            ConfirmArchiveSheet(jobs: jobs) { model.runArchive(jobs); selected = [] }.environment(model)
        }
    }

    func destination(_ dest: ArchiveDestination?) -> some View {
        HStack(spacing: 12) {
            Image(systemName: dest == nil ? "externaldrive.badge.xmark" : "externaldrive.fill").font(.title2)
                .foregroundStyle(dest == nil ? Theme.critical : Theme.good)
            VStack(alignment: .leading, spacing: 2) {
                if let d = dest {
                    Text(L("退避先：\(d.volumeName)（接続中）", "Archive disk: \(d.volumeName) (connected)")).font(.headline)
                    Text(L("\(d.volumeRoot.path)/\(Archiver.folderName)・空き \(model.archiveFreeSpace.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "不明")", "\(d.volumeRoot.path)/\(Archiver.folderName) · \(model.archiveFreeSpace.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "unknown") free"))
                        .font(.caption).foregroundStyle(.secondary)
                    Text(L("退避先のフォルダは追跡フォルダに追加しないでください（同じ曲が別のプロジェクトとして登録されます）", "Don't add the archive folder to your tracked folders (the same song would be registered as a separate project)"))
                        .font(.caption).foregroundStyle(.secondary)
                } else if let name = model.archiveVolumeName {
                    Text(L("退避先：\(name)（接続されていません）", "Archive disk: \(name) (not connected)")).font(.headline)
                    Text(L("ディスクを接続すると退避や戻すことができます。", "Connect the disk to archive or restore.")).font(.caption).foregroundStyle(.secondary)
                } else {
                    Text(L("退避先のディスクが未設定です", "No archive disk set")).font(.headline)
                }
            }
            Spacer()
            Button(L("ディスクを選ぶ…", "Choose Disk…")) {
                let panel = NSOpenPanel()
                panel.canChooseDirectories = true; panel.canChooseFiles = false
                panel.directoryURL = URL(fileURLWithPath: "/Volumes")
                panel.message = L("退避先にする外付けディスクを選んでください", "Choose the external disk to archive to")
                if panel.runModal() == .OK, let u = panel.url { model.chooseArchiveDisk(u) }
            }
        }
        .padding(12)
        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 10))
    }

    func candidateRow(_ p: Project) -> some View {
        let blockers = model.archiveMoveBlockers(p)
        return HStack(spacing: 12) {
            Toggle("", isOn: Binding(get: { selected.contains(p.id) }, set: { on in if on { selected.insert(p.id) } else { selected.remove(p.id) } }))
                .labelsHidden().accessibilityLabel(p.displayName)
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text(p.displayName).font(.body.weight(.medium))
                    Text(p.status == .completed ? L("完成", "Done") : L("最後の保存 \(model.analyses[p.id]?.lastActivity.map(Fmt.date) ?? "—")", "Last saved \(model.analyses[p.id]?.lastActivity.map(Fmt.date) ?? "—")")).font(.caption).foregroundStyle(.secondary)
                    if let a = p.archive { Text(L("\(a.volumeName) にコピーあり（\(Fmt.date(a.archivedAt))）", "Copy on \(a.volumeName) (\(Fmt.date(a.archivedAt)))")).font(.caption).foregroundStyle(.secondary) }
                }
                if !blockers.isEmpty {
                    HStack(spacing: 6) {
                        Label(blockers.joined(separator: L("／", " / ")), systemImage: "exclamationmark.triangle")
                            .font(.caption).foregroundStyle(Theme.warning).lineLimit(2)
                        Button(L("ファイルタブへ", "Go to Files")) { model.select(p.id); model.tab = .files }.controlSize(.small)
                    }
                    .help(L("この状態ではコピーだけできます。移動すると退避先で鳴らない、またはほかのセットの音源が消えます。", "Only copying is available in this state. Moving would leave the archive unable to play, or remove audio used by other sets."))
                }
            }
            Spacer()
            Text(model.folderSizes[p.id].map { $0 < 0 ? L("計測中", "Measuring…") : ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "").font(.caption).foregroundStyle(.secondary)
            Picker("", selection: Binding(get: { blockers.isEmpty ? (modes[p.id] ?? .copy) : .copy }, set: { modes[p.id] = $0 })) {
                Text(L("コピー（残す）", "Copy (keep original)")).tag(ArchiveMode.copy)
                Text(L("移動（元をゴミ箱へ）", "Move (original to Trash)")).tag(ArchiveMode.move)
            }
            .labelsHidden().frame(width: 170)
            .disabled(!blockers.isEmpty)
            if blockers.isEmpty, modes[p.id] == .move {
                Label(L("元をゴミ箱へ", "Original to Trash"), systemImage: "trash").font(.caption).foregroundStyle(Theme.critical)
            }
        }
        .padding(.vertical, 4)
    }

    func archivedRow(_ p: Project) -> some View {
        let a = p.archive!
        let mounted = model.mountedArchiveDestination.flatMap { $0.volumeUUID == a.volumeUUID ? $0 : nil }
        let connected = mounted != nil
        return HStack {
            Text(p.displayName).font(.body.weight(.medium))
            Text(a.mode == .move ? L("移動済み", "Moved") : L("コピーあり", "Copied")).font(.caption).foregroundStyle(.secondary)
            Text("\(a.volumeName)/\(a.relativePath)").font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            Spacer()
            Text(connected ? L("接続中", "Connected") : L("未接続", "Not connected")).font(.caption).foregroundStyle(connected ? Theme.good : .secondary)
            if a.mode == .move {
                Button(L("メインに戻す", "Restore to Main Disk")) { model.restoreArchived(p) }.disabled(!connected || model.archiving)
                    .help(L("外付けディスクから元の場所へコピーして戻します（ディスクのコピーは残します）", "Copies it back from the external disk to its original location (the copy on the disk is kept)"))
            }
            if let root = mounted?.volumeRoot {
                Button(L("Finder で表示", "Show in Finder")) { NSWorkspace.shared.activateFileViewerSelecting([root.appendingPathComponent(a.relativePath)]) }
            }
        }
        .padding(.vertical, 3)
    }
}

struct ConfirmArchiveSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let jobs: [(Project, ArchiveMode)]
    let run: () -> Void

    var body: some View {
        let total = jobs.compactMap { model.folderSizes[$0.0.id] }.filter { $0 > 0 }.reduce(0, +)
        let moves = jobs.filter { $0.1 == .move }.count
        VStack(alignment: .leading, spacing: 10) {
            Text(L("\(jobs.count) 件を \(model.archiveDestination?.volumeName ?? "") へ退避", "Archive \(jobs.count) \(jobs.count == 1 ? "project" : "projects") to \(model.archiveDestination?.volumeName ?? "")")).font(.title3.weight(.semibold))
            ForEach(jobs, id: \.0.id) { p, mode in
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text(p.name)
                        Spacer()
                        Text(mode == .move ? L("移動（元はゴミ箱へ）", "Move (original to Trash)") : L("コピー（元も残す）", "Copy (keep original)")).font(.caption).foregroundStyle(mode == .move ? Theme.critical : .secondary)
                    }
                    ForEach(model.archiveMoveBlockers(p).filter { $0.hasPrefix(L("外部の音源", "External audio")) }, id: \.self) { w in
                        Label(L("\(w)。退避先のコピーだけでは鳴らない可能性があります（元はメインに残ります）", "\(w). The copy on the archive disk may not play on its own (the original stays on main storage)"), systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(Theme.warning)
                    }
                }
            }
            Text(L("合計 約 \(ByteCountFormatter.string(fromByteCount: total, countStyle: .file))", "Total: about \(ByteCountFormatter.string(fromByteCount: total, countStyle: .file))")).font(.callout)
            VStack(alignment: .leading, spacing: 3) {
                Text(L("・コピーのあと、全ファイルの中身を照合します。一致しなければ退避先のコピーを消して中止し、元はそのままです。", "• After copying, the contents of every file are verified. If anything differs, the copy on the archive disk is deleted and the job is canceled; the original is untouched."))
                if moves > 0 {
                    Text(L("・移動するものは、照合後に元のフォルダをゴミ箱へ移します（ゴミ箱を空にするまでは戻せます）。Live の起動中は移動しません。", "• For moves, the original folder is moved to the Trash after verification (restorable until you empty the Trash). Nothing is moved while Live is running."))
                    Text(L("・TrackFlow の履歴・企画・タスクはそのまま残り、ディスクが外れていても見られます。", "• TrackFlow history, plans and tasks stay as they are and remain viewable even when the disk is disconnected."))
                    Text(L("・カレンダーに登録した作業予定は削除します。", "• Work sessions registered in the calendar are deleted."))
                }
                Text(L("・大きいプロジェクト（数 GB）はコピーと照合に数分以上かかります。その間は「コピーしています…」のまま進みます。", "• Large projects (several GB) take a few minutes or more to copy and verify. It will keep showing \"Copying…\" in the meantime."))
            }
            .font(.caption)
            HStack {
                Spacer()
                Button(L("キャンセル", "Cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(L("退避する", "Archive"), role: .destructive) { run(); dismiss() }
                    .buttonStyle(.borderedProminent).tint(Theme.critical)
            }
        }
        .padding(20)
        .frame(width: 560)
    }
}

struct DataSettingsSection: View {
    @Environment(AppModel.self) private var model
    @State private var pendingRestore: (URL, DataExporter.Summary)?

    var body: some View {
        Section(L("データの書き出しと復元", "Export and Restore Data")) {
            Text(L("TrackFlow の記録（履歴・企画・タスク・作業記録・設定）を、日付つきのフォルダに書き出します。表計算アプリで開ける CSV も付きます。外付けディスクにも書き出せます。", "Exports TrackFlow's records (history, plans, tasks, work log, settings) to a dated folder, along with CSV files you can open in a spreadsheet app. You can also export to an external disk."))
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Button(L("書き出す…", "Export…")) {
                    let panel = NSOpenPanel()
                    panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.canCreateDirectories = true
                    panel.directoryURL = model.archiveDestination?.volumeRoot ?? FileManager.default.homeDirectoryForCurrentUser
                    panel.message = L("書き出し先のフォルダを選んでください", "Choose the destination folder")
                    if panel.runModal() == .OK, let u = panel.url { model.exportData(to: u) }
                }
                Button(L("復元…", "Restore…")) {
                    let panel = NSOpenPanel()
                    panel.canChooseDirectories = true; panel.canChooseFiles = false
                    panel.message = L("「TrackFlow Backup …」フォルダを選んでください", "Choose a \"TrackFlow Backup …\" folder")
                    if panel.runModal() == .OK, let u = panel.url {
                        do { pendingRestore = (u, try DataExporter.validate(u)) } catch { model.lastError = error.localizedDescription }
                    }
                }
            }
            if let (u, s) = pendingRestore {
                VStack(alignment: .leading, spacing: 6) {
                    Text(L("「\(u.lastPathComponent)」（プロジェクト \(s.projects) 件・保存 \(s.snapshots) 件）で今のデータを置き換えます。今のデータは先に自動で書き出します。", "Replaces your current data with \"\(u.lastPathComponent)\" (\(s.projects) \(s.projects == 1 ? "project" : "projects"), \(s.snapshots) \(s.snapshots == 1 ? "snapshot" : "snapshots")). Your current data is exported automatically first."))
                    HStack {
                        Button(L("キャンセル", "Cancel")) { pendingRestore = nil }
                        Button(L("復元の準備をする", "Prepare Restore")) { model.stageRestore(from: u); pendingRestore = nil }
                    }
                }
                .font(.callout)
            }
            if model.restoreStaged {
                HStack {
                    Text(L("再起動すると復元が完了します。MCP で接続している AI は、そのあと接続し直されます。", "Restoring finishes when you restart. AI clients connected via MCP will reconnect afterwards.")).font(.callout)
                    Button(L("今すぐ再起動", "Restart Now")) { model.relaunch() }
                }
            }
            if let m = model.dataMessage { Text(m).font(.caption).textSelection(.enabled) }
        }
    }
}
