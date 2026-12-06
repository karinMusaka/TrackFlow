import Foundation
import Testing
@testable import TrackFlowCore

@Suite struct StartDateTests {
    func tempStore() throws -> Store {
        try Store(path: FileManager.default.temporaryDirectory.appendingPathComponent("tf-\(UUID()).sqlite").path)
    }

    /// root/Song Project/Song.als saved 2026-10-01; the folder itself was created 2026-05-24.
    func makeProject(folderCreated: Date) throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("tf-start-\(UUID().uuidString)")
        let proj = root.appendingPathComponent("Song Project")
        try FileManager.default.createDirectory(at: proj, withIntermediateDirectories: true)
        let als = proj.appendingPathComponent("Song.als")
        try Fixtures.gzip(Fixtures.smallSetXML).write(to: als)
        try FileManager.default.setAttributes([.modificationDate: Fixtures.day("2026-10-01")], ofItemAtPath: als.path)
        try FileManager.default.setAttributes([.creationDate: folderCreated], ofItemAtPath: proj.path)
        return root
    }

    @Test func ingestRecordsFolderCreationDateOnce() throws {
        let root = try makeProject(folderCreated: Fixtures.day("2026-05-24"))
        let store = try tempStore()
        _ = try Ingestor.ingest(store: store, roots: [root])
        #expect(try store.projects()[0].folderCreated == Fixtures.day("2026-05-24"))

        // A later copy (new creation date) must not move the recorded start.
        try FileManager.default.setAttributes([.creationDate: Fixtures.day("2026-09-01")],
                                              ofItemAtPath: root.appendingPathComponent("Song Project").path)
        _ = try Ingestor.ingest(store: store, roots: [root])
        #expect(try store.projects()[0].folderCreated == Fixtures.day("2026-05-24"))
    }

    @Test func inferredStartPrefersEarliestAndManualWins() {
        var p = Project(id: 1, path: "/x", name: "x", root: "/", startDate: nil, deadline: nil, status: .active,
                        targetSeconds: 180, createdAt: Fixtures.day("2026-10-01"))
        let first = Fixtures.day("2026-08-14")
        #expect(p.start(firstSnapshot: first) == StartDate(date: first, source: .firstSave))
        p.folderCreated = Fixtures.day("2026-05-24")
        #expect(p.start(firstSnapshot: first) == StartDate(date: Fixtures.day("2026-05-24"), source: .folder))
        // Copied folder: creation date is later than the first save, so the first save wins.
        p.folderCreated = Fixtures.day("2026-09-30")
        #expect(p.start(firstSnapshot: first) == StartDate(date: first, source: .firstSave))
        p.startDate = Fixtures.day("2026-01-01")
        #expect(p.start(firstSnapshot: first) == StartDate(date: Fixtures.day("2026-01-01"), source: .manual))
    }

    @Test func analyzerUsesFolderCreationAsStart() throws {
        let root = try makeProject(folderCreated: Fixtures.day("2026-05-24"))
        let store = try tempStore()
        _ = try Ingestor.ingest(store: store, roots: [root])
        let a = try Analyzer.analyze(store: store, project: store.projects()[0], workWeekdays: Set(1...7),
                                     now: Fixtures.day("2026-10-12"))
        #expect(a.startSource == .folder)
        #expect(a.pace.startDate == Pacemaker.workDay(Fixtures.day("2026-05-24"), calendar: .current))
    }
}
