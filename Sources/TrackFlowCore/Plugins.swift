import Foundation
import SQLite3

// MARK: Plug-ins referenced by sets

public enum PluginFormat: String, Codable, Sendable, CaseIterable {
    case vst3, au, vst2, clap
    public var label: String {
        switch self {
        case .vst3: "VST3"
        case .au: "AU"
        case .vst2: "VST"
        case .clap: "CLAP"
        }
    }
}

/// A third-party plug-in as a Live set refers to it. Ableton's own devices are other elements and never appear here.
public struct PluginRef: Hashable, Codable, Sendable {
    public var format: PluginFormat
    /// VST3: class id as a UUID string; AU: "type:subtype:manufacturer"; VST: unique id.
    public var uid: String
    public var name: String
    public var vendor: String
    public init(format: PluginFormat, uid: String, name: String, vendor: String) {
        self.format = format; self.uid = uid; self.name = name; self.vendor = vendor
    }
}

public enum PluginExtractor {

    static let valueRegexes: [String: NSRegularExpression] = Dictionary(uniqueKeysWithValues:
        ["Name", "Manufacturer", "ComponentType", "ComponentSubType", "ComponentManufacturer", "Path", "PlugName", "UniqueId"].map {
            ($0, try! NSRegularExpression(pattern: "<\($0) Value=\"([^\"]*)\""))
        })
    static let fieldRegex = try! NSRegularExpression(pattern: "<Fields\\.([0-3]) Value=\"(-?\\d+)\"")

    static func value(_ tag: String, in block: String) -> String? {
        guard let re = valueRegexes[tag] else { return nil }
        for m in re.matches(in: block, range: NSRange(block.startIndex..., in: block)) {
            if let r = Range(m.range(at: 1), in: block), !block[r].isEmpty { return unescape(String(block[r])) }
        }
        return nil
    }

    static func unescape(_ s: String) -> String {
        s.replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">").replacingOccurrences(of: "&amp;", with: "&")
    }

    /// Four signed 32-bit fields → "xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx" (as in Live's plug-in database).
    static func vst3UID(_ fields: [Int64]) -> String? {
        guard fields.count == 4 else { return nil }
        let h = fields.map { String(format: "%08x", UInt32(truncatingIfNeeded: $0)) }.joined()
        let c = Array(h)
        return [String(c[0..<8]), String(c[8..<12]), String(c[12..<16]), String(c[16..<20]), String(c[20..<32])].joined(separator: "-")
    }

    static func fourCC(_ v: String?) -> String {
        guard let v, let i = Int64(v) else { return "" }
        let u = UInt32(truncatingIfNeeded: i)
        let bytes = [UInt8(u >> 24 & 0xff), UInt8(u >> 16 & 0xff), UInt8(u >> 8 & 0xff), UInt8(u & 0xff)]
        return String(bytes: bytes, encoding: .macOSRoman) ?? String(u)
    }

    /// Plug-in → number of instances in the set.
    public static func extract(xml: String) -> [PluginRef: Int] { extract(xmlData: Data(xml.utf8)) }

    static let openTag = Data("<PluginDesc>".utf8), closeTag = Data("</PluginDesc>".utf8)

    /// Byte-level search for the blocks (String searching a 40 MB set is ~5x slower); only the small blocks become Strings.
    public static func extract(xmlData xml: Data) -> [PluginRef: Int] {
        var out: [PluginRef: Int] = [:]
        var cursor = xml.startIndex
        while let open = xml.range(of: openTag, in: cursor..<xml.endIndex),
              let close = xml.range(of: closeTag, in: open.upperBound..<xml.endIndex) {
            cursor = close.upperBound
            let block = String(decoding: xml[open.upperBound..<close.lowerBound], as: UTF8.self)
            if let ref = parse(block: block) { out[ref, default: 0] += 1 }
        }
        return out
    }

    static func parse(block: String) -> PluginRef? {
        var ref: PluginRef?
        if block.contains("<Vst3PluginInfo") {
            var fields: [Int: Int64] = [:]
            for f in fieldRegex.matches(in: block, range: NSRange(block.startIndex..., in: block)) {
                guard let ir = Range(f.range(at: 1), in: block), let vr = Range(f.range(at: 2), in: block), let i = Int(block[ir]) else { continue }
                if fields[i] == nil { fields[i] = Int64(block[vr]) }
            }
            let uid = vst3UID((0..<4).compactMap { fields[$0] }) ?? ""
            ref = PluginRef(format: .vst3, uid: uid, name: value("Name", in: block) ?? "", vendor: "")
        } else if block.contains("<AuPluginInfo") {
            let uid = [fourCC(value("ComponentType", in: block)), fourCC(value("ComponentSubType", in: block)), fourCC(value("ComponentManufacturer", in: block))].joined(separator: ":")
            ref = PluginRef(format: .au, uid: uid, name: value("Name", in: block) ?? "", vendor: value("Manufacturer", in: block) ?? "")
        } else if block.contains("<VstPluginInfo") {
            let path = value("Path", in: block) ?? ""
            let name = value("PlugName", in: block) ?? URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
            ref = PluginRef(format: .vst2, uid: value("UniqueId", in: block) ?? "", name: name, vendor: "")
        }
        guard let ref, !(ref.uid.isEmpty && ref.name.isEmpty) else { return nil }
        return ref
    }

    public static func extract(alsFile url: URL) throws -> [PluginRef: Int] {
        extract(xmlData: try Gzip.decompress(Data(contentsOf: url)))
    }
}

// MARK: Installed plug-ins

public struct InstalledPlugin: Identifiable, Equatable, Sendable {
    public var id: String { path }
    public var path: String
    public var format: PluginFormat
    /// File name without extension ("FabFilter Pro-Q 3"); the same across formats for most vendors.
    public var bundleName: String
    public var vendor: String
    public var version: String
    /// Plug-in names inside the bundle (a shell like WaveShell holds many).
    public var names: [String]
    public var vst3IDs: [String]
    public var bundleIdentifierIsApple = false
    public var productKey: String { PluginCatalog.normalize(bundleName) }
}

public struct PluginUse: Sendable {
    public var projectID: Int64
    public var snapshotTakenAt: Date
    /// From the project's latest snapshot (what the project uses now).
    public var latest: Bool
    public var ref: PluginRef
    public var instances: Int
    public init(projectID: Int64, snapshotTakenAt: Date, latest: Bool, ref: PluginRef, instances: Int) {
        self.projectID = projectID; self.snapshotTakenAt = snapshotTakenAt; self.latest = latest; self.ref = ref; self.instances = instances
    }
}

public struct PluginUsage: Equatable, Sendable {
    public var projectIDs: Set<Int64> = []
    public var latestProjectIDs: Set<Int64> = []
    public var lastUsed: Date?
    public var instances = 0
}

public struct PluginProduct: Identifiable, Sendable {
    public var id: String { key }
    public var key: String
    public var name: String
    public var vendor: String
    public var installs: [InstalledPlugin]
    public var usage: PluginUsage
    /// Used by any snapshot of any project (any format): never offered for removal.
    public var isUsed: Bool { !usage.projectIDs.isEmpty }
    /// Parts of macOS (Apple's own components) are never offered for removal either.
    public var isSystem: Bool { vendor.lowercased() == "apple" || installs.contains { $0.bundleIdentifierIsApple } }
    public var formats: [PluginFormat] { Array(Set(installs.map(\.format))).sorted { $0.rawValue < $1.rawValue } }
}

public enum PluginError: Error, LocalizedError {
    case inUse(String), outsidePluginFolders(String)
    public var errorDescription: String? {
        switch self {
        case .inUse(let n): L("「\(n)」はプロジェクトで使われているため削除できません", "\"\(n)\" is used by a project and can't be deleted")
        case .outsidePluginFolders(let p): L("プラグインのフォルダの外にあるため削除できません：\(p)", "It is outside the plug-in folders, so it can't be deleted: \(p)")
        }
    }
}

public enum PluginCatalog {
    public static let defaultDirs: [URL] = {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return ["Components", "VST3", "VST", "CLAP"].flatMap { sub in
            [URL(fileURLWithPath: "/Library/Audio/Plug-Ins").appendingPathComponent(sub), home.appendingPathComponent("Library/Audio/Plug-Ins").appendingPathComponent(sub)]
        }
    }()

    public static let defaultLiveDatabase = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Ableton/Live Database/Live-plugins-1.db")

    public static func normalize(_ s: String) -> String { s.lowercased().filter { $0.isLetter || $0.isNumber } }

    static func format(of url: URL) -> PluginFormat? {
        switch url.pathExtension.lowercased() {
        case "vst3": .vst3
        case "component": .au
        case "vst": .vst2
        case "clap": .clap
        default: nil
        }
    }

    struct LiveEntry { var id: String; var name: String; var vendor: String; var version: String }

    /// Live's own scan results: module path → VST3 classes with vendor and version.
    static func liveEntries(_ db: URL) -> [String: [LiveEntry]] {
        var h: OpaquePointer?
        guard sqlite3_open_v2(db.path, &h, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { sqlite3_close(h); return [:] }
        defer { sqlite3_close(h) }
        var stmt: OpaquePointer?
        let sql = "SELECT m.path, p.dev_identifier, p.name, p.vendor, p.version FROM plugins p JOIN plugin_modules m ON m.module_id = p.module_id"
        guard sqlite3_prepare_v2(h, sql, -1, &stmt, nil) == SQLITE_OK else { return [:] }
        defer { sqlite3_finalize(stmt) }
        func col(_ i: Int32) -> String { sqlite3_column_text(stmt, i).map { String(cString: $0) } ?? "" }
        var out: [String: [LiveEntry]] = [:]
        while sqlite3_step(stmt) == SQLITE_ROW {
            let id = col(1).split(separator: ":").last.map(String.init) ?? ""
            out[URL(fileURLWithPath: col(0)).standardizedFileURL.path, default: []].append(LiveEntry(id: id.lowercased(), name: col(2), vendor: col(3), version: col(4)))
        }
        return out
    }

    public static func scanInstalled(dirs: [URL] = defaultDirs, liveDatabase: URL = defaultLiveDatabase) -> [InstalledPlugin] {
        let live = liveEntries(liveDatabase)
        var out: [InstalledPlugin] = []
        for dir in dirs {
            let items = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
            for url in items {
                guard let fmt = format(of: url) else { continue }
                let plist = (try? Data(contentsOf: url.appendingPathComponent("Contents/Info.plist")))
                    .flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any] } ?? [:]
                let bundleName = url.deletingPathExtension().lastPathComponent
                var names: [String] = []
                var vendor = ""
                var version = plist["CFBundleShortVersionString"] as? String ?? ""
                var ids: [String] = []
                if let comps = plist["AudioComponents"] as? [[String: Any]] {
                    for c in comps {
                        let full = c["name"] as? String ?? ""
                        if let colon = full.firstIndex(of: ":") {
                            vendor = vendor.isEmpty ? String(full[..<colon]).trimmingCharacters(in: .whitespaces) : vendor
                            names.append(String(full[full.index(after: colon)...]).trimmingCharacters(in: .whitespaces))
                        } else if !full.isEmpty { names.append(full) }
                    }
                }
                if let entries = live[url.standardizedFileURL.path] {
                    ids = entries.map(\.id)
                    names += entries.map(\.name)
                    if vendor.isEmpty { vendor = entries.first { !$0.vendor.isEmpty }?.vendor ?? "" }
                    if version.isEmpty { version = entries.first?.version ?? "" }
                }
                if vendor.isEmpty, let bid = plist["CFBundleIdentifier"] as? String {
                    let parts = bid.split(separator: ".")
                    if parts.count >= 2 { vendor = String(parts[1]) }
                }
                if names.isEmpty { names = [bundleName] }
                var seen = Set<String>()
                names = names.filter { seen.insert($0).inserted }
                out.append(InstalledPlugin(path: url.path, format: fmt, bundleName: bundleName, vendor: vendor, version: version, names: names, vst3IDs: ids,
                                           bundleIdentifierIsApple: (plist["CFBundleIdentifier"] as? String ?? "").hasPrefix("com.apple.")))
            }
        }
        return out.sorted { ($0.bundleName.lowercased(), $0.format.rawValue) < ($1.bundleName.lowercased(), $1.format.rawValue) }
    }

    /// Which installed product a reference points to: by VST3 class id first, then by name (all formats), conservatively.
    public static func resolverPublic(_ installed: [InstalledPlugin]) -> (PluginRef) -> Set<String> { resolver(installed) }

    static func resolver(_ installed: [InstalledPlugin]) -> (PluginRef) -> Set<String> {
        var byID: [String: String] = [:]
        var byName: [String: Set<String>] = [:]
        for i in installed {
            for id in i.vst3IDs { byID[id] = i.productKey }
            for n in i.names + [i.bundleName] { byName[normalize(n), default: []].insert(i.productKey) }
            if !i.vendor.isEmpty { for n in i.names { byName[normalize(i.vendor + n), default: []].insert(i.productKey) } }
        }
        return { ref in
            var keys = Set<String>()
            if let k = byID[ref.uid.lowercased()] { keys.insert(k) }
            let n = normalize(ref.name)
            if !n.isEmpty {
                keys.formUnion(byName[n] ?? [])
                if !ref.vendor.isEmpty { keys.formUnion(byName[normalize(ref.vendor + ref.name)] ?? []) }
            }
            return keys
        }
    }

    public static func products(installed: [InstalledPlugin], uses: [PluginUse]) -> [PluginProduct] {
        let resolve = resolver(installed)
        var usage: [String: PluginUsage] = [:]
        for u in uses {
            for key in resolve(u.ref) {
                var x = usage[key, default: PluginUsage()]
                x.projectIDs.insert(u.projectID)
                if u.latest { x.latestProjectIDs.insert(u.projectID); x.instances += u.instances }
                x.lastUsed = max(x.lastUsed ?? .distantPast, u.snapshotTakenAt)
                usage[key] = x
            }
        }
        return Dictionary(grouping: installed, by: \.productKey).map { key, group in
            let preferred = group.first { $0.format == .vst3 } ?? group[0]
            return PluginProduct(key: key, name: preferred.bundleName, vendor: group.first { !$0.vendor.isEmpty }?.vendor ?? "",
                                 installs: group.sorted { $0.format.rawValue < $1.format.rawValue }, usage: usage[key] ?? PluginUsage())
        }
        .sorted { $0.name.lowercased() < $1.name.lowercased() }
    }

    /// Products no tracked set has ever used.
    public static func candidates(_ products: [PluginProduct]) -> [PluginProduct] { products.filter { !$0.isUsed && !$0.isSystem } }

    /// Plug-ins sets use that are not installed (Live would show them as missing).
    public static func missing(uses: [PluginUse], installed: [InstalledPlugin]) -> [PluginRef] {
        let resolve = resolver(installed)
        var seen = Set<String>()
        return uses.map(\.ref).filter { resolve($0).isEmpty && seen.insert($0.format.rawValue + $0.uid + $0.name).inserted }
            .sorted { $0.name < $1.name }
    }

    /// Last check before moving bundles to the Trash: never a used product, never anything outside the plug-in folders.
    public static func checkRemovable(_ items: [InstalledPlugin], products: [PluginProduct], pluginDirs: [URL] = defaultDirs) throws {
        let used = Set(products.filter { $0.isUsed || $0.isSystem }.map(\.key))
        let roots = pluginDirs.map { $0.standardizedFileURL.path + "/" }
        for i in items {
            if used.contains(i.productKey) { throw PluginError.inUse(i.bundleName) }
            let p = URL(fileURLWithPath: i.path).standardizedFileURL
            guard format(of: p) != nil, roots.contains(where: { p.path.hasPrefix($0) && !p.path.dropFirst($0.count).contains("/") }) else {
                throw PluginError.outsidePluginFolders(i.path)
            }
        }
    }

    /// Bundles whose folder this user cannot write (e.g. /Library/Audio/Plug-Ins) need the Finder (admin password) to move.
    public static func needsAdmin(_ path: String) -> Bool {
        !FileManager.default.isWritableFile(atPath: URL(fileURLWithPath: path).deletingLastPathComponent().path)
    }

    public static func size(of path: String) -> Int64 {
        let url = URL(fileURLWithPath: path)
        guard let e = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.totalFileAllocatedSizeKey]) else { return 0 }
        var total: Int64 = 0
        for case let f as URL in e { total += Int64((try? f.resourceValues(forKeys: [.totalFileAllocatedSizeKey]).totalFileAllocatedSize) ?? 0) }
        return total
    }

    /// Other DAWs installed on this Mac (plug-ins unused in Live may still be used there).
    public static func otherDAWs(applications: URL = URL(fileURLWithPath: "/Applications")) -> [String] {
        let known = ["Logic Pro", "GarageBand", "FL Studio", "Studio One", "Cubase", "Nuendo", "Pro Tools", "Bitwig Studio", "REAPER", "Reaper", "LUNA", "Digital Performer", "Reason"]
        let apps = (try? FileManager.default.contentsOfDirectory(atPath: applications.path)) ?? []
        return known.filter { k in apps.contains { $0.hasPrefix(k) && $0.hasSuffix(".app") } }
    }
}

extension PluginCatalog {
    /// Reads the plug-ins of snapshots recorded before plug-in tracking existed. A snapshot whose file is gone or has
    /// changed since cannot be read any more and is marked as scanned with nothing (its plug-ins stay unknown).
    @discardableResult
    public static func backfill(store: Store, progress: ((Int, Int) -> Void)? = nil) throws -> (read: Int, unknown: Int) {
        let todo = try store.snapshotsMissingPluginScan()
        var read = 0, unknown = 0
        let shas = Dictionary(uniqueKeysWithValues: try store.allSnapshots().map { ($0.id, $0.sha256) })
        for (i, s) in todo.enumerated() {
            progress?(i + 1, todo.count)
            let url = URL(fileURLWithPath: s.path)
            if Scanner.isDataless(url) || Archiver.isOnAbsentVolume(s.path) { continue }   // cloud-only / disk unplugged: try again later
            if FileManager.default.fileExists(atPath: s.path),
               let data = try? Data(contentsOf: url, options: .mappedIfSafe), Scanner.sha256(data) == shas[s.id].map(Snapshot.contentSHA),
               let refs = try? PluginExtractor.extract(xmlData: Gzip.decompress(data)) {
                try store.savePlugins(snapshotID: s.id, refs); read += 1
            } else {
                try store.savePlugins(snapshotID: s.id, [:], readable: false); unknown += 1
            }
        }
        return (read, unknown)
    }
}

// MARK: Vendor uninstall guidance

public enum VendorGuide {
    public struct Manager: Equatable, Sendable {
        public var app: String
        public var howTo: String
    }

    static let table: [(match: [String], app: String)] = [
        (["native instruments"], "Native Access"),
        (["izotope"], "iZotope Product Portal"),
        (["waves"], "Waves Central"),
        (["ik multimedia"], "IK Product Manager"),
        (["softube"], "Softube Central"),
        (["plugin alliance", "brainworx"], "Plugin Alliance Installation Manager"),
        (["arturia"], "Arturia Software Center"),
        (["universal audio", "uadx", "uad"], "UA Connect"),
        (["spitfire"], "Spitfire Audio"),
        (["output"], "Output Hub"),
        (["steinberg"], "Steinberg Download Assistant"),
        (["antares"], "Antares Central"),
        (["slate digital"], "Slate Digital Connect"),
        (["xln audio"], "XLN Online Installer"),
        (["celemony"], "Melodyne"),
    ]

    public static func manager(for vendor: String) -> Manager? {
        let v = vendor.lowercased()
        guard !v.isEmpty else { return nil }
        return table.first { row in row.match.contains { v == $0 || v.hasPrefix($0) || v.contains($0) && $0.count > 4 } }
            .map { Manager(app: $0.app, howTo: L("「\($0.app)」を開き、インストール済みの製品から選んでアンインストールします（細かい手順はメーカーのサポートページを確認してください）", "Open \"\($0.app)\", pick the product from the installed list and uninstall it (see the manufacturer's support page for detailed steps)")) }
    }

    /// The manager app if it is installed (for an "open" button).
    public static func appURL(_ name: String, applications: URL = URL(fileURLWithPath: "/Applications")) -> URL? {
        let fm = FileManager.default
        let direct = applications.appendingPathComponent("\(name).app")
        if fm.fileExists(atPath: direct.path) { return direct }
        // One level down: /Applications/<Vendor>/<name>.app
        for dir in (try? fm.contentsOfDirectory(at: applications, includingPropertiesForKeys: [.isDirectoryKey])) ?? [] where dir.pathExtension != "app" {
            let u = dir.appendingPathComponent("\(name).app")
            if fm.fileExists(atPath: u.path) { return u }
        }
        return nil
    }
}

// MARK: Store

extension Store {
    func createPluginTables() throws {
        try exec("""
        CREATE TABLE IF NOT EXISTS snapshot_plugins(
          snapshot_id INTEGER NOT NULL REFERENCES snapshots(id) ON DELETE CASCADE, format TEXT NOT NULL, uid TEXT NOT NULL,
          name TEXT NOT NULL, vendor TEXT NOT NULL, instances INTEGER NOT NULL, PRIMARY KEY(snapshot_id, format, uid, name));
        CREATE TABLE IF NOT EXISTS plugin_scans(snapshot_id INTEGER PRIMARY KEY REFERENCES snapshots(id) ON DELETE CASCADE,
          ok INTEGER NOT NULL DEFAULT 1);
        """)
        let cols = try query("PRAGMA table_info(plugin_scans)", []) { $0.text(1) }
        if !cols.contains("ok") {
            do { try exec("ALTER TABLE plugin_scans ADD COLUMN ok INTEGER NOT NULL DEFAULT 1") } catch StoreError.sqlite(let m) where m.contains("duplicate column") {}
            // Earlier builds recorded unreadable snapshots as "no plug-ins"; scan those again so they are marked properly.
            try exec("DELETE FROM plugin_scans WHERE snapshot_id NOT IN (SELECT DISTINCT snapshot_id FROM snapshot_plugins)")
        }
    }

    /// Records the plug-ins of one snapshot (an empty map records "scanned, none").
    public func savePlugins(snapshotID: Int64, _ refs: [PluginRef: Int], readable: Bool = true) throws {
        try sync {
            try exec("BEGIN")
            do {
                try run("DELETE FROM snapshot_plugins WHERE snapshot_id=?", [snapshotID])
                for (r, n) in refs {
                    try run("INSERT INTO snapshot_plugins(snapshot_id, format, uid, name, vendor, instances) VALUES(?,?,?,?,?,?)",
                            [snapshotID, r.format.rawValue, r.uid, r.name, r.vendor, n])
                }
                try run("INSERT OR REPLACE INTO plugin_scans(snapshot_id, ok) VALUES(?,?)", [snapshotID, readable ? 1 : 0])
                try exec("COMMIT")
            } catch { try? exec("ROLLBACK"); throw error }
        }
    }

    public func snapshotsMissingPluginScan() throws -> [(id: Int64, path: String)] {
        try sync {
            try query("SELECT id, file_path FROM snapshots WHERE id NOT IN (SELECT snapshot_id FROM plugin_scans) ORDER BY taken_at DESC", []) { ($0.int64(0), $0.text(1)) }
        }
    }

    /// Snapshots whose plug-ins are not known: never read (cloud-only) or unreadable (file gone or changed since).
    public func unknownPluginSnapshots() throws -> [(snapshotID: Int64, projectID: Int64, latest: Bool)] {
        try sync {
            try query("""
            SELECT s.id, s.project_id, s.id = (SELECT id FROM snapshots x WHERE x.project_id = s.project_id ORDER BY taken_at DESC LIMIT 1)
            FROM snapshots s LEFT JOIN plugin_scans p ON p.snapshot_id = s.id WHERE p.snapshot_id IS NULL OR p.ok = 0
            """, []) { ($0.int64(0), $0.int64(1), $0.int64(2) != 0) }
        }
    }

    /// Every recorded use, flagged when it comes from the project's latest snapshot.
    public func pluginUses() throws -> [PluginUse] {
        try sync {
            try query("""
            SELECT s.project_id, s.taken_at, s.id = (SELECT id FROM snapshots x WHERE x.project_id = s.project_id ORDER BY taken_at DESC LIMIT 1),
                   p.format, p.uid, p.name, p.vendor, p.instances
            FROM snapshot_plugins p JOIN snapshots s ON s.id = p.snapshot_id
            """, []) { r in
                PluginUse(projectID: r.int64(0), snapshotTakenAt: r.date(1)!, latest: r.int64(2) != 0,
                          ref: PluginRef(format: PluginFormat(rawValue: r.text(3)) ?? .vst3, uid: r.text(4), name: r.text(5), vendor: r.text(6)),
                          instances: Int(r.int64(7)))
            }
        }
    }
}
