import Foundation
import Testing
@testable import TrackFlowCore

@Suite struct IngestTests {
    /// root/Song Project/{Song.als, Backup/Song [..].als, Samples/x.als}, root/Only Backup Project/Backup/x.als
    func makeTree() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("tf-root-\(UUID().uuidString)")
        let proj = root.appendingPathComponent("Song Project")
        let fm = FileManager.default
        for d in [proj.appendingPathComponent("Backup"), proj.appendingPathComponent("Samples"),
                  root.appendingPathComponent("Only Backup Project/Backup")] {
            try fm.createDirectory(at: d, withIntermediateDirectories: true)
        }
        let gz = try Fixtures.gzip(Fixtures.smallSetXML)
        let older = try Fixtures.gzip(Fixtures.smallSetXML.replacingOccurrences(of: "<Limiter Id=\"1\" />", with: ""))
        try gz.write(to: proj.appendingPathComponent("Song.als"))
        let backup = proj.appendingPathComponent("Backup/Song [2026-10-01 120000].als")
        try older.write(to: backup)
        try fm.setAttributes([.modificationDate: Fixtures.day("2026-10-01")], ofItemAtPath: backup.path)
        try gz.write(to: proj.appendingPathComponent("Samples/ignored.als"))
        try gz.write(to: root.appendingPathComponent("Only Backup Project/Backup/x.als"))
        return root
    }

    @Test func discoverGroupsBackupsUnderProject() throws {
        let root = try makeTree()
        let found = Scanner.discover(roots: [root])
        #expect(found.map(\.name) == ["Song"])
        #expect(found[0].files.count == 2)
        #expect(found[0].files.filter(\.isBackup).count == 1)
    }

    @Test func ingestIsIdempotentAndOrdersHistory() throws {
        let root = try makeTree()
        let store = try Store(path: FileManager.default.temporaryDirectory.appendingPathComponent("tf-\(UUID()).sqlite").path)
        let first = try Ingestor.ingest(store: store, roots: [root])
        #expect(first.projects == 1)
        #expect(first.newSnapshots == 2)
        #expect(first.failed.isEmpty)
        let second = try Ingestor.ingest(store: store, roots: [root])
        #expect(second.newSnapshots == 0)

        let p = try store.projects()[0]
        let snaps = try store.snapshots(projectID: p.id)
        #expect(snaps.first!.source == .backup)
        #expect(snaps.last!.source == .live)
        #expect(snaps.last!.score > snaps.first!.score)  // the limiter adds master points

        let a = try Analyzer.analyze(store: store, project: p, workWeekdays: Set(1...7))
        #expect(a.history.count == 2)
        #expect(a.breakdown != nil)
        #expect(!a.suggestions.isEmpty)
        let facts = ReportPrompt.facts(a)
        #expect(facts.contains("Song"))
        #expect(facts.contains("進捗スコア"))
    }

    @Test func suggestionsSkipExistingTasks() {
        var m = ALSMetrics(); m.tempo = 120; m.audioTracks = 3; m.tracksWithAnyClips = 3; m.arrangementEndBeats = 120
        let all = TaskSuggester.suggest(metrics: m, targetSeconds: 180, existing: [])
        #expect(all.contains { $0.title.hasPrefix("アレンジを目標尺") })
        #expect(all.contains { $0.stage == .master })
        let existing = [TaskItem(id: 1, projectID: 1, title: "アレンジを目標尺 3:00 まで伸ばす（現在 0:30）", stage: .arrange,
                                 done: false, source: .auto, createdAt: Date())]
        // Same task with a different current value must not be suggested again.
        #expect(!TaskSuggester.suggest(metrics: m, targetSeconds: 180, existing: existing).contains { $0.title.hasPrefix("アレンジを目標尺") })
    }

    @Test func mastered() {
        var m = ALSMetrics(); m.mainTrackDevices = ["Pro-L 2"]
        #expect(!TaskSuggester.suggest(metrics: m, targetSeconds: 180, existing: []).contains { $0.title.contains("リミッター") })
    }
}
