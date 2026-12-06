import Foundation

public enum MCPConfigError: Error, LocalizedError {
    case unreadable(String), unknownForm(String)
    public var errorDescription: String? {
        switch self {
        case .unreadable(let p): L("設定ファイルを読めないため、書き込みを中止しました：\(p)", "Could not read the config file, so writing was cancelled: \(p)")
        case .unknownForm(let p): L("設定ファイルに TrackFlow の項目が見慣れない書き方で入っているため、書き込みを中止しました（手で直してください）：\(p)", "The TrackFlow entry in the config file is in an unfamiliar form, so writing was cancelled (please fix it by hand): \(p)")
        }
    }
}

/// Adds the TrackFlow MCP server to AI clients' config files without touching anything else in them.
public enum MCPConfigWriter {
    /// `[mcp_servers.<name>]` appended at the end, or only its `command` line rewritten. Keeps the first backup,
    /// file permissions, line endings and symlinks. Refuses forms it does not understand (dotted keys, inline tables).
    public static func upsertTOML(_ file: URL, name: String, command: String) throws {
        let target = file.resolvingSymlinksInPath()
        let fm = FileManager.default
        let exists = fm.fileExists(atPath: target.path)
        var text = ""
        if exists {
            guard let t = try? String(contentsOf: target, encoding: .utf8) else { throw MCPConfigError.unreadable(target.path) }
            text = t
        }
        let newline = text.contains("\r\n") ? "\r\n" : "\n"
        let quoted = "\"" + command.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
        var lines = text.components(separatedBy: newline)
        func isHeader(_ line: String) -> Bool {
            // [mcp_servers.name], [mcp_servers."name"], [ mcp_servers . 'name' ] # comment
            var l = line
            if let hash = l.firstIndex(of: "#") { l = String(l[..<hash]) }
            let compact = l.filter { !$0.isWhitespace }.replacingOccurrences(of: "\"", with: "").replacingOccurrences(of: "'", with: "")
            return compact == "[mcp_servers.\(name)]"
        }
        let headerIndex = lines.firstIndex(where: isHeader)
        // Any other mention of this server (dotted keys, inline table, sub-tables without the main header) is left to the user.
        let mentions = lines.enumerated().filter { $0.element.replacingOccurrences(of: "\"", with: "").replacingOccurrences(of: "'", with: "").contains("mcp_servers.\(name)") }
        if mentions.contains(where: { $0.offset != headerIndex && !$0.element.trimmingCharacters(in: .whitespaces).hasPrefix("#") && !$0.element.contains("[mcp_servers.\(name).") }) {
            throw MCPConfigError.unknownForm(target.path)
        }
        if let i = headerIndex {
            var j = i + 1
            var replaced = false
            while j < lines.count, !lines[j].trimmingCharacters(in: .whitespaces).hasPrefix("[") {
                let t = lines[j].trimmingCharacters(in: .whitespaces)
                if t.hasPrefix("command") && t.dropFirst("command".count).trimmingCharacters(in: .whitespaces).hasPrefix("=") {
                    lines[j] = "command = \(quoted)"; replaced = true; break
                }
                j += 1
            }
            if !replaced { lines.insert("command = \(quoted)", at: i + 1) }
            text = lines.joined(separator: newline)
        } else {
            if !text.isEmpty && !text.hasSuffix(newline) { text += newline }
            text += [ "", "# TrackFlow (Ableton Live progress / planning / pomodoro)", "[mcp_servers.\(name)]", "command = \(quoted)", "" ].joined(separator: newline)
        }
        try write(text: Data(text.utf8), to: target, existed: exists)
    }

    /// `mcpServers.<name> = {command, args: []}` in a JSON config (Claude Desktop). Other keys are kept (JSON key order may change).
    public static func upsertJSON(_ file: URL, name: String, command: String) throws {
        let target = file.resolvingSymlinksInPath()
        let exists = FileManager.default.fileExists(atPath: target.path)
        var obj: [String: Any] = [:]
        if exists {
            guard let d = try? Data(contentsOf: target), let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else {
                throw MCPConfigError.unreadable(target.path)
            }
            obj = o
        }
        var servers = obj["mcpServers"] as? [String: Any] ?? [:]
        servers[name] = ["command": command, "args": [String]()]
        obj["mcpServers"] = servers
        let data = try JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try write(text: data, to: target, existed: exists)
    }

    /// Writes atomically, keeping the very first backup and the original permissions.
    static func write(text: Data, to target: URL, existed: Bool) throws {
        let fm = FileManager.default
        var perms: Any?
        if existed {
            perms = try? fm.attributesOfItem(atPath: target.path)[.posixPermissions]
            let backup = target.appendingPathExtension("trackflow-backup")
            if !fm.fileExists(atPath: backup.path) { try fm.copyItem(at: target, to: backup) }
        }
        try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: target, options: .atomic)
        if let p = perms { try fm.setAttributes([.posixPermissions: p], ofItemAtPath: target.path) }
    }
}
