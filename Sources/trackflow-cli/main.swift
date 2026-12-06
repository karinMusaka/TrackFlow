import Foundation
import TrackFlowCore

// Headless access to the same pipeline as the app (DB location: TRACKFLOW_DB or the app default).
//   trackflow-cli scan                      (ingest the roots saved in the app's settings)
//   trackflow-cli list
//   trackflow-cli report <project name>     (progress report, then the measurement facts)
//   trackflow-cli stage <task title>        (EmbeddingGemma 2 stage inference)

let args = Array(CommandLine.arguments.dropFirst())
let store = try Store()
L10n.apply(setting: (try? store.setting(L10n.settingKey)) ?? nil)
let ai = AIService()
let weekdays: Set<Int> = Set((try? store.setting("workWeekdays"))?.split(separator: ",").compactMap { Int($0) } ?? Array(1...7))

func analysis(_ name: String) async throws -> ProjectAnalysis {
    let projects = try store.projects()
    guard let p = projects.first(where: { $0.name == name }) else {
        fputs("project not found: \(name)\n", stderr); exit(1)
    }
    return try Analyzer.analyze(store: store, project: p, workWeekdays: weekdays, embeddings: try await ai.embeddings(store: store),
                                priorVelocity: try Analyzer.priorVelocity(store: store, excluding: p.id), allProjects: projects)
}

switch args.first {
case "scan":
    let saved = (try? store.setting("roots")).flatMap { $0 }.flatMap { try? JSONDecoder().decode([String].self, from: Data($0.utf8)) } ?? []
    guard !saved.isEmpty else { fputs("no roots in settings\n", stderr); exit(1) }
    let r = try Ingestor.ingest(store: store, roots: saved.map { URL(fileURLWithPath: $0) })
    print("projects \(r.projects)\tnew snapshots \(r.newSnapshots)\tfailed \(r.failed.count)\tcloud-only \(r.skippedCloudOnly)")
case "pairs":
    // Latest snapshot of every project, centered vectors, all pairs by cosine (read-only).
    let emb = try await ai.embeddings(store: store)
    let latest = try store.projects().compactMap { p -> (Project, Snapshot)? in (try store.snapshots(projectID: p.id).last).map { (p, $0) } }
    var pairs: [(Double, String, String)] = []
    for i in latest.indices { for j in latest.indices where j > i {
        guard let a = emb[latest[i].1.id], let b = emb[latest[j].1.id] else { continue }
        pairs.append((VectorMath.cosine(a, b), latest[i].0.name, latest[j].0.name))
    } }
    for (c, a, b) in pairs.sorted(by: { $0.0 > $1.0 }) { print(String(format: "%.3f", c), a, "|", b) }
case "past":
    // 似た過去作 for one project (caches profile vectors in the DB like the app does).
    guard args.count > 1, let p = try store.projects().first(where: { $0.name == args[1] }) else { fputs("usage: past <project name>\n", stderr); exit(1) }
    let names = Dictionary(uniqueKeysWithValues: try store.projects().map { ($0.id, $0.name) })
    for w in try await ai.pastWorks(store: store, projectID: p.id, limit: 5) { print(String(format: "%.3f", w.similarity), names[w.projectID] ?? "?") }
case "audio":
    // Pairwise closeness of audio files with EmbeddingGemma 2 (740m); vectors are cached in the DB.
    let files = args.dropFirst().map { URL(fileURLWithPath: $0) }
    var vs: [[Float]] = []
    for f in files { vs.append(try await ai.audioVector(store: store, url: f)) }
    for i in files.indices { for j in files.indices where j > i {
        let c = VectorMath.cosine(vs[i], vs[j])
        print(String(format: "%.3f", c), AudioCloseness(c).label, files[i].lastPathComponent, "|", files[j].lastPathComponent)
    } }
case "rank":
    let now = Date()
    var projects: [CreatorProject] = [], activity: [Date] = []
    for p in try store.projects() {
        let a = try Analyzer.analyze(store: store, project: p, workWeekdays: weekdays)
        projects.append(CreatorProject(start: a.pace.startDate ?? a.history.first?.date,
                                       completedAt: p.status == .completed ? (a.lastActivity ?? p.createdAt) : nil))
        activity += a.history.map(\.date)
    }
    activity += try store.workRecords(from: now.addingTimeInterval(-60 * 86400), to: now).map(\.start)
    let r = Gamification.evaluate(Gamification.stats(projects: projects, activity: activity, now: now))
    print(L("\(r.rank.label)（\(Int(r.score)) 点）", "\(r.rank.label) (\(Int(r.score)) pts)") + "\t\(r.rank.flavor)")
    print(L("作業頻度 \(Int(r.frequency))・新規作成 \(Int(r.creation))・完成の速さ \(Int(r.speed))", "Frequency \(Int(r.frequency)) · New projects \(Int(r.creation)) · Finishing speed \(Int(r.speed))") + "\t\(r.stats)")
    print(L("ヒント: ", "Hint: ") + r.hint + (r.capReason.map { L("\n上限: ", "\nCap: ") + $0 } ?? "") + L("\n二つ名: ", "\nNicknames: ") + r.nicknames.joined(separator: L("、", ", ")))
case "list":
    for p in try store.projects() {
        let a = try Analyzer.analyze(store: store, project: p, workWeekdays: weekdays,
                                     priorVelocity: try Analyzer.priorVelocity(store: store, excluding: p.id))
        print("\(p.name)\t\(a.pace.currentScore)\t\(a.breakdown?.stage.label ?? "-")\tAI:\(a.latest?.aiStage?.label ?? "-")\t\(a.pace.status.label)")
    }
case "report":
    let a = try await analysis(args.dropFirst().joined(separator: " "))
    print(ProgressReport.build(a)); print("\n----- facts -----\n"); print(ReportPrompt.facts(a))
case "timeline":
    let name = args.dropFirst().joined(separator: " ")
    guard let p = try store.projects().first(where: { $0.name == name }), let snap = try store.snapshots(projectID: p.id).last else { exit(1) }
    do {
        let t = try ALSParser.parseDetailed(data: Data(contentsOf: URL(fileURLWithPath: snap.filePath))).timeline
        print("beats \(t.lengthBeats) tracks \(t.tracks.count) clips \(t.tracks.map(\.clips.count)) locators \(t.locators.count)")
    } catch { print("error: \(error)") }
    let url = URL(fileURLWithPath: snap.filePath)
    print("dataless", Scanner.isDataless(url), "sha match", (try? Data(contentsOf: url)).map { Scanner.sha256($0) == snap.sha256 } ?? false,
          "stored", (try? store.timeline(snapshotID: snap.id)) as Any)
    print("Ingestor.timeline ->", (try Ingestor.timeline(store: store, snapshot: snap)).map { "\($0.tracks.count) tracks" } ?? "nil")
case "stress":
    // Parses every project's latest .als concurrently, several rounds, and counts failures.
    let files = try store.projects().compactMap { try store.snapshots(projectID: $0.id).last?.filePath }
    let failures = UnsafeCounter()
    for _ in 0..<5 {
        DispatchQueue.concurrentPerform(iterations: files.count) { i in
            do { _ = try ALSParser.parseDetailed(data: Data(contentsOf: URL(fileURLWithPath: files[i]))) }
            catch { failures.add("\(URL(fileURLWithPath: files[i]).lastPathComponent): \(error)") }
        }
    }
    print("parsed \(files.count * 5), failures \(failures.items.count)"); failures.items.prefix(5).forEach { print($0) }
case "collect-scan":
    // Dry run only: never writes.
    let name = args.dropFirst().joined(separator: " ")
    guard let p = try store.projects().first(where: { $0.name == name }),
          let live = try store.snapshots(projectID: p.id).last(where: { $0.source == .live }) else { exit(1) }
    let plan = try Collector.scan(setURL: URL(fileURLWithPath: live.filePath))
    print(URL(fileURLWithPath: live.filePath).lastPathComponent)
    for c in RefCategory.allCases {
        let rs = plan.refs.filter { $0.category == c }
        if !rs.isEmpty { print("  \(c.label): \(rs.count) files (\(rs.reduce(0) { $0 + $1.occurrences }) refs), missing \(rs.filter { !$0.exists }.count)") }
    }
    print("  collect by default: \(plan.collectable(Collector.defaultCategories).count) files, \(plan.bytes(for: Collector.defaultCategories) / 1_000_000) MB")
case "collect-file":
    // Explicit path only (used to test on copies): collect-file <set.als> <backup dir> | undo <manifest.json>
    if args.count >= 3, args[1] == "undo" { try Collector.undo(URL(fileURLWithPath: args[2])); print("undone"); break }
    guard args.count >= 3 else { print("usage: collect-file <set.als> <backup dir>"); exit(1) }
    let r = try Collector.collect(plan: try Collector.scan(setURL: URL(fileURLWithPath: args[1])),
                                  categories: Collector.defaultCategories, backupRoot: URL(fileURLWithPath: args[2]))
    print("copied \(r.copied.count), reused \(r.reused), rewritten refs \(r.rewrittenRefs), missing \(r.missing.count)")
    print("backup \(r.backupURL.path)\nmanifest \(r.manifestURL.path)")
case "organize-plan":
    // Dry run only: prints where each project folder would move.
    let projects = try store.projects()
    let first = Dictionary(uniqueKeysWithValues: try projects.map { ($0.id, try store.snapshots(projectID: $0.id).first?.takenAt ?? Date()) })
    for m in Organizer.plan(projects, firstSnapshot: first) {
        print("\(m.name)\(Organizer.isCloud(m.from.path) ? " [cloud: skipped]" : ""): \(m.from.path)\n   → \(m.to.path)\(m.related.isEmpty ? "" : "\n   + " + m.related.map(\.lastPathComponent).joined(separator: ", "))\(m.tags.isEmpty ? "" : "\n   tags: " + m.tags.joined(separator: ", "))")
    }
case "export":
    // Writes a data backup into the given folder (same as the app's 書き出す).
    let support = URL(fileURLWithPath: Store.defaultPath).deletingLastPathComponent()
    let out = try DataExporter.export(store: store, supportDirectory: support, to: URL(fileURLWithPath: args[1]))
    let s = try DataExporter.validate(out)
    print("exported \(out.path): projects \(s.projects), snapshots \(s.snapshots)")
case "stage-restore":
    // Same as the app's 復元: checks the backup, exports the current data, stages it for the next launch.
    try DataExporter.stageRestore(from: URL(fileURLWithPath: args[1]), store: store, database: URL(fileURLWithPath: Store.defaultPath))
    print("staged; open TrackFlow to finish")
case "plugins-time":
    let f = URL(fileURLWithPath: args[1])
    var t = Date()
    let data = try Data(contentsOf: f); let xml = try Gzip.decompress(data)
    print("decompress", Date().timeIntervalSince(t), xml.count); t = Date()
    let str = String(decoding: xml, as: UTF8.self)
    print("string", Date().timeIntervalSince(t)); t = Date()
    let refs = PluginExtractor.extract(xml: str)
    print("extract", Date().timeIntervalSince(t), refs.count); t = Date()
    _ = PluginCatalog.scanInstalled()
    print("scanInstalled", Date().timeIntervalSince(t))
case "plugins":
    // Read-only: installed plug-ins vs. every snapshot file that still exists (nothing is written).
    let installed = PluginCatalog.scanInstalled()
    let projects = try store.projects()
    var uses: [PluginUse] = []
    var read = 0, unreadable = 0
    for p in projects {
        let snaps = try store.snapshots(projectID: p.id)
        for (i, s) in snaps.enumerated() {
            let url = URL(fileURLWithPath: s.filePath)
            guard FileManager.default.fileExists(atPath: s.filePath), !Scanner.isDataless(url),
                  let refs = try? PluginExtractor.extract(alsFile: url) else { unreadable += 1; continue }
            read += 1
            uses += refs.map { PluginUse(projectID: p.id, snapshotTakenAt: s.takenAt, latest: i == snaps.count - 1, ref: $0.key, instances: $0.value) }
        }
    }
    let products = PluginCatalog.products(installed: installed, uses: uses)
    print("installed bundles \(installed.count), products \(products.count), snapshots read \(read), unreadable/missing \(unreadable)")
    print("used products \(products.filter(\.isUsed).count), candidates \(PluginCatalog.candidates(products).count)")
    for p in products.filter(\.isUsed).sorted(by: { $0.usage.projectIDs.count > $1.usage.projectIDs.count }).prefix(15) {
        print("  used \(p.usage.projectIDs.count) projects: \(p.name) [\(p.vendor)] \(p.formats.map(\.label).joined(separator: "/"))")
    }
    print("missing:", PluginCatalog.missing(uses: uses, installed: installed).map(\.name))
    print("other DAWs:", PluginCatalog.otherDAWs())
    print("sample candidates:", PluginCatalog.candidates(products).prefix(10).map { "\($0.name) [\($0.vendor)] \($0.formats.map(\.label))" })
case "stage":
    print(try await ai.inferStage(for: args.dropFirst().joined(separator: " "), knownTasks: try store.allTasks()).label)
default:
    print("usage: trackflow-cli scan | rank | list | report <name> | tasks <name> | stage <title> | timeline <name>")
}

final class UnsafeCounter: @unchecked Sendable {
    private let lock = NSLock()
    private(set) var items: [String] = []
    func add(_ s: String) { lock.withLock { items.append(s) } }
}
