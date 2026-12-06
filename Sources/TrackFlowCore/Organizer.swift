import Foundation

/// One planned folder move: the "<Name> Project" folder plus related files lying next to it (e.g. "<name>_mix.wav").
public struct ProjectMove: Codable, Equatable, Sendable {
    public var projectID: Int64
    public var name: String
    public var from: URL
    public var to: URL
    public var related: [URL]
    public var reason: String
    /// Names of the folders the project is leaving (e.g. "request2026", "あまねもも"), kept as tags.
    public var tags: [String] = []
    /// Kind guessed from folder names (only for unclassified projects); applied when the move runs.
    public var inferredKind: ProjectKind?
}

public struct MoveLog: Codable, Sendable {
    public struct Entry: Codable, Sendable {
        public var projectID: Int64
        public var from: String
        public var to: String
        public var related: [[String]]   // [from, to]
        public var addedTags: [String]? = nil
        public var previousKind: ProjectKind? = nil
    }
    public var date: Date
    public var entries: [Entry]
}

public enum OrganizerError: Error, LocalizedError {
    case destinationExists(String)
    case moveFailed(String)
    /// A run stopped part-way. `log` is the undo log of what did move (nil when nothing moved).
    case interrupted(log: URL?, reason: String)
    case notAnExport(String)

    public var errorDescription: String? {
        switch self {
        case .destinationExists(let p): L("移動先にすでに同名のものがあります：\(p)", "An item with the same name already exists at the destination: \(p)")
        case .moveFailed(let p): L("移動を確認できませんでした：\(p)", "Could not confirm the move: \(p)")
        case .interrupted(_, let reason): reason
        case .notAnExport(let f): L("このプロジェクトの書き出しファイルではないため、ゴミ箱に移しません：\(f)", "This is not an export file of this project, so it will not be moved to the Trash: \(f)")
        }
    }
}

/// Folder layout: <root>/{Works,Demos,Ideas,Unsorted}/<year>/<Name> Project, completed → Completed/<year>, on hold → OnHold/<year>.
public enum Organizer {
    /// Kind suggested by the folders a project lives in ("idea/…" → アイデア, "demo" → デモ, "request…/依頼" → 作品).
    public static func inferredKind(_ p: Project) -> ProjectKind? {
        guard p.kind == .unclassified else { return nil }
        let parts = URL(fileURLWithPath: key(p.path)).deletingLastPathComponent().pathComponents.map { $0.lowercased() }
            .dropFirst(URL(fileURLWithPath: key(p.root)).pathComponents.count)
        if parts.contains(where: { $0.contains("request") || $0.contains("依頼") || $0.contains("commission") || $0 == "works" }) { return .work }
        if parts.contains(where: { $0.contains("demo") || $0.contains("デモ") }) { return .demo }
        if parts.contains(where: { $0.contains("idea") || $0.contains("アイデア") || $0.contains("アイディア") }) { return .idea }
        return nil
    }

    public static func kindFolder(_ p: Project) -> String {
        switch p.status {
        case .completed: return "Completed"
        case .archived: return "OnHold"
        case .active:
            switch p.kind {
            case .work: return "Works"
            case .demo: return "Demos"
            case .idea: return "Ideas"
            case .unclassified: return "Unsorted"
            }
        }
    }

    /// Year the project started: start date, else the earlier of the folder creation and the first snapshot.
    static func year(_ p: Project, firstSnapshot: Date?) -> Int {
        var q = p
        if q.folderCreated == nil { q.folderCreated = (try? FileManager.default.attributesOfItem(atPath: p.path)[.creationDate] as? Date) ?? nil }
        let d = q.start(firstSnapshot: firstSnapshot)?.date ?? p.createdAt
        return Calendar.current.component(.year, from: d)
    }

    /// macOS exposes /var, /tmp and /etc both with and without the /private prefix.
    public static func key(_ path: String) -> String {
        let n = Collector.normalize(path)
        return n.hasPrefix("/private/") ? String(n.dropFirst("/private".count)) : n
    }

    public static func plan(_ projects: [Project], firstSnapshot: [Int64: Date]) -> [ProjectMove] {
        let fm = FileManager.default
        var claimed = Set<String>()
        var moves: [ProjectMove] = []
        for original in projects.sorted(by: { $0.name < $1.name }) {
            var p = original
            let inferred = inferredKind(p)
            if let k = inferred { p.kind = k }
            let from = URL(fileURLWithPath: p.path)
            let root = URL(fileURLWithPath: p.root)
            let dir = root.appendingPathComponent(kindFolder(p)).appendingPathComponent(String(year(p, firstSnapshot: firstSnapshot[p.id])))
            var to = dir.appendingPathComponent(from.lastPathComponent)
            if key(to.path) == key(from.path) { continue }   // already in place
            var n = 2
            while fm.fileExists(atPath: to.path) || claimed.contains(key(to.path).lowercased()) {
                to = dir.appendingPathComponent("\(from.lastPathComponent) \(n)"); n += 1
            }
            claimed.insert(key(to.path).lowercased())
            moves.append(ProjectMove(projectID: p.id, name: p.name, from: from, to: to, related: relatedFiles(of: p, folder: from),
                                     reason: "\(kindFolder(p))/\(year(p, firstSnapshot: firstSnapshot[p.id]))",
                                     tags: folderTags(of: p, folder: from).filter { !p.tags.contains($0) }, inferredKind: inferred))
        }
        return moves
    }

    static let genericFolders: Set<String> = ["idea", "ideas", "works", "demos", "unsorted", "completed", "onhold", "project", "projects",
                                               "ableton projects", "vocaloid data"]

    /// Intermediate folder names between the tracked root and the project folder, minus years, months and generic words.
    static func folderTags(of p: Project, folder: URL) -> [String] {
        let rootParts = URL(fileURLWithPath: key(p.root)).pathComponents
        let parts = URL(fileURLWithPath: key(folder.path)).deletingLastPathComponent().pathComponents
        guard parts.starts(with: rootParts) else { return [] }
        let base = p.name.lowercased()
        return parts.dropFirst(rootParts.count).filter { c in
            let l = c.lowercased()
            let digits = c.filter(\.isNumber)
            let isDate = !digits.isEmpty && c.count - digits.count <= 2   // 2026, 2026年, 2026年10月 …
            return !genericFolders.contains(l) && !isDate && !l.hasPrefix(base) && !base.hasPrefix(l.replacingOccurrences(of: " project", with: ""))
                && !l.hasSuffix(" project")
        }
    }

    public static func isCloud(_ path: String) -> Bool { path.contains("/Library/CloudStorage/") || path.contains("/Mobile Documents/") }

    /// Files (not folders) next to the project folder whose name contains the project name, e.g. bounces and MIDI.
    static func relatedFiles(of p: Project, folder: URL) -> [URL] {
        let parent = folder.deletingLastPathComponent()
        guard key(parent.path) != key(p.root) else { return [] }   // never sweep the tracked root itself
        let base = p.name.lowercased()
        guard base.count >= 3 else { return [] }
        let items = (try? FileManager.default.contentsOfDirectory(at: parent, includingPropertiesForKeys: [.isDirectoryKey])) ?? []
        let isDir = { (u: URL) in (try? u.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
        // Sibling projects with a longer name that also starts with ours ("Love Song" next to "Love") own their exports.
        let longerSiblings = items.filter(isDir).map { $0.lastPathComponent.lowercased() }
            .filter { $0.hasSuffix(" project") }.map { String($0.dropLast(" project".count)) }
            .filter { $0.count > base.count && $0.hasPrefix(base) }
        // "<name>", "<name>_mix", "<name> 2", "<name>-master" …: the name, then the end or a separator.
        func startsWithName(_ file: String, _ name: String) -> Bool {
            let stem = (file as NSString).deletingPathExtension.lowercased()
            guard stem.hasPrefix(name) else { return false }
            return stem.count == name.count || " _-.([".contains(stem[stem.index(stem.startIndex, offsetBy: name.count)])
        }
        return items.filter { u in
            let n = u.lastPathComponent
            return !isDir(u) && !n.hasPrefix(".") && startsWithName(n, base) && !longerSiblings.contains { startsWithName(n, $0) }
        }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    /// Moves folders (same volume, rename) and re-points TrackFlow's records at the new paths. Returns the undo log.
    @discardableResult
    public static func execute(_ moves: [ProjectMove], store: Store, logDir: URL, afterMove: (() throws -> Void)? = nil) throws -> URL {
        let fm = FileManager.default
        var entries: [MoveLog.Entry] = []
        try fm.createDirectory(at: logDir, withIntermediateDirectories: true)
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd HHmmss"
        let url = logDir.appendingPathComponent("organize [\(f.string(from: Date()))] \(UUID().uuidString.prefix(4)).json")
        // The log is rewritten after every project, so a failure part-way still leaves an undo record for what moved.
        func saveLog() throws { try JSONEncoder().encode(MoveLog(date: Date(), entries: entries)).write(to: url) }
        do {
            for m in moves {
                if fm.fileExists(atPath: m.to.path) { throw OrganizerError.destinationExists(m.to.path) }
                try fm.createDirectory(at: m.to.deletingLastPathComponent(), withIntermediateDirectories: true)
                try fm.moveItem(at: m.from, to: m.to)
                guard fm.fileExists(atPath: m.to.path), !fm.fileExists(atPath: m.from.path) else { throw OrganizerError.moveFailed(m.to.path) }
                // The folder has moved: record it before anything else can fail, so the undo log never misses it.
                entries.append(.init(projectID: m.projectID, from: m.from.path, to: m.to.path, related: []))
                try saveLog()
                var related: [[String]] = []
                do {
                    try afterMove?()
                    for r in m.related {
                        let dest = m.to.deletingLastPathComponent().appendingPathComponent(r.lastPathComponent)
                        guard !fm.fileExists(atPath: dest.path) else { continue }   // never overwrite; leave it where it was
                        try fm.moveItem(at: r, to: dest)
                        related.append([r.path, dest.path])
                    }
                    try relocate(store: store, projectID: m.projectID, from: m.from, to: m.to)
                } catch {
                    // Put this project back as it was, so the folders and TrackFlow's records agree, then stop.
                    for r in related.reversed() { try? fm.moveItem(atPath: r[1], toPath: r[0]) }
                    if (try? fm.moveItem(at: m.to, to: m.from)) != nil { entries.removeLast() } else { entries[entries.count - 1].related = related }
                    throw error
                }
                entries[entries.count - 1].related = related
                entries[entries.count - 1].addedTags = m.tags
                entries[entries.count - 1].previousKind = m.inferredKind == nil ? nil : .unclassified
                try saveLog()
                for t in m.tags { try store.addTag(projectID: m.projectID, t) }
                if let k = m.inferredKind { try store.setKind(projectID: m.projectID, k) }
                removeEmptyParents(of: m.from, root: rootOf(m, store: store))
            }
        } catch {
            if entries.isEmpty { try? fm.removeItem(at: url) } else { try? saveLog() }
            let reason = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            throw OrganizerError.interrupted(log: entries.isEmpty ? nil : url, reason: reason)
        }
        try saveLog()
        return url
    }

    /// Moves everything back (reverse order) and restores the records.
    public static func undo(_ logURL: URL, store: Store) throws {
        let fm = FileManager.default
        let log = try JSONDecoder().decode(MoveLog.self, from: Data(contentsOf: logURL))
        var remaining = log.entries
        for e in log.entries.reversed() {
            let from = URL(fileURLWithPath: e.from), to = URL(fileURLWithPath: e.to)
            switch (fm.fileExists(atPath: from.path), fm.fileExists(atPath: to.path)) {
            case (true, false):
                break   // an earlier undo moved the folder back and stopped before the records: finish the rest
            case (true, true):
                throw OrganizerError.destinationExists(from.path)
            default:
                try fm.createDirectory(at: from.deletingLastPathComponent(), withIntermediateDirectories: true)
                try fm.moveItem(at: to, to: from)
            }
            for r in e.related where r.count == 2 && fm.fileExists(atPath: r[1]) && !fm.fileExists(atPath: r[0]) {
                try fm.moveItem(atPath: r[1], toPath: r[0])
            }
            try relocate(store: store, projectID: e.projectID, from: to, to: from)
            for t in e.addedTags ?? [] { try store.removeTag(projectID: e.projectID, t) }
            if let k = e.previousKind { try store.setKind(projectID: e.projectID, k) }
            let root = (try? store.projects())?.first { $0.id == e.projectID }?.root ?? "/"
            removeEmptyParents(of: to, root: URL(fileURLWithPath: root))
            // Drop what is back in place, so an undo that stops part-way can be run again for the rest.
            remaining.removeLast()
            try JSONEncoder().encode(MoveLog(date: log.date, entries: remaining)).write(to: logURL)
        }
        try? fm.removeItem(at: logURL)
    }

    static func relocate(store: Store, projectID: Int64, from: URL, to: URL) throws {
        // The project row uses the scanner's form of the path so the next scan finds the same project.
        try store.relocate(projectID: projectID, oldFolderKey: key(from.path), newFolder: to.path,
                           newProjectPath: to.standardizedFileURL.path, key: key)
    }

    /// Removes folders left empty by a move (ignoring .DS_Store), walking up while they stay empty.
    static func rootOf(_ m: ProjectMove, store: Store) -> URL {
        URL(fileURLWithPath: (try? store.projects())?.first { $0.id == m.projectID }?.root ?? "/")
    }

    static func removeEmptyParents(of moved: URL, root: URL) {
        let fm = FileManager.default
        var dir = moved.deletingLastPathComponent()
        let stop = key(root.path)
        for _ in 0..<6 {
            let k = key(dir.path)
            guard k.hasPrefix(stop + "/"), k != stop else { return }   // never remove the tracked root or anything outside it
            let items = ((try? fm.contentsOfDirectory(atPath: dir.path)) ?? ["?"]).filter { $0 != ".DS_Store" && $0 != "Icon\r" }
            guard items.isEmpty else { return }
            try? fm.removeItem(at: dir)
            dir = dir.deletingLastPathComponent()
        }
    }

    // MARK: Cleanup candidates

    /// Ideas/unsorted projects not saved for `idleDays` with a score below `maxScore`. Nothing is removed automatically.
    public static func cleanupCandidates(_ items: [(Project, Date?, Double)], now: Date, idleDays: Int, maxScore: Double) -> [Project] {
        let limit = now.addingTimeInterval(-Double(idleDays) * 86400)
        return items.filter { p, last, score in
            p.status != .completed && [.idea, .unclassified].contains(p.kind) && (last ?? .distantPast) < limit && score < maxScore
        }.map(\.0).sorted { $0.name < $1.name }
    }

    /// Moves a project folder to the Trash (recoverable) and drops it from TrackFlow.
    public static func trash(_ p: Project, store: Store) throws {
        try trashFolder(p)
        try store.deleteProject(p.id)
    }

    /// Only the folder (and, when asked, its exports beside it); the caller removes the project row once anything tied
    /// to it (calendar events) is cleaned up. `alsoTrash` must be among `exports(of:)`; anything else is refused first.
    public static func trashFolder(_ p: Project, alsoTrash: [URL] = [],
                                   using trash: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }) throws {
        let allowed = Set(exports(of: p).map { key($0.path) })
        if let stray = alsoTrash.first(where: { !allowed.contains(key($0.path)) }) {
            throw OrganizerError.notAnExport(stray.lastPathComponent)
        }
        try trash(URL(fileURLWithPath: p.path))
        for f in alsoTrash where FileManager.default.fileExists(atPath: f.path) { try trash(f) }
    }

    /// Files beside the project folder that belong to it (exports such as "<name>_mix.wav"), as organize moves them.
    public static func exports(of p: Project) -> [URL] { relatedFiles(of: p, folder: URL(fileURLWithPath: p.path)) }

    /// Total size of a folder in bytes.
    public static func size(of folder: URL) -> Int64 {
        guard let e = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.totalFileAllocatedSizeKey, .isRegularFileKey]) else { return 0 }
        var total: Int64 = 0
        for case let u as URL in e {
            let v = try? u.resourceValues(forKeys: [.totalFileAllocatedSizeKey, .isRegularFileKey])
            if v?.isRegularFile == true { total += Int64(v?.totalFileAllocatedSize ?? 0) }
        }
        return total
    }
}
