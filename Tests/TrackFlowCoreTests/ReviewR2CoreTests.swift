import Foundation
import Testing
@testable import TrackFlowCore

/// Second review round: core findings.
@Suite struct ReviewR2CoreTests {
    func store() throws -> Store {
        try Store(path: FileManager.default.temporaryDirectory.appendingPathComponent("tf-r2c-\(UUID()).sqlite").path)
    }

    /// X5: going back to earlier content (restoring a backup) is a real change of state.
    @Test func reverting_to_earlier_content_becomes_the_latest_snapshot() throws {
        let s = try store()
        let p = try s.upsertProject(path: "/r/A Project", name: "A", root: "/r")
        func put(_ sha: String, _ day: String, score: Double) throws -> Int64? {
            try s.insertSnapshot(projectID: p, filePath: "/r/A Project/A.als", takenAt: Fixtures.day(day), sha256: sha, source: .live,
                                 metrics: ALSMetrics(), score: score, stage: .sketch)
        }
        #expect(try put("aaa", "2026-10-01", score: 10) != nil)
        #expect(try put("bbb", "2026-10-02", score: 40) != nil)
        #expect(try put("aaa", "2026-10-03", score: 10) != nil)          // back to A
        #expect(try put("aaa", "2026-10-03", score: 10) == nil)          // the same observation again
        #expect(try put("aaa", "2026-10-04", score: 10) == nil)          // A is already the latest
        let snaps = try s.snapshots(projectID: p)
        #expect(snaps.count == 3)
        #expect(snaps.last?.contentSHA == "aaa")
        #expect(snaps.last?.score == 10)
        #expect(try put("bbb", "2026-09-01", score: 40) == nil)          // older than the latest: plain duplicate
    }
}
