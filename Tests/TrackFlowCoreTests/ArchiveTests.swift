import Foundation
import SQLite3
import Testing
@testable import TrackFlowCore

@Suite struct ArchiveTests {
    /// Moves in tests delete the original instead of filling the user's real Trash.
    let removeInsteadOfTrash: (URL) throws -> Void = { try FileManager.default.removeItem(at: $0) }

    let fm = FileManager.default

    /// A tracked root with one project (set + a sample + Backup), an export next to it, and an "external disk" folder.
    func setup(name: String = "夜の歌") throws -> (Store, Project, URL, ArchiveDestination) {
        let base = fm.temporaryDirectory.appendingPathComponent("tf-arc-\(UUID())")
        let root = base.appendingPathComponent("root")
        let folder = root.appendingPathComponent("Works/2026/\(name) Project")
        try fm.createDirectory(at: folder.appendingPathComponent("Samples/Imported"), withIntermediateDirectories: true)
        try fm.createDirectory(at: folder.appendingPathComponent("Backup"), withIntermediateDirectories: true)
        try Fixtures.gzip(Fixtures.smallSetXML).write(to: folder.appendingPathComponent("\(name).als"))
        try Fixtures.gzip(Fixtures.smallSetXML + "<!-- b -->").write(to: folder.appendingPathComponent("Backup/\(name) [2026-10-01].als"))
        try Data((0..<300_000).map { UInt8($0 % 251) }).write(to: folder.appendingPathComponent("Samples/Imported/kick.wav"))
        try Data("junk".utf8).write(to: folder.appendingPathComponent(".DS_Store"))
        try Data([1, 2, 3]).write(to: root.appendingPathComponent("Works/2026/\(name)_mix.wav"))   // export next to the folder
        let store = try Store(path: base.appendingPathComponent("tf.sqlite").path)
        _ = try Ingestor.ingest(store: store, roots: [root])
        try store.setKind(projectID: try store.projects()[0].id, .work)
        let disk = base.appendingPathComponent("disk")
        try fm.createDirectory(at: disk, withIntermediateDirectories: true)
        let dest = ArchiveDestination(volumeRoot: disk, volumeUUID: "TEST-UUID", volumeName: "backup")
        return (store, try store.projects()[0], root, dest)
    }

    @Test func copyKeepsTheOriginalAndRecordsTheArchive() throws {
        let (store, p, _, dest) = try setup()
        let plan = try Archiver.plan(p, mode: .copy, destination: dest, store: store)
        #expect(plan.to.path.hasSuffix("TrackFlow Archive/Works/2026/夜の歌 Project"))
        #expect(plan.related.map(\.lastPathComponent) == ["夜の歌_mix.wav"])
        try Archiver.execute(plan, store: store, liveRunning: false, trash: removeInsteadOfTrash)
        #expect(fm.fileExists(atPath: p.path))                                              // original kept
        #expect(fm.fileExists(atPath: plan.to.appendingPathComponent("Samples/Imported/kick.wav").path))
        #expect(fm.fileExists(atPath: plan.to.deletingLastPathComponent().appendingPathComponent("夜の歌_mix.wav").path))
        let a = try #require(try store.projects()[0].archive)
        #expect(a.mode == .copy && a.volumeUUID == "TEST-UUID" && a.relativePath == "TrackFlow Archive/Works/2026/夜の歌 Project")
        #expect(try store.projects()[0].path == p.path)
    }

    // C8: a project already copied to the disk can later be moved; the verified copy is reused, not refused as "exists".
    @Test func moveAfterCopyReusesTheVerifiedCopy() throws {
        let (store, p, _, dest) = try setup()
        try Archiver.execute(try Archiver.plan(p, mode: .copy, destination: dest, store: store), store: store, liveRunning: false, trash: removeInsteadOfTrash)
        let plan = try Archiver.plan(try store.projects()[0], mode: .move, destination: dest, store: store)
        try Archiver.execute(plan, store: store, liveRunning: false, trash: removeInsteadOfTrash)
        #expect(!fm.fileExists(atPath: p.path))
        #expect(try store.projects()[0].archive?.mode == .move)
        #expect(Organizer.key(try store.projects()[0].path) == Organizer.key(plan.to.path))
    }

    // R1 (second review): the project changed after it was copied; archiving again refreshes TrackFlow's own copy.
    @Test func archivingAgainAfterEditingRefreshesTheOwnCopy() throws {
        let (store, p, root, dest) = try setup()
        try Archiver.execute(try Archiver.plan(p, mode: .copy, destination: dest, store: store), store: store, liveRunning: false, trash: removeInsteadOfTrash)
        let set = URL(fileURLWithPath: p.path).appendingPathComponent("夜の歌.als")
        try Fixtures.gzip(Fixtures.smallSetXML + "<!-- edited -->").write(to: set)
        try Data([9, 9, 9, 9]).write(to: root.appendingPathComponent("Works/2026/夜の歌_mix.wav"))   // a new export too
        let plan = try Archiver.plan(try store.projects()[0], mode: .move, destination: dest, store: store)
        try Archiver.execute(plan, store: store, liveRunning: false, trash: removeInsteadOfTrash)
        #expect(try Data(contentsOf: plan.to.appendingPathComponent("夜の歌.als")) == (try Fixtures.gzip(Fixtures.smallSetXML + "<!-- edited -->")))
        #expect(try Data(contentsOf: plan.to.deletingLastPathComponent().appendingPathComponent("夜の歌_mix.wav")) == Data([9, 9, 9, 9]))
        #expect(!fm.fileExists(atPath: p.path))
        // No temporary folder is left next to the archive.
        #expect(try fm.contentsOfDirectory(atPath: plan.to.deletingLastPathComponent().path).filter { $0.contains("trackflow-") }.isEmpty)
    }

    // C8: a different folder already at the destination is still refused (never overwritten, never deleted).
    @Test func foreignFolderAtDestinationIsRefused() throws {
        let (store, p, _, dest) = try setup()
        let plan = try Archiver.plan(p, mode: .move, destination: dest, store: store)
        try fm.createDirectory(at: plan.to, withIntermediateDirectories: true)
        try Data("other".utf8).write(to: plan.to.appendingPathComponent("x.txt"))
        #expect(throws: ArchiveError.self) { try Archiver.execute(plan, store: store, liveRunning: false, trash: removeInsteadOfTrash) }
        #expect(fm.fileExists(atPath: plan.to.appendingPathComponent("x.txt").path))
        #expect(fm.fileExists(atPath: p.path))
    }

    @Test func moveVerifiesTrashesAndRepointsHistory() throws {
        let (store, p, _, dest) = try setup()
        let plan = try Archiver.plan(p, mode: .move, destination: dest, store: store)
        #expect(throws: ArchiveError.self) { try Archiver.execute(plan, store: store, liveRunning: true, trash: removeInsteadOfTrash) }   // never while Live runs
        try Archiver.execute(plan, store: store, liveRunning: false, trash: removeInsteadOfTrash)
        #expect(!fm.fileExists(atPath: p.path))
        let moved = try store.projects()[0]
        #expect(Organizer.key(moved.path) == Organizer.key(plan.to.path))
        #expect(try store.snapshots(projectID: p.id).allSatisfy { Organizer.key($0.filePath).hasPrefix(Organizer.key(plan.to.path)) })
        #expect(moved.archive?.mode == .move && moved.archive?.originalPath == p.path)
        // Rescanning the original root does not resurrect it, and the history is still there.
        _ = try Ingestor.ingest(store: store, roots: [URL(fileURLWithPath: p.root)])
        #expect(try store.projects().count == 1)
        #expect(try store.snapshots(projectID: p.id).count == 2)

        // Restore: copy back, verify, re-point; the archive copy stays on the disk.
        try Archiver.restore(projectID: p.id, store: store, volumeRoot: dest.volumeRoot)
        #expect(fm.fileExists(atPath: p.path) && fm.fileExists(atPath: plan.to.path))
        let back = try store.projects()[0]
        #expect(Organizer.key(back.path) == Organizer.key(p.path) && back.archive?.mode == .copy)
    }

    @Test func refusesProblemsBeforeCopying() throws {
        let (store, p, _, dest) = try setup()
        // Destination folder already there.
        let plan = try Archiver.plan(p, mode: .copy, destination: dest, store: store)
        try fm.createDirectory(at: plan.to, withIntermediateDirectories: true)
        #expect(throws: ArchiveError.self) { try Archiver.execute(plan, store: store, liveRunning: false, trash: removeInsteadOfTrash) }
        try fm.removeItem(at: plan.to)
        // A name exFAT cannot store.
        try Data([0]).write(to: URL(fileURLWithPath: p.path).appendingPathComponent("a:b?.txt"))
        do { try Archiver.execute(plan, store: store, liveRunning: false, trash: removeInsteadOfTrash); Issue.record("should refuse") }
        catch ArchiveError.illegalNames(let names) { #expect(names.contains { $0.hasSuffix("a:b?.txt") }) }
        #expect(!fm.fileExists(atPath: plan.to.path))
        // Cloud projects are never archived.
        var cloud = p; cloud.path = "/Users/x/Library/CloudStorage/GoogleDrive-a/My Drive/x Project"
        #expect(throws: ArchiveError.self) { try Archiver.plan(cloud, mode: .copy, destination: dest, store: store) }
    }

    @Test func aMismatchKeepsTheOriginalAndRemovesThePartialCopy() throws {
        let (store, p, _, dest) = try setup()
        let plan = try Archiver.plan(p, mode: .move, destination: dest, store: store)
        // Simulate Live saving during the copy: the source changes after the first manifest.
        #expect(throws: ArchiveError.self) {
            try Archiver.execute(plan, store: store, liveRunning: false, afterCopy: {
                try Data("changed".utf8).write(to: URL(fileURLWithPath: p.path).appendingPathComponent("夜の歌.als"))
            }, trash: removeInsteadOfTrash)
        }
        #expect(fm.fileExists(atPath: p.path))
        #expect(!fm.fileExists(atPath: plan.to.path))
        #expect(try store.projects()[0].archive == nil)
    }

    @Test func manifestIgnoresMetadataFilesAndNormalisesNames() throws {
        let dir = fm.temporaryDirectory.appendingPathComponent("tf-man-\(UUID())")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: dir.appendingPathComponent("ガ.wav".decomposedStringWithCanonicalMapping))
        try Data("m".utf8).write(to: dir.appendingPathComponent("._ガ.wav"))
        try Data("m".utf8).write(to: dir.appendingPathComponent("Icon\r"))
        let m = try Archiver.manifest(of: dir)
        #expect(Array(m.keys) == ["ガ.wav".precomposedStringWithCanonicalMapping])
    }

    @Test func absentVolumeIsRecognised() {
        #expect(Archiver.isOnAbsentVolume("/Volumes/tf-not-mounted-\(UUID())/x/y.als"))
        #expect(!Archiver.isOnAbsentVolume("/Users/x/y.als"))
    }
}

@Suite struct DataExportTests {
    let fm = FileManager.default

    @Test func exportValidateStageAndApply() throws {
        let base = fm.temporaryDirectory.appendingPathComponent("tf-exp-\(UUID())")
        let support = base.appendingPathComponent("support")
        try fm.createDirectory(at: support.appendingPathComponent("backups"), withIntermediateDirectories: true)
        try Data("collect backup".utf8).write(to: support.appendingPathComponent("backups/x.als"))
        try Data(count: 10).write(to: support.appendingPathComponent("unrelated.dmg"))   // something else sharing the folder
        let dbPath = support.appendingPathComponent("custom.sqlite")   // not the default name: the swap must follow the file in use
        let store = try Store(path: dbPath.path)
        let id = try store.upsertProject(path: "/x/a Project", name: "a", root: "/x")
        _ = try store.addTask(projectID: id, title: "作詞", stage: .sketch, source: .manual)
        _ = try store.addWorkRecord(projectID: id, taskID: nil, start: Date(timeIntervalSince1970: 1_800_000_000), end: Date(timeIntervalSince1970: 1_800_003_600), source: .manual)

        let out = base.appendingPathComponent("disk")
        try fm.createDirectory(at: out, withIntermediateDirectories: true)
        let folder = try DataExporter.export(store: store, supportDirectory: support, to: out, now: Fixtures.day("2026-10-12 14:50"))
        #expect(folder.lastPathComponent == "TrackFlow Backup 2026-10-12 1450")
        #expect(fm.fileExists(atPath: folder.appendingPathComponent("trackflow.sqlite").path))
        #expect(fm.fileExists(atPath: folder.appendingPathComponent("backups/x.als").path))
        #expect(!fm.fileExists(atPath: folder.appendingPathComponent("unrelated.dmg").path))
        let csv = try String(contentsOf: folder.appendingPathComponent("tasks.csv"), encoding: .utf8)
        #expect(csv.contains("作詞"))
        #expect(try String(contentsOf: folder.appendingPathComponent("work_records.csv"), encoding: .utf8).contains("60"))

        let summary = try DataExporter.validate(folder)
        #expect(summary.projects == 1)
        #expect(throws: (any Error).self) { try DataExporter.validate(base) }   // not a backup

        // Change the live data, stage the backup, apply at "next launch".
        _ = try store.upsertProject(path: "/x/b Project", name: "b", root: "/x")
        try DataExporter.stageRestore(from: folder, store: store, database: dbPath, now: Fixtures.day("2026-10-12 15:00"))
        #expect(DataExporter.restoreIsStaged(database: dbPath))
        #expect(fm.fileExists(atPath: support.appendingPathComponent("pre-restore").path))   // current data exported first
        try DataExporter.applyStagedRestore(database: dbPath, now: Fixtures.day("2026-10-12 15:01"))
        #expect(!DataExporter.restoreIsStaged(database: dbPath))
        let restored = try Store(path: dbPath.path)
        #expect(try restored.projects().map(\.name) == ["a"])
    }

    // X6 (second review): restoring onto a Mac that lost its data also brings back the collect backups and organize logs.
    @Test func restoreBringsBackBackupsAndOrganizeLogs() throws {
        let base = fm.temporaryDirectory.appendingPathComponent("tf-x6-\(UUID())")
        let support = base.appendingPathComponent("support")
        for d in ["backups", "organize-logs"] { try fm.createDirectory(at: support.appendingPathComponent(d), withIntermediateDirectories: true) }
        try Data("collect backup".utf8).write(to: support.appendingPathComponent("backups/x.als"))
        try Data("{}".utf8).write(to: support.appendingPathComponent("organize-logs/l.json"))
        let dbPath = support.appendingPathComponent("trackflow.sqlite")
        let store = try Store(path: dbPath.path)
        _ = try store.upsertProject(path: "/x/a Project", name: "a", root: "/x")
        let out = base.appendingPathComponent("disk")
        try fm.createDirectory(at: out, withIntermediateDirectories: true)
        let folder = try DataExporter.export(store: store, supportDirectory: support, to: out, now: Fixtures.day("2026-10-12 14:50"))
        // The data is lost, and something new appears before the restore.
        try fm.removeItem(at: support.appendingPathComponent("backups"))
        try fm.removeItem(at: support.appendingPathComponent("organize-logs"))
        try fm.createDirectory(at: support.appendingPathComponent("backups"), withIntermediateDirectories: true)
        try Data("newer".utf8).write(to: support.appendingPathComponent("backups/new.als"))
        try DataExporter.stageRestore(from: folder, store: store, database: dbPath, now: Fixtures.day("2026-10-12 15:00"))
        try DataExporter.applyStagedRestore(database: dbPath, now: Fixtures.day("2026-10-12 15:01"))
        #expect(try String(contentsOf: support.appendingPathComponent("backups/x.als"), encoding: .utf8) == "collect backup")
        #expect(fm.fileExists(atPath: support.appendingPathComponent("organize-logs/l.json").path))
        #expect(!fm.fileExists(atPath: support.appendingPathComponent("backups/new.als").path))
        // What was replaced is kept.
        let kept = try fm.contentsOfDirectory(atPath: support.appendingPathComponent("pre-restore").path).filter { $0.hasPrefix("replaced") }
        #expect(kept.count == 1)
        #expect(fm.fileExists(atPath: support.appendingPathComponent("pre-restore/\(kept[0])/backups/new.als").path))
    }
}
