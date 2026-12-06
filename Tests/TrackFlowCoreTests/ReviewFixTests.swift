import Foundation
import Testing
@testable import TrackFlowCore

/// Regressions for the 2026-10-12 review (docs/REVIEW.md).
@Suite struct ReviewFixTests {
    func tree() throws -> (root: URL, store: Store) {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("tf-rev-\(UUID().uuidString)")
        let root = base.appendingPathComponent("root")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Song Project"), withIntermediateDirectories: true)
        let store = try Store(path: base.appendingPathComponent("tf.sqlite").path)
        try store.setSetting("roots", String(decoding: try JSONEncoder().encode([root.path]), as: UTF8.self))
        return (root, store)
    }

    // C17 + R7 (second review): an unreadable file is remembered with the parser version, so it is not re-read every
    // two minutes, but it is still reported, retried when it changes, and retried after a parser update.
    @Test func failedParseIsRetried() throws {
        let (root, store) = try tree()
        let als = root.appendingPathComponent("Song Project/Song.als")
        try Data("not gzip".utf8).write(to: als)
        let first = try Ingestor.ingest(store: store, roots: [root])
        #expect(first.failed.count == 1)
        // Same bytes, same mtime: not parsed again, but still counted as unreadable.
        let second = try Ingestor.ingest(store: store, roots: [root])
        #expect(second.failed.isEmpty)
        #expect(second.unreadable == 1)
        // A failure recorded by an older parser is retried.
        let seen = try #require(Scanner.discover(roots: [root]).first?.files.first { $0.url.lastPathComponent == "Song.als" })
        try store.recordFile(path: seen.url.path, mtime: seen.mtime.timeIntervalSince1970, size: seen.size, sha256: "error:0")
        let retried = try Ingestor.ingest(store: store, roots: [root])
        #expect(retried.failed.count == 1)
        // Once the file is readable it is picked up without having to change its mtime/size first.
        let good = try Fixtures.gzip(Fixtures.smallSetXML)
        let attrs = try FileManager.default.attributesOfItem(atPath: als.path)
        try good.write(to: als)
        try FileManager.default.setAttributes([.modificationDate: attrs[.modificationDate]!], ofItemAtPath: als.path)
        let third = try Ingestor.ingest(store: store, roots: [root])
        #expect(third.failed.isEmpty)
        #expect(third.newSnapshots == 1)
    }

    func server(_ store: Store) -> MCPServer {
        MCPServer(name: "t", version: "t", tools: TrackFlowTools.make(store: store, now: { Fixtures.day("2026-10-12 20:00") }))
    }

    func tool(_ s: MCPServer, _ name: String, _ args: [String: Any]) throws -> (isError: Bool, data: [String: Any]) {
        let req = try JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": ["name": name, "arguments": args]])
        let line = try #require(s.handle(String(decoding: req, as: UTF8.self)))
        let r = (try JSONSerialization.jsonObject(with: Data(line.utf8)) as! [String: Any])["result"] as! [String: Any]
        return (r["isError"] as! Bool, r["structuredContent"] as? [String: Any] ?? [:])
    }

    // C12: changing the target length over MCP rescored the snapshots, like the app does.
    @Test func mcpTargetLengthRescores() throws {
        let (root, store) = try tree()
        try Fixtures.gzip(Fixtures.smallSetXML).write(to: root.appendingPathComponent("Song Project/Song.als"))
        _ = try Ingestor.ingest(store: store, roots: [root])
        let p = try #require(try store.projects().first)
        let before = try #require(try store.snapshots(projectID: p.id).last).score
        let r = try tool(server(store), "update_project", ["project_id": p.id, "target_length_seconds": 30])
        #expect(!r.isError)
        let after = try #require(try store.snapshots(projectID: p.id).last).score
        let expected = ProgressScorer.score(try #require(try store.snapshots(projectID: p.id).last).metrics, targetSeconds: 30).total
        #expect(after == expected)
        #expect(after != before)
    }

    // C23: estimates from MCP are kept within 5 minutes … 24 hours.
    @Test func mcpTaskEstimateIsClamped() throws {
        let (root, store) = try tree()
        try Fixtures.gzip(Fixtures.smallSetXML).write(to: root.appendingPathComponent("Song Project/Song.als"))
        _ = try Ingestor.ingest(store: store, roots: [root])
        let p = try #require(try store.projects().first)
        let s = server(store)
        _ = try tool(s, "add_task", ["project_id": p.id, "title": "負", "estimate_minutes": -50])
        _ = try tool(s, "add_task", ["project_id": p.id, "title": "巨大", "estimate_minutes": 999_999])
        let tasks = try store.tasks(projectID: p.id)
        #expect(tasks.first { $0.title == "負" }?.minutes == 5)
        #expect(tasks.first { $0.title == "巨大" }?.minutes == 1440)
    }
}

/// C10/C22: the event mapping after a reschedule is computed as a whole and written in one transaction.
@Suite struct CalendarMappingTests {
    @Test func oneSlotShiftKeepsEveryEvent() throws {
        let t1 = Fixtures.day("2026-10-13 18:00"), t2 = Fixtures.day("2026-10-13 20:00"), t3 = Fixtures.day("2026-10-13 22:00")
        let existing = [t1: "e1", t2: "e2"]
        let sync = CalendarRules.syncSessions(wanted: [t2, t3], existing: existing, now: Fixtures.day("2026-10-13 09:00"), calendar: Fixtures.tokyo)
        #expect(sync.update.map(\.id) == ["e1", "e2"])
        let mapping = CalendarRules.mapping(existing: existing, sync: sync, updated: [t2: "e1", t3: "e2"], created: [:])
        #expect(mapping == [t2: "e1", t3: "e2"])

        // The store applies it atomically: e1 is no longer lost when e2's old key equals e1's new key.
        let store = try Store(path: FileManager.default.temporaryDirectory.appendingPathComponent("tf-\(UUID()).sqlite").path)
        let pid = try store.upsertProject(path: "/x/A Project", name: "A", root: "/x")
        for (d, id) in existing { try store.setCalendarEvent(projectID: pid, day: d, eventID: id) }
        try store.replaceCalendarEvents(projectID: pid, removing: Set(existing.keys), adding: mapping)
        #expect(try store.calendarEvents(projectID: pid) == [t2: "e1", t3: "e2"])
    }

    @Test func deletesAndCreatesAreReflected() {
        let t1 = Fixtures.day("2026-10-13 20:00"), t2 = Fixtures.day("2026-10-14 20:00"), t3 = Fixtures.day("2026-10-15 20:00")
        let existing = [t1: "e1", t2: "e2"]
        let sync = CalendarRules.SessionSync(create: [t3], update: [.init(id: "e1", from: t1, to: t1)], delete: ["e2"])
        #expect(CalendarRules.mapping(existing: existing, sync: sync, updated: [t1: "e1"], created: [t3: "n3"]) == [t1: "e1", t3: "n3"])
    }
}

/// C21: between 00:00 and 05:00 the planner still offers the rest of the current work day (beast mode runs to 28:00).
@Suite struct PlannerWorkDayTests {
    @Test func lateNightBelongsToThePreviousWorkDay() {
        let cal = Fixtures.tokyo
        var s = PlannerSettings(); s.workHours.enabled = false
        let now = Fixtures.day("2026-10-14 01:00")
        let input = PlannerInput(currentScore: 40, deadline: nil, now: now, pointsPerHour: 5, workWeekdays: Set(1...7), tasks: [],
                                 events: [], skippedDays: [], settings: s, beastUntil: Fixtures.day("2026-10-20 00:00"))
        let first = Planner.plan(input, calendar: cal).sessions.first!
        #expect(first.day == cal.startOfDay(for: Fixtures.day("2026-10-13 00:00")))   // still the 13th (work day)
        #expect(first.start >= now && first.end <= Fixtures.day("2026-10-14 04:00"))
    }
}

/// A2: the 2-minute rescan must not reclassify (O(N²)) and rewrite every snapshot when nothing changed.
@Suite struct ClassifyIdleTests {
    @Test func unchangedLibraryIsNotReclassified() async throws {
        let store = try Store(path: FileManager.default.temporaryDirectory.appendingPathComponent("tf-\(UUID()).sqlite").path)
        var rng = SystemRandomNumberGenerator()
        // Three projects × 6 snapshots, all already embedded: enough neighbours, so no prototype (Ollama) call is needed.
        for p in 0..<3 {
            let pid = try store.upsertProject(path: "/x/P\(p) Project", name: "P\(p)", root: "/x")
            for d in 0..<6 {
                let sid = try #require(try store.insertSnapshot(projectID: pid, filePath: "/x/P\(p) Project/P.als", takenAt: Fixtures.day("2026-09-0\(d + 1) 22:00"),
                                                              sha256: "\(p)-\(d)", source: .live, metrics: ALSMetrics(), score: Double(d * 15), stage: Stage.forScore(Double(d * 15))))
                try store.saveEmbedding(snapshotID: sid, model: "embeddinggemma-2:270m", vector: (0..<8).map { _ in Float.random(in: -1...1, using: &rng) })
            }
        }
        // Nothing listens on this port: any network call would throw.
        let ai = AIService(client: OllamaClient(baseURL: URL(string: "http://127.0.0.1:9")!))
        #expect(try await ai.embedAndClassify(store: store) == 0)
        let first = try store.allSnapshots().map { ($0.id, $0.aiStage, $0.aiConfidence) }
        #expect(first.allSatisfy { $0.1 != nil })
        // Second pass with nothing new: skipped entirely (a sentinel written in between must survive).
        let probe = try #require(first.first?.0)
        try store.setAIStage(snapshotID: probe, stage: .master, confidence: 0.123)
        #expect(try await ai.embedAndClassify(store: store) == 0)
        #expect(try store.allSnapshots().first { $0.id == probe }?.aiConfidence == 0.123)
        // A confirmed label changes the neighbours, so the next pass classifies again.
        try store.confirmStage(snapshotID: probe, .master)   // its score stage is スケッチ, so this is a real change
        _ = try await ai.embedAndClassify(store: store)
        #expect(try store.allSnapshots().first { $0.id == probe }?.aiConfidence != 0.123)
    }
}


/// S1: projects share one person's evenings — no overlaps, one daily cap, priority by deadline → kind → activity.
@Suite struct SharedPlanTests {
    let cal = Fixtures.tokyo
    func item(_ id: Int64, deadline: String? = nil, kind: ProjectKind = .idea, last: String = "2026-10-01") -> Planner.SharedItem {
        var s = PlannerSettings(); s.workHours.enabled = false
        let input = PlannerInput(currentScore: 20, deadline: deadline.map { Fixtures.day($0) }, now: Fixtures.day("2026-10-12 09:00"),
                                 pointsPerHour: 2, workWeekdays: Set(1...7), tasks: [], events: [], skippedDays: [], settings: s, beastUntil: nil)
        return Planner.SharedItem(id: id, name: "P\(id)", status: .active, kind: kind, lastActivity: Fixtures.day(last), input: input)
    }

    @Test func sessionsNeverOverlapAndShareTheDailyCap() {
        let plans = Planner.planShared([item(1), item(2), item(3)], calendar: cal)
        let all = plans.values.flatMap(\.sessions).sorted { $0.start < $1.start }
        #expect(all.count > 10)
        for (a, b) in zip(all, all.dropFirst()) { #expect(a.end <= b.start) }
        let perDay = Dictionary(grouping: all, by: \.day).mapValues { $0.reduce(0) { $0 + $1.minutes } }
        #expect(perDay.values.allSatisfy { $0 <= PlannerSettings().normal.dailyMaxMinutes })
    }

    /// X4 (second review): "rest after 6 days in a row" is about the person, not about each project.
    @Test func restDaysHoldAcrossProjects() {
        let plans = Planner.planShared([item(1, deadline: "2026-12-01"), item(2)], calendar: cal)
        let days = Set(plans.values.flatMap(\.sessions).map(\.day)).sorted()
        var run = 1, longest = 1
        for (a, b) in zip(days, days.dropFirst()) {
            run = cal.dateComponents([.day], from: a, to: b).day == 1 ? run + 1 : 1
            longest = max(longest, run)
        }
        #expect(!days.isEmpty)
        #expect(longest <= PlannerSettings().normal.maxConsecutiveDays!)
    }

    @Test func priorityIsDeadlineThenKindThenActivity() {
        let order = Planner.sharedOrder([item(1, kind: .idea, last: "2026-10-10"), item(2, kind: .work), item(3, deadline: "2026-11-30", kind: .idea),
                                        item(4, kind: .idea, last: "2026-10-11"), item(5, deadline: "2026-11-01", kind: .demo)])
        #expect(order.map(\.id) == [5, 3, 2, 4, 1])
        // The first in line gets the first evening.
        let plans = Planner.planShared([item(1), item(2, deadline: "2026-12-01")], calendar: cal)
        #expect(plans[2]!.sessions.first!.start < plans[1]!.sessions.first!.start)
    }

    @Test func sharedPlanningStaysFast() {
        let events = PlannerPerformanceTests().yearOfEvents(from: cal.startOfDay(for: Fixtures.day("2026-10-12 09:00")))
        let items = (1...20).map { i -> Planner.SharedItem in var x = item(Int64(i), deadline: i % 3 == 0 ? "2026-12-0\(i % 9 + 1)" : nil); x.input.events = events; return x }
        let elapsed = ContinuousClock().measure { _ = Planner.planShared(items, calendar: cal) }
        #expect(elapsed < .milliseconds(1500), "\(elapsed)")
    }
}
