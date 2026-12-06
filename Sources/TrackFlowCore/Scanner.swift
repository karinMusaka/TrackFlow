import CryptoKit
import Foundation

public struct ALSFile: Sendable {
    public var url: URL
    public var mtime: Date
    public var size: Int
    public var isBackup: Bool
    /// Cloud placeholder (File Provider "dataless"): reading it would trigger a download, so it is skipped.
    public var dataless: Bool
}

public struct DiscoveredProject: Sendable {
    public var folder: URL
    public var name: String
    public var root: URL
    public var files: [ALSFile]
}

/// Finds "<Name> Project" folders and their .als files (including Backup/) under the tracked roots.
public enum Scanner {
    static let skipFolders: Set<String> = ["Samples", "Ableton Project Info", "User Library", "Factory Packs", "Packs", "Recorded", "Processed"]
    static let SF_DATALESS: UInt32 = 0x4000_0000

    public static func discover(roots: [URL]) -> [DiscoveredProject] {
        var byFolder: [URL: DiscoveredProject] = [:]
        let keys: [URLResourceKey] = [.isDirectoryKey, .contentModificationDateKey, .fileSizeKey]
        for root in roots {
            guard let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys,
                                                         options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
            for case let url as URL in e {
                let values = try? url.resourceValues(forKeys: Set(keys))
                if values?.isDirectory == true {
                    if skipFolders.contains(url.lastPathComponent) { e.skipDescendants() }
                    continue
                }
                guard url.pathExtension.lowercased() == "als" else { continue }
                let parent = url.deletingLastPathComponent()
                let isBackup = parent.lastPathComponent == "Backup"
                let folder = (isBackup ? parent.deletingLastPathComponent() : parent).standardizedFileURL
                let file = ALSFile(url: url, mtime: values?.contentModificationDate ?? .distantPast, size: values?.fileSize ?? 0,
                                   isBackup: isBackup, dataless: isDataless(url))
                byFolder[folder, default: DiscoveredProject(folder: folder, name: projectName(folder), root: root, files: [])].files.append(file)
            }
        }
        // A folder holding only backups is not a live project.
        return byFolder.values.filter { $0.files.contains { !$0.isBackup } }.sorted { $0.name < $1.name }
    }

    public static func projectName(_ folder: URL) -> String {
        let n = folder.lastPathComponent
        for suffix in [" Project", " project"] where n.hasSuffix(suffix) { return String(n.dropLast(suffix.count)) }
        return n
    }

    public static func isDataless(_ url: URL) -> Bool {
        var st = stat()
        guard lstat(url.path, &st) == 0 else { return false }
        return st.st_flags & SF_DATALESS != 0
    }

    public static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

public struct IngestSummary: Sendable {
    public var projects = 0
    public var newSnapshots = 0
    public var skippedCloudOnly = 0
    public var failed: [String] = []
    /// Files that failed before with the current parser and have not changed since (not parsed again).
    public var unreadable = 0
}

public enum Ingestor {
    /// Parses every new or changed .als into a snapshot. Unchanged files are skipped via the (path, mtime, size) index.
    /// Parsing runs in parallel; database writes stay serialized in mtime order.
    public static func ingest(store: Store, roots: [URL], progress: (@Sendable (String) -> Void)? = nil) throws -> IngestSummary {
        var summary = IngestSummary()
        let projects = Scanner.discover(roots: roots)
        let known = Dictionary(uniqueKeysWithValues: try store.projects().map { ($0.path, $0) })

        struct Job { var projectID: Int64; var project: String; var target: Double; var file: ALSFile }
        var jobs: [Job] = []
        for p in projects {
            summary.projects += 1
            let pid = try store.upsertProject(path: p.folder.path, name: p.name, root: p.root.path)
            if known[p.folder.path]?.folderCreated == nil,
               let created = (try? p.folder.resourceValues(forKeys: [.creationDateKey]))?.creationDate {
                try store.recordFolderCreated(projectID: pid, created)
            }
            let target = known[p.folder.path]?.targetSeconds ?? ProgressScorer.defaultTargetSeconds
            for f in p.files.sorted(by: { $0.mtime < $1.mtime }) {
                if f.dataless { summary.skippedCloudOnly += 1; continue }
                if let known = try store.indexedFile(path: f.url.path, mtime: f.mtime.timeIntervalSince1970, size: f.size) {
                    if known == ALSParser.failureMarker { summary.unreadable += 1; continue }
                    if !known.hasPrefix("error") { continue }   // "error" / "error:<old version>": parse again
                }
                jobs.append(Job(projectID: pid, project: p.name, target: target, file: f))
            }
        }

        typealias Parsed = Result<(sha: String, metrics: ALSMetrics, timeline: Timeline, plugins: [PluginRef: Int]), Error>
        let batch = 8
        for start in stride(from: 0, to: jobs.count, by: batch) {
            let slice = Array(jobs[start..<min(start + batch, jobs.count)])
            progress?(L("解析中 \(start + slice.count)/\(jobs.count)：\(slice[0].project)", "Analyzing \(start + slice.count)/\(jobs.count): \(slice[0].project)"))
            let results = UnsafeResults<Parsed>(count: slice.count)
            DispatchQueue.concurrentPerform(iterations: slice.count) { i in
                results[i] = Result {
                    let data = try Data(contentsOf: slice[i].file.url, options: .mappedIfSafe)
                    let parsed = try ALSParser.parseDetailed(data: data)
                    let plugins = (try? PluginExtractor.extract(xmlData: Gzip.decompress(data))) ?? [:]
                    return (Scanner.sha256(data), parsed.metrics, parsed.timeline, plugins)
                }
            }
            for (job, result) in zip(slice, results.values) {
                let f = job.file
                let mtime = f.mtime.timeIntervalSince1970
                switch result {
                case .success(let r):
                    let s = ProgressScorer.score(r.metrics, targetSeconds: job.target)
                    if let sid = try store.insertSnapshot(projectID: job.projectID, filePath: f.url.path, takenAt: f.mtime, sha256: r.sha,
                                                          source: f.isBackup ? .backup : .live, metrics: r.metrics, score: s.total, stage: s.stage) {
                        summary.newSnapshots += 1
                        try store.saveTimeline(snapshotID: sid, r.timeline)
                        try store.savePlugins(snapshotID: sid, r.plugins)
                    }
                    try store.recordFile(path: f.url.path, mtime: mtime, size: f.size, sha256: r.sha)
                case .failure(let error):
                    // Remembered with the parser version: not re-read every scan, but retried when the file changes
                    // (a half-synced file) or when a newer parser could read it.
                    summary.failed.append("\(f.url.lastPathComponent): \(error)")
                    try store.recordFile(path: f.url.path, mtime: mtime, size: f.size, sha256: ALSParser.failureMarker)
                }
            }
        }
        return summary
    }

    /// Timeline for a snapshot; snapshots ingested before timelines existed are re-read from disk (if the file is still there).
    public static func timeline(store: Store, snapshot: Snapshot) throws -> Timeline? {
        if let t = try store.timeline(snapshotID: snapshot.id) { return t }
        let url = URL(fileURLWithPath: snapshot.filePath)
        guard !Scanner.isDataless(url), FileManager.default.fileExists(atPath: url.path) else { return nil }
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard Scanner.sha256(data) == snapshot.sha256 else { return nil }  // file changed since; the next scan records it
        let t = try ALSParser.parseDetailed(data: data).timeline
        try store.saveTimeline(snapshotID: snapshot.id, t)
        return t
    }

    /// Recomputes scores after the target length of a project changes.
    public static func rescore(store: Store, projectID: Int64, targetSeconds: Double) throws {
        for s in try store.snapshots(projectID: projectID) {
            let b = ProgressScorer.score(s.metrics, targetSeconds: targetSeconds)
            try store.rescore(snapshotID: s.id, score: b.total, stage: b.stage)
        }
    }
}

/// Fixed-size result buffer written from concurrentPerform, guarded by a lock.
final class UnsafeResults<T>: @unchecked Sendable {
    private var storage: [T?]
    private let lock = NSLock()
    init(count: Int) { storage = Array(repeating: nil, count: count) }
    subscript(i: Int) -> T? {
        get { lock.withLock { storage[i] } }
        set { lock.withLock { storage[i] = newValue } }
    }
    var values: [T] { lock.withLock { storage.map { $0! } } }
}
