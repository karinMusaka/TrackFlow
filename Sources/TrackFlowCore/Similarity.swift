import CryptoKit
import Foundation

// MARK: - 似ているアイデア (EmbeddingGemma 2 over the latest snapshot of each project)

public struct IdeaPair: Sendable, Equatable {
    public enum Level: Sendable, Equatable { case nearDuplicate, similar }
    public var a: Int64
    public var b: Int64
    public var similarity: Double
    public var level: Level
    /// Both sets at the same tempo (BPM), if they are.
    public var sameTempo: Double?
    public var sharedTrackNames: [String]
    public var sharedDevices: [String]
}

/// Pairs of projects whose latest saves look alike, so a duplicate idea can be merged or thrown away.
/// Thresholds come from the real library (2026-10-12, 120 pairs of centered vectors): median 0.01, p90 0.34;
/// the two pairs that are obviously the same idea scored 0.90 and 0.84, a family of riff sketches 0.60–0.69.
public enum SimilarIdeas {
    public static let nearDuplicate = 0.80
    public static let similar = 0.60

    public static func key(_ a: Int64, _ b: Int64) -> String { "\(min(a, b))-\(max(a, b))" }

    /// `latest`: project id → its latest snapshot; `vectors`: snapshot id → centered embedding.
    /// A pair is shown when at least one side is an unfinished idea / unclassified sketch (that's what gets thrown away).
    public static func pairs(projects: [Project], latest: [Int64: Snapshot], vectors: [Int64: [Float]], dismissed: Set<String>) -> [IdeaPair] {
        let usable = projects.filter { !$0.isArchivedAway && latest[$0.id].flatMap { vectors[$0.id] } != nil }
        func candidate(_ p: Project) -> Bool { [.idea, .unclassified].contains(p.kind) && p.status != .completed }
        var out: [IdeaPair] = []
        for i in usable.indices {
            for j in usable.indices where j > i {
                let p = usable[i], q = usable[j]
                guard candidate(p) || candidate(q), !dismissed.contains(key(p.id, q.id)),
                      let sp = latest[p.id], let sq = latest[q.id], let vp = vectors[sp.id], let vq = vectors[sq.id] else { continue }
                let c = VectorMath.cosine(vp, vq)
                guard c >= similar else { continue }
                out.append(IdeaPair(a: p.id, b: q.id, similarity: c, level: c >= nearDuplicate ? .nearDuplicate : .similar,
                                    sameTempo: abs(sp.metrics.tempo - sq.metrics.tempo) < 0.5 ? sp.metrics.tempo : nil,
                                    sharedTrackNames: shared(sp.metrics.trackNames.filter { !isDefaultName($0) }, sq.metrics.trackNames),
                                    sharedDevices: shared(Array(sp.metrics.devices.keys), Array(sq.metrics.devices.keys))))
            }
        }
        return out.sorted { $0.similarity > $1.similarity }
    }

    static func shared(_ a: [String], _ b: [String]) -> [String] {
        let other = Set(b.map { $0.lowercased() })
        var seen = Set<String>()
        return a.filter { other.contains($0.lowercased()) && seen.insert($0.lowercased()).inserted }.sorted()
    }

    /// Live's untouched names ("1-Audio", "2-MIDI", "A-Reverb") say nothing about the music.
    static func isDefaultName(_ s: String) -> Bool {
        s.range(of: #"^([0-9]+|[A-Z])[- ](Audio|MIDI|Reverb|Delay)$"#, options: [.regularExpression, .caseInsensitive]) != nil
    }
}

extension Store {
    public func dismissIdeaPair(_ a: Int64, _ b: Int64) throws {
        var keys = try dismissedIdeaPairs()
        keys.insert(SimilarIdeas.key(a, b))
        try setSetting("ideas.dismissed", keys.sorted().joined(separator: ","))
    }

    public func dismissedIdeaPairs() throws -> Set<String> {
        Set((try setting("ideas.dismissed") ?? "").split(separator: ",").map(String.init))
    }
}

// MARK: - 似た過去作 (EmbeddingGemma 2 over a text profile of each project)

/// One text per project in the same shape for every project, so a new project's plan (concept, genre, references)
/// can be compared with older projects' plans *and* what their sets contain (tempo, sections, track names).
public enum ProjectProfile {
    public static func text(project p: Project, plan: ProjectPlan?, metrics m: ALSMetrics?) -> String {
        var lines = ["Song: \(p.displayName)\(p.title == nil ? "" : " (\(p.name))"). Kind: \(p.kind.rawValue)."]
        if !p.tags.isEmpty { lines.append("Tags: \(p.tags.joined(separator: ", ")).") }
        if let plan {
            if !plan.concept.isEmpty { lines.append("Concept: \(plan.concept)") }
            let facts = [plan.genre.isEmpty ? nil : "genre \(plan.genre)", plan.mood.isEmpty ? nil : "mood \(plan.mood)",
                         plan.key.isEmpty ? nil : "key \(plan.key)", plan.bpm.flatMap { ProjectPlan.bpmRange.contains($0) ? "\(Int($0.rounded())) BPM" : nil }].compactMap { $0 }
            if !facts.isEmpty { lines.append("Plan: \(facts.joined(separator: ", ")).") }
            let refs = plan.references.map { r in [r.note, r.kind == .file ? URL(fileURLWithPath: r.value).deletingPathExtension().lastPathComponent : r.value]
                .filter { !$0.isEmpty }.joined(separator: " — ") }
            if !refs.isEmpty { lines.append("References: \(refs.joined(separator: "; ")).") }
        }
        if let m {
            var set = ["\(Int(m.tempo)) BPM"]
            if !m.locators.isEmpty { set.append("sections \(m.locators.joined(separator: ", "))") }
            let names = m.trackNames.filter { !SimilarIdeas.isDefaultName($0) }.prefix(30)
            if !names.isEmpty { set.append("tracks \(names.joined(separator: ", "))") }
            lines.append("Set: \(set.joined(separator: "; ")).")
        }
        return lines.joined(separator: "\n")
    }

    public static func hash(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
    }
}

public struct PastWork: Sendable, Equatable, Identifiable {
    public var id: Int64 { projectID }
    public var projectID: Int64
    public var similarity: Double
}

extension Store {
    func createProfileTable() throws {
        try sync {
            try run("""
            CREATE TABLE IF NOT EXISTS profile_embeddings(
              project_id INTEGER PRIMARY KEY REFERENCES projects(id) ON DELETE CASCADE,
              model TEXT NOT NULL, text_hash TEXT NOT NULL, vector BLOB NOT NULL)
            """, [])
        }
    }

    public func saveProfileEmbedding(projectID: Int64, model: String, textHash: String, vector: [Float]) throws {
        let blob = vector.withUnsafeBufferPointer { Data(buffer: $0) }
        try sync { try run("INSERT OR REPLACE INTO profile_embeddings(project_id, model, text_hash, vector) VALUES(?,?,?,?)", [projectID, model, textHash, blob]) }
    }

    /// The cached vector, only while the profile text it was made from is unchanged.
    public func profileEmbedding(projectID: Int64, model: String, textHash: String) throws -> [Float]? {
        try sync {
            try query("SELECT vector FROM profile_embeddings WHERE project_id=? AND model=? AND text_hash=?", [projectID, model, textHash]) {
                Self.floats($0.blob(0))
            }.first
        }
    }

    /// 「どういう曲にしたいか」 per project, for the sidebar tooltip.
    public func planConcepts() throws -> [Int64: String] {
        let rows = try sync { try query("SELECT project_id, json FROM plans", []) { ($0.int64(0), $0.text(1)) } }
        var out: [Int64: String] = [:]
        for (id, json) in rows {
            guard let plan = try? JSONDecoder().decode(ProjectPlan.self, from: Data(json.utf8)) else { continue }
            let c = plan.concept.trimmingCharacters(in: .whitespacesAndNewlines)
            if !c.isEmpty { out[id] = c }
        }
        return out
    }
}
