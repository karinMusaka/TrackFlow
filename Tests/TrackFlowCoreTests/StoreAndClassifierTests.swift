import Foundation
import SQLite3
import Testing
@testable import TrackFlowCore

@Suite struct StoreTests {
    func tempStore() throws -> Store {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("tf-\(UUID().uuidString).sqlite")
        return try Store(path: url.path)
    }

    @Test func projectAndSnapshotRoundTrip() throws {
        let s = try tempStore()
        let pid = try s.upsertProject(path: "/x/Song Project", name: "Song", root: "/x")
        #expect(try s.upsertProject(path: "/x/Song Project", name: "Song", root: "/x") == pid)
        var m = ALSMetrics(); m.tempo = 140; m.trackNames = ["Kick"]
        let inserted = try s.insertSnapshot(projectID: pid, filePath: "/x/Song Project/Song.als", takenAt: Fixtures.day("2026-10-01"),
                                            sha256: "abc", source: .live, metrics: m, score: 12.5, stage: .sketch)
        #expect(inserted != nil)
        let dup = try s.insertSnapshot(projectID: pid, filePath: "/x/b.als", takenAt: Fixtures.day("2026-10-02"),
                                       sha256: "abc", source: .backup, metrics: m, score: 12.5, stage: .sketch)
        #expect(dup == nil)
        let snaps = try s.snapshots(projectID: pid)
        #expect(snaps.count == 1)
        #expect(snaps[0].metrics.tempo == 140)
        #expect(snaps[0].score == 12.5)
    }

    @Test func projectSettings() throws {
        let s = try tempStore()
        let pid = try s.upsertProject(path: "/x/A Project", name: "A", root: "/x")
        try s.setDeadline(projectID: pid, Fixtures.day("2026-11-01"))
        try s.setStatus(projectID: pid, .completed)
        let p = try s.projects().first!
        #expect(p.deadline == Fixtures.day("2026-11-01"))
        #expect(p.status == .completed)
        try s.setDeadline(projectID: pid, nil)
        #expect(try s.projects().first!.deadline == nil)
    }

    @Test func tasksCRUD() throws {
        let s = try tempStore()
        let pid = try s.upsertProject(path: "/x/A Project", name: "A", root: "/x")
        let t = try s.addTask(projectID: pid, title: "EQ", stage: .mix, source: .manual)
        try s.setTaskDone(t, true)
        let tasks = try s.tasks(projectID: pid)
        #expect(tasks.count == 1 && tasks[0].done && tasks[0].stage == .mix)
        try s.deleteTask(t)
        #expect(try s.tasks(projectID: pid).isEmpty)
    }

    @Test func embeddingsRoundTrip() throws {
        let s = try tempStore()
        let pid = try s.upsertProject(path: "/x/A Project", name: "A", root: "/x")
        let sid = try s.insertSnapshot(projectID: pid, filePath: "/a.als", takenAt: Date(), sha256: "1", source: .live,
                                       metrics: ALSMetrics(), score: 0, stage: .sketch)!
        try s.saveEmbedding(snapshotID: sid, model: "m", vector: [0.5, -1, 2])
        #expect(try s.embedding(snapshotID: sid) == [0.5, -1, 2])
        #expect(try s.snapshotsMissingEmbedding(model: "m").isEmpty)
        #expect(try s.snapshotsMissingEmbedding(model: "other").count == 1)
    }

    @Test func fileIndexSkipsUnchanged() throws {
        let s = try tempStore()
        try s.recordFile(path: "/a.als", mtime: 100, size: 5, sha256: "h")
        #expect(try s.indexedFile(path: "/a.als", mtime: 100, size: 5) == "h")
        #expect(try s.indexedFile(path: "/a.als", mtime: 101, size: 5) == nil)
    }
}

@Suite struct ClassifierTests {
    @Test func cosine() {
        #expect(abs(VectorMath.cosine([1, 0], [1, 0]) - 1) < 1e-6)
        #expect(abs(VectorMath.cosine([1, 0], [0, 1])) < 1e-6)
    }

    @Test func picksNearestPrototypeAndExemplars() {
        let protos: [Stage: [Float]] = [.sketch: [1, 0, 0, 0], .arrange: [0, 1, 0, 0], .mix: [0, 0, 1, 0], .master: [0, 0, 0, 1]]
        let r = StageClassifier.classify(vector: [0.1, 0.2, 0.9, 0.1], prototypes: protos, exemplars: [])
        #expect(r.stage == .mix)
        #expect(r.confidence > 0.25)
        // Exemplars labelled by the user outweigh a weak prototype match.
        let ex: [(Stage, [Float])] = [(.master, [0.1, 0.2, 0.85, 0.15]), (.master, [0.1, 0.25, 0.9, 0.1]), (.master, [0.1, 0.2, 0.88, 0.12])]
        let r2 = StageClassifier.classify(vector: [0.1, 0.2, 0.9, 0.1], prototypes: protos, exemplars: ex)
        #expect(r2.stage == .master)
    }

    @Test func summaryMentionsKeyFacts() {
        var m = ALSMetrics(); m.tempo = 128; m.audioTracks = 3; m.mainTrackDevices = ["Limiter"]; m.devices = ["Eq8": 2]
        m.arrangementEndBeats = 256; m.trackNames = ["Kick", "Vox"]
        let s = SnapshotSummarizer.summary(m)
        #expect(s.contains("Limiter"))
        #expect(s.contains("Kick"))
        #expect(s.contains("2:00"))
    }
}

@Suite struct VectorMathTests {
    @Test func centeringRemovesCommonComponent() {
        let vs: [[Float]] = [[10, 1], [10, -1]]
        let m = VectorMath.mean(vs)
        #expect(m == [10, 0])
        #expect(VectorMath.cosine(vs[0], vs[1]) > 0.97)
        #expect(VectorMath.cosine(VectorMath.center(vs[0], m), VectorMath.center(vs[1], m)) < -0.99)
    }
}

@Suite struct KindAndTagTests {
    func tempStore() throws -> Store {
        try Store(path: FileManager.default.temporaryDirectory.appendingPathComponent("tf-\(UUID().uuidString).sqlite").path)
    }

    @Test func kindDefaultsToUnclassifiedAndPersists() throws {
        let s = try tempStore()
        let pid = try s.upsertProject(path: "/x/A Project", name: "A", root: "/x")
        #expect(try s.projects()[0].kind == .unclassified)
        try s.setKind(projectID: pid, .work)
        #expect(try s.projects()[0].kind == .work)
    }

    @Test func tagsAreTrimmedDeduplicatedAndSorted() throws {
        let s = try tempStore()
        let pid = try s.upsertProject(path: "/x/A Project", name: "A", root: "/x")
        try s.addTag(projectID: pid, " ボカロ ")
        try s.addTag(projectID: pid, "ボカロ")
        try s.addTag(projectID: pid, "依頼")
        try s.addTag(projectID: pid, "  ")
        #expect(try s.projects()[0].tags == ["ボカロ", "依頼"])
        try s.removeTag(projectID: pid, "ボカロ")
        #expect(try s.projects()[0].tags == ["依頼"])
        #expect(try s.allTags() == ["依頼"])
    }

    @Test func migratesDatabaseWithoutKindColumn() throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("tf-old-\(UUID().uuidString).sqlite").path
        var db: OpaquePointer?
        sqlite3_open(path, &db)
        sqlite3_exec(db, """
        CREATE TABLE projects(id INTEGER PRIMARY KEY, path TEXT UNIQUE NOT NULL, name TEXT NOT NULL, root TEXT NOT NULL,
          start_date REAL, deadline REAL, status TEXT NOT NULL DEFAULT 'active', target_seconds REAL NOT NULL DEFAULT 180, created_at REAL NOT NULL);
        INSERT INTO projects(path, name, root, created_at) VALUES('/old', 'Old', '/', 0);
        """, nil, nil, nil)
        sqlite3_close(db)
        let s = try Store(path: path)
        #expect(try s.projects()[0].kind == .unclassified)
    }
}

@Suite struct TimelineStoreTests {
    @Test func timelineRoundTrip() throws {
        let s = try Store(path: FileManager.default.temporaryDirectory.appendingPathComponent("tf-\(UUID().uuidString).sqlite").path)
        let pid = try s.upsertProject(path: "/x/A Project", name: "A", root: "/x")
        let sid = try s.insertSnapshot(projectID: pid, filePath: "/a.als", takenAt: Date(), sha256: "1", source: .live,
                                       metrics: ALSMetrics(), score: 0, stage: .sketch)!
        let t = Timeline(lengthBeats: 8, tracks: [.init(name: "K", color: 1, clips: [.init(start: 0, end: 4, color: 2, disabled: false)])], locators: [])
        try s.saveTimeline(snapshotID: sid, t)
        #expect(try s.timeline(snapshotID: sid) == t)
        #expect(try s.timeline(snapshotID: 999) == nil)
    }
}
