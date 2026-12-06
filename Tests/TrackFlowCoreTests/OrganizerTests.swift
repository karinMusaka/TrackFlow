import Foundation
import Testing
@testable import TrackFlowCore

@Suite(.serialized) struct OrganizerTests {
    struct Env { var root: URL; var store: Store }

    /// root/idea/2026/toumeiningen/tomeiningen Project (+ related tomeiningen_mix.wav next to it), root/Song Project
    func makeEnv() throws -> Env {
        let fm = FileManager.default
        let root = URL(fileURLWithPath: String(cString: realpath(fm.temporaryDirectory.path, nil))).appendingPathComponent("tf-org-\(UUID().uuidString)")
        let a = root.appendingPathComponent("idea/2026/toumeiningen/tomeiningen Project")
        let b = root.appendingPathComponent("Song Project")
        for d in [a.appendingPathComponent("Backup"), b] { try fm.createDirectory(at: d, withIntermediateDirectories: true) }
        let gz = try Fixtures.gzip(Fixtures.smallSetXML)
        try gz.write(to: a.appendingPathComponent("tomeiningen.als"))
        try gz.write(to: b.appendingPathComponent("Song.als"))
        try Data("mix".utf8).write(to: root.appendingPathComponent("idea/2026/toumeiningen/tomeiningen_mix.wav"))
        try Data("other".utf8).write(to: root.appendingPathComponent("idea/2026/toumeiningen/notes.txt"))
        let store = try Store(path: fm.temporaryDirectory.appendingPathComponent("tf-\(UUID()).sqlite").path)
        _ = try Ingestor.ingest(store: store, roots: [root])
        return Env(root: root, store: store)
    }

    func project(_ env: Env, _ name: String) throws -> Project { try env.store.projects().first { $0.name == name }! }

    @Test func targetsFollowKindStatusAndYear() throws {
        let env = try makeEnv()
        var t = try project(env, "tomeiningen"); t.kind = .work; t.startDate = Fixtures.day("2026-09-01")
        var s = try project(env, "Song"); s.status = .completed; s.startDate = Fixtures.day("2025-05-01")
        let moves = Organizer.plan([t, s], firstSnapshot: [:])
        #expect(moves.first { $0.projectID == t.id }?.to.path == env.root.path + "/Works/2026/tomeiningen Project")
        #expect(moves.first { $0.projectID == s.id }?.to.path == env.root.path + "/Completed/2025/Song Project")
        // Related file next to the project folder travels with it; unrelated files stay.
        #expect(moves.first { $0.projectID == t.id }?.related.map(\.lastPathComponent) == ["tomeiningen_mix.wav"])
        // Folder names between the root and the project are kept as tags (years and generic names dropped).
        #expect(moves.first { $0.projectID == t.id }?.tags == ["toumeiningen"])
        #expect(moves.first { $0.projectID == s.id }?.tags == [])
    }

    @Test func emptyParentCleanupStopsAtRoot() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("tf-root-\(UUID())")
        let inner = root.appendingPathComponent("a/b")
        try fm.createDirectory(at: inner, withIntermediateDirectories: true)
        Organizer.removeEmptyParents(of: inner.appendingPathComponent("X Project"), root: root)
        #expect(!fm.fileExists(atPath: root.appendingPathComponent("a").path))
        #expect(fm.fileExists(atPath: root.path))
    }

    @Test func cloudProjectsAreFlagged() {
        #expect(Organizer.isCloud("/Users/x/Library/CloudStorage/GoogleDrive-a/マイドライブ/x Project"))
        #expect(!Organizer.isCloud("/Users/x/Documents/Ableton Projects/x Project"))
    }

    @Test func alreadyPlacedProjectsAreSkippedAndCollisionsSuffixed() throws {
        let env = try makeEnv()
        var t = try project(env, "tomeiningen"); t.kind = .idea; t.startDate = Fixtures.day("2026-01-01")
        try FileManager.default.createDirectory(at: env.root.appendingPathComponent("Ideas/2026/tomeiningen Project"), withIntermediateDirectories: true)
        let moves = Organizer.plan([t], firstSnapshot: [:])
        #expect(moves.first?.to.lastPathComponent == "tomeiningen Project 2")
        var placed = try project(env, "Song"); placed.kind = .unclassified; placed.startDate = Fixtures.day("2026-01-01")
        let dest = env.root.appendingPathComponent("Unsorted/2026/Song Project")
        try FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: URL(fileURLWithPath: placed.path), to: dest)
        placed.path = dest.path
        #expect(Organizer.plan([placed], firstSnapshot: [:]).isEmpty)
    }

    @Test func executeMovesFoldersKeepsHistoryAndCanUndo() throws {
        let env = try makeEnv()
        var t = try project(env, "tomeiningen"); t.kind = .work; t.startDate = Fixtures.day("2026-09-01")
        try env.store.setKind(projectID: t.id, .work)
        let before = try env.store.snapshots(projectID: t.id).count
        let moves = Organizer.plan([t], firstSnapshot: [:])
        let log = try Organizer.execute(moves, store: env.store, logDir: env.root.appendingPathComponent("../tf-logs-\(UUID())").standardizedFileURL)

        let newPath = env.root.path + "/Works/2026/tomeiningen Project"
        #expect(FileManager.default.fileExists(atPath: newPath + "/tomeiningen.als"))
        #expect(FileManager.default.fileExists(atPath: env.root.path + "/Works/2026/tomeiningen_mix.wav"))
        #expect(!FileManager.default.fileExists(atPath: env.root.path + "/idea/2026/toumeiningen/tomeiningen Project"))
        #expect(FileManager.default.fileExists(atPath: env.root.path + "/idea/2026/toumeiningen/notes.txt"))   // unrelated file stays

        // Same project id, same history, new paths; a rescan does not create a duplicate project.
        let moved = try env.store.projects().first { $0.id == t.id }!
        #expect(Organizer.key(moved.path) == Organizer.key(newPath))   // stored in the scanner's spelling
        #expect(try env.store.snapshots(projectID: t.id).count == before)
        #expect(try env.store.snapshots(projectID: t.id).allSatisfy { $0.filePath.hasPrefix(newPath) })
        let rescan = try Ingestor.ingest(store: env.store, roots: [env.root])
        #expect(rescan.newSnapshots == 0)
        #expect(try env.store.projects().count == 2)

        #expect(try env.store.projects().first { $0.id == t.id }!.tags == ["toumeiningen"])
        try Organizer.undo(log, store: env.store)
        #expect(try env.store.projects().first { $0.id == t.id }!.tags.isEmpty)   // tags added by the move are removed again
        #expect(FileManager.default.fileExists(atPath: env.root.path + "/idea/2026/toumeiningen/tomeiningen Project/tomeiningen.als"))
        #expect(FileManager.default.fileExists(atPath: env.root.path + "/idea/2026/toumeiningen/tomeiningen_mix.wav"))
        #expect(try env.store.projects().first { $0.id == t.id }!.path.hasSuffix("/idea/2026/toumeiningen/tomeiningen Project"))
    }

    /// R4/X3 (second review): the folder went back but the records did not (e.g. the database was busy); undo again finishes.
    @Test func undoResumesWhenTheFolderIsAlreadyBack() throws {
        let env = try makeEnv()
        var t = try project(env, "tomeiningen"); t.kind = .work; t.startDate = Fixtures.day("2026-09-01")
        try env.store.setKind(projectID: t.id, .work)
        let log = try Organizer.execute(Organizer.plan([t], firstSnapshot: [:]), store: env.store,
                                        logDir: env.root.appendingPathComponent("../tf-logs-\(UUID())").standardizedFileURL)
        let moved = env.root.appendingPathComponent("Works/2026/tomeiningen Project")
        let original = env.root.appendingPathComponent("idea/2026/toumeiningen/tomeiningen Project")
        try FileManager.default.moveItem(at: moved, to: original)       // the first undo moved it, then stopped
        try Organizer.undo(log, store: env.store)
        #expect(FileManager.default.fileExists(atPath: original.path + "/tomeiningen.als"))
        #expect(FileManager.default.fileExists(atPath: env.root.path + "/idea/2026/toumeiningen/tomeiningen_mix.wav"))
        #expect(try env.store.projects().first { $0.id == t.id }!.path.hasSuffix("/idea/2026/toumeiningen/tomeiningen Project"))
        #expect(!FileManager.default.fileExists(atPath: log.path))
    }

    /// Deleting a project: the folder, and only the exports beside it that belong to it, go to the Trash.
    @Test func deletingAProjectTrashesItsFolderAndChosenExportsOnly() throws {
        let env = try makeEnv()
        let t = try project(env, "tomeiningen")
        let exports = Organizer.exports(of: t)
        #expect(exports.map(\.lastPathComponent) == ["tomeiningen_mix.wav"])        // notes.txt is not the project's
        var trashed: [String] = []
        try Organizer.trashFolder(t, alsoTrash: exports) { trashed.append($0.lastPathComponent) }
        #expect(trashed == ["tomeiningen Project", "tomeiningen_mix.wav"])
        // A file that is not one of the project's exports is refused, and nothing is trashed.
        trashed = []
        let stray = env.root.appendingPathComponent("idea/2026/toumeiningen/notes.txt")
        #expect(throws: (any Error).self) { try Organizer.trashFolder(t, alsoTrash: [stray]) { trashed.append($0.lastPathComponent) } }
        #expect(trashed.isEmpty)
    }

    @Test func cleanupCandidates() throws {
        let now = Fixtures.day("2026-10-12")
        func p(_ id: Int64, _ kind: ProjectKind, _ status: ProjectStatus = .active) -> Project {
            Project(id: id, path: "/p\(id)", name: "P\(id)", root: "/", startDate: nil, deadline: nil, status: status, targetSeconds: 180,
                    createdAt: now, kind: kind, tags: [], beastUntil: nil)
        }
        let input: [(Project, Date?, Double)] = [
            (p(1, .idea), Fixtures.day("2026-01-01"), 20),          // old idea, low score → candidate
            (p(2, .work), Fixtures.day("2026-01-01"), 20),          // works are never suggested
            (p(3, .unclassified), Fixtures.day("2026-10-01"), 10),  // recent → not yet
            (p(4, .idea), Fixtures.day("2026-01-01"), 70),          // high score → keep
            (p(5, .demo, .completed), Fixtures.day("2025-01-01"), 10),
        ]
        let c = Organizer.cleanupCandidates(input, now: now, idleDays: 90, maxScore: 40)
        #expect(c.map(\.id) == [1])
    }

    @Test func scanRacingAMoveDoesNotDuplicateTheProject() throws {
        let env = try makeEnv()
        var t = try project(env, "tomeiningen"); t.kind = .work; t.startDate = Fixtures.day("2026-09-01")
        let moves = Organizer.plan([t], firstSnapshot: [:])
        try Organizer.execute(moves, store: env.store, logDir: env.root.deletingLastPathComponent().appendingPathComponent("tf-logs-\(UUID())"),
                              afterMove: { _ = try Ingestor.ingest(store: env.store, roots: [env.root]) })
        #expect(try env.store.projects().count == 2)
        #expect(try env.store.projects().first { $0.id == t.id } != nil)            // original id (and its history) survives
        #expect(try env.store.snapshots(projectID: t.id).isEmpty == false)
    }

    @Test func partialFailureStillLogsCompletedMoves() throws {
        let env = try makeEnv()
        var t = try project(env, "tomeiningen"); t.kind = .work; t.startDate = Fixtures.day("2026-09-01")
        var s = try project(env, "Song"); s.kind = .work; s.startDate = Fixtures.day("2026-09-01")
        let moves = Organizer.plan([t, s], firstSnapshot: [:])
        // The second destination appears after planning.
        #expect(moves.count == 2)
        let second = moves[1].to
        try FileManager.default.createDirectory(at: second, withIntermediateDirectories: true)
        let logDir = env.root.deletingLastPathComponent().appendingPathComponent("tf-logs-\(UUID())")
        #expect(throws: OrganizerError.self) { try Organizer.execute(moves, store: env.store, logDir: logDir) }
        let logs = try FileManager.default.contentsOfDirectory(at: logDir, includingPropertiesForKeys: nil)
        #expect(logs.count == 1)
        let log = try JSONDecoder().decode(MoveLog.self, from: Data(contentsOf: logs[0]))
        #expect(log.entries.map(\.projectID) == [moves[0].projectID])
    }

    @Test func undoRestoresInferredKind() throws {
        let env = try makeEnv()
        let t = try project(env, "tomeiningen")
        let log = try Organizer.execute(Organizer.plan([t], firstSnapshot: [:]), store: env.store,
                                        logDir: env.root.deletingLastPathComponent().appendingPathComponent("tf-logs-\(UUID())"))
        #expect(try env.store.projects().first { $0.id == t.id }!.kind == .idea)
        try Organizer.undo(log, store: env.store)
        #expect(try env.store.projects().first { $0.id == t.id }!.kind == .unclassified)
    }

    @Test func kindIsInferredFromFolderNames() throws {
        let env = try makeEnv()
        let t = try project(env, "tomeiningen")        // lives under idea/2026/…
        #expect(Organizer.inferredKind(t) == .idea)
        let m = Organizer.plan([t], firstSnapshot: [:]).first!
        #expect(m.inferredKind == .idea)
        #expect(m.to.path.contains("/Ideas/"))
    }

    // C1: when something after the folder move fails, the folder goes back and nothing half-done is left behind.
    @Test func failureAfterMoveRollsBack() throws {
        let env = try makeEnv()
        var t = try project(env, "tomeiningen"); t.kind = .work; t.startDate = Fixtures.day("2026-09-01")
        let moves = Organizer.plan([t], firstSnapshot: [:])
        struct Boom: Error {}
        let logDir = env.root.deletingLastPathComponent().appendingPathComponent("tf-logs-\(UUID())")
        #expect(throws: OrganizerError.self) { try Organizer.execute(moves, store: env.store, logDir: logDir, afterMove: { throw Boom() }) }
        #expect(FileManager.default.fileExists(atPath: moves[0].from.path))
        #expect(!FileManager.default.fileExists(atPath: moves[0].to.path))
        #expect(try project(env, "tomeiningen").path == t.path)
        #expect(((try? FileManager.default.contentsOfDirectory(atPath: logDir.path)) ?? []).isEmpty)
    }

    // C6: a run that fails before moving anything reports no log, so the app never offers to undo an older run.
    @Test func failureBeforeAnyMoveHasNoLog() throws {
        let env = try makeEnv()
        var t = try project(env, "tomeiningen"); t.kind = .work; t.startDate = Fixtures.day("2026-09-01")
        let moves = Organizer.plan([t], firstSnapshot: [:])
        try FileManager.default.createDirectory(at: moves[0].to, withIntermediateDirectories: true)
        do {
            try Organizer.execute(moves, store: env.store, logDir: env.root.deletingLastPathComponent().appendingPathComponent("tf-logs-\(UUID())"))
            Issue.record("should have thrown")
        } catch OrganizerError.interrupted(let log, _) {
            #expect(log == nil)
        }
    }

    // C5: an undo that stops part-way can be run again and finishes the rest.
    @Test func interruptedUndoCanBeResumed() throws {
        let env = try makeEnv()
        var t = try project(env, "tomeiningen"); t.kind = .work; t.startDate = Fixtures.day("2026-09-01")
        var s = try project(env, "Song"); s.kind = .work; s.startDate = Fixtures.day("2026-09-01")
        let moves = Organizer.plan([t, s], firstSnapshot: [:])
        let log = try Organizer.execute(moves, store: env.store, logDir: env.root.deletingLastPathComponent().appendingPathComponent("tf-logs-\(UUID())"))
        // Undo runs in reverse: the second move is reverted, then the first is blocked by something now at its old place.
        let blocker = moves[0].from
        try FileManager.default.createDirectory(at: blocker, withIntermediateDirectories: true)
        #expect(throws: OrganizerError.self) { try Organizer.undo(log, store: env.store) }
        #expect(FileManager.default.fileExists(atPath: moves[1].from.path))
        try FileManager.default.removeItem(at: blocker)
        try Organizer.undo(log, store: env.store)
        #expect(FileManager.default.fileExists(atPath: moves[0].from.path))
        #expect(try project(env, "tomeiningen").path == t.path)
        #expect(try project(env, "Song").path == s.path)
    }

    // C9: an export belongs to the project whose name it starts with — not to a shorter name it merely contains.
    @Test func relatedFilesDoNotSweepSiblingExports() throws {
        let fm = FileManager.default
        let dir = URL(fileURLWithPath: String(cString: realpath(fm.temporaryDirectory.path, nil))).appendingPathComponent("tf-rel-\(UUID())/sub")
        for n in ["Love Project", "Love Song Project"] { try fm.createDirectory(at: dir.appendingPathComponent(n), withIntermediateDirectories: true) }
        for f in ["Love.wav", "Love_mix.wav", "Love Song.wav", "Love Song_master.wav", "Lovely.wav", "my Love.wav"] {
            try Data("x".utf8).write(to: dir.appendingPathComponent(f))
        }
        func names(_ n: String) -> [String] {
            let p = Project(id: 1, path: dir.appendingPathComponent("\(n) Project").path, name: n, root: dir.deletingLastPathComponent().path,
                            startDate: nil, deadline: nil, status: .active, targetSeconds: 180, createdAt: Date())
            return Organizer.relatedFiles(of: p, folder: URL(fileURLWithPath: p.path)).map(\.lastPathComponent)
        }
        #expect(names("Love") == ["Love.wav", "Love_mix.wav"])
        #expect(names("Love Song") == ["Love Song.wav", "Love Song_master.wav"])
    }
}
