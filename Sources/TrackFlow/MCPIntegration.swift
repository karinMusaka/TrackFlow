import AppKit
import SwiftUI
import TrackFlowCore
import notify

// MARK: Changes from the MCP helper

extension AppModel {
    /// The MCP helper writes to the same database and posts a Darwin notification; reload what it may have changed.
    func listenForExternalChanges() {
        var token: Int32 = 0
        notify_register_dispatch(ChangeNotice.name, &token, .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.externalChange() }
        }
    }

    func externalChange() {
        pomodoro = (try? store.pomodoro()) ?? pomodoro
        if pomodoro.isRunning { requestNotificationPermission() }   // a pomodoro started from MCP still notifies at the end
        loadRequests()
        // An AI client often makes several calls in a row: rebuild once after they settle, not once per call (C3).
        externalReloadTask?.cancel()
        externalReloadTask = Task {
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            loadRecentWork()
            for id in plans.keys { loadPlan(id) }
            reload()
        }
    }

    func loadRequests() { externalRequests = (try? store.externalRequests()) ?? [] }

    /// Saves each project's calendar-aware schedule so the MCP helper (which has no calendar access) returns the same plan.
    func cacheSchedules() {
        let iso = ISO8601DateFormatter()
        for a in analyses.values {
            let sessions: [[String: Any]] = a.planner.sessions.prefix(60).map {
                ["start": iso.string(from: $0.start), "end": iso.string(from: $0.end), "minutes": $0.minutes, "stage": $0.stage.rawValue,
                 "target_score": $0.targetScore, "task_ids": $0.taskIDs, "over_deadline": $0.overDeadline]
            }
            let obj: [String: Any] = ["project": a.project.name, "feasible": a.planner.feasible, "required_minutes": a.planner.requiredMinutes,
                                      "available_minutes": a.planner.availableMinutes ?? NSNull(), "calendar_considered": calendarEnabled && calendarAuthorized,
                                      "sessions": sessions, "report": ProgressReport.build(a)]
            if let d = try? JSONSerialization.data(withJSONObject: obj) { try? store.saveScheduleCache(projectID: a.project.id, String(decoding: d, as: UTF8.self)) }
        }
    }

    /// Opens the screen where the user confirms the requested operation; nothing runs without that confirmation.
    func review(_ r: ExternalRequest) {
        perform { try store.setExternalRequestState(r.id, .opened) }
        loadRequests()
        showRequests = false
        guard projects.contains(where: { $0.id == r.projectID }) else { lastError = L("対象のプロジェクトが見つかりません", "Project not found"); return }
        switch r.action {
        case .calendarSync:
            select(r.projectID); tab = .schedule
            if let a = analyses[r.projectID] { previewReschedule(a) }
        case .collect:
            select(r.projectID); tab = .files
        case .organize:
            showDashboard = false; showWorkLog = false; showPlugins = false; showArchive = false; showOrganize = true
            organizeSelection = [r.projectID]
        case .trash:
            pendingTrash = projects.filter { $0.id == r.projectID }
        }
    }

    func reject(_ r: ExternalRequest) {
        perform { try store.setExternalRequestState(r.id, .rejected) }
        loadRequests()
    }
}

extension ExternalRequest.Action {
    var label: String {
        switch self {
        case .calendarSync: L("カレンダーに作業予定を登録", "Add work sessions to the calendar")
        case .organize: L("フォルダを整理（移動）", "Organize folders (move)")
        case .trash: L("ゴミ箱へ移す", "Move to Trash")
        case .collect: L("すべてを集めて保存", "Collect All and Save")
        }
    }
}

struct RequestsBanner: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        if !model.externalRequests.isEmpty {
            HStack {
                Image(systemName: "tray.and.arrow.down.fill")
                Text(L("外部の AI からの依頼が \(model.externalRequests.count) 件あります（実行には確認が必要です）", model.externalRequests.count == 1 ? "1 request from an external AI (confirmation required to run)" : "\(model.externalRequests.count) requests from an external AI (confirmation required to run)"))
                Spacer()
                Button(L("確認する", "Review…")) { model.showRequests = true }
            }
            .padding(10)
            .background(Theme.series.opacity(0.12))
        }
    }
}

struct RequestsSheet: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L("外部の AI からの依頼", "Requests from external AI")).font(.title2.weight(.semibold))
            Text(L("MCP で接続した AI（Claude・Codex・Grok）が頼んだ操作です。「確認画面を開く」で、いつもの確認画面に進みます。実行するかはそこで決めてください。", "Operations requested by AIs connected via MCP (Claude, Codex, Grok). “Open Confirmation…” takes you to the usual confirmation screen, where you decide whether to run it."))
                .font(.caption).foregroundStyle(.secondary)
            ForEach(model.externalRequests) { r in
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("\(r.action.label)：\(model.projects.first { $0.id == r.projectID }?.name ?? L("（不明）", "(unknown)"))").font(.headline)
                        if !r.note.isEmpty { Text(L("理由：\(r.note)", "Reason: \(r.note)")).foregroundStyle(.secondary) }
                        Text(Clock.day.string(from: r.createdAt) + " " + Clock.time.string(from: r.createdAt)).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(L("却下", "Reject")) { model.reject(r) }
                    Button(L("確認画面を開く", "Open Confirmation…")) { model.review(r) }.buttonStyle(.borderedProminent)
                }
                Divider()
            }
            HStack { Spacer(); Button(L("閉じる", "Close")) { model.showRequests = false }.keyboardShortcut(.cancelAction) }
        }
        .padding(20)
        .frame(width: 600)
    }
}

// MARK: Registering the MCP server with AI clients

enum MCPClient: String, CaseIterable, Identifiable {
    case claudeDesktop, codex, grok, claudeCode
    var id: String { rawValue }
    var label: String {
        switch self {
        case .claudeCode: "Claude Code"
        case .claudeDesktop: "Claude Desktop"
        case .codex: "Codex"
        case .grok: L("Grok Build（grok コマンド）", "Grok Build (grok command)")
        }
    }
}

enum MCPRegistrar {
    static let serverName = "trackflow"
    static var helperPath: String { Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/trackflow-mcp").path }
    static var home: URL { FileManager.default.homeDirectoryForCurrentUser }

    static func configFile(_ c: MCPClient) -> URL {
        switch c {
        case .claudeCode: home.appendingPathComponent(".claude.json")
        case .claudeDesktop: home.appendingPathComponent("Library/Application Support/Claude/claude_desktop_config.json")
        case .codex: home.appendingPathComponent(".codex/config.toml")
        case .grok: home.appendingPathComponent(".grok/config.toml")
        }
    }

    enum Status: Equatable { case registered, otherPath(String), notRegistered, clientMissing }

    static func status(_ c: MCPClient) -> Status {
        switch c {
        case .claudeCode, .claudeDesktop:
            guard let d = try? Data(contentsOf: configFile(c)), let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else {
                return c == .claudeDesktop && !FileManager.default.fileExists(atPath: "/Applications/Claude.app") ? .clientMissing : .notRegistered
            }
            guard let s = (o["mcpServers"] as? [String: Any])?[serverName] as? [String: Any], let cmd = s["command"] as? String else { return .notRegistered }
            return cmd == helperPath ? .registered : .otherPath(cmd)
        case .codex, .grok:
            guard cli(c) != nil else { return .clientMissing }
            guard let text = try? String(contentsOf: configFile(c), encoding: .utf8) else { return .notRegistered }
            // Find [mcp_servers.trackflow] and its command line.
            let lines = text.components(separatedBy: .newlines)
            guard let i = lines.firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "[mcp_servers.\(serverName)]" }) else { return .notRegistered }
            for l in lines[(i + 1)...] {
                let t = l.trimmingCharacters(in: .whitespaces)
                if t.hasPrefix("[") { break }
                if t.hasPrefix("command") {
                    let cmd = t.split(separator: "=", maxSplits: 1).last.map { $0.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "\"'")) } ?? ""
                    return cmd == helperPath ? .registered : .otherPath(cmd)
                }
            }
            return .notRegistered
        }
    }

    static func cli(_ c: MCPClient) -> String? {
        let name: String
        switch c { case .claudeCode: name = "claude"; case .codex: name = "codex"; case .grok: name = "grok"; case .claudeDesktop: return nil }
        return [home.appendingPathComponent(".local/bin/\(name)").path, "/opt/homebrew/bin/\(name)", "/usr/local/bin/\(name)"]
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// Adds (or points at this app) the trackflow server. Other servers in the config are left untouched.
    static func register(_ c: MCPClient) throws {
        let path = helperPath
        guard FileManager.default.isExecutableFile(atPath: path) else { throw ToolError.bad(L("MCP のプログラムが見つかりません：\(path)", "MCP program not found: \(path)")) }
        switch c {
        case .claudeCode:
            guard let bin = cli(c) else { throw ToolError.bad(L("claude コマンドが見つかりません", "claude command not found")) }
            // `add` refuses an existing name; remove only when it points somewhere else (the app moved).
            if case .otherPath = status(c) { try run(bin, ["mcp", "remove", "-s", "user", serverName]) }
            try run(bin, ["mcp", "add", "-s", "user", serverName, "--", path])
        case .codex, .grok:
            // The CLIs rewrite the whole TOML file (dropping comments, reordering); append our section instead.
            try MCPConfigWriter.upsertTOML(configFile(c), name: serverName, command: path)
        case .claudeDesktop:
            // A running Claude Desktop rewrites this file from its in-memory copy (seen 2026-10-12: the entry vanished
            // two hours after registering). Quit it first, write, then launch it again so it loads the new entry.
            let wasRunning = quitClaudeDesktop()
            try MCPConfigWriter.upsertJSON(configFile(c), name: serverName, command: path)
            if wasRunning, let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: claudeDesktopBundleID) {
                NSWorkspace.shared.openApplication(at: app, configuration: NSWorkspace.OpenConfiguration())
            }
        }
        guard status(c) == .registered else { throw ToolError.bad(L("\(c.label) への登録を確認できませんでした", "Could not confirm registration with \(c.label)")) }
    }

    static let claudeDesktopBundleID = "com.anthropic.claudefordesktop"
    static var claudeDesktopRunning: Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: claudeDesktopBundleID).isEmpty
    }

    /// Asks Claude Desktop to quit and waits up to 20 s. Returns whether it was running.
    static func quitClaudeDesktop() -> Bool {
        let apps = NSRunningApplication.runningApplications(withBundleIdentifier: claudeDesktopBundleID)
        guard !apps.isEmpty else { return false }
        apps.forEach { $0.terminate() }
        for _ in 0..<40 where claudeDesktopRunning { Thread.sleep(forTimeInterval: 0.5) }
        return true
    }

    @discardableResult
    static func run(_ bin: String, _ args: [String]) throws -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: bin)
        p.arguments = args
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = [home.appendingPathComponent(".local/bin").path, "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"].joined(separator: ":")
        p.environment = env
        let out = Pipe()
        p.standardOutput = out; p.standardError = out
        p.standardInput = FileHandle.nullDevice
        try p.run()
        // Read before waiting: a full pipe would block the child and waitUntilExit would never return.
        let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { throw ToolError.bad(L("\(URL(fileURLWithPath: bin).lastPathComponent) \(args.joined(separator: " ")) が失敗しました：\(text.suffix(300))", "\(URL(fileURLWithPath: bin).lastPathComponent) \(args.joined(separator: " ")) failed: \(text.suffix(300))")) }
        return text
    }
}

struct MCPSettingsSection: View {
    @State private var statuses: [MCPClient: MCPRegistrar.Status] = [:]
    @State private var message: String?

    var body: some View {
        Section(L("MCP（外部の AI から操作）", "MCP (control from external AI)")) {
            Text(L("Claude・Codex・Grok から TrackFlow のプロジェクト・企画・タスク・作業記録・ポモドーロを操作できます。カレンダーへの書き込み、フォルダの移動、ゴミ箱、すべてを集めて保存は、AI からは依頼だけが届き、このアプリで確認してから実行します。", "Claude, Codex and Grok can operate TrackFlow projects, plans, tasks, work logs and Pomodoro. For calendar writes, folder moves, Trash and Collect All and Save, the AI only sends a request, and it runs after you confirm it in this app."))
                .font(.caption).foregroundStyle(.secondary)
            LabeledContent(L("プログラムの場所", "Program location")) {
                Text(MCPRegistrar.helperPath.replacingOccurrences(of: NSHomeDirectory(), with: "~")).font(.caption)
                    .textSelection(.enabled).lineLimit(1).truncationMode(.middle).help(MCPRegistrar.helperPath)
            }
            ForEach(MCPClient.allCases) { c in
                HStack {
                    Text(c.label)
                    Spacer()
                    switch statuses[c] ?? .notRegistered {
                    case .registered: Label(L("登録済み", "Registered"), systemImage: "checkmark.circle.fill").foregroundStyle(Theme.good)
                    case .otherPath: Text(L("別の場所で登録済み", "Registered at another location")).foregroundStyle(Theme.critical).help(L("アプリを移動した場合は登録し直してください", "If you moved the app, register again"))
                    case .notRegistered: Text(L("未登録", "Not registered")).foregroundStyle(.secondary)
                    case .clientMissing: Text(L("見つかりません", "Not found")).foregroundStyle(.secondary)
                    }
                    if statuses[c] != .registered && statuses[c] != .clientMissing {
                        Button((statuses[c] == .notRegistered || statuses[c] == nil ? L("登録", "Register") : L("登録し直す", "Register Again"))
                               + (c == .claudeDesktop && MCPRegistrar.claudeDesktopRunning ? L("（Claude を終了して起動し直す）", " (quit and relaunch Claude)") : "")) {
                            message = L("\(c.label) に登録しています…", "Registering with \(c.label)…")
                            Task.detached {
                                let result: String
                                do { try MCPRegistrar.register(c); result = L("\(c.label) に登録しました。\(c == .claudeDesktop ? "Claude Desktop を開くと使えます（起動中だった場合は起動し直しました）。" : "次に起動したセッションから使えます。")", "Registered with \(c.label). \(c == .claudeDesktop ? "It is ready once you open Claude Desktop (it was relaunched if it was running)." : "It is available from the next session you start.")") }
                                catch { result = error.localizedDescription }
                                await MainActor.run { message = result; refresh() }
                            }
                        }
                    }
                }
            }
            Text(L("Grok Bot アプリは、MCP サーバーをアプリ内の設定（アカウントの設定）から読み込みます。Grok Bot の MCP 設定で、名前「trackflow」、コマンドに上の「プログラムの場所」を指定して追加してください（stdio）。", "The Grok Bot app loads MCP servers from its in-app settings (account settings). In Grok Bot's MCP settings, add a server named “trackflow” and set the command to the “Program location” above (stdio)."))
                .font(.caption).foregroundStyle(.secondary)
            Button(L("プログラムの場所をコピー", "Copy Program Location")) {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(MCPRegistrar.helperPath, forType: .string)
                message = L("コピーしました", "Copied")
            }
            if let m = message { Text(m).font(.caption) }
        }
        .onAppear(perform: refresh)
    }

    func refresh() { for c in MCPClient.allCases { statuses[c] = MCPRegistrar.status(c) } }
}
