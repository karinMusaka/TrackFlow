import CryptoKit
import Foundation
import SQLite3

public enum ArchiveMode: String, Codable, Sendable { case copy, move }

/// Where a project was archived. The disk is identified by its volume UUID; the folder by its path inside the disk,
/// so a disk mounted under another name ("backup 1") is still found.
public struct ArchiveInfo: Codable, Equatable, Sendable {
    public var volumeUUID: String
    public var volumeName: String
    public var relativePath: String
    public var originalPath: String
    public var relatedNames: [String]
    public var archivedAt: Date
    public var mode: ArchiveMode
}

public struct ArchiveDestination: Sendable {
    public var volumeRoot: URL
    public var volumeUUID: String
    public var volumeName: String
    public init(volumeRoot: URL, volumeUUID: String, volumeName: String) {
        self.volumeRoot = volumeRoot; self.volumeUUID = volumeUUID; self.volumeName = volumeName
    }
}

public struct ArchivePlan: Sendable {
    public var projectID: Int64
    public var name: String
    public var mode: ArchiveMode
    public var from: URL
    public var to: URL
    /// Exports next to the project folder (moved/copied along).
    public var related: [URL]
    public var destination: ArchiveDestination
    public var bytes: Int64
}

public enum ArchiveError: Error, LocalizedError {
    case cloud, dataless(String), illegalNames([String]), exists(String), noSpace(needed: Int64, free: Int64)
    case mismatch([String]), changedDuringCopy, liveRunning, volumeAbsent(String), notArchived, originalExists(String)

    public var errorDescription: String? {
        let f = { (b: Int64) in ByteCountFormatter.string(fromByteCount: b, countStyle: .file) }
        switch self {
        case .cloud: return L("Google Drive などクラウド上のプロジェクトは退避できません", "Projects in cloud folders such as Google Drive can't be archived")
        case .dataless(let p): return L("実体がクラウドにしかないファイルがあります（ダウンロードしてから退避してください）：\(p)", "Some files exist only in the cloud (download them before archiving): \(p)")
        case .illegalNames(let n): return L("外付けディスク（exFAT）に保存できない名前のファイルがあります。名前を変えてから退避してください：\n", "Some files have names that can't be saved on an external disk (exFAT). Rename them before archiving:\n") + n.prefix(10).joined(separator: "\n")
        case .exists(let p): return L("退避先に同じ名前のフォルダがすでにあります：\(p)", "A folder with the same name already exists at the destination: \(p)")
        case .noSpace(let need, let free): return L("退避先の空き容量が足りません（必要 \(f(need))・空き \(f(free))）", "Not enough free space at the destination (need \(f(need)), free \(f(free)))")
        case .mismatch(let m): return L("コピーした内容が元と一致しなかったため、退避先のコピーを消して中止しました：\n", "The copy did not match the original, so the copy at the destination was deleted and the operation was cancelled:\n") + m.prefix(10).joined(separator: "\n")
        case .changedDuringCopy: return L("コピー中にプロジェクトが保存されたため中止しました（元はそのままです）。Live を閉じてからもう一度実行してください", "The project was saved during copying, so the operation was cancelled (the original is untouched). Close Live and try again")
        case .liveRunning: return L("Live の起動中は「移動」できません。Live を終了してから実行してください（コピーだけなら実行できます）", "You can't \"move\" while Live is running. Quit Live and try again (copying alone is fine)")
        case .volumeAbsent(let n): return L("退避先のディスク「\(n)」が接続されていません", "The destination disk \"\(n)\" is not connected")
        case .notArchived: return L("このプロジェクトはメインのストレージにあります", "This project is on the main storage")
        case .originalExists(let p): return L("元の場所に同じ名前のフォルダがすでにあるため戻せません：\(p)", "Can't restore because a folder with the same name already exists at the original location: \(p)")
        }
    }
}

public struct FileDigest: Equatable, Sendable {
    public var size: Int64
    public var sha256: String
}

public enum Archiver {
    public static let folderName = "TrackFlow Archive"
    static let skipped: Set<String> = [".DS_Store", "Icon\r"]
    /// Characters exFAT cannot store in a name.
    static let illegal = CharacterSet(charactersIn: "\"*:<>?\\|").union(.controlCharacters)

    static func isSkipped(_ name: String) -> Bool { skipped.contains(name) || name.hasPrefix("._") }

    // MARK: Disks

    public static func destination(for folder: URL) -> ArchiveDestination? {
        let keys: Set<URLResourceKey> = [.volumeURLKey, .volumeUUIDStringKey, .volumeNameKey]
        guard let v = try? folder.resourceValues(forKeys: keys), let root = v.volume else { return nil }
        return ArchiveDestination(volumeRoot: root, volumeUUID: v.volumeUUIDString ?? "", volumeName: v.volumeName ?? root.lastPathComponent)
    }

    /// The mount point of the disk with this UUID, if it is connected.
    public static func mountedVolume(uuid: String) -> URL? {
        let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: [.volumeUUIDStringKey], options: [.skipHiddenVolumes]) ?? []
        return urls.first { (try? $0.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString) == uuid }
    }

    /// A path on an external disk that is not mounted right now (treat like cloud-only: try again later).
    public static func isOnAbsentVolume(_ path: String) -> Bool {
        let parts = URL(fileURLWithPath: path).pathComponents
        guard parts.count > 2, parts[1] == "Volumes" else { return false }
        return !FileManager.default.fileExists(atPath: "/Volumes/" + parts[2])
    }

    public static func freeSpace(_ volume: URL) -> Int64? {
        let v = try? volume.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
        if let x = v?.volumeAvailableCapacityForImportantUsage, x > 0 { return x }
        return v?.volumeAvailableCapacity.map(Int64.init)
    }

    // MARK: Content

    static func sha256(of url: URL) throws -> String {
        let h = try FileHandle(forReadingFrom: url)
        defer { try? h.close() }
        var hasher = SHA256()
        while let chunk = try h.read(upToCount: 4 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func files(in folder: URL) -> [(URL, String)] {
        let base = folder.standardizedFileURL.resolvingSymlinksInPath().path
        guard let e = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey]) else { return [] }
        var out: [(URL, String)] = []
        for case let u as URL in e {
            if isSkipped(u.lastPathComponent) { continue }
            guard (try? u.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
            let full = u.standardizedFileURL.resolvingSymlinksInPath().path
            let rel = full.hasPrefix(base + "/") ? String(full.dropFirst(base.count + 1)) : u.lastPathComponent
            out.append((u, rel.precomposedStringWithCanonicalMapping))
        }
        return out
    }

    /// Relative path (Unicode-normalised) → size and SHA-256, streaming. Metadata files are left out.
    public static func manifest(of folder: URL) throws -> [String: FileDigest] {
        var m: [String: FileDigest] = [:]
        for (u, rel) in files(in: folder) {
            let size = Int64((try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            m[rel] = FileDigest(size: size, sha256: try sha256(of: u))
        }
        return m
    }

    static func diff(_ a: [String: FileDigest], _ b: [String: FileDigest]) -> [String] {
        Set(a.keys).union(b.keys).sorted().filter { a[$0] != b[$0] }
    }

    // MARK: Plan / execute

    public static func plan(_ p: Project, mode: ArchiveMode, destination: ArchiveDestination, store: Store) throws -> ArchivePlan {
        guard !Organizer.isCloud(p.path), !Organizer.isCloud(p.root) else { throw ArchiveError.cloud }
        let from = URL(fileURLWithPath: p.path)
        let first = try store.snapshots(projectID: p.id).first?.takenAt
        let to = destination.volumeRoot.appendingPathComponent(folderName).appendingPathComponent(Organizer.kindFolder(p))
            .appendingPathComponent(String(Organizer.year(p, firstSnapshot: first))).appendingPathComponent(from.lastPathComponent)
        let related = Organizer.relatedFiles(of: p, folder: from)
        let bytes = files(in: from).reduce(Int64(0)) { $0 + Int64((try? $1.0.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
            + related.reduce(Int64(0)) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
        return ArchivePlan(projectID: p.id, name: p.name, mode: mode, from: from, to: to, related: related, destination: destination, bytes: bytes)
    }

    /// Checks everything that can be checked before a byte is written.
    public static func preflight(_ plan: ArchivePlan, reusing: Bool = false) throws {
        let fm = FileManager.default
        if !reusing, fm.fileExists(atPath: plan.to.path) { throw ArchiveError.exists(plan.to.path) }
        for r in plan.related where !reusing && fm.fileExists(atPath: plan.to.deletingLastPathComponent().appendingPathComponent(r.lastPathComponent).path) {
            throw ArchiveError.exists(plan.to.deletingLastPathComponent().appendingPathComponent(r.lastPathComponent).path)
        }
        var bad: [String] = []
        if let e = fm.enumerator(at: plan.from, includingPropertiesForKeys: nil) {
            for case let u as URL in e where !isSkipped(u.lastPathComponent) {
                if u.lastPathComponent.unicodeScalars.contains(where: illegal.contains) { bad.append(u.path) }
                if Scanner.isDataless(u) { throw ArchiveError.dataless(u.path) }
            }
        }
        bad += plan.related.filter { $0.lastPathComponent.unicodeScalars.contains(where: illegal.contains) }.map(\.path)
        if plan.to.lastPathComponent.unicodeScalars.contains(where: illegal.contains) { bad.append(plan.to.lastPathComponent) }
        if !bad.isEmpty { throw ArchiveError.illegalNames(bad) }
        let need = plan.bytes + plan.bytes / 20 + 50 << 20
        if let free = freeSpace(plan.destination.volumeRoot), free < need { throw ArchiveError.noSpace(needed: need, free: free) }
    }

    /// Copy (and for `.move`, trash the original), verifying content first. On any failure the partial copy is removed
    /// and the original is left as it was. `afterCopy` is a test hook (e.g. a save landing mid-copy).
    /// `trash` moves the original to the Trash; tests pass a deleting closure so the user's Trash stays clean.
    public static func execute(_ plan: ArchivePlan, store: Store, liveRunning: Bool, afterCopy: (() throws -> Void)? = nil,
                               trash: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }) throws {
        if plan.mode == .move && liveRunning { throw ArchiveError.liveRunning }
        let fm = FileManager.default
        // A copy TrackFlow already made at exactly this place (e.g. "copy" first, "move" later) is reused once it
        // verifies equal below; anything else at the destination is refused and never touched.
        let recorded = try store.projects().first { $0.id == plan.projectID }?.archive
        let reusing = fm.fileExists(atPath: plan.to.path) && recorded.map {
            $0.volumeUUID == plan.destination.volumeUUID
                && Organizer.key(plan.destination.volumeRoot.appendingPathComponent($0.relativePath).path) == Organizer.key(plan.to.path)
        } == true
        try preflight(plan, reusing: reusing)
        let source = try manifest(of: plan.from)
        let relatedSums = try Dictionary(uniqueKeysWithValues: plan.related.map { ($0.lastPathComponent, try sha256(of: $0)) })
        let destParent = plan.to.deletingLastPathComponent()
        var created: [URL] = []
        func cleanup() { for u in created.reversed() { try? fm.removeItem(at: u) } }
        // TrackFlow's own copy is stale when the project changed after it was copied: copy fresh next to it, verify,
        // then swap, so a failure still leaves the old copy as it was.
        let staleOwnCopy = try reusing && manifest(of: plan.to) != source
        let target = staleOwnCopy ? destParent.appendingPathComponent(".\(plan.to.lastPathComponent).trackflow-\(UUID().uuidString)") : plan.to
        var staleRelated: [(fresh: URL, old: URL)] = []
        do {
            try fm.createDirectory(at: destParent, withIntermediateDirectories: true)
            if !reusing || staleOwnCopy {
                try fm.copyItem(at: plan.from, to: target); created.append(target)
            }
            for r in plan.related {
                let d = destParent.appendingPathComponent(r.lastPathComponent)
                if reusing && fm.fileExists(atPath: d.path) {
                    if try sha256(of: d) == relatedSums[r.lastPathComponent] { continue }
                    let fresh = destParent.appendingPathComponent(".\(r.lastPathComponent).trackflow-\(UUID().uuidString)")
                    try fm.copyItem(at: r, to: fresh); created.append(fresh); staleRelated.append((fresh, d))
                    continue
                }
                try fm.copyItem(at: r, to: d); created.append(d)
            }
            try afterCopy?()
            let copied = try manifest(of: target)
            let d = diff(source, copied)
            guard d.isEmpty else { throw ArchiveError.mismatch(d) }
            for r in plan.related {
                let copy = staleRelated.first { $0.old.lastPathComponent == r.lastPathComponent }?.fresh ?? destParent.appendingPathComponent(r.lastPathComponent)
                if try sha256(of: copy) != relatedSums[r.lastPathComponent] { throw ArchiveError.mismatch([r.lastPathComponent]) }
            }
            // A save in Live during a long copy would leave a stale archive.
            guard try manifest(of: plan.from) == source else { throw ArchiveError.changedDuringCopy }
            if staleOwnCopy {
                _ = try fm.replaceItemAt(plan.to, withItemAt: target); created.removeAll { $0 == target }
            }
            for (fresh, old) in staleRelated {
                _ = try fm.replaceItemAt(old, withItemAt: fresh); created.removeAll { $0 == fresh }
            }
        } catch {
            cleanup()
            throw error
        }
        let rel = String(plan.to.standardizedFileURL.path.dropFirst(plan.destination.volumeRoot.standardizedFileURL.path.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        var info = ArchiveInfo(volumeUUID: plan.destination.volumeUUID, volumeName: plan.destination.volumeName, relativePath: rel,
                               originalPath: plan.from.standardizedFileURL.path, relatedNames: plan.related.map(\.lastPathComponent),
                               archivedAt: Date(), mode: .copy)
        // The verified copy is on record before anything irreversible happens, so it can never be orphaned.
        try store.setArchive(projectID: plan.projectID, info)
        if plan.mode == .move {
            if liveRunning { throw ArchiveError.liveRunning }
            // Records follow the folder first; if the original cannot be trashed they are pointed back.
            try Organizer.relocate(store: store, projectID: plan.projectID, from: plan.from, to: plan.to)
            do { try trash(plan.from) } catch {
                try? Organizer.relocate(store: store, projectID: plan.projectID, from: plan.to, to: plan.from)
                throw error
            }
            for r in plan.related { try? trash(r) }
            info.mode = .move
            try store.setArchive(projectID: plan.projectID, info)
        }
    }

    /// Copies a moved project back to where it was, verifies it and re-points the records. The disk copy is kept.
    public static func restore(projectID: Int64, store: Store, volumeRoot: URL) throws {
        guard let p = try store.projects().first(where: { $0.id == projectID }), var info = p.archive, info.mode == .move else { throw ArchiveError.notArchived }
        let fm = FileManager.default
        let archived = volumeRoot.appendingPathComponent(info.relativePath)
        guard fm.fileExists(atPath: archived.path) else { throw ArchiveError.volumeAbsent(info.volumeName) }
        let original = URL(fileURLWithPath: info.originalPath)
        guard !fm.fileExists(atPath: original.path) else { throw ArchiveError.originalExists(original.path) }
        let source = try manifest(of: archived)
        var created: [URL] = []
        do {
            try fm.createDirectory(at: original.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.copyItem(at: archived, to: original); created.append(original)
            for name in info.relatedNames {
                let from = archived.deletingLastPathComponent().appendingPathComponent(name)
                let to = original.deletingLastPathComponent().appendingPathComponent(name)
                if fm.fileExists(atPath: from.path), !fm.fileExists(atPath: to.path) { try fm.copyItem(at: from, to: to); created.append(to) }
            }
            let d = diff(source, try manifest(of: original))
            guard d.isEmpty else { throw ArchiveError.mismatch(d) }
        } catch {
            for u in created.reversed() { try? fm.removeItem(at: u) }
            throw error
        }
        try Organizer.relocate(store: store, projectID: projectID, from: URL(fileURLWithPath: p.path), to: original)
        info.mode = .copy
        try store.setArchive(projectID: projectID, info)
    }
}

extension Store {
    func createArchiveColumns() throws {
        let cols = try query("PRAGMA table_info(projects)", []) { $0.text(1) }
        if !cols.contains("archive_json") {
            do { try exec("ALTER TABLE projects ADD COLUMN archive_json TEXT") } catch StoreError.sqlite(let m) where m.contains("duplicate column") {}
        }
    }

    public func setArchive(projectID: Int64, _ info: ArchiveInfo?) throws {
        let json = try info.map { String(decoding: try JSONEncoder().encode($0), as: UTF8.self) }
        try sync { try run("UPDATE projects SET archive_json=? WHERE id=?", [json, projectID]) }
    }

    /// Consistent copy of the live database (works while the MCP helper has it open; includes the WAL).
    public func vacuum(into path: String) throws {
        try sync { try exec("VACUUM INTO '\(path.replacingOccurrences(of: "'", with: "''"))'") }
    }
}

// MARK: Data export / restore

public enum DataExporter {
    public struct Summary: Sendable { public var projects: Int; public var snapshots: Int }

    static let dbName = "trackflow.sqlite"
    static let stagedName = "trackflow.sqlite.restore"

    static func stamp(_ d: Date) -> String {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd HHmm"
        return f.string(from: d)
    }

    static func csv(_ rows: [[String]]) -> String {
        rows.map { $0.map { v in v.contains(where: { ",\"\n\r".contains($0) }) ? "\"" + v.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : v }
            .joined(separator: ",") }.joined(separator: "\n") + "\n"
    }

    /// Writes `<dir>/TrackFlow Backup yyyy-MM-dd HHmm/` with the database, TrackFlow's own files and CSVs.
    @discardableResult
    public static func export(store: Store, supportDirectory: URL, to dir: URL, now: Date = Date()) throws -> URL {
        let fm = FileManager.default
        var out = dir.appendingPathComponent("TrackFlow Backup \(stamp(now))")
        var n = 2
        while fm.fileExists(atPath: out.path) { out = dir.appendingPathComponent("TrackFlow Backup \(stamp(now)) \(n)"); n += 1 }
        try fm.createDirectory(at: out, withIntermediateDirectories: true)
        do {
            try write(store: store, supportDirectory: supportDirectory, into: out, now: now)
        } catch {
            try? fm.removeItem(at: out)   // never leave a half-written backup that looks complete
            throw error
        }
        return out
    }

    /// TrackFlow's own folders next to the database (only these are copied, never whatever else shares the folder).
    static let ownFolders = ["backups", "organize-logs"]

    static func write(store: Store, supportDirectory: URL, into out: URL, now: Date) throws {
        let fm = FileManager.default
        try store.vacuum(into: out.appendingPathComponent(dbName).path)
        for name in ownFolders {
            let item = supportDirectory.appendingPathComponent(name)
            if fm.fileExists(atPath: item.path) { try fm.copyItem(at: item, to: out.appendingPathComponent(name)) }
        }
        let projects = try store.projects()
        let names = Dictionary(uniqueKeysWithValues: projects.map { ($0.id, $0.name) })
        let iso = ISO8601DateFormatter()
        iso.timeZone = .current   // local time with offset (e.g. +09:00), readable in a spreadsheet
        try Data(csv([["id", "name", "kind", "status", "deadline", "path", "archived_to"]] + projects.map {
            [String($0.id), $0.name, $0.kind.label, $0.status.label, $0.deadline.map(iso.string) ?? "", $0.path,
             $0.archive.map { "\($0.volumeName):\($0.relativePath)" } ?? ""]
        }).utf8).write(to: out.appendingPathComponent("projects.csv"))
        try Data(csv([["id", "project", "title", "stage", "done", "minutes"]] + store.allTasks().map {
            [String($0.id), names[$0.projectID] ?? "", $0.title, $0.stage.label, $0.done ? "1" : "0", String($0.minutes)]
        }).utf8).write(to: out.appendingPathComponent("tasks.csv"))
        try Data(csv([["id", "project", "start", "end", "minutes", "source"]] + store.workRecords(from: .distantPast, to: .distantFuture).map {
            [String($0.id), $0.projectID.flatMap { names[$0] } ?? "", iso.string(from: $0.start), iso.string(from: $0.end), String($0.minutes), $0.source.rawValue]
        }).utf8).write(to: out.appendingPathComponent("work_records.csv"))
        try Data(L("""
        TrackFlow のデータの書き出し（\(stamp(now))）
        - trackflow.sqlite：TrackFlow のデータベース（履歴・企画・タスク・作業記録・設定）。TrackFlow の設定 →「データ」→「復元」で読み込めます
        - projects.csv / tasks.csv / work_records.csv：表計算アプリで開ける一覧
        - backups / organize-logs：すべてを集めて保存の元ファイル、整理の記録

        """, """
        TrackFlow data export (\(stamp(now)))
        - trackflow.sqlite: the TrackFlow database (history, plans, tasks, work log, settings). Can be loaded from TrackFlow Settings > Data > Restore
        - projects.csv / tasks.csv / work_records.csv: lists you can open in a spreadsheet app
        - backups / organize-logs: the source files of Collect All and Save, and the Organize logs

        """).utf8).write(to: out.appendingPathComponent("README.txt"))
    }

    /// Opens a backup's database read-only and checks it is a sound TrackFlow database.
    public static func validate(_ folder: URL) throws -> Summary {
        let path = folder.appendingPathComponent(dbName).path
        guard FileManager.default.fileExists(atPath: path) else { throw ToolError.bad(L("TrackFlow の書き出しフォルダではありません（trackflow.sqlite がありません）", "This is not a TrackFlow export folder (trackflow.sqlite is missing)")) }
        var h: OpaquePointer?
        guard sqlite3_open_v2(path, &h, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { sqlite3_close(h); throw ToolError.bad(L("データベースを開けません", "Could not open the database")) }
        defer { sqlite3_close(h) }
        func scalar(_ sql: String) -> String? {
            var st: OpaquePointer?
            guard sqlite3_prepare_v2(h, sql, -1, &st, nil) == SQLITE_OK else { return nil }
            defer { sqlite3_finalize(st) }
            guard sqlite3_step(st) == SQLITE_ROW else { return nil }
            return sqlite3_column_text(st, 0).map { String(cString: $0) }
        }
        guard scalar("PRAGMA integrity_check") == "ok" else { throw ToolError.bad(L("データベースが壊れています（整合性チェックに失敗）", "The database is corrupted (integrity check failed)")) }
        guard let p = scalar("SELECT COUNT(*) FROM projects").flatMap(Int.init), let s = scalar("SELECT COUNT(*) FROM snapshots").flatMap(Int.init) else {
            throw ToolError.bad(L("TrackFlow のデータベースではありません", "This is not a TrackFlow database"))
        }
        return Summary(projects: p, snapshots: s)
    }

    static func staged(_ database: URL) -> URL { database.deletingLastPathComponent().appendingPathComponent(database.lastPathComponent + ".restore") }

    /// Checks the backup, exports the current data to `pre-restore/`, and stages the backup for the next launch.
    /// `database` is the file in use (normally …/TrackFlow/trackflow.sqlite).
    public static func stageRestore(from folder: URL, store: Store, database: URL, now: Date = Date()) throws {
        _ = try validate(folder)
        let support = database.deletingLastPathComponent()
        let pre = support.appendingPathComponent("pre-restore")
        try FileManager.default.createDirectory(at: pre, withIntermediateDirectories: true)
        try export(store: store, supportDirectory: support, to: pre, now: now)
        let target = staged(database)
        try? FileManager.default.removeItem(at: target)
        // Collect backups and organize logs belong with the database (it points at them); stage them too.
        for name in ownFolders {
            let staged = support.appendingPathComponent(name + ".restore")
            try? FileManager.default.removeItem(at: staged)
            let exported = folder.appendingPathComponent(name)
            if FileManager.default.fileExists(atPath: exported.path) { try FileManager.default.copyItem(at: exported, to: staged) }
        }
        try FileManager.default.copyItem(at: folder.appendingPathComponent(dbName), to: target)
    }

    public static func restoreIsStaged(database: URL) -> Bool { FileManager.default.fileExists(atPath: staged(database).path) }

    /// Run before the database is opened: the current files go to `pre-restore/replaced …`, the staged copy takes their place.
    public static func applyStagedRestore(database: URL, now: Date = Date()) throws {
        let fm = FileManager.default
        let source = staged(database)
        guard fm.fileExists(atPath: source.path) else { return }
        let keep = database.deletingLastPathComponent().appendingPathComponent("pre-restore/replaced \(stamp(now))")
        try fm.createDirectory(at: keep, withIntermediateDirectories: true)
        for suffix in ["", "-wal", "-shm"] {
            let f = URL(fileURLWithPath: database.path + suffix)
            if fm.fileExists(atPath: f.path) { try fm.moveItem(at: f, to: keep.appendingPathComponent(f.lastPathComponent)) }
        }
        try fm.moveItem(at: source, to: database)
        let support = database.deletingLastPathComponent()
        for name in ownFolders {
            let staged = support.appendingPathComponent(name + ".restore")
            guard fm.fileExists(atPath: staged.path) else { continue }
            let current = support.appendingPathComponent(name)
            if fm.fileExists(atPath: current.path) { try fm.moveItem(at: current, to: keep.appendingPathComponent(name)) }
            try fm.moveItem(at: staged, to: current)
        }
    }
}
