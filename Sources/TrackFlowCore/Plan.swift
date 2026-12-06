import Foundation
import SQLite3

/// Planning notes for a song: what it should be and what it is modelled on.
public struct ProjectPlan: Codable, Equatable, Sendable {
    public var concept = ""
    public var genre = ""
    public var bpm: Double?
    /// Accepted BPM values; anything outside is refused on input and ignored when read back.
    public static let bpmRange: ClosedRange<Double> = 20...999
    public var key = ""
    public var mood = ""
    public var references: [PlanReference] = []
    public init() {}
}

public struct PlanReference: Codable, Equatable, Sendable, Identifiable {
    public enum Kind: String, Codable, Sendable { case url, file }
    public var id = UUID()
    public var kind: Kind
    /// A URL, or an absolute path to a local audio file.
    public var value: String
    public var note: String
    public init(kind: Kind, value: String, note: String = "") { self.kind = kind; self.value = value; self.note = note }
}

/// One element the song needs (lyrics, vocal recording, artwork …). Can be turned into a task.
public struct PlanItem: Identifiable, Equatable, Sendable {
    public var id: Int64
    public var projectID: Int64
    public var title: String
    public var done: Bool
    public var taskID: Int64?
    public var position: Int
}

public enum PlanDefaults {
    public static func checklist(for kind: ProjectKind) -> [String] {
        switch kind {
        case .work: [L("コンセプトとリファレンスを決める", "Decide the concept and references"), L("作詞", "Write lyrics"), L("メロディとコード", "Melody and chords"), L("仮歌", "Guide vocal"), L("ボーカル録音", "Record vocals"), L("アレンジ", "Arrangement"), L("ミックス", "Mix"), L("マスタリング", "Mastering"), L("ジャケット・アートワーク", "Cover art"), L("配信登録", "Distribution setup")]
        case .demo: [L("コンセプトを決める", "Decide the concept"), L("リファレンスを選ぶ", "Pick references"), L("メロディとコード", "Melody and chords"), L("主要パートの打ち込み", "Program the main parts"), L("仮ミックス", "Rough mix"), L("書き出して共有", "Export and share")]
        case .idea: [L("ループかフレーズを録る", "Record a loop or phrase"), L("方向性をメモする", "Note the direction")]
        case .unclassified: [L("コンセプトを決める", "Decide the concept"), L("リファレンスを選ぶ", "Pick references")]
        }
    }
}

extension Store {
    public func plan(projectID: Int64) throws -> ProjectPlan? {
        try sync {
            try query("SELECT json FROM plans WHERE project_id=?", [projectID]) { $0.text(0) }.first
                .flatMap { try? JSONDecoder().decode(ProjectPlan.self, from: Data($0.utf8)) }
        }
    }

    public func savePlan(projectID: Int64, _ plan: ProjectPlan) throws {
        var plan = plan
        if let b = plan.bpm, !ProjectPlan.bpmRange.contains(b) { plan.bpm = nil }   // e.g. a typo of 1e300 in the BPM field
        let json = String(decoding: try JSONEncoder().encode(plan), as: UTF8.self)
        try sync { try run("INSERT INTO plans(project_id, json) VALUES(?,?) ON CONFLICT(project_id) DO UPDATE SET json=excluded.json", [projectID, json]) }
    }

    public func planItems(projectID: Int64) throws -> [PlanItem] {
        try sync {
            try query("SELECT id, project_id, title, done, task_id, position FROM plan_items WHERE project_id=? ORDER BY position, id", [projectID]) { r in
                PlanItem(id: r.int64(0), projectID: r.int64(1), title: r.text(2), done: r.int64(3) != 0,
                         taskID: r.isNull(4) ? nil : r.int64(4), position: Int(r.int64(5)))
            }
        }
    }

    @discardableResult
    public func addPlanItem(projectID: Int64, title: String) throws -> Int64 {
        try sync {
            let next = try query("SELECT COALESCE(MAX(position), -1) + 1 FROM plan_items WHERE project_id=?", [projectID]) { $0.int64(0) }.first ?? 0
            try run("INSERT INTO plan_items(project_id, title, position) VALUES(?,?,?)", [projectID, title, next])
            return sqlite3_last_insert_rowid(db)
        }
    }

    public func setPlanItemDone(_ id: Int64, _ done: Bool) throws {
        try sync {
            try run("UPDATE plan_items SET done=? WHERE id=?", [done ? 1 : 0, id])
            try run("UPDATE tasks SET done=?, done_at=? WHERE id=(SELECT task_id FROM plan_items WHERE id=?)",
                    [done ? 1 : 0, done ? Date().timeIntervalSince1970 : nil, id])
        }
    }

    public func renamePlanItem(_ id: Int64, _ title: String) throws {
        try sync { try run("UPDATE plan_items SET title=? WHERE id=?", [title, id]) }
    }

    public func deletePlanItem(_ id: Int64) throws {
        try sync { try run("DELETE FROM plan_items WHERE id=?", [id]) }
    }

    /// Creates a task from the item (stage of the project's latest snapshot) and links it; returns the task id.
    @discardableResult
    public func promotePlanItem(_ id: Int64) throws -> Int64 {
        guard let (projectID, title, existing) = try sync({
            try query("SELECT project_id, title, task_id FROM plan_items WHERE id=?", [id]) { ($0.int64(0), $0.text(1), $0.isNull(2) ? nil : $0.int64(2)) }.first
        }) else { throw StoreError.sqlite("plan item \(id) not found") }
        if let t = existing, try tasks(projectID: projectID).contains(where: { $0.id == t }) { return t }
        let score = try sync { try query("SELECT score FROM snapshots WHERE project_id=? ORDER BY taken_at DESC LIMIT 1", [projectID]) { $0.double(0) }.first } ?? 0
        let task = try addTask(projectID: projectID, title: title, stage: Stage.forScore(score), source: .manual)
        try sync { try run("UPDATE plan_items SET task_id=? WHERE id=?", [task, id]) }
        return task
    }
}
