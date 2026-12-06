import Foundation
import Testing
@testable import TrackFlowCore

@Suite struct SimilarityTests {
    func store() throws -> Store {
        try Store(path: FileManager.default.temporaryDirectory.appendingPathComponent("tf-sim-\(UUID()).sqlite").path)
    }

    func project(_ id: Int64, _ name: String, kind: ProjectKind = .idea, status: ProjectStatus = .active) -> Project {
        var p = Project(id: id, path: "/r/\(name) Project", name: name, root: "/r", startDate: nil, deadline: nil,
                        status: status, targetSeconds: 180, createdAt: Date())
        p.kind = kind
        return p
    }

    func snapshot(_ id: Int64, project: Int64, tempo: Double, tracks: [String], devices: [String: Int]) -> Snapshot {
        var m = ALSMetrics()
        m.tempo = tempo; m.trackNames = tracks; m.devices = devices
        return Snapshot(id: id, projectID: project, filePath: "/x.als", takenAt: Date(), sha256: "s\(id)", source: .live,
                        metrics: m, score: 20, stage: .sketch)
    }

    @Test func pairsAreGradedAndExplained() {
        let projects = [project(1, "vocadeath01"), project(2, "vocametal01"), project(3, "beat01", kind: .unclassified), project(4, "Song", kind: .work)]
        let latest: [Int64: Snapshot] = [
            1: snapshot(11, project: 1, tempo: 180, tracks: ["Guitar L", "Guitar R", "Kick", "1-Audio"], devices: ["Amp": 2, "EQ Eight": 3]),
            2: snapshot(12, project: 2, tempo: 180, tracks: ["Guitar L", "Guitar R", "Bass", "1-Audio"], devices: ["Amp": 2, "Compressor": 1]),
            3: snapshot(13, project: 3, tempo: 90, tracks: ["Drums"], devices: [:]),
            4: snapshot(14, project: 4, tempo: 120, tracks: ["Vocal"], devices: [:]),
        ]
        let vectors: [Int64: [Float]] = [11: [1, 0, 0], 12: [0.95, 0.31, 0], 13: [0.45, 0.89, 0], 14: [0, 0, 1]]
        let pairs = SimilarIdeas.pairs(projects: projects, latest: latest, vectors: vectors, dismissed: [])
        #expect(pairs.count == 2)
        let top = pairs[0]
        #expect(Set([top.a, top.b]) == [1, 2])
        #expect(top.level == .nearDuplicate)
        #expect(top.sameTempo == 180)
        #expect(top.sharedTrackNames == ["Guitar L", "Guitar R"])   // Live's default "1-Audio" is not evidence
        #expect(top.sharedDevices == ["Amp"])
        #expect(pairs[1].level == .similar)
        #expect(Set([pairs[1].a, pairs[1].b]) == [2, 3])
    }

    @Test func finishedWorkAloneIsNotACandidateAndDismissedPairsStayHidden() {
        let projects = [project(1, "A", kind: .work), project(2, "B", kind: .work, status: .completed), project(3, "C")]
        let latest: [Int64: Snapshot] = [1: snapshot(11, project: 1, tempo: 120, tracks: [], devices: [:]),
                                         2: snapshot(12, project: 2, tempo: 120, tracks: [], devices: [:]),
                                         3: snapshot(13, project: 3, tempo: 120, tracks: [], devices: [:])]
        let v: [Int64: [Float]] = [11: [1, 0], 12: [1, 0.01], 13: [1, 0.02]]
        // A–B: two works → not an idea pair. A–C and B–C involve the idea C.
        let all = SimilarIdeas.pairs(projects: projects, latest: latest, vectors: v, dismissed: [])
        #expect(Set(all.map { SimilarIdeas.key($0.a, $0.b) }) == [SimilarIdeas.key(1, 3), SimilarIdeas.key(2, 3)])
        let shown = SimilarIdeas.pairs(projects: projects, latest: latest, vectors: v, dismissed: [SimilarIdeas.key(3, 1)])
        #expect(shown.map { SimilarIdeas.key($0.a, $0.b) } == [SimilarIdeas.key(2, 3)])
    }

    @Test func dismissedPairsPersist() throws {
        let s = try store()
        try s.dismissIdeaPair(5, 2)
        #expect(try s.dismissedIdeaPairs() == [SimilarIdeas.key(2, 5)])
    }

    @Test func profileTextCarriesPlanAndSet() {
        var p = project(1, "beat01", kind: .demo)
        p.title = "夜明けのビート"; p.tags = ["lofi"]
        var plan = ProjectPlan()
        plan.concept = "切ないローファイ"; plan.genre = "Lo-fi"; plan.bpm = 82; plan.key = "Am"
        plan.references = [PlanReference(kind: .url, value: "https://youtu.be/x", note: "ドラムの質感")]
        var m = ALSMetrics(); m.tempo = 82; m.trackNames = ["Rhodes", "1-MIDI"]; m.locators = ["Intro"]
        let t = ProjectProfile.text(project: p, plan: plan, metrics: m)
        for part in ["夜明けのビート", "beat01", "lofi", "切ないローファイ", "Lo-fi", "Am", "82", "ドラムの質感", "Rhodes", "Intro"] {
            #expect(t.contains(part), "missing \(part)")
        }
        #expect(!t.contains("1-MIDI"))
        // An empty project still has a usable (non-empty) profile.
        #expect(!ProjectProfile.text(project: project(2, "x"), plan: nil, metrics: nil).isEmpty)
    }

    @Test func profileEmbeddingsAreCachedByText() throws {
        let s = try store()
        let id = try s.upsertProject(path: "/r/a Project", name: "a", root: "/r")
        try s.saveProfileEmbedding(projectID: id, model: "m", textHash: "h1", vector: [1, 2])
        #expect(try s.profileEmbedding(projectID: id, model: "m", textHash: "h1") == [1, 2])
        #expect(try s.profileEmbedding(projectID: id, model: "m", textHash: "h2") == nil)   // text changed → re-embed
    }

    @Test func planConceptsForTheSidebar() throws {
        let s = try store()
        let a = try s.upsertProject(path: "/r/a Project", name: "a", root: "/r")
        let b = try s.upsertProject(path: "/r/b Project", name: "b", root: "/r")
        var plan = ProjectPlan(); plan.concept = "  サビで開ける  "
        try s.savePlan(projectID: a, plan)
        try s.savePlan(projectID: b, ProjectPlan())
        #expect(try s.planConcepts() == [a: "サビで開ける"])
    }
}
