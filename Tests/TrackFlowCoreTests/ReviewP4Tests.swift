import Foundation
import Testing
@testable import TrackFlowCore

/// Regression tests for the phase-4 review findings (P4-xx).
@Suite struct ReviewP4Tests {
    func t(_ s: String) -> Date { Fixtures.day(s) }
    let cfg = PomodoroConfig()

    // P4-01: a sleep / app-closed gap ends the timer at the last moment it was seen, instead of counting every phase.
    @Test func sleepGapStopsThePomodoro() {
        var p = PomodoroState.idle
        p.start(projectID: 1, taskID: nil, now: t("2026-10-12 20:00"), config: cfg)
        p.markSeen(t("2026-10-12 20:10"))
        let done = p.advance(to: t("2026-10-13 04:00"), config: cfg)
        #expect(done == [DateInterval(start: t("2026-10-12 20:00"), end: t("2026-10-12 20:10"))])
        #expect(p.phase == .idle)
        #expect(p.interruptedAt == t("2026-10-12 20:10"))
    }

    // P4-01: the timer stops after the long break instead of cycling forever.
    @Test func stopsAfterTheLongBreak() {
        var p = PomodoroState.idle
        p.start(projectID: 1, taskID: nil, now: t("2026-10-12 20:00"), config: cfg)
        var total = 0
        var minute = t("2026-10-12 20:00")
        while minute < t("2026-10-12 23:00") {
            minute = minute.addingTimeInterval(60)
            p.markSeen(minute)
            total += p.advance(to: minute, config: cfg).count
        }
        #expect(total == 4)
        #expect(p.phase == .idle)
    }

    // P4-16: older saved state without new keys still decodes (the running timer is not lost).
    @Test func oldStateJSONDecodes() throws {
        let json = #"{"phase":"work","phaseStart":813473140,"pausedTotal":0,"completedWork":1,"projectID":3}"#
        let s = try JSONDecoder().decode(PomodoroState.self, from: Data(json.utf8))
        #expect(s.phase == .work && s.projectID == 3 && s.pendingSegments.isEmpty)
    }

    // P4-16: a sampling gap of a few minutes (lid closed) is not counted as work.
    @Test func shortSleepIsNotWork() {
        var tr = ActivityTracker()
        _ = tr.ingest(ActivitySample(date: t("2026-10-12 20:00"), liveFrontmost: true, idleSeconds: 0))
        let e = tr.ingest(ActivitySample(date: t("2026-10-12 20:08"), liveFrontmost: true, idleSeconds: 1))
        #expect(e == .closedAndOpened(DateInterval(start: t("2026-10-12 20:00"), end: t("2026-10-12 20:00")), t("2026-10-12 20:08")))
    }

    // P4-03: the pomodoro state is saved compare-and-swap; a stale writer loses instead of overwriting.
    @Test func pomodoroSaveIsCompareAndSwap() throws {
        let store = try Store(path: FileManager.default.temporaryDirectory.appendingPathComponent("tf-\(UUID()).sqlite").path)
        var a = try store.pomodoro()
        a.start(projectID: 1, taskID: nil, now: t("2026-10-12 20:00"), config: cfg)
        #expect(try store.savePomodoro(a, expecting: 0))
        var b = try store.pomodoro()               // revision 1
        b.pause(at: t("2026-10-12 20:05"))
        #expect(try store.savePomodoro(b, expecting: b.revision))
        a.pause(at: t("2026-10-12 20:06"))         // stale copy (revision 0 → 1 expected but disk is 2)
        #expect(try !store.savePomodoro(a, expecting: a.revision))
        #expect(try store.pomodoro().pausedAt == t("2026-10-12 20:05"))
    }
}

@Suite struct ReviewP4ToolTests {
    func setup() throws -> (MCPServer, Store, URL) {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("tf-p4-\(UUID())")
        let root = base.appendingPathComponent("root")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let store = try Store(path: base.appendingPathComponent("tf.sqlite").path)
        try store.setSetting("roots", String(decoding: try JSONEncoder().encode([root.path]), as: UTF8.self))
        _ = try ProjectCreator.create(NewProjectRequest(name: "p", kind: .idea, deadline: Fixtures.day("2026-12-01 00:00"), root: root.path, template: nil,
                                                        now: Fixtures.day("2026-10-12 12:00")), store: store)
        return (MCPServer(name: "t", version: "t", tools: TrackFlowTools.make(store: store, now: { Fixtures.day("2026-10-12 20:00") })), store, base)
    }

    func call(_ s: MCPServer, _ name: String, _ args: [String: Any]) throws -> (Bool, [String: Any]) {
        let req = try JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": ["name": name, "arguments": args]])
        let line = try #require(s.handle(String(decoding: req, as: UTF8.self)))
        let r = (try JSONSerialization.jsonObject(with: Data(line.utf8)) as! [String: Any])["result"] as! [String: Any]
        return (r["isError"] as! Bool, r["structuredContent"] as? [String: Any] ?? [:])
    }

    // P4-02: a bad pomodoro call writes nothing.
    @Test func invalidPomodoroCallWritesNothing() throws {
        let (s, store, _) = try setup()
        #expect(try call(s, "pomodoro", ["action": "start", "project": "missing"]).0)
        #expect(try call(s, "pomodoro", ["action": "explode"]).0)
        #expect(try store.pomodoro().phase == .idle)
        #expect(try store.workRecords(from: .distantPast, to: .distantFuture).isEmpty)
    }

    // P4-05: absurd numbers are rejected or clamped, never crash.
    @Test func hugeNumbersDoNotCrash() throws {
        let (s, _, _) = try setup()
        _ = try call(s, "get_work_log", ["days": 1e300])
        _ = try call(s, "get_schedule", ["project": "p", "days": -5])
        _ = try call(s, "get_project", ["project_id": 1e300])
    }

    // P4-12: validation happens before any write; an empty deadline is an error, not a clear.
    @Test func updateProjectIsAllOrNothing() throws {
        let (s, store, _) = try setup()
        #expect(try call(s, "update_project", ["project": "p", "kind": "work", "status": "bogus"]).0)
        #expect(try store.projects()[0].kind == .idea)
        #expect(try call(s, "update_project", ["project": "p", "deadline": ""]).0)
        #expect(try store.projects()[0].deadline != nil)
        let items = try store.planItems(projectID: 1)
        #expect(try call(s, "edit_checklist", ["project": "p", "add": ["x"], "done": [999]]).0)
        #expect(try store.planItems(projectID: 1).count == items.count)
    }

    // P4-11: file references must be existing audio files.
    @Test func fileReferencesMustBeAudio() throws {
        let (s, _, base) = try setup()
        #expect(try call(s, "update_plan", ["project": "p", "add_references": [["value": "/etc/passwd"]]]).0)
        let wav = base.appendingPathComponent("ref.wav"); try Data([0]).write(to: wav)
        #expect(!(try call(s, "update_plan", ["project": "p", "add_references": [["value": wav.path]]]).0))
    }

    // P4-10: identical pending requests are not duplicated; notes are capped.
    @Test func requestsAreDeduplicated() throws {
        let (s, store, _) = try setup()
        let a = try call(s, "request_action", ["project": "p", "action": "trash", "note": String(repeating: "あ", count: 2000)]).1
        let b = try call(s, "request_action", ["project": "p", "action": "trash"]).1
        #expect(TrackFlowTools.int(a["request_id"]) == TrackFlowTools.int(b["request_id"]))
        #expect(try store.externalRequests().count == 1)
        #expect(try store.externalRequests()[0].note.count <= 500)
    }

    // P4-17: get_timer reports the phase the timer is actually in.
    @Test func getTimerAdvances() throws {
        let (s, store, _) = try setup()
        var p = PomodoroState.idle
        p.start(projectID: 1, taskID: nil, now: Fixtures.day("2026-10-12 19:50"), config: PomodoroConfig())
        p.markSeen(Fixtures.day("2026-10-12 20:00"))
        _ = try store.savePomodoro(p, expecting: 0)
        // 19:50 + 25 min is still work at 20:00 → 15 min left.
        #expect(TrackFlowTools.int(try call(s, "get_timer", [:]).1["remaining_seconds"]) == 900)
    }
}

@Suite struct ReviewP4ProtocolTests {
    let s = MCPServer(name: "t", version: "t", tools: [
        MCPServer.Tool(name: "nan", description: "", inputSchema: ["type": "object"]) { _ in ["x": Double.nan] }])

    // P4-14
    @Test func protocolEdgeCases() {
        #expect(s.handle(#"{"jsonrpc":"2.0","id":5,"result":{}}"#) == nil)              // a client response
        #expect(s.handle(#"{"jsonrpc":"2.0","id":null,"method":"ping"}"#) == nil)       // null id is not a request
        let r = s.handle(#"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"nan"}}"#)
        #expect(r != nil && !(r!.contains("NaN")))                                         // no crash, valid JSON
        #expect((try? JSONSerialization.jsonObject(with: Data(r!.utf8))) != nil)
    }
}

@Suite struct MCPConfigWriterTests {
    func file(_ text: String) throws -> URL {
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("cfg-\(UUID()).toml")
        try Data(text.utf8).write(to: u)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: u.path)
        return u
    }

    // P4-06 / P4-07
    @Test func appendsOnceKeepsEverythingElse() throws {
        let original = "# my config\r\n[mcp_servers.other]\r\ncommand = \"x\"\r\n"
        let u = try file(original)
        try MCPConfigWriter.upsertTOML(u, name: "trackflow", command: "/A/trackflow-mcp")
        let once = try String(contentsOf: u, encoding: .utf8)
        #expect(once.hasPrefix(original))
        try MCPConfigWriter.upsertTOML(u, name: "trackflow", command: "/B/trackflow-mcp")   // the app moved
        let twice = try String(contentsOf: u, encoding: .utf8)
        #expect(twice.components(separatedBy: "[mcp_servers.trackflow]").count == 2)
        #expect(twice.contains("\"/B/trackflow-mcp\"") && !twice.contains("/A/"))
        #expect(try String(contentsOf: u.appendingPathExtension("trackflow-backup"), encoding: .utf8) == original)   // first backup kept
        #expect((try FileManager.default.attributesOfItem(atPath: u.path)[.posixPermissions] as? Int) == 0o600)
    }

    @Test func toleratesHeaderVariantsAndRefusesUnknownForms() throws {
        let quoted = try file("[mcp_servers.\"trackflow\"] # mine\ncommand = \"/old\"\n")
        try MCPConfigWriter.upsertTOML(quoted, name: "trackflow", command: "/new")
        let q = try String(contentsOf: quoted, encoding: .utf8)
        #expect(q.contains("\"/new\"") && !q.contains("/old") && q.components(separatedBy: "trackflow").count == 2)
        let dotted = try file("mcp_servers.trackflow.command = \"/old\"\n")
        #expect(throws: (any Error).self) { try MCPConfigWriter.upsertTOML(dotted, name: "trackflow", command: "/new") }
        #expect(try String(contentsOf: dotted, encoding: .utf8) == "mcp_servers.trackflow.command = \"/old\"\n")
    }

    @Test func symlinkedConfigStaysASymlink() throws {
        let target = try file("[x]\n")
        let link = FileManager.default.temporaryDirectory.appendingPathComponent("link-\(UUID()).toml")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        try MCPConfigWriter.upsertTOML(link, name: "trackflow", command: "/c")
        #expect((try? FileManager.default.destinationOfSymbolicLink(atPath: link.path)) != nil)
        #expect(try String(contentsOf: target, encoding: .utf8).contains("[mcp_servers.trackflow]"))
    }
}
