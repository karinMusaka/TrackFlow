import Foundation
import SQLite3

public enum ToolError: Error, LocalizedError {
    case bad(String)
    public var errorDescription: String? { if case .bad(let m) = self { return m }; return nil }
}

/// Requests from outside (MCP) for operations a person must approve in the app.
public struct ExternalRequest: Identifiable, Equatable, Sendable {
    public enum Action: String, Sendable, CaseIterable { case calendarSync = "calendar_sync", organize, trash, collect }
    /// opened = the user opened the confirmation screen; whether they ran it is not tracked.
    public enum State: String, Sendable { case pending, opened, rejected }
    public var id: Int64
    public var action: Action
    public var projectID: Int64
    public var note: String
    public var createdAt: Date
    public var state: State
}

extension Store {
    func createExternalTables() throws {
        try exec("""
        CREATE TABLE IF NOT EXISTS external_requests(
          id INTEGER PRIMARY KEY, action TEXT NOT NULL, project_id INTEGER NOT NULL REFERENCES projects(id) ON DELETE CASCADE,
          note TEXT NOT NULL DEFAULT '', created_at REAL NOT NULL, state TEXT NOT NULL DEFAULT 'pending');
        CREATE TABLE IF NOT EXISTS schedule_cache(
          project_id INTEGER PRIMARY KEY REFERENCES projects(id) ON DELETE CASCADE, json TEXT NOT NULL, updated_at REAL NOT NULL);
        """)
    }

    @discardableResult
    public func addExternalRequest(_ action: ExternalRequest.Action, projectID: Int64, note: String) throws -> Int64 {
        try sync {
            try run("INSERT INTO external_requests(action, project_id, note, created_at) VALUES(?,?,?,?)",
                    [action.rawValue, projectID, note, Date().timeIntervalSince1970])
            return sqlite3_last_insert_rowid(db)
        }
    }

    public func externalRequests(state: ExternalRequest.State? = .pending) throws -> [ExternalRequest] {
        try sync {
            try query("SELECT id, action, project_id, note, created_at, state FROM external_requests" + (state == nil ? "" : " WHERE state=?") + " ORDER BY id",
                      state.map { [$0.rawValue] } ?? []) { r in
                ExternalRequest(id: r.int64(0), action: ExternalRequest.Action(rawValue: r.text(1)) ?? .organize, projectID: r.int64(2),
                                note: r.text(3), createdAt: r.date(4)!,
                                state: ExternalRequest.State(rawValue: r.text(5) == "approved" ? "opened" : r.text(5)) ?? .pending)
            }
        }
    }

    public func setExternalRequestState(_ id: Int64, _ state: ExternalRequest.State) throws {
        try sync { try run("UPDATE external_requests SET state=? WHERE id=?", [state.rawValue, id]) }
    }

    /// The app stores the schedule it computed with calendar events so outside readers see the same plan.
    public func saveScheduleCache(projectID: Int64, _ json: String) throws {
        try sync { try run("INSERT INTO schedule_cache(project_id, json, updated_at) VALUES(?,?,?) ON CONFLICT(project_id) DO UPDATE SET json=excluded.json, updated_at=excluded.updated_at",
                           [projectID, json, Date().timeIntervalSince1970]) }
    }

    public func scheduleCache(projectID: Int64) throws -> (json: String, updated: Date)? {
        try sync { try query("SELECT json, updated_at FROM schedule_cache WHERE project_id=?", [projectID]) { ($0.text(0), $0.date(1)!) }.first }
    }
}

/// The tool set exposed over MCP. Names/descriptions in English; values Japanese where they are labels.
public enum TrackFlowTools {
    static let iso: ISO8601DateFormatter = { let f = ISO8601DateFormatter(); f.timeZone = .current; f.formatOptions = [.withInternetDateTime]; return f }()
    static let ymd: DateFormatter = { let f = DateFormatter(); f.calendar = Calendar(identifier: .gregorian); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"; return f }()

    static func date(_ v: Any?) throws -> Date? {
        guard let s = v as? String, !s.isEmpty else { return nil }
        if let d = iso.date(from: s) ?? ymd.date(from: s) { return d }
        throw ToolError.bad(L("日付を読めません：\(s)（YYYY-MM-DD か ISO 8601 で指定してください）", "Could not read the date: \(s) (use YYYY-MM-DD or ISO 8601)"))
    }
    static func str(_ d: Date?) -> Any { d.map { ymd.string(from: $0) } ?? NSNull() }
    static func time(_ d: Date?) -> Any { d.map { iso.string(from: $0) } ?? NSNull() }

    static func int(_ v: Any?) -> Int64? {
        if let i = v as? Int { return Int64(i) }
        if let i = v as? Int64 { return i }
        if let d = v as? Double { return Int64(exactly: d) }   // nil for 1e300, NaN, 1.5 (never traps)
        if let s = v as? String { return Int64(s) }
        return nil
    }

    /// A day count kept within 1…366.
    static func days(_ v: Any?, default d: Int) -> Int { Int(min(366, max(1, int(v) ?? Int64(d)))) }

    static let audioExtensions: Set<String> = ["wav", "aif", "aiff", "mp3", "m4a", "flac", "ogg", "aac", "caf", "alac"]

    static func settings(_ store: Store) -> (weekdays: Set<Int>, planner: PlannerSettings, roots: [String]) {
        let w = Set(((try? store.setting("workWeekdays")) ?? nil)?.split(separator: ",").compactMap { Int($0) } ?? [])
        let p = ((try? store.setting("planner")) ?? nil).flatMap { try? JSONDecoder().decode(PlannerSettings.self, from: Data($0.utf8)) } ?? PlannerSettings()
        let r = ((try? store.setting("roots")) ?? nil).flatMap { try? JSONDecoder().decode([String].self, from: Data($0.utf8)) } ?? []
        return (w.isEmpty ? Set(1...7) : w, p, r)
    }

    /// `project_id` (number) or `project` (exact or unique partial name).
    static func project(_ args: [String: Any], _ store: Store) throws -> Project {
        let all = try store.projects()
        if let id = int(args["project_id"]) {
            guard let p = all.first(where: { $0.id == id }) else { throw ToolError.bad(L("project_id \(id) のプロジェクトはありません", "No project with project_id \(id)")) }
            return p
        }
        if let name = args["project"] as? String, !name.isEmpty {
            if let p = all.first(where: { $0.name == name }) { return p }
            let titled = all.filter { $0.title == name }
            if titled.count == 1 { return titled[0] }
            if titled.count > 1 {
                throw ToolError.bad(L("曲名「\(name)」のプロジェクトが複数あります：", "Multiple projects have the song title \"\(name)\": ") + titled.map { "\($0.name)(id \($0.id))" }.joined(separator: L("、", ", ")) + L("。project_id で指定してください", ". Specify it with project_id"))
            }
            let hits = all.filter { $0.name.localizedCaseInsensitiveContains(name) || ($0.title?.localizedCaseInsensitiveContains(name) ?? false) }
            if hits.count == 1 { return hits[0] }
            throw ToolError.bad(hits.isEmpty ? L("「\(name)」に一致するプロジェクトはありません", "No project matches \"\(name)\"") :
                                L("「\(name)」に一致するプロジェクトが複数あります：", "Multiple projects match \"\(name)\": ") + hits.map { "\($0.name)(id \($0.id))" }.joined(separator: L("、", ", ")))
        }
        throw ToolError.bad(L("project_id か project（名前）を指定してください", "Specify project_id or project (name)"))
    }

    static func analysis(_ p: Project, _ store: Store) throws -> ProjectAnalysis {
        let s = settings(store)
        return try Analyzer.analyze(store: store, project: p, workWeekdays: s.weekdays, settings: s.planner)
    }

    static func summary(_ a: ProjectAnalysis) -> [String: Any] {
        let p = a.project
        return ["id": p.id, "name": p.name, "title": p.title ?? NSNull(), "kind": p.kind.rawValue, "kind_label": p.kind.label, "status": p.status.rawValue,
                "status_label": p.status.label, "score": (a.pace.currentScore * 10).rounded() / 10,
                "stage": a.breakdown?.stage.rawValue ?? NSNull(), "stage_label": a.breakdown?.stage.label ?? "—",
                "pace": a.pace.status.rawValue, "pace_label": a.pace.status.label,
                "probability_on_time": a.pace.probabilityOnTime.map { ($0 * 100).rounded() / 100 } ?? NSNull(),
                "deadline": str(p.deadline), "start_date": str(a.pace.startDate), "start_source": a.startSource?.rawValue ?? NSNull(),
                "tags": p.tags, "last_activity": time(a.lastActivity), "path": p.path]
    }

    static func changed() { ChangeNotice.post() }

    static func schema(_ props: [String: Any], required: [String] = []) -> [String: Any] {
        var s: [String: Any] = ["type": "object", "properties": props, "additionalProperties": false]
        if !required.isEmpty { s["required"] = required }
        return s
    }
    static let projectRef: [String: Any] = [
        "project_id": ["type": "integer", "description": "Project id from list_projects"],
        "project": ["type": "string", "description": "Project name (exact, or a unique partial match) when project_id is unknown"],
    ]
    static func withProject(_ more: [String: Any]) -> [String: Any] { projectRef.merging(more) { a, _ in a } }

    public static func make(store: Store, now: @escaping () -> Date = Date.init) -> [MCPServer.Tool] {
        var tools: [MCPServer.Tool] = []
        func add(_ name: String, _ desc: String, _ schema: [String: Any], _ h: @escaping ([String: Any]) throws -> Any) {
            tools.append(MCPServer.Tool(name: name, description: desc, inputSchema: schema, handler: h))
        }

        // MARK: Read

        add("list_projects", "List Ableton Live projects with progress score (0-100), stage, pace status (ahead/onTrack/behind) and deadline.",
            schema(["status": ["type": "string", "enum": ["active", "completed", "archived", "all"], "description": "Default active"],
                    "kind": ["type": "string", "enum": ProjectKind.allCases.map(\.rawValue)]])) { args in
            let status = args["status"] as? String ?? "active"
            let kind = (args["kind"] as? String).flatMap(ProjectKind.init(rawValue:))
            let ps = try store.projects().filter { (status == "all" || $0.status.rawValue == status) && (kind == nil || $0.kind == kind) }
            return ["projects": try ps.map { summary(try analysis($0, store)) }]
        }

        add("get_project", "Full detail of one project: progress, pace, plan (concept, references), checklist, open tasks, tracked work time, next work sessions.",
            schema(projectRef)) { args in
            let p = try project(args, store)
            let a = try analysis(p, store)
            var d = summary(a)
            let plan = try store.plan(projectID: p.id) ?? ProjectPlan()
            d["plan"] = ["concept": plan.concept, "genre": plan.genre, "bpm": plan.bpm ?? NSNull(), "key": plan.key, "mood": plan.mood,
                         "references": plan.references.map { ["kind": $0.kind.rawValue, "value": $0.value, "note": $0.note] }]
            d["checklist"] = try store.planItems(projectID: p.id).map { ["id": $0.id, "title": $0.title, "done": $0.done, "task_id": $0.taskID ?? NSNull()] }
            d["tasks"] = a.tasks.filter { !$0.done }.map { ["id": $0.id, "title": $0.title, "stage": $0.stage.rawValue, "minutes": $0.minutes] }
            d["tracked_minutes"] = a.trackedMinutes
            d["projected_finish_p50"] = str(a.pace.projectedFinishP50)
            d["projected_finish_p90"] = str(a.pace.projectedFinishP90)
            d["target_length_seconds"] = p.targetSeconds
            return d
        }

        add("get_schedule", "Planned work sessions for a project. Uses the schedule the TrackFlow app computed with the user's calendars when available.",
            schema(withProject(["days": ["type": "integer", "description": "How many days ahead (default 14)"]]))) { args in
            let p = try project(args, store)
            let days = days(args["days"], default: 14)
            let limit = now().addingTimeInterval(Double(days) * 86400)
            if let cache = try store.scheduleCache(projectID: p.id),
               let obj = try? JSONSerialization.jsonObject(with: Data(cache.json.utf8)) as? [String: Any] {
                var o = obj
                if let s = o["sessions"] as? [[String: Any]] {
                    // The cache lives until the app recomputes; leave out sessions that already ended.
                    let t = now()
                    o["sessions"] = s.filter {
                        let start = ($0["start"] as? String).flatMap { iso.date(from: $0) } ?? .distantFuture
                        let end = ($0["end"] as? String).flatMap { iso.date(from: $0) } ?? start
                        return start <= limit && end > t
                    }
                }
                o["source"] = "app (calendar-aware), updated \(iso.string(from: cache.updated))"
                return o
            }
            let a = try analysis(p, store)
            return ["project": p.name, "source": "computed without calendar events (open the TrackFlow app to include them)",
                    "feasible": a.planner.feasible,
                    "sessions": a.planner.sessions.filter { $0.start <= limit && $0.end > now() }.map {
                        ["start": iso.string(from: $0.start), "end": iso.string(from: $0.end), "minutes": $0.minutes, "stage": $0.stage.rawValue,
                         "target_score": $0.targetScore]
                    }]
        }

        add("get_report", "Progress report for a project (status, pace, next steps, schedule adjustment) plus the raw measurement facts. Write prose for the user from these; never change the numbers.",
            schema(projectRef)) { args in
            let p = try project(args, store)
            let a = try analysis(p, store)
            if let cache = try store.scheduleCache(projectID: p.id),
               let obj = try? JSONSerialization.jsonObject(with: Data(cache.json.utf8)) as? [String: Any], let report = obj["report"] as? String {
                return ["project": p.name, "report": report, "facts": ReportPrompt.facts(a),
                        "source": "app (calendar-aware, shared schedule), updated \(iso.string(from: cache.updated))"]
            }
            return ["project": p.name, "report": ProgressReport.build(a), "facts": ReportPrompt.facts(a),
                    "source": "computed without calendar events or other projects (open the TrackFlow app to include them)"]
        }

        add("get_work_log", "Tracked work time (automatic Live tracking, pomodoro and manual) for the last N days, per day and per project.",
            schema(["days": ["type": "integer", "description": "Default 7"]])) { args in
            let days = days(args["days"], default: 7)
            let to = now(), from = to.addingTimeInterval(-Double(days) * 86400)
            let recs = try store.workRecords(from: from, to: to)
            let names = Dictionary(uniqueKeysWithValues: try store.projects().map { ($0.id, $0.name) })
            return ["total_minutes": WorkStats.minutes(recs),
                    "by_day": WorkStats.minutesByWorkDay(recs, calendar: .current).sorted { $0.key < $1.key }.map { ["day": ymd.string(from: $0.key), "minutes": $0.value] },
                    "by_project": WorkStats.minutesByProject(recs).map { ["project_id": $0.key, "name": names[$0.key] ?? "?", "minutes": $0.value] },
                    "unassigned_minutes": WorkStats.minutes(recs.filter { $0.projectID == nil })]
        }

        add("list_templates", "Ableton Live templates available for create_project.", schema([:])) { _ in
            ["templates": ProjectCreator.templates().map { ["name": $0.name, "group": $0.group] },
             "roots": settings(store).roots.filter { !Organizer.isCloud($0) }]
        }

        add("get_timer", "Current pomodoro timer state.", schema([:])) { _ in
            var s = try store.pomodoro()
            let c = try store.pomodoroConfig()
            _ = s.advance(to: now(), config: c)   // report the phase it is really in (nothing is recorded here)
            return ["phase": s.phase.rawValue, "paused": s.pausedAt != nil, "remaining_seconds": s.remaining(at: now(), config: c),
                    "project_id": s.projectID ?? NSNull(), "completed_work": s.completedWork]
        }

        // MARK: Write (direct)

        add("create_project", "Create a new project folder <root>/<Kind>/<year>/<name> Project with a Live set copied from a template, purpose (kind) and deadline.",
            schema(["name": ["type": "string"], "kind": ["type": "string", "enum": ProjectKind.allCases.map(\.rawValue), "description": "work=作品, demo=デモ, idea=アイデア"],
                    "deadline": ["type": "string", "description": "YYYY-MM-DD"],
                    "template": ["type": "string", "description": "Template name from list_templates; omit for the first one, or \"none\" for folder only"],
                    "root": ["type": "string", "description": "One of the roots from list_templates; default the first"]], required: ["name", "kind"])) { args in
            let s = settings(store)
            let roots = s.roots.filter { !Organizer.isCloud($0) }
            guard !roots.isEmpty else { throw ToolError.bad(L("ローカルの追跡フォルダがありません。TrackFlow の設定で追加してください", "There are no local tracked folders. Add one in TrackFlow Settings")) }
            let root = args["root"] as? String ?? roots[0]
            guard roots.contains(root) else { throw ToolError.bad(L("root は追跡フォルダから選んでください：\(roots.joined(separator: "、"))", "Choose root from the tracked folders: \(roots.joined(separator: ", "))")) }
            guard let kind = (args["kind"] as? String).flatMap(ProjectKind.init(rawValue:)) else { throw ToolError.bad(L("kind が不正です", "Invalid kind")) }
            let templates = ProjectCreator.templates()
            var template: String?
            switch args["template"] as? String {
            case "none": template = nil
            case nil, "": template = templates.first?.path
            case let name?:
                guard let t = templates.first(where: { $0.name == name }) else { throw ToolError.bad(L("テンプレート「\(name)」はありません（list_templates を参照）", "No template \"\(name)\" (see list_templates)")) }
                template = t.path
            }
            let id = try ProjectCreator.create(NewProjectRequest(name: args["name"] as? String ?? "", kind: kind, deadline: try date(args["deadline"]),
                                                                 root: root, template: template, now: now()), store: store)
            changed()
            let p = try store.projects().first { $0.id == id }!
            return ["created": true, "project_id": id, "path": p.path, "checklist": try store.planItems(projectID: id).map(\.title)]
        }

        add("update_project", "Change the song title, kind, status, deadline, start date, target length or tags of a project. The song title is separate from the folder (project) name, which never changes.",
            schema(withProject(["title": ["type": "string", "description": "Song title; empty string clears it"],
                                "kind": ["type": "string", "enum": ProjectKind.allCases.map(\.rawValue)],
                                "status": ["type": "string", "enum": ProjectStatus.allCases.map(\.rawValue)],
                                "deadline": ["type": "string", "description": "YYYY-MM-DD, or \"none\" to clear"],
                                "start_date": ["type": "string", "description": "YYYY-MM-DD"],
                                "target_length_seconds": ["type": "number"],
                                "add_tags": ["type": "array", "items": ["type": "string"]],
                                "remove_tags": ["type": "array", "items": ["type": "string"]]]))) { args in
            let p = try project(args, store)
            // Validate everything before writing anything.
            let kind = try (args["kind"] as? String).map { k -> ProjectKind in guard let v = ProjectKind(rawValue: k) else { throw ToolError.bad(L("kind が不正です", "Invalid kind")) }; return v }
            let status = try (args["status"] as? String).map { k -> ProjectStatus in guard let v = ProjectStatus(rawValue: k) else { throw ToolError.bad(L("status が不正です", "Invalid status")) }; return v }
            var deadline: Date??
            if let d = args["deadline"] as? String {
                if d == "none" { deadline = .some(nil) } else {
                    guard let v = try date(d) else { throw ToolError.bad(L("deadline は YYYY-MM-DD か \"none\" で指定してください", "Specify deadline as YYYY-MM-DD or \"none\"")) }
                    deadline = .some(v)
                }
            }
            let start = try date(args["start_date"])
            let target = (args["target_length_seconds"] as? Double).map { min(900, max(30, $0)) }
            let addTags = (args["add_tags"] as? [String] ?? []).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty && $0.count <= 40 }
            let removeTags = args["remove_tags"] as? [String] ?? []
            if let v = args["title"] as? String { try store.setTitle(projectID: p.id, v) }
            if let v = kind { try store.setKind(projectID: p.id, v) }
            if let v = status { try store.setStatus(projectID: p.id, v) }
            if let v = deadline { try store.setDeadline(projectID: p.id, v) }
            if let v = start { try store.setStartDate(projectID: p.id, v) }
            if let v = target {
                try store.setTargetSeconds(projectID: p.id, v)
                try Ingestor.rescore(store: store, projectID: p.id, targetSeconds: v)   // scores depend on the target length
            }
            for t in addTags { try store.addTag(projectID: p.id, t) }
            for t in removeTags { try store.removeTag(projectID: p.id, t) }
            changed()
            return summary(try analysis(try project(["project_id": p.id], store), store))
        }

        add("update_plan", "Edit the song plan: concept (what kind of song), genre, bpm, key, mood, and add/remove references (URLs or local audio file paths).",
            schema(withProject(["concept": ["type": "string"], "genre": ["type": "string"], "bpm": ["type": "number"], "key": ["type": "string"], "mood": ["type": "string"],
                                "add_references": ["type": "array", "items": ["type": "object", "properties": ["value": ["type": "string", "description": "http(s) URL or absolute path to an audio file"], "note": ["type": "string"]], "required": ["value"]]],
                                "remove_references": ["type": "array", "items": ["type": "string"], "description": "Values to remove"]]))) { args in
            let p = try project(args, store)
            var plan = try store.plan(projectID: p.id) ?? ProjectPlan()
            if let v = args["concept"] as? String { plan.concept = v }
            if let v = args["genre"] as? String { plan.genre = v }
            if let v = (args["bpm"] as? Double) ?? (args["bpm"] as? Int).map(Double.init) {
                guard ProjectPlan.bpmRange.contains(v) else { throw ToolError.bad(L("bpm は \(Int(ProjectPlan.bpmRange.lowerBound))〜\(Int(ProjectPlan.bpmRange.upperBound)) で指定してください", "Specify bpm between \(Int(ProjectPlan.bpmRange.lowerBound)) and \(Int(ProjectPlan.bpmRange.upperBound))")) }
                plan.bpm = v
            }
            if let v = args["key"] as? String { plan.key = v }
            if let v = args["mood"] as? String { plan.mood = v }
            for r in args["add_references"] as? [[String: Any]] ?? [] {
                guard let v = r["value"] as? String, !v.isEmpty else { continue }
                let isURL = v.hasPrefix("http://") || v.hasPrefix("https://")
                if !isURL {
                    let u = URL(fileURLWithPath: v)
                    guard v.hasPrefix("/"), audioExtensions.contains(u.pathExtension.lowercased()), FileManager.default.fileExists(atPath: v) else {
                        throw ToolError.bad(L("リファレンスは http(s) の URL か、手元にある音声ファイルの絶対パスで指定してください：\(v)", "Specify a reference as an http(s) URL or the absolute path of a local audio file: \(v)"))
                    }
                }
                plan.references.append(PlanReference(kind: isURL ? .url : .file, value: v, note: r["note"] as? String ?? ""))
            }
            let remove = Set(args["remove_references"] as? [String] ?? [])
            plan.references.removeAll { remove.contains($0.value) }
            try store.savePlan(projectID: p.id, plan)
            changed()
            return ["saved": true, "references": plan.references.count]
        }

        add("edit_checklist", "Add, check off, rename, delete, or turn into a task the items of a project's required-elements checklist.",
            schema(withProject(["add": ["type": "array", "items": ["type": "string"]],
                                "done": ["type": "array", "items": ["type": "integer"], "description": "Item ids to mark done"],
                                "undone": ["type": "array", "items": ["type": "integer"]],
                                "delete": ["type": "array", "items": ["type": "integer"]],
                                "to_task": ["type": "array", "items": ["type": "integer"], "description": "Item ids to turn into tasks"]]))) { args in
            let p = try project(args, store)
            let own = Set(try store.planItems(projectID: p.id).map(\.id))
            func ids(_ k: String) throws -> [Int64] {
                let xs = (args[k] as? [Any] ?? []).compactMap(int)
                guard xs.allSatisfy(own.contains) else { throw ToolError.bad(L("このプロジェクトの項目ではない id があります（\(k)）", "Some ids are not items of this project (\(k))")) }
                return xs
            }
            let done = try ids("done"), undone = try ids("undone"), toTask = try ids("to_task"), delete = try ids("delete")
            let add = (args["add"] as? [String] ?? []).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            guard add.allSatisfy({ $0.count <= 100 }) else { throw ToolError.bad(L("項目名は100文字以内にしてください", "Item names must be 100 characters or fewer")) }
            for t in add { try store.addPlanItem(projectID: p.id, title: t) }
            for i in done { try store.setPlanItemDone(i, true) }
            for i in undone { try store.setPlanItemDone(i, false) }
            for i in toTask { try store.promotePlanItem(i) }
            for i in delete { try store.deletePlanItem(i) }
            changed()
            return ["checklist": try store.planItems(projectID: p.id).map { ["id": $0.id, "title": $0.title, "done": $0.done, "task_id": $0.taskID ?? NSNull()] }]
        }

        add("add_task", "Add a task to a project.",
            schema(withProject(["title": ["type": "string"], "stage": ["type": "string", "enum": Stage.allCases.map(\.rawValue), "description": "Default: the project's current stage"],
                                "estimate_minutes": ["type": "integer"]]), required: ["title"])) { args in
            let p = try project(args, store)
            guard let title = (args["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty else { throw ToolError.bad(L("title が空です", "title is empty")) }
            let stage = try (args["stage"] as? String).map { s -> Stage in guard let v = Stage(rawValue: s) else { throw ToolError.bad(L("stage が不正です", "Invalid stage")) }; return v }
                ?? Stage.forScore(try analysis(p, store).pace.currentScore)
            let id = try store.addTask(projectID: p.id, title: title, stage: stage, source: .manual)
            if let m = int(args["estimate_minutes"]) { try store.setTaskEstimate(id, minutes: min(1440, max(5, Int(m)))) }
            changed()
            return ["task_id": id, "stage": stage.rawValue]
        }

        add("set_task_done", "Mark tasks done or not done.",
            schema(["task_ids": ["type": "array", "items": ["type": "integer"]], "done": ["type": "boolean", "description": "Default true"]], required: ["task_ids"])) { args in
            let ids = (args["task_ids"] as? [Any] ?? []).compactMap(int)
            let known = Set(try store.allTasks().map(\.id))
            guard !ids.isEmpty, ids.allSatisfy(known.contains) else { throw ToolError.bad(L("存在しない task_id があります", "Some task_ids do not exist")) }
            for i in ids { try store.setTaskDone(i, args["done"] as? Bool ?? true) }
            changed()
            return ["updated": ids.count]
        }

        add("pomodoro", "Control the pomodoro timer shown in the TrackFlow menu bar: start (optionally for a project), pause, resume or stop. Completed work is recorded.",
            schema(withProject(["action": ["type": "string", "enum": ["start", "pause", "resume", "stop"]]]), required: ["action"])) { args in
            // Validate before touching anything.
            guard let action = args["action"] as? String, ["start", "pause", "resume", "stop"].contains(action) else {
                throw ToolError.bad(L("action は start / pause / resume / stop のいずれかです", "action must be one of start / pause / resume / stop"))
            }
            let pid: Int64? = action == "start" && (args["project_id"] != nil || args["project"] != nil) ? try project(args, store).id : nil
            let c = try store.pomodoroConfig()
            let t = now()
            // The app saves the same state; compare-and-swap and retry on a concurrent change.
            for _ in 0..<5 {
                var s = try store.pomodoro()
                let base = s.revision
                var finished: [(DateInterval, Int64?, Int64?)] = s.advance(to: t, config: c).map { ($0, s.projectID, s.taskID) }
                switch action {
                case "start":
                    finished += s.stop(at: t).map { ($0, s.projectID, s.taskID) }
                    s.start(projectID: pid, taskID: nil, now: t, config: c)
                    s.markSeen(t)   // without it, an app opened hours later would count every elapsed phase as work
                case "pause": s.pause(at: t)
                case "resume": s.resume(at: t); s.markSeen(t)
                default: finished += s.stop(at: t).map { ($0, s.projectID, s.taskID) }
                }
                guard try store.savePomodoro(s, expecting: base) else { continue }
                for (i, p, task) in finished where i.duration >= 60 {
                    try store.addWorkRecord(projectID: p, taskID: task, start: i.start, end: i.end, source: .pomodoro)
                }
                changed()
                return ["phase": s.phase.rawValue, "paused": s.pausedAt != nil, "remaining_seconds": s.remaining(at: t, config: c), "project_id": s.projectID ?? NSNull()]
            }
            throw ToolError.bad(L("タイマーが同時に更新されたため、操作できませんでした。もう一度試してください", "The timer was updated at the same time, so the action could not be performed. Please try again"))
        }

        add("log_work", "Record work time done outside the automatic tracker.",
            schema(withProject(["start": ["type": "string", "description": "ISO 8601"], "end": ["type": "string", "description": "ISO 8601"]]), required: ["start", "end"])) { args in
            let p = try project(args, store)
            guard let s = try date(args["start"]), let e = try date(args["end"]), e > s else { throw ToolError.bad(L("start < end の日時を指定してください", "Specify dates with start < end")) }
            guard e.timeIntervalSince(s) <= 16 * 3600, e <= now().addingTimeInterval(60) else { throw ToolError.bad(L("16時間以内の過去の記録だけ追加できます", "Only past records of 16 hours or less can be added")) }
            let id = try store.addWorkRecord(projectID: p.id, taskID: nil, start: s, end: e, source: .manual)
            changed()
            return ["record_id": id, "minutes": Int(e.timeIntervalSince(s) / 60)]
        }

        // MARK: Requests needing approval in the app

        add("request_action", "Ask the user to approve, in the TrackFlow app, an operation that writes to their calendar or moves/deletes files: calendar_sync (register planned sessions in the calendar), organize (move the project folder into the kind/year layout), trash (move the project to the Trash), collect (copy external samples into the project). Nothing happens until the user approves.",
            schema(withProject(["action": ["type": "string", "enum": ExternalRequest.Action.allCases.map(\.rawValue)], "note": ["type": "string", "description": "Why, shown to the user"]]), required: ["action"])) { args in
            let p = try project(args, store)
            guard let a = (args["action"] as? String).flatMap(ExternalRequest.Action.init(rawValue:)) else { throw ToolError.bad(L("action が不正です", "Invalid action")) }
            if let same = try store.externalRequests().first(where: { $0.action == a && $0.projectID == p.id }) {
                return ["request_id": same.id, "state": "pending", "message": L("同じ依頼がすでに確認待ちです。", "The same request is already awaiting confirmation.")]
            }
            guard try store.externalRequests().count < 50 else { throw ToolError.bad(L("確認待ちの依頼が多すぎます。アプリで整理してもらってください", "Too many requests are awaiting confirmation. Ask the user to clear them in the app")) }
            let id = try store.addExternalRequest(a, projectID: p.id, note: String((args["note"] as? String ?? "").prefix(500)))
            changed()
            return ["request_id": id, "state": "pending", "message": L("TrackFlow アプリに確認を表示しました。実行はユーザーが承認したときだけです。", "A confirmation was shown in the TrackFlow app. It runs only if the user approves.")]
        }

        add("list_requests", "Status of operations requested with request_action: pending (not looked at yet), opened (the user opened the confirmation screen; they decide there), rejected.", schema([:])) { _ in
            ["requests": try store.externalRequests(state: nil).suffix(30).map { ["id": $0.id, "action": $0.action.rawValue, "project_id": $0.projectID, "state": $0.state.rawValue, "note": $0.note] }]
        }

        return tools
    }
}
