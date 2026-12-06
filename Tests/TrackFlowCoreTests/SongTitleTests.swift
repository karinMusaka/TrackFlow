import Foundation
import Testing
@testable import TrackFlowCore

@Suite struct SongTitleTests {
    func store() throws -> Store {
        try Store(path: FileManager.default.temporaryDirectory.appendingPathComponent("tf-\(UUID()).sqlite").path)
    }

    @Test func titleIsSeparateFromFolderName() throws {
        let s = try store()
        let id = try s.upsertProject(path: "/r/beat01 Project", name: "beat01", root: "/r")
        #expect(try s.projects()[0].displayName == "beat01")
        try s.setTitle(projectID: id, "  夜明けのビート  ")
        let p = try s.projects()[0]
        #expect(p.title == "夜明けのビート")
        #expect(p.name == "beat01")               // folder name untouched
        #expect(p.displayName == "夜明けのビート")
        // Rescans keep the title.
        _ = try s.upsertProject(path: "/r/beat01 Project", name: "beat01", root: "/r")
        #expect(try s.projects()[0].title == "夜明けのビート")
        try s.setTitle(projectID: id, "   ")
        #expect(try s.projects()[0].title == nil)
        #expect(try s.projects()[0].displayName == "beat01")
    }

    @Test func mcpSetsAndFindsByTitle() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("tf-title-\(UUID())")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let s = try Store(path: base.appendingPathComponent("tf.sqlite").path)
        let id = try s.upsertProject(path: base.appendingPathComponent("beat01 Project").path, name: "beat01", root: base.path)
        let tools = TrackFlowTools.make(store: s, now: { Fixtures.day("2026-10-12 20:00") })
        let update = try #require(tools.first { $0.name == "update_project" })
        let r = try update.handler(["project_id": id, "title": "夜明けのビート"]) as! [String: Any]
        #expect(r["title"] as? String == "夜明けのビート")
        #expect(r["name"] as? String == "beat01")
        let p = try TrackFlowTools.project(["project": "夜明け"], s)
        #expect(p.id == id)
        let cleared = try update.handler(["project_id": id, "title": ""]) as! [String: Any]
        #expect(cleared["title"] is NSNull)
    }
}
