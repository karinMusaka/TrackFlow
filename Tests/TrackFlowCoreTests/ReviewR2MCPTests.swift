import Foundation
import Testing
@testable import TrackFlowCore

/// Second review round: MCP helper findings (R2, X9, X10, X11, X12).
@Suite struct ReviewR2MCPTests {
    func env() throws -> (Store, [String: MCPServer.Tool]) {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("tf-r2-\(UUID())")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let s = try Store(path: base.appendingPathComponent("tf.sqlite").path)
        let tools = TrackFlowTools.make(store: s, now: { Fixtures.day("2026-10-12 20:00") })
        return (s, Dictionary(uniqueKeysWithValues: tools.map { ($0.name, $0) }))
    }

    @Test func lookupPrefersExactFolderNameAndRejectsDuplicateTitles() throws {
        let (s, _) = try env()
        let bar = try s.upsertProject(path: "/r/Bar Project", name: "Bar", root: "/r")
        let foo = try s.upsertProject(path: "/r/Foo Project", name: "Foo", root: "/r")
        try s.setTitle(projectID: bar, "Foo")            // Bar's song title equals Foo's folder name
        #expect(try TrackFlowTools.project(["project": "Foo"], s).id == foo)
        let other = try s.upsertProject(path: "/r/Baz Project", name: "Baz", root: "/r")
        try s.setTitle(projectID: other, "Same"); try s.setTitle(projectID: foo, "Same")
        #expect(throws: (any Error).self) { try TrackFlowTools.project(["project": "Same"], s) }
    }

    @Test func checklistDoneAlsoUpdatesLinkedTask() throws {
        let (s, t) = try env()
        let p = try s.upsertProject(path: "/r/A Project", name: "A", root: "/r")
        let item = try s.addPlanItem(projectID: p, title: "ボーカル録り")
        let task = try s.promotePlanItem(item)
        _ = try t["edit_checklist"]!.handler(["project_id": p, "done": [item]])
        #expect(try s.tasks(projectID: p).first { $0.id == task }?.done == true)
        _ = try t["edit_checklist"]!.handler(["project_id": p, "undone": [item]])
        #expect(try s.tasks(projectID: p).first { $0.id == task }?.done == false)
    }

    @Test func pomodoroStartedFromMCPIsObserved() throws {
        let (s, t) = try env()
        _ = try t["pomodoro"]!.handler(["action": "start"])
        #expect(try s.pomodoro().lastSeen == Fixtures.day("2026-10-12 20:00"))
        _ = try t["pomodoro"]!.handler(["action": "pause"])
        _ = try t["pomodoro"]!.handler(["action": "resume"])
        #expect(try s.pomodoro().lastSeen == Fixtures.day("2026-10-12 20:00"))
    }

    @Test func cachedScheduleDropsFinishedSessions() throws {
        let (s, t) = try env()
        let p = try s.upsertProject(path: "/r/A Project", name: "A", root: "/r")
        let iso = ISO8601DateFormatter()
        func session(_ a: String, _ b: String) -> [String: Any] { ["start": iso.string(from: Fixtures.day(a)), "end": iso.string(from: Fixtures.day(b)), "minutes": 60] }
        let json = try JSONSerialization.data(withJSONObject: ["project": "A", "feasible": true, "sessions": [
            session("2026-10-10 20:00", "2026-10-10 21:00"),       // finished
            session("2026-10-12 19:30", "2026-10-12 21:00"),       // in progress
            session("2026-10-13 20:00", "2026-10-13 21:00")]])
        try s.saveScheduleCache(projectID: p, String(decoding: json, as: UTF8.self))
        let r = try t["get_schedule"]!.handler(["project_id": p]) as! [String: Any]
        #expect((r["sessions"] as! [[String: Any]]).count == 2)
    }

    @Test func absurdBPMIsRefusedAndOldDataCannotCrash() throws {
        let (s, t) = try env()
        let p = try s.upsertProject(path: "/r/A Project", name: "A", root: "/r")
        #expect(throws: (any Error).self) { try t["update_plan"]!.handler(["project_id": p, "bpm": 1e300]) }
        #expect(try s.plan(projectID: p)?.bpm == nil)
        _ = try t["update_plan"]!.handler(["project_id": p, "bpm": 128])
        #expect(try s.plan(projectID: p)?.bpm == 128)
        var plan = ProjectPlan(); plan.bpm = 1e300                 // already stored by an older build
        let proj = try s.projects().first { $0.id == p }!
        #expect(!ProjectProfile.text(project: proj, plan: plan, metrics: nil).contains("BPM"))   // must not trap on Int(1e300)
    }
}
