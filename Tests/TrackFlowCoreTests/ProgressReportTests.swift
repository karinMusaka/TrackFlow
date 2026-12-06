import Foundation
import Testing
@testable import TrackFlowCore

/// The progress report is assembled from the measurements in code (no generative model).
@Suite struct ProgressReportTests {
    func analysis() throws -> ProjectAnalysis {
        let root = try IngestTests().makeTree()
        let store = try Store(path: FileManager.default.temporaryDirectory.appendingPathComponent("tf-\(UUID()).sqlite").path)
        _ = try Ingestor.ingest(store: store, roots: [root])
        return try Analyzer.analyze(store: store, project: try store.projects()[0], workWeekdays: Set(1...7))
    }

    func task(_ id: Int64, _ title: String, _ stage: Stage, minutes: Int? = nil, done: Bool = false) -> TaskItem {
        var t = TaskItem(id: id, projectID: 1, title: title, stage: stage, done: done, source: .manual, createdAt: Date())
        t.estimateMinutes = minutes
        return t
    }

    @Test func hasTheFourSectionsAndTheScore() throws {
        let a = try analysis()
        let r = L10n.$scoped.withValue(.ja) { ProgressReport.build(a) }
        for h in ["## 現状", "## ペース", "## 次にやること", "## スケジュール調整"] { #expect(r.contains(h), "missing \(h)") }
        #expect(r.contains("/ 100"))
        let en = L10n.$scoped.withValue(.en) { ProgressReport.build(a) }
        for h in ["## Status", "## Pace", "## Next steps", "## Schedule adjustment"] { #expect(en.contains(h), "missing \(h)") }
    }

    @Test func openTasksComeFirstCurrentStageFirstThenSuggestions() throws {
        var a = try analysis()
        let stage = a.breakdown?.stage ?? .sketch
        let other = Stage.allCases.first { $0 != stage }!
        a.tasks = [task(1, "他の工程の作業", other), task(2, "今の工程の作業", stage, minutes: 30), task(3, "終わった作業", stage, done: true)]
        a.suggestions = [TaskSuggestion(title: "自動の提案", stage: stage, source: .auto)]
        let r = L10n.$scoped.withValue(.ja) { ProgressReport.build(a) }
        let next = r.components(separatedBy: "## 次にやること")[1].components(separatedBy: "## ")[0]
        #expect(!next.contains("終わった作業"))
        let i1 = next.range(of: "今の工程の作業")!.lowerBound, i2 = next.range(of: "他の工程の作業")!.lowerBound
        let i3 = next.range(of: "自動の提案")!.lowerBound
        #expect(i1 < i2 && i2 < i3)
    }

    @Test func behindRecommendsTheGentlestAdjustment() throws {
        var a = try analysis()
        a.pace.status = .behind
        let day = Fixtures.day("2026-12-01")
        a.planner.adjustments = [.beastMode(until: day), .extendDeadline(day), .addWeekdays([7])]
        let r = L10n.$scoped.withValue(.ja) { ProgressReport.build(a) }
        let adj = r.components(separatedBy: "## スケジュール調整")[1]
        // Adding a work day beats extending the deadline, which beats dropping the health limits.
        #expect(adj.contains("おすすめ：作業曜日に 土 を追加する"))
        #expect(adj.contains("ほかの案"))
        #expect(adj.contains("ビーストモード"))

        a.planner.adjustments = [.beastMode(until: day), .extendDeadline(day)]
        let r2 = L10n.$scoped.withValue(.ja) { ProgressReport.build(a) }
        #expect(r2.contains("おすすめ：締切を"))
    }

    @Test func noDeadlineAndDoneSayWhatToDo() throws {
        var a = try analysis()
        a.pace.status = .noDeadline
        #expect(L10n.$scoped.withValue(.ja) { ProgressReport.build(a) }.contains("締切を設定すると"))
        a.pace.status = .done
        #expect(L10n.$scoped.withValue(.ja) { ProgressReport.build(a) }.contains("完成済み"))
    }
}
