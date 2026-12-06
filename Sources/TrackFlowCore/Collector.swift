import Foundation

/// Where a sample referenced by a set lives, from the FileRef's RelativePathType
/// (verified on the user's sets: 3 project, 1/0 elsewhere, 6 User Library, 5 Core Library/Packs, 7 Live app bundle).
public enum RefCategory: String, CaseIterable, Codable, Sendable {
    case project, elsewhere, userLibrary, packs, builtin, other

    public var label: String {
        switch self {
        case .project: L("プロジェクト内", "In project")
        case .elsewhere: L("その他の場所", "Elsewhere")
        case .userLibrary: "User Library"
        case .packs: L("Core Library・パック", "Core Library / Packs")
        case .builtin: L("Live 本体", "Live itself")
        case .other: L("その他", "Other")
        }
    }

    static func from(type: Int) -> RefCategory {
        switch type {
        case 3: .project
        case 0, 1: .elsewhere
        case 6: .userLibrary
        case 5: .packs
        case 7: .builtin
        default: .other
        }
    }
}

public struct SampleRef: Equatable, Sendable {
    /// Absolute, unescaped path Live will resolve.
    public var path: String
    public var category: RefCategory
    public var exists: Bool
    public var size: Int64
    /// Number of FileRef elements pointing at this file.
    public var occurrences: Int
}

public struct CollectPlan: Sendable {
    public var setURL: URL
    public var projectFolder: URL
    public var refs: [SampleRef]

    public var missing: [SampleRef] { refs.filter { !$0.exists } }

    public func collectable(_ categories: Set<RefCategory>) -> [SampleRef] {
        refs.filter { $0.exists && $0.category != .project && categories.contains($0.category) }
    }

    public func bytes(for categories: Set<RefCategory>) -> Int64 {
        collectable(categories).reduce(0) { $0 + $1.size }
    }
}

public struct CollectResult: Sendable {
    public var copied: [(from: URL, to: URL)]
    public var reused: Int
    public var rewrittenRefs: Int
    public var missing: [SampleRef]
    public var backupURL: URL
    public var manifestURL: URL
}

public enum CollectError: Error, LocalizedError {
    case rewriteMismatch(expected: Int, actual: Int)
    case verificationFailed(String)
    case gzipFailed(Int32)
    case setChangedSinceCollect
    case setChangedDuringCollect

    public var errorDescription: String? {
        switch self {
        case .rewriteMismatch(let e, let a): L("参照の書き換え数が一致しません（予定 \(e)・実際 \(a)）。元のファイルは変更していません。", "The number of rewritten references does not match (expected \(e), actual \(a)). The original file was not changed.")
        case .verificationFailed(let why): L("書き換え後の検証に失敗しました（\(why)）。元のファイルは変更していません。", "Verification after rewriting failed (\(why)). The original file was not changed.")
        case .gzipFailed(let code): L("圧縮に失敗しました（gzip 終了コード \(code)）。元のファイルは変更していません。", "Compression failed (gzip exit code \(code)). The original file was not changed.")
        case .setChangedDuringCollect: L("処理中にセットが保存されたため中止しました（Live で開いていませんか？）。新しい保存はそのまま残しています。", "The Set was saved during processing, so the operation was cancelled (is it open in Live?). The new save has been left as is.")
        case .setChangedSinceCollect: L("集めた後にセットが保存し直されているため、元に戻すと新しい作業が消えます。元に戻しませんでした。", "The Set was saved again after collecting, so undoing would erase newer work. It was not undone.")
        }
    }
}

/// TrackFlow's own "Collect All and Save": copies outside samples into <Project>/Samples/Imported and rewrites the FileRefs.
/// The original set is backed up outside the project, and the rewritten set must re-parse to identical metrics before it replaces the original.
public enum Collector {
    public static let defaultCategories: Set<RefCategory> = [.elsewhere, .userLibrary]
    static let audioExtensions: Set<String> = ["wav", "wave", "aif", "aiff", "aifc", "mp3", "flac", "ogg", "m4a", "aac", "alac", "caf"]
    static let fileRefPattern = try! NSRegularExpression(pattern: "<FileRef>(.*?)</FileRef>", options: [.dotMatchesLineSeparators])

    struct RawRef {
        var range: NSRange          // the inner text of <FileRef>…</FileRef>
        var type: Int
        var relativePath: String
        var path: String            // resolved, unescaped
    }

    // MARK: Dry run

    public static func scan(setURL: URL) throws -> CollectPlan {
        let xml = String(decoding: try Gzip.decompress(Data(contentsOf: setURL)), as: UTF8.self)
        let project = setURL.deletingLastPathComponent()
        var byPath: [String: SampleRef] = [:]
        var order: [String] = []
        for r in rawRefs(in: xml, project: project) {
            if var existing = byPath[r.path] { existing.occurrences += 1; byPath[r.path] = existing; continue }
            let attrs = try? FileManager.default.attributesOfItem(atPath: r.path)
            var category = RefCategory.from(type: r.type)
            if category != .project, canonical(r.path).hasPrefix(canonical(project.path) + "/") { category = .project }
            byPath[r.path] = SampleRef(path: r.path, category: category, exists: attrs != nil,
                                       size: (attrs?[.size] as? NSNumber)?.int64Value ?? 0, occurrences: 1)
            order.append(r.path)
        }
        return CollectPlan(setURL: setURL, projectFolder: project, refs: order.map { byPath[$0]! })
    }

    static func rawRefs(in xml: String, project: URL) -> [RawRef] {
        let ns = xml as NSString
        return fileRefPattern.matches(in: xml, range: NSRange(location: 0, length: ns.length)).compactMap { m in
            let inner = ns.substring(with: m.range(at: 1))
            guard let type = value("RelativePathType", in: inner).flatMap(Int.init) else { return nil }
            let rel = unescape(value("RelativePath", in: inner) ?? "")
            var path = unescape(value("Path", in: inner) ?? "")
            if type == 3, !rel.isEmpty { path = project.appendingPathComponent(rel).path }  // Live resolves type 3 via RelativePath
            if !path.isEmpty { path = normalize(path) }
            guard !path.isEmpty, audioExtensions.contains(URL(fileURLWithPath: path).pathExtension.lowercased()) else { return nil }
            return RawRef(range: m.range(at: 1), type: type, relativePath: rel, path: path)
        }
    }

    static func value(_ element: String, in block: String) -> String? {
        guard let r = block.range(of: "<\(element) Value=\""), let end = block[r.upperBound...].firstIndex(of: "\"") else { return nil }
        return String(block[r.upperBound..<end])
    }

    // MARK: Collect

    public static func collect(plan: CollectPlan, categories: Set<RefCategory>, backupRoot: URL,
                               now: Date = Date(), beforeReplace: (() throws -> Void)? = nil) throws -> CollectResult {
        let fm = FileManager.default
        let imported = plan.projectFolder.appendingPathComponent("Samples/Imported")

        // 1. Decide destinations (dedupe by source; same name + same content → reuse; else " (2)").
        //    Names are compared case-insensitively: APFS treats Kick.wav and kick.wav as the same file.
        var destination: [String: URL] = [:]
        var copied: [(from: URL, to: URL)] = []
        var reused = 0
        var claimed = Set<String>()
        for ref in plan.collectable(categories) {
            let src = URL(fileURLWithPath: ref.path)
            let base = src.deletingPathExtension().lastPathComponent, ext = src.pathExtension
            var n = 1
            while true {
                let name = n == 1 ? src.lastPathComponent : "\(base) (\(n)).\(ext)"
                let dest = imported.appendingPathComponent(name)
                let key = dest.path.precomposedStringWithCanonicalMapping.lowercased()
                if claimed.contains(key) { n += 1; continue }
                if fm.fileExists(atPath: dest.path) {
                    if try sameContent(src, dest) { destination[ref.path] = dest; reused += 1; claimed.insert(key); break }
                    n += 1; continue
                }
                destination[ref.path] = dest; claimed.insert(key); copied.append((src, dest)); break
            }
        }

        // 2. Rewrite the XML in memory. Every rewritten FileRef must have all three value elements.
        let original = try Data(contentsOf: plan.setURL)
        let originalSHA = Scanner.sha256(original)
        let xml = String(decoding: try Gzip.decompress(original), as: UTF8.self)
        let refs = rawRefs(in: xml, project: plan.projectFolder)
        let planned = refs.filter { destination[$0.path] != nil }.count
        let ns = NSMutableString(string: xml)
        var rewritten = 0
        for r in refs.reversed() {
            guard let dest = destination[r.path] else { continue }
            var inner: String? = ns.substring(with: r.range)
            inner = inner.flatMap { replaceValue("RelativePathType", in: $0, with: "3") }
            inner = inner.flatMap { replaceValue("RelativePath", in: $0, with: escape("Samples/Imported/" + dest.lastPathComponent)) }
            inner = inner.flatMap { replaceValue("Path", in: $0, with: escape(dest.path)) }
            guard let edited = inner else { continue }
            ns.replaceCharacters(in: r.range, with: edited)
            rewritten += 1
        }
        guard rewritten == planned else { throw CollectError.rewriteMismatch(expected: planned, actual: rewritten) }
        let intended = ns as String

        // 3–6 happen inside one cleanup scope: any failure removes copies, temp, backup and manifest; the set stays as it was.
        var created: [URL] = []
        let tmp = plan.projectFolder.appendingPathComponent(".trackflow-\(UUID().uuidString).als")
        var backup: URL?
        var manifestURL: URL?
        do {
            // 3. Copy samples (sources are never modified); a short copy (e.g. interrupted cloud download) is an error.
            try fm.createDirectory(at: imported, withIntermediateDirectories: true)
            for c in copied {
                try fm.copyItem(at: c.from, to: c.to)
                created.append(c.to)
                let a = try fm.attributesOfItem(atPath: c.from.path)[.size] as? NSNumber
                let b = try fm.attributesOfItem(atPath: c.to.path)[.size] as? NSNumber
                guard a == b else { throw CollectError.verificationFailed(L("\(c.from.lastPathComponent) のコピーが不完全", "The copy of \(c.from.lastPathComponent) is incomplete")) }
            }

            // 4. Write a hidden temp set and verify it is exactly what was intended and parses to the same metrics.
            try gzip(intended, to: tmp)
            let written = try Data(contentsOf: tmp)
            guard String(decoding: try Gzip.decompress(written), as: UTF8.self) == intended else {
                throw CollectError.verificationFailed(L("書き出した内容が意図と一致しない", "The written content does not match the intended content"))
            }
            guard try ALSParser.parse(data: original) == ALSParser.parse(data: written) else {
                throw CollectError.verificationFailed(L("解析結果が元と一致しない", "The analysis result does not match the original"))
            }
            let check = try scan(setURL: tmp)
            for dest in Set(destination.values) where !check.refs.contains(where: { $0.path == dest.path && $0.exists }) {
                throw CollectError.verificationFailed(L("\(dest.lastPathComponent) が参照されていない", "\(dest.lastPathComponent) is not referenced"))
            }

            // 5. Back up the original and write the undo manifest before touching the set.
            backup = try backupURL(for: plan, root: backupRoot, now: now)
            try original.write(to: backup!)
            let manifest = Manifest(setPath: plan.setURL.path, backupPath: backup!.path, resultSHA: Scanner.sha256(written),
                                    created: created.map(\.path),
                                    createdSHA: try created.map { Scanner.sha256(try Data(contentsOf: $0, options: .mappedIfSafe)) }, date: now)
            manifestURL = backup!.deletingPathExtension().appendingPathExtension("json")
            try JSONEncoder().encode(manifest).write(to: manifestURL!)

            // 6. The set must not have been saved (e.g. by Live) since it was read; otherwise that save would be lost.
            try beforeReplace?()
            guard Scanner.sha256(try Data(contentsOf: plan.setURL)) == originalSHA else { throw CollectError.setChangedDuringCollect }
            _ = try fm.replaceItemAt(plan.setURL, withItemAt: tmp)
        } catch {
            try? fm.removeItem(at: tmp)
            for u in created { try? fm.removeItem(at: u) }
            if let b = backup { try? fm.removeItem(at: b) }
            if let m = manifestURL { try? fm.removeItem(at: m) }
            throw error
        }
        return CollectResult(copied: copied, reused: reused, rewrittenRefs: rewritten, missing: plan.missing,
                             backupURL: backup!, manifestURL: manifestURL!)
    }

    // MARK: Undo

    struct Manifest: Codable {
        var setPath: String
        var backupPath: String
        /// The set as written by the collect; undo refuses if the set has been saved again since.
        var resultSHA: String
        var created: [String]
        var createdSHA: [String]
        var date: Date
    }

    /// Restores the backed-up set and removes the samples this collect created (only if they are unchanged).
    public static func undo(_ manifestURL: URL) throws {
        let m = try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: manifestURL))
        guard Scanner.sha256(try Data(contentsOf: URL(fileURLWithPath: m.setPath))) == m.resultSHA else { throw CollectError.setChangedSinceCollect }
        let data = try Data(contentsOf: URL(fileURLWithPath: m.backupPath))
        try data.write(to: URL(fileURLWithPath: m.setPath), options: .atomic)
        // Another set in the project may have reused a copied sample since; keep anything still referenced.
        let set = URL(fileURLWithPath: m.setPath)
        let others = ((try? FileManager.default.contentsOfDirectory(at: set.deletingLastPathComponent(), includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension.lowercased() == "als" && $0.lastPathComponent != set.lastPathComponent && !$0.lastPathComponent.hasPrefix(".") }
        let stillUsed = Set(others.flatMap { (try? scan(setURL: $0))?.refs.map { canonical($0.path) } ?? [] })
        for (path, sha) in zip(m.created, m.createdSHA) where !stillUsed.contains(canonical(path)) {
            if let d = try? Data(contentsOf: URL(fileURLWithPath: path)), Scanner.sha256(d) == sha {
                try? FileManager.default.removeItem(atPath: path)
            }
        }
        try? FileManager.default.removeItem(at: manifestURL)
    }

    /// Latest undo manifest for a set, if any.
    public static func latestManifest(for setURL: URL, backupRoot: URL) -> URL? {
        let dir = backupRoot.appendingPathComponent(setURL.deletingLastPathComponent().lastPathComponent)
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        return files.filter { $0.pathExtension == "json" }
            .compactMap { u -> (URL, Manifest)? in (try? JSONDecoder().decode(Manifest.self, from: Data(contentsOf: u))).map { (u, $0) } }
            .filter { $0.1.setPath == setURL.path }
            .max { $0.1.date < $1.1.date }?.0
    }

    // MARK: Helpers

    /// Real path of an existing file (symlinks resolved, so /var/… and /private/var/… compare equal); lexical form otherwise.
    static func canonical(_ path: String) -> String {
        guard let r = realpath(path, nil) else { return normalize(path) }
        defer { free(r) }
        return String(cString: r)
    }

    /// Resolves "." and ".." lexically. (URL.standardizedFileURL would also strip "/private" from existing paths,
    /// which breaks comparisons with paths Live wrote.)
    static func normalize(_ path: String) -> String {
        var out: [Substring] = []
        for c in path.split(separator: "/", omittingEmptySubsequences: true) {
            if c == "." { continue }
            if c == ".." { if !out.isEmpty { out.removeLast() }; continue }
            out.append(c)
        }
        return "/" + out.joined(separator: "/")
    }

    public static var defaultBackupRoot: URL {
        URL(fileURLWithPath: Store.defaultPath).deletingLastPathComponent().appendingPathComponent("backups", isDirectory: true)
    }

    static func backupURL(for plan: CollectPlan, root: URL, now: Date) throws -> URL {
        let dir = root.appendingPathComponent(plan.projectFolder.lastPathComponent, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HHmmss"
        let base = "\(plan.setURL.deletingPathExtension().lastPathComponent) [\(f.string(from: now))]"
        var url = dir.appendingPathComponent(base + ".als"), n = 2
        while FileManager.default.fileExists(atPath: url.path) { url = dir.appendingPathComponent("\(base) \(n).als"); n += 1 }
        return url
    }

    /// nil when the element is absent, so a half-rewritten FileRef can never be produced.
    static func replaceValue(_ element: String, in block: String, with newValue: String) -> String? {
        guard let r = block.range(of: "<\(element) Value=\""), let end = block[r.upperBound...].firstIndex(of: "\"") else { return nil }
        return block.replacingCharacters(in: r.upperBound..<end, with: newValue)
    }

    static func sameContent(_ a: URL, _ b: URL) throws -> Bool {
        let sa = try FileManager.default.attributesOfItem(atPath: a.path)[.size] as? NSNumber
        let sb = try FileManager.default.attributesOfItem(atPath: b.path)[.size] as? NSNumber
        guard sa == sb else { return false }
        return Scanner.sha256(try Data(contentsOf: a, options: .mappedIfSafe)) == Scanner.sha256(try Data(contentsOf: b, options: .mappedIfSafe))
    }

    static func gzip(_ text: String, to url: URL) throws {
        let raw = url.deletingPathExtension().appendingPathExtension("xml")
        try Data(text.utf8).write(to: raw)
        defer { try? FileManager.default.removeItem(at: raw) }
        FileManager.default.createFile(atPath: url.path, contents: nil)
        let out = try FileHandle(forWritingTo: url)
        defer { try? out.close() }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/gzip")
        p.arguments = ["-n", "-c", raw.path]
        p.standardOutput = out
        try p.run()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { throw CollectError.gzipFailed(p.terminationStatus) }
    }

    public static func unescape(_ s: String) -> String {
        guard s.contains("&") else { return s }
        var out = "", i = s.startIndex
        while i < s.endIndex {
            if s[i] == "&", let semi = s[i...].firstIndex(of: ";") {
                let entity = String(s[s.index(after: i)..<semi])
                var replacement: String?
                switch entity {
                case "amp": replacement = "&"
                case "lt": replacement = "<"
                case "gt": replacement = ">"
                case "quot": replacement = "\""
                case "apos": replacement = "'"
                default:
                    if entity.hasPrefix("#x") || entity.hasPrefix("#X"), let v = UInt32(entity.dropFirst(2), radix: 16), let u = Unicode.Scalar(v) { replacement = String(u) }
                    else if entity.hasPrefix("#"), let v = UInt32(entity.dropFirst()), let u = Unicode.Scalar(v) { replacement = String(u) }
                }
                if let r = replacement { out += r; i = s.index(after: semi); continue }
            }
            out.append(s[i]); i = s.index(after: i)
        }
        return out
    }

    public static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }
}
