import Foundation
import notify

/// Minimal MCP server over newline-delimited JSON-RPC 2.0 (stdio transport). Stateless apart from the tool set.
public final class MCPServer {
    public struct Tool {
        public var name: String
        public var description: String
        public var inputSchema: [String: Any]
        public var handler: ([String: Any]) throws -> Any
        public init(name: String, description: String, inputSchema: [String: Any], handler: @escaping ([String: Any]) throws -> Any) {
            self.name = name; self.description = description; self.inputSchema = inputSchema; self.handler = handler
        }
    }

    public static let supportedVersions = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]
    public let name: String
    public let version: String
    public var tools: [Tool]

    public init(name: String, version: String, tools: [Tool]) { self.name = name; self.version = version; self.tools = tools }

    /// Handles one line; returns the response line, or nil for notifications.
    public func handle(_ line: String) -> String? {
        guard let data = line.data(using: .utf8), let obj = try? JSONSerialization.jsonObject(with: data),
              let msg = obj as? [String: Any] else {
            return encode(["jsonrpc": "2.0", "id": NSNull(), "error": ["code": -32700, "message": "Parse error"]])
        }
        // A null id is not a valid request id; treat it like a notification (no reply).
        let id = msg["id"].flatMap { $0 is NSNull ? nil : $0 }
        guard let method = msg["method"] as? String else {
            // Responses from the client (result/error) need no reply.
            if msg["result"] != nil || msg["error"] != nil { return nil }
            return id == nil ? nil : encode(["jsonrpc": "2.0", "id": id!, "error": ["code": -32600, "message": "Invalid Request"]])
        }
        let params = msg["params"] as? [String: Any] ?? [:]
        // Notifications (no id) never get a response.
        guard let id else { return nil }
        func ok(_ result: Any) -> String { encode(["jsonrpc": "2.0", "id": id, "result": result]) }
        func fail(_ code: Int, _ message: String) -> String { encode(["jsonrpc": "2.0", "id": id, "error": ["code": code, "message": message]]) }
        switch method {
        case "initialize":
            let asked = params["protocolVersion"] as? String ?? ""
            return ok(["protocolVersion": Self.supportedVersions.contains(asked) ? asked : Self.supportedVersions[0],
                       "capabilities": ["tools": ["listChanged": false]],
                       "serverInfo": ["name": name, "version": version],
                       "instructions": "TrackFlow: Ableton Live project progress, planning, schedule, work tracking and pomodoro. Use list_projects first to get project ids. Calendar writes, folder moves, trash and collect-all are only requested here and must be approved by the user in the TrackFlow app."])
        case "ping":
            return ok([String: Any]())
        case "tools/list":
            return ok(["tools": tools.map { ["name": $0.name, "description": $0.description, "inputSchema": $0.inputSchema] }])
        case "tools/call":
            guard let toolName = params["name"] as? String, let tool = tools.first(where: { $0.name == toolName }) else {
                return fail(-32602, "Unknown tool: \(params["name"] as? String ?? "")")
            }
            let args = params["arguments"] as? [String: Any] ?? [:]
            do {
                let result = Self.sanitize(try tool.handler(args))
                var out: [String: Any] = ["content": [["type": "text", "text": Self.text(result)]], "isError": false]
                if let dict = result as? [String: Any] { out["structuredContent"] = dict }
                return ok(out)
            } catch {
                let message = (error as? LocalizedError)?.errorDescription ?? "\(error)"
                return ok(["content": [["type": "text", "text": message]], "isError": true])
            }
        default:
            return fail(-32601, "Method not found: \(method)")
        }
    }

    static func text(_ v: Any) -> String {
        if let s = v as? String { return s }
        guard JSONSerialization.isValidJSONObject(v),
              let d = try? JSONSerialization.data(withJSONObject: v, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) else { return "\(v)" }
        return String(decoding: d, as: UTF8.self)
    }

    /// NaN / infinity cannot be written as JSON (and make JSONSerialization raise); they become null.
    static func sanitize(_ v: Any) -> Any {
        switch v {
        case let d as Double: return d.isFinite ? d : NSNull()
        case let f as Float: return f.isFinite ? f : NSNull()
        case let a as [Any]: return a.map(sanitize)
        case let o as [String: Any]: return o.mapValues(sanitize)
        default: return v
        }
    }

    func encode(_ v: [String: Any]) -> String {
        let clean = Self.sanitize(v)
        guard JSONSerialization.isValidJSONObject(clean),
              let d = try? JSONSerialization.data(withJSONObject: clean, options: [.withoutEscapingSlashes]) else {
            return #"{"jsonrpc":"2.0","id":null,"error":{"code":-32603,"message":"Internal error: unserializable result"}}"#
        }
        return String(decoding: d, as: UTF8.self)
    }

    /// Reads stdin until EOF. Only protocol messages go to stdout; diagnostics go to stderr.
    public func runStdio() {
        while let line = readLine(strippingNewline: true) {
            guard !line.trimmingCharacters(in: .whitespaces).isEmpty else { continue }
            if let response = handle(line) {
                FileHandle.standardOutput.write(Data((response + "\n").utf8))
            }
        }
    }
}

/// Tells a running TrackFlow app that another process changed the database.
public enum ChangeNotice {
    public static let name = "local.trackflow.changed"
    public static func post() { notify_post(name) }
}
