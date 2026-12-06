import Foundation
import SQLite3

public enum StoreError: Error { case sqlite(String) }

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// SQLite persistence. All calls are serialized on an internal queue, so a Store can be shared across tasks.
public final class Store: @unchecked Sendable {
    var db: OpaquePointer?
    private let queue = DispatchQueue(label: "trackflow.store")

    public static var defaultPath: String {
        if let override = ProcessInfo.processInfo.environment["TRACKFLOW_DB"] { return override }
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("TrackFlow", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("trackflow.sqlite").path
    }

    public init(path: String = Store.defaultPath) throws {
        guard sqlite3_open(path, &db) == SQLITE_OK else { throw StoreError.sqlite("open \(path)") }
        // The MCP helper writes to the same database; wait for its locks instead of failing.
        sqlite3_busy_timeout(db, 5000)
        try exec("""
        PRAGMA journal_mode=WAL;
        PRAGMA foreign_keys=ON;
        CREATE TABLE IF NOT EXISTS projects(
          id INTEGER PRIMARY KEY, path TEXT UNIQUE NOT NULL, name TEXT NOT NULL, root TEXT NOT NULL,
          start_date REAL, deadline REAL, status TEXT NOT NULL DEFAULT 'active',
          target_seconds REAL NOT NULL DEFAULT 180, created_at REAL NOT NULL);
        CREATE TABLE IF NOT EXISTS snapshots(
          id INTEGER PRIMARY KEY, project_id INTEGER NOT NULL REFERENCES projects(id) ON DELETE CASCADE,
          file_path TEXT NOT NULL, taken_at REAL NOT NULL, sha256 TEXT NOT NULL, source TEXT NOT NULL,
          metrics_json TEXT NOT NULL, score REAL NOT NULL, stage TEXT NOT NULL,
          ai_stage TEXT, ai_confidence REAL, confirmed_stage TEXT,
          UNIQUE(project_id, sha256));
        CREATE INDEX IF NOT EXISTS snapshots_project ON snapshots(project_id, taken_at);
        CREATE TABLE IF NOT EXISTS embeddings(
          snapshot_id INTEGER PRIMARY KEY REFERENCES snapshots(id) ON DELETE CASCADE,
          model TEXT NOT NULL, dim INTEGER NOT NULL, vector BLOB NOT NULL);
        CREATE TABLE IF NOT EXISTS tasks(
          id INTEGER PRIMARY KEY, project_id INTEGER NOT NULL REFERENCES projects(id) ON DELETE CASCADE,
          title TEXT NOT NULL, stage TEXT NOT NULL, done INTEGER NOT NULL DEFAULT 0, source TEXT NOT NULL,
          created_at REAL NOT NULL, done_at REAL);
        CREATE TABLE IF NOT EXISTS file_index(path TEXT PRIMARY KEY, mtime REAL NOT NULL, size INTEGER NOT NULL, sha256 TEXT NOT NULL);
        CREATE TABLE IF NOT EXISTS settings(key TEXT PRIMARY KEY, value TEXT NOT NULL);
        CREATE TABLE IF NOT EXISTS timelines(
          snapshot_id INTEGER PRIMARY KEY REFERENCES snapshots(id) ON DELETE CASCADE, json TEXT NOT NULL);
        CREATE TABLE IF NOT EXISTS calendar_events(
          project_id INTEGER NOT NULL REFERENCES projects(id) ON DELETE CASCADE, day REAL NOT NULL, event_id TEXT NOT NULL,
          PRIMARY KEY(project_id, day));
        CREATE TABLE IF NOT EXISTS skipped_days(
          project_id INTEGER NOT NULL REFERENCES projects(id) ON DELETE CASCADE, day REAL NOT NULL, PRIMARY KEY(project_id, day));
        CREATE TABLE IF NOT EXISTS project_tags(
          project_id INTEGER NOT NULL REFERENCES projects(id) ON DELETE CASCADE, tag TEXT NOT NULL,
          PRIMARY KEY(project_id, tag));
        CREATE TABLE IF NOT EXISTS reports(
          id INTEGER PRIMARY KEY, project_id INTEGER NOT NULL REFERENCES projects(id) ON DELETE CASCADE,
          created_at REAL NOT NULL, model TEXT NOT NULL, body TEXT NOT NULL);
        CREATE TABLE IF NOT EXISTS plans(
          project_id INTEGER PRIMARY KEY REFERENCES projects(id) ON DELETE CASCADE, json TEXT NOT NULL);
        CREATE TABLE IF NOT EXISTS plan_items(
          id INTEGER PRIMARY KEY, project_id INTEGER NOT NULL REFERENCES projects(id) ON DELETE CASCADE,
          title TEXT NOT NULL, done INTEGER NOT NULL DEFAULT 0, task_id INTEGER, position INTEGER NOT NULL);
        """)
        try migrate()
        try createWorkTables()
        try createExternalTables()
        try createPluginTables()
        try createArchiveColumns()
        try createProfileTable()
        try createAudioTable()
    }

    deinit { sqlite3_close(db) }

    /// Adds columns introduced after the first release to existing databases.
    private func migrate() throws {
        // The app and the MCP helper can open the database at the same moment; a column the other just added is fine.
        func add(_ sql: String) throws {
            do { try exec(sql) } catch StoreError.sqlite(let m) where m.contains("duplicate column") {}
        }
        let cols = try query("PRAGMA table_info(projects)", []) { $0.text(1) }
        if !cols.contains("kind") { try add("ALTER TABLE projects ADD COLUMN kind TEXT NOT NULL DEFAULT 'unclassified'") }
        if !cols.contains("beast_until") { try add("ALTER TABLE projects ADD COLUMN beast_until REAL") }
        if !cols.contains("folder_created") { try add("ALTER TABLE projects ADD COLUMN folder_created REAL") }
        if !cols.contains("title") { try add("ALTER TABLE projects ADD COLUMN title TEXT") }
        let taskCols = try query("PRAGMA table_info(tasks)", []) { $0.text(1) }
        if !taskCols.contains("estimate_minutes") { try add("ALTER TABLE tasks ADD COLUMN estimate_minutes INTEGER") }
    }

    // MARK: Projects

    @discardableResult
    public func upsertProject(path: String, name: String, root: String) throws -> Int64 {
        try sync {
            try run("INSERT INTO projects(path, name, root, created_at) VALUES(?,?,?,?) ON CONFLICT(path) DO UPDATE SET name=excluded.name, root=excluded.root",
                    [path, name, root, Date().timeIntervalSince1970])
            return try query("SELECT id FROM projects WHERE path=?", [path]) { $0.int64(0) }.first!
        }
    }

    public func projects() throws -> [Project] {
        try sync {
            let tags = Dictionary(grouping: try query("SELECT project_id, tag FROM project_tags ORDER BY tag", []) { ($0.int64(0), $0.text(1)) },
                                  by: \.0).mapValues { $0.map(\.1) }
            return try query("SELECT id, path, name, root, start_date, deadline, status, target_seconds, created_at, kind, beast_until, archive_json, folder_created, title FROM projects ORDER BY name", []) { r in
                Project(id: r.int64(0), path: r.text(1), name: r.text(2), root: r.text(3), startDate: r.date(4), deadline: r.date(5),
                        status: ProjectStatus(rawValue: r.text(6)) ?? .active, targetSeconds: r.double(7), createdAt: r.date(8)!,
                        kind: ProjectKind(rawValue: r.text(9)) ?? .unclassified, tags: tags[r.int64(0)] ?? [], beastUntil: r.date(10),
                        archive: r.isNull(11) ? nil : try? JSONDecoder().decode(ArchiveInfo.self, from: Data(r.text(11).utf8)),
                        folderCreated: r.date(12), title: r.isNull(13) ? nil : r.text(13))
            }
        }
    }

    public func setDeadline(projectID: Int64, _ date: Date?) throws {
        try sync { try run("UPDATE projects SET deadline=? WHERE id=?", [date?.timeIntervalSince1970, projectID]) }
    }

    /// Records the folder creation date the first time only; a later copy or restore gets a new date that must not move the start.
    public func recordFolderCreated(projectID: Int64, _ date: Date) throws {
        try sync { try run("UPDATE projects SET folder_created=? WHERE id=? AND folder_created IS NULL", [date.timeIntervalSince1970, projectID]) }
    }

    /// Song title; blank clears it. Capped at 100 characters.
    public func setTitle(projectID: Int64, _ title: String?) throws {
        let t = title?.trimmingCharacters(in: .whitespacesAndNewlines).prefix(100)
        try sync { try run("UPDATE projects SET title=? WHERE id=?", [t.flatMap { $0.isEmpty ? nil : String($0) }, projectID]) }
    }

    public func setStartDate(projectID: Int64, _ date: Date?) throws {
        try sync { try run("UPDATE projects SET start_date=? WHERE id=?", [date?.timeIntervalSince1970, projectID]) }
    }

    public func setStatus(projectID: Int64, _ status: ProjectStatus) throws {
        try sync { try run("UPDATE projects SET status=? WHERE id=?", [status.rawValue, projectID]) }
    }

    public func setBeastUntil(projectID: Int64, _ date: Date?) throws {
        try sync { try run("UPDATE projects SET beast_until=? WHERE id=?", [date?.timeIntervalSince1970, projectID]) }
    }

    public func skippedDays(projectID: Int64) throws -> Set<Date> {
        try sync { Set(try query("SELECT day FROM skipped_days WHERE project_id=?", [projectID]) { $0.date(0)! }) }
    }

    public func setSkipped(projectID: Int64, day: Date, _ skipped: Bool) throws {
        try sync {
            if skipped { try run("INSERT OR IGNORE INTO skipped_days(project_id, day) VALUES(?,?)", [projectID, day.timeIntervalSince1970]) }
            else { try run("DELETE FROM skipped_days WHERE project_id=? AND day=?", [projectID, day.timeIntervalSince1970]) }
        }
    }

    public func setTaskEstimate(_ id: Int64, minutes: Int?) throws {
        try sync { try run("UPDATE tasks SET estimate_minutes=? WHERE id=?", [minutes, id]) }
    }

    public func setKind(projectID: Int64, _ kind: ProjectKind) throws {
        try sync { try run("UPDATE projects SET kind=? WHERE id=?", [kind.rawValue, projectID]) }
    }

    public func addTag(projectID: Int64, _ tag: String) throws {
        let t = tag.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        try sync { try run("INSERT OR IGNORE INTO project_tags(project_id, tag) VALUES(?,?)", [projectID, t]) }
    }

    public func removeTag(projectID: Int64, _ tag: String) throws {
        try sync { try run("DELETE FROM project_tags WHERE project_id=? AND tag=?", [projectID, tag]) }
    }

    public func allTags() throws -> [String] {
        try sync { try query("SELECT DISTINCT tag FROM project_tags ORDER BY tag", []) { $0.text(0) } }
    }

    /// Re-points a moved project folder: the project path, its snapshots' file paths and the file index.
    /// `key` normalises /private-prefixed paths so both spellings match the old folder.
    public func relocate(projectID: Int64, oldFolderKey: String, newFolder: String, newProjectPath: String, key: (String) -> String) throws {
        try sync {
            try exec("BEGIN")
            do {
                // A scan that ran mid-move may already have registered the folder as a new project; drop that duplicate.
                try run("DELETE FROM projects WHERE path=? AND id<>?", [newProjectPath, projectID])
                try run("UPDATE projects SET path=? WHERE id=?", [newProjectPath, projectID])
                let snaps = try query("SELECT id, file_path FROM snapshots WHERE project_id=?", [projectID]) { ($0.int64(0), $0.text(1)) }
                for (id, path) in snaps {
                    let k = key(path)
                    guard k.hasPrefix(oldFolderKey + "/") else { continue }
                    try run("UPDATE snapshots SET file_path=? WHERE id=?", [newFolder + k.dropFirst(oldFolderKey.count), id])
                }
                let files = try query("SELECT path FROM file_index", []) { $0.text(0) }
                for path in files {
                    let k = key(path)
                    guard k.hasPrefix(oldFolderKey + "/") else { continue }
                    try run("UPDATE OR REPLACE file_index SET path=? WHERE path=?", [newFolder + k.dropFirst(oldFolderKey.count), path])
                }
                try exec("COMMIT")
            } catch {
                try? exec("ROLLBACK")
                throw error
            }
        }
    }

    public func deleteProject(_ id: Int64) throws {
        try sync { try run("DELETE FROM projects WHERE id=?", [id]) }
    }

    public func setTargetSeconds(projectID: Int64, _ seconds: Double) throws {
        try sync { try run("UPDATE projects SET target_seconds=? WHERE id=?", [seconds, projectID]) }
    }

    // MARK: Snapshots

    /// Returns nil when the same content (sha256) is already stored for the project — unless the stored copy is not the
    /// latest and this observation is newer than the latest: going back to earlier content (e.g. restoring a backup) is a
    /// real change of state, so it is stored again with the key "<sha>+<time>" to keep UNIQUE(project_id, sha256).
    @discardableResult
    public func insertSnapshot(projectID: Int64, filePath: String, takenAt: Date, sha256: String, source: SnapshotSource,
                               metrics: ALSMetrics, score: Double, stage: Stage) throws -> Int64? {
        let json = String(decoding: try JSONEncoder().encode(metrics), as: UTF8.self)
        return try sync {
            func insert(_ key: String) throws -> Int64? {
                try run("INSERT OR IGNORE INTO snapshots(project_id, file_path, taken_at, sha256, source, metrics_json, score, stage) VALUES(?,?,?,?,?,?,?,?)",
                        [projectID, filePath, takenAt.timeIntervalSince1970, key, source.rawValue, json, score, stage.rawValue])
                return sqlite3_changes(db) > 0 ? sqlite3_last_insert_rowid(db) : nil
            }
            if let id = try insert(sha256) { return id }
            guard let latest = try query("SELECT sha256, taken_at FROM snapshots WHERE project_id=? ORDER BY taken_at DESC LIMIT 1",
                                         [projectID], { ($0.text(0), $0.double(1)) }).first,
                  Snapshot.contentSHA(latest.0) != sha256, takenAt.timeIntervalSince1970 > latest.1 else { return nil }
            return try insert("\(sha256)+\(Int(takenAt.timeIntervalSince1970))")
        }
    }

    static let snapshotColumns = "id, project_id, file_path, taken_at, sha256, source, metrics_json, score, stage, ai_stage, ai_confidence, confirmed_stage"

    static func snapshot(_ r: Row) -> Snapshot {
        let metrics = (try? JSONDecoder().decode(ALSMetrics.self, from: Data(r.text(6).utf8))) ?? ALSMetrics()
        return Snapshot(id: r.int64(0), projectID: r.int64(1), filePath: r.text(2), takenAt: r.date(3)!, sha256: r.text(4),
                        source: SnapshotSource(rawValue: r.text(5)) ?? .live, metrics: metrics, score: r.double(7),
                        stage: Stage(rawValue: r.text(8)) ?? .sketch, aiStage: r.optText(9).flatMap(Stage.init),
                        aiConfidence: r.optDouble(10), confirmedStage: r.optText(11).flatMap(Stage.init))
    }

    public func snapshots(projectID: Int64) throws -> [Snapshot] {
        try sync { try query("SELECT \(Self.snapshotColumns) FROM snapshots WHERE project_id=? ORDER BY taken_at", [projectID], Self.snapshot) }
    }

    public func allSnapshots() throws -> [Snapshot] {
        try sync { try query("SELECT \(Self.snapshotColumns) FROM snapshots ORDER BY project_id, taken_at", [], Self.snapshot) }
    }

    public func rescore(snapshotID: Int64, score: Double, stage: Stage) throws {
        try sync { try run("UPDATE snapshots SET score=?, stage=? WHERE id=?", [score, stage.rawValue, snapshotID]) }
    }

    public func setAIStage(snapshotID: Int64, stage: Stage, confidence: Double) throws {
        try sync { try run("UPDATE snapshots SET ai_stage=?, ai_confidence=? WHERE id=?", [stage.rawValue, confidence, snapshotID]) }
    }

    public func confirmStage(snapshotID: Int64, _ stage: Stage?) throws {
        try sync { try run("UPDATE snapshots SET confirmed_stage=? WHERE id=?", [stage?.rawValue, snapshotID]) }
    }

    // MARK: Timelines

    public func saveTimeline(snapshotID: Int64, _ t: Timeline) throws {
        let json = String(decoding: try JSONEncoder().encode(t), as: UTF8.self)
        try sync { try run("INSERT OR REPLACE INTO timelines(snapshot_id, json) VALUES(?,?)", [snapshotID, json]) }
    }

    public func timeline(snapshotID: Int64) throws -> Timeline? {
        try sync {
            try query("SELECT json FROM timelines WHERE snapshot_id=?", [snapshotID]) {
                try JSONDecoder().decode(Timeline.self, from: Data($0.text(0).utf8))
            }.first
        }
    }

    // MARK: Calendar events written by TrackFlow

    public func calendarEvents(projectID: Int64) throws -> [Date: String] {
        try sync {
            Dictionary(uniqueKeysWithValues: try query("SELECT day, event_id FROM calendar_events WHERE project_id=?", [projectID]) {
                ($0.date(0)!, $0.text(1))
            })
        }
    }

    public func allCalendarEventIDs() throws -> Set<String> {
        try sync { Set(try query("SELECT event_id FROM calendar_events", []) { $0.text(0) }) }
    }

    /// Replaces a set of rows in one transaction (a reschedule's old starts out, the new mapping in).
    public func replaceCalendarEvents(projectID: Int64, removing: Set<Date>, adding: [Date: String]) throws {
        try sync {
            try exec("BEGIN")
            do {
                for d in removing { try run("DELETE FROM calendar_events WHERE project_id=? AND day=?", [projectID, d.timeIntervalSince1970]) }
                for (d, id) in adding {
                    try run("INSERT OR REPLACE INTO calendar_events(project_id, day, event_id) VALUES(?,?,?)", [projectID, d.timeIntervalSince1970, id])
                }
                try exec("COMMIT")
            } catch { try? exec("ROLLBACK"); throw error }
        }
    }

    public func setCalendarEvent(projectID: Int64, day: Date, eventID: String?) throws {
        try sync {
            if let id = eventID {
                try run("INSERT OR REPLACE INTO calendar_events(project_id, day, event_id) VALUES(?,?,?)", [projectID, day.timeIntervalSince1970, id])
            } else {
                try run("DELETE FROM calendar_events WHERE project_id=? AND day=?", [projectID, day.timeIntervalSince1970])
            }
        }
    }

    // MARK: Embeddings

    public func saveEmbedding(snapshotID: Int64, model: String, vector: [Float]) throws {
        let blob = vector.withUnsafeBufferPointer { Data(buffer: $0) }
        try sync { try run("INSERT OR REPLACE INTO embeddings(snapshot_id, model, dim, vector) VALUES(?,?,?,?)", [snapshotID, model, vector.count, blob]) }
    }

    public func embedding(snapshotID: Int64) throws -> [Float]? {
        try sync { try query("SELECT vector FROM embeddings WHERE snapshot_id=?", [snapshotID]) { Self.floats($0.blob(0)) }.first }
    }

    public func embeddings(model: String) throws -> [Int64: [Float]] {
        try sync {
            Dictionary(uniqueKeysWithValues: try query("SELECT snapshot_id, vector FROM embeddings WHERE model=?", [model]) {
                ($0.int64(0), Self.floats($0.blob(1)))
            })
        }
    }

    public func snapshotsMissingEmbedding(model: String) throws -> [Snapshot] {
        try sync {
            try query("SELECT \(Self.snapshotColumns.split(separator: ",").map { "s." + $0.trimmingCharacters(in: .whitespaces) }.joined(separator: ", ")) FROM snapshots s LEFT JOIN embeddings e ON e.snapshot_id=s.id AND e.model=? WHERE e.snapshot_id IS NULL ORDER BY s.taken_at",
                      [model], Self.snapshot)
        }
    }

    static func floats(_ d: Data) -> [Float] {
        d.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
    }

    // MARK: Tasks

    @discardableResult
    public func addTask(projectID: Int64, title: String, stage: Stage, source: TaskSource) throws -> Int64 {
        try sync {
            try run("INSERT INTO tasks(project_id, title, stage, source, created_at) VALUES(?,?,?,?,?)",
                    [projectID, title, stage.rawValue, source.rawValue, Date().timeIntervalSince1970])
            return sqlite3_last_insert_rowid(db)
        }
    }

    public func tasks(projectID: Int64) throws -> [TaskItem] {
        try sync {
            try query("SELECT id, project_id, title, stage, done, source, created_at, estimate_minutes FROM tasks WHERE project_id=? ORDER BY done, created_at", [projectID]) { r in
                TaskItem(id: r.int64(0), projectID: r.int64(1), title: r.text(2), stage: Stage(rawValue: r.text(3)) ?? .sketch,
                         done: r.int64(4) != 0, source: TaskSource(rawValue: r.text(5)) ?? .manual, createdAt: r.date(6)!,
                         estimateMinutes: r.isNull(7) ? nil : Int(r.int64(7)))
            }
        }
    }

    public func allTasks() throws -> [TaskItem] {
        try sync {
            try query("SELECT id, project_id, title, stage, done, source, created_at, estimate_minutes FROM tasks ORDER BY created_at", []) { r in
                TaskItem(id: r.int64(0), projectID: r.int64(1), title: r.text(2), stage: Stage(rawValue: r.text(3)) ?? .sketch,
                         done: r.int64(4) != 0, source: TaskSource(rawValue: r.text(5)) ?? .manual, createdAt: r.date(6)!,
                         estimateMinutes: r.isNull(7) ? nil : Int(r.int64(7)))
            }
        }
    }

    public func setTaskDone(_ id: Int64, _ done: Bool) throws {
        try sync { try run("UPDATE tasks SET done=?, done_at=? WHERE id=?", [done ? 1 : 0, done ? Date().timeIntervalSince1970 : nil, id]) }
    }

    public func setTaskStage(_ id: Int64, _ stage: Stage) throws {
        try sync { try run("UPDATE tasks SET stage=? WHERE id=?", [stage.rawValue, id]) }
    }

    public func deleteTask(_ id: Int64) throws {
        try sync { try run("DELETE FROM tasks WHERE id=?", [id]) }
    }

    // MARK: File index, settings, reports

    public func recordFile(path: String, mtime: Double, size: Int, sha256: String) throws {
        try sync { try run("INSERT OR REPLACE INTO file_index(path, mtime, size, sha256) VALUES(?,?,?,?)", [path, mtime, size, sha256]) }
    }

    public func indexedFile(path: String, mtime: Double, size: Int) throws -> String? {
        // Failures are stored as "error:<parser version>" (or plain "error" by older builds); the scanner decides.
        try sync { try query("SELECT sha256 FROM file_index WHERE path=? AND mtime=? AND size=?", [path, mtime, size]) { $0.text(0) }.first }
    }

    public func setting(_ key: String) throws -> String? {
        try sync { try query("SELECT value FROM settings WHERE key=?", [key]) { $0.text(0) }.first }
    }

    public func setSetting(_ key: String, _ value: String) throws {
        try sync { try run("INSERT OR REPLACE INTO settings(key, value) VALUES(?,?)", [key, value]) }
    }


    // MARK: SQLite plumbing

    func sync<T>(_ body: () throws -> T) throws -> T { try queue.sync(execute: body) }

    func exec(_ sql: String) throws {
        var err: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(db, sql, nil, nil, &err) != SQLITE_OK {
            let msg = err.map { String(cString: $0) } ?? "exec"
            sqlite3_free(err)
            throw StoreError.sqlite(msg)
        }
    }

    private func prepare(_ sql: String, _ args: [Any?]) throws -> OpaquePointer? {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw StoreError.sqlite(String(cString: sqlite3_errmsg(db)))
        }
        for (i, a) in args.enumerated() {
            let idx = Int32(i + 1)
            switch a {
            case nil: sqlite3_bind_null(stmt, idx)
            case let v as Int64: sqlite3_bind_int64(stmt, idx, v)
            case let v as Int: sqlite3_bind_int64(stmt, idx, Int64(v))
            case let v as Double: sqlite3_bind_double(stmt, idx, v)
            case let v as String: sqlite3_bind_text(stmt, idx, v, -1, SQLITE_TRANSIENT)
            case let v as Data: _ = v.withUnsafeBytes { sqlite3_bind_blob(stmt, idx, $0.baseAddress, Int32(v.count), SQLITE_TRANSIENT) }
            default: sqlite3_bind_null(stmt, idx)
            }
        }
        return stmt
    }

    func run(_ sql: String, _ args: [Any?]) throws {
        let stmt = try prepare(sql, args)
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_DONE else { throw StoreError.sqlite(String(cString: sqlite3_errmsg(db))) }
    }

    func query<T>(_ sql: String, _ args: [Any?], _ map: (Row) throws -> T) throws -> [T] {
        let stmt = try prepare(sql, args)
        defer { sqlite3_finalize(stmt) }
        var out: [T] = []
        while true {
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_DONE { break }
            guard rc == SQLITE_ROW else { throw StoreError.sqlite(String(cString: sqlite3_errmsg(db))) }
            out.append(try map(Row(stmt: stmt)))
        }
        return out
    }

    struct Row {
        let stmt: OpaquePointer?
        func isNull(_ i: Int32) -> Bool { sqlite3_column_type(stmt, i) == SQLITE_NULL }
        func int64(_ i: Int32) -> Int64 { sqlite3_column_int64(stmt, i) }
        func double(_ i: Int32) -> Double { sqlite3_column_double(stmt, i) }
        func optDouble(_ i: Int32) -> Double? { isNull(i) ? nil : double(i) }
        func text(_ i: Int32) -> String { sqlite3_column_text(stmt, i).map { String(cString: $0) } ?? "" }
        func optText(_ i: Int32) -> String? { isNull(i) ? nil : text(i) }
        func date(_ i: Int32) -> Date? { isNull(i) ? nil : Date(timeIntervalSince1970: double(i)) }
        func blob(_ i: Int32) -> Data {
            guard let p = sqlite3_column_blob(stmt, i) else { return Data() }
            return Data(bytes: p, count: Int(sqlite3_column_bytes(stmt, i)))
        }
    }
}
