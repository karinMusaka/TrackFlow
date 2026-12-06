import Foundation
import Testing
@testable import TrackFlowCore

@Suite struct MCPServerTests {
    func setup() throws -> (MCPServer, Store, URL, URL) {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("tf-mcp-\(UUID())")
        let root = base.appendingPathComponent("root")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let store = try Store(path: base.appendingPathComponent("tf.sqlite").path)
        try store.setSetting("roots", String(decoding: try JSONEncoder().encode([root.path]), as: UTF8.self))
        let server = MCPServer(name: "trackflow", version: "test", tools: TrackFlowTools.make(store: store, now: { Fixtures.day("2026-10-12 20:00") }))
        return (server, store, root, base)
    }

    func call(_ s: MCPServer, _ id: Int, _ method: String, _ params: [String: Any] = [:]) throws -> [String: Any] {
        let req = try JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": id, "method": method, "params": params])
        let line = try #require(s.handle(String(decoding: req, as: UTF8.self)))
        #expect(!line.contains("\n"))   // one message per line
        return try JSONSerialization.jsonObject(with: Data(line.utf8)) as! [String: Any]
    }

    func tool(_ s: MCPServer, _ name: String, _ args: [String: Any]) throws -> (isError: Bool, data: [String: Any], text: String) {
        let r = try call(s, 9, "tools/call", ["name": name, "arguments": args])["result"] as! [String: Any]
        let text = ((r["content"] as! [[String: Any]])[0]["text"] as! String)
        return (r["isError"] as! Bool, r["structuredContent"] as? [String: Any] ?? [:], text)
    }

    @Test func handshakeAndToolList() throws {
        let (s, _, _, _) = try setup()
        let init_ = try call(s, 1, "initialize", ["protocolVersion": "2025-06-18", "capabilities": [:], "clientInfo": ["name": "t", "version": "1"]])
        let result = init_["result"] as! [String: Any]
        #expect(result["protocolVersion"] as? String == "2025-06-18")
        #expect(s.handle(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#) == nil)
        #expect((try call(s, 2, "ping")["result"]) != nil)
        let tools = (try call(s, 3, "tools/list")["result"] as! [String: Any])["tools"] as! [[String: Any]]
        let names = Set(tools.map { $0["name"] as! String })
        #expect(names.isSuperset(of: ["list_projects", "get_project", "create_project", "update_plan", "edit_checklist", "pomodoro", "request_action"]))
        #expect(tools.allSatisfy { ($0["inputSchema"] as? [String: Any])?["type"] as? String == "object" })
        #expect((try call(s, 4, "nope")["error"] as? [String: Any])?["code"] as? Int == -32601)
        #expect(s.handle("not json")!.contains("-32700"))
    }

    @Test func createPlanChecklistTaskAndPomodoro() throws {
        let (s, store, root, _) = try setup()
        let created = try tool(s, "create_project", ["name": "MCP曲", "kind": "demo", "deadline": "2026-12-24", "template": "none"])
        #expect(!created.isError)
        let id = try #require(TrackFlowTools.int(created.data["project_id"]))
        #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent("Demos/2026/MCP曲 Project").path))

        #expect(!(try tool(s, "update_plan", ["project": "MCP", "concept": "疾走感のある曲", "bpm": 174,
                                             "add_references": [["value": "https://example.com/a", "note": "サビ"]]])).isError)
        #expect(try store.plan(projectID: id)?.bpm == 174)
        let items = try store.planItems(projectID: id)
        let edited = try tool(s, "edit_checklist", ["project_id": id, "add": ["作詞"], "done": [items[0].id], "to_task": [items[1].id]])
        #expect(!edited.isError)
        #expect(try store.tasks(projectID: id).contains { $0.title == items[1].title })
        #expect(!(try tool(s, "add_task", ["project_id": id, "title": "ベース", "estimate_minutes": 45])).isError)

        let started = try tool(s, "pomodoro", ["action": "start", "project_id": id])
        #expect(started.data["phase"] as? String == "work")
        #expect(try store.pomodoro().projectID == id)

        let detail = try tool(s, "get_project", ["project_id": id])
        #expect((detail.data["checklist"] as? [Any])?.count == items.count + 1)
        #expect(detail.data["deadline"] as? String == "2026-12-24")
    }

    @Test func refusesUnsafeInput() throws {
        let (s, store, _, base) = try setup()
        #expect(try tool(s, "create_project", ["name": "../evil", "kind": "idea", "template": "none"]).isError)
        #expect(try tool(s, "create_project", ["name": "x", "kind": "idea", "template": "none", "root": base.path]).isError)   // not a tracked root
        #expect(try tool(s, "create_project", ["name": "x", "kind": "idea", "template": "/etc/passwd"]).isError)
        #expect(try tool(s, "get_project", ["project": "missing"]).isError)
        #expect(try store.projects().isEmpty)
        // Confirmation-only actions do nothing but queue a request.
        _ = try tool(s, "create_project", ["name": "y", "kind": "idea", "template": "none"])
        let req = try tool(s, "request_action", ["project": "y", "action": "trash", "note": "不要"])
        #expect(!req.isError)
        #expect(try store.externalRequests().count == 1)
        #expect(try store.projects().count == 1)
    }
}
