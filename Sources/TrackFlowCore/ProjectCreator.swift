import Foundation

public struct NewProjectRequest: Codable, Equatable, Sendable {
    public var name: String
    public var kind: ProjectKind
    public var deadline: Date?
    /// Tracked root the project goes under (Organizer layout: <root>/<Kind>/<year>/<name> Project).
    public var root: String
    /// .als to copy as the first set; nil creates the folder only.
    public var template: String?
    public var now: Date
    public init(name: String, kind: ProjectKind, deadline: Date?, root: String, template: String?, now: Date = Date()) {
        self.name = name; self.kind = kind; self.deadline = deadline; self.root = root; self.template = template; self.now = now
    }
}

public struct TemplateOption: Identifiable, Equatable, Sendable {
    public var id: String { path }
    public var name: String
    public var path: String
    public var group: String
}

public enum ProjectCreatorError: Error, LocalizedError, Equatable {
    case invalidName(String), cloudRoot, exists(String), badTemplate(String)
    public var errorDescription: String? {
        switch self {
        case .invalidName(let n): L("使えない名前です：「\(n)」（空、/ や : を含む、. で始まる名前は使えません）", "Invalid name: \"\(n)\" (names that are empty, contain / or :, or start with . are not allowed)")
        case .cloudRoot: L("Google Drive などクラウド上のフォルダには作れません。ローカルの追跡フォルダを選んでください。", "Projects can't be created in cloud folders such as Google Drive. Choose a local tracked folder.")
        case .exists(let p): L("同じ名前のフォルダがすでにあります：\(p)", "A folder with the same name already exists: \(p)")
        case .badTemplate(let p): L("テンプレートが .als ファイルではないか、見つかりません：\(p)", "The template is not an .als file or was not found: \(p)")
        }
    }
}

public enum ProjectCreator {
    public static func validate(name raw: String) throws -> String {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 100, !name.hasPrefix("."), !name.contains("/"), !name.contains(":"),
              !name.contains("\0") else { throw ProjectCreatorError.invalidName(raw) }
        return name
    }

    /// Folder the project will be created in (not yet checked for collisions).
    public static func folder(for r: NewProjectRequest, name: String, calendar: Calendar = .current) -> URL {
        var p = Project(id: 0, path: "", name: name, root: r.root, startDate: nil, deadline: nil, status: .active, targetSeconds: 180,
                        createdAt: r.now)
        p.kind = r.kind
        return URL(fileURLWithPath: r.root).appendingPathComponent(Organizer.kindFolder(p))
            .appendingPathComponent(String(calendar.component(.year, from: r.now)))
            .appendingPathComponent("\(name) Project").standardizedFileURL
    }

    /// Creates `<root>/<Kind>/<year>/<name> Project/<name>.als`, the project row (kind, deadline, start date) and the default checklist.
    @discardableResult
    public static func create(_ r: NewProjectRequest, store: Store, calendar: Calendar = .current) throws -> Int64 {
        let name = try validate(name: r.name)
        guard !Organizer.isCloud(r.root) else { throw ProjectCreatorError.cloudRoot }
        let fm = FileManager.default
        if let t = r.template {
            var isDir: ObjCBool = false
            guard t.lowercased().hasSuffix(".als"), fm.fileExists(atPath: t, isDirectory: &isDir), !isDir.boolValue else {
                throw ProjectCreatorError.badTemplate(t)
            }
        }
        let folder = folder(for: r, name: name, calendar: calendar)
        // The folder must stay inside the root even if the name were crafted to escape it.
        guard Organizer.key(folder.path).hasPrefix(Organizer.key(URL(fileURLWithPath: r.root).standardizedFileURL.path) + "/") else {
            throw ProjectCreatorError.invalidName(r.name)
        }
        // A case-insensitive volume treats "Song" and "song" as the same folder.
        let parent = folder.deletingLastPathComponent()
        let siblings = (try? fm.contentsOfDirectory(atPath: parent.path)) ?? []
        if fm.fileExists(atPath: folder.path) || siblings.contains(where: { $0.lowercased() == folder.lastPathComponent.lowercased() }) {
            throw ProjectCreatorError.exists(folder.path)
        }
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        do {
            if let t = r.template {
                let set = folder.appendingPathComponent("\(name).als")
                try fm.copyItem(at: URL(fileURLWithPath: t), to: set)
                // A copy keeps the template's date; the first snapshot should be dated when the project was made.
                try fm.setAttributes([.modificationDate: r.now, .creationDate: r.now], ofItemAtPath: set.path)
            }
            // Record the folder the way the scanner will (standardized once it exists, root as configured),
            // otherwise the next rescan registers the same folder a second time.
            let stored = URL(fileURLWithPath: folder.path).standardizedFileURL.path
            let id = try store.upsertProject(path: stored, name: name, root: URL(fileURLWithPath: r.root).path)
            try store.setKind(projectID: id, r.kind)
            try store.setStartDate(projectID: id, calendar.startOfDay(for: r.now))
            if let d = r.deadline { try store.setDeadline(projectID: id, d) }
            for item in PlanDefaults.checklist(for: r.kind) { try store.addPlanItem(projectID: id, title: item) }
            return id
        } catch {
            try? fm.removeItem(at: folder)   // nothing of the user's is in a folder created a moment ago
            throw error
        }
    }

    /// User Library templates first, then the ones that ship with Live.
    public static func templates(userTemplates: URL = FileManager.default.homeDirectoryForCurrentUser
                                    .appendingPathComponent("Music/Ableton/User Library/Templates"),
                                 liveApps: [URL] = installedLiveApps()) -> [TemplateOption] {
        func list(_ dir: URL, _ group: String) -> [TemplateOption] {
            ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [])
                .filter { $0.pathExtension.lowercased() == "als" }
                .map { TemplateOption(name: $0.deletingPathExtension().lastPathComponent, path: $0.path, group: group) }
                .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }
        var out = list(userTemplates, "User Library")
        for app in liveApps {
            let res = app.appendingPathComponent("Contents/App-Resources")
            let builtin = res.appendingPathComponent("Builtin/Templates/DefaultLiveSet.als")
            if FileManager.default.fileExists(atPath: builtin.path) {
                out.append(TemplateOption(name: L("空のセット（Live 標準）", "Empty Set (Live default)"), path: builtin.path, group: app.deletingPathExtension().lastPathComponent))
            }
            out += list(res.appendingPathComponent("Core Library/Templates"), app.deletingPathExtension().lastPathComponent)
        }
        return out
    }

    /// Release builds of Live before betas.
    public static func installedLiveApps() -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: "/Applications"), includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.lastPathComponent.hasPrefix("Ableton Live") && $0.pathExtension == "app" }
            .sorted { ($0.lastPathComponent.contains("Beta") ? 1 : 0, $0.lastPathComponent) < ($1.lastPathComponent.contains("Beta") ? 1 : 0, $1.lastPathComponent) }
    }
}
