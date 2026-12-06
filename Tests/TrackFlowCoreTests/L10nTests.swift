import Foundation
import Testing
@testable import TrackFlowCore

@Suite struct L10nTests {
    @Test func scopedLanguageWins() {
        L10n.$scoped.withValue(.en) { #expect(L("保存", "Save") == "Save") }
        L10n.$scoped.withValue(.ja) { #expect(L("保存", "Save") == "保存") }
    }

    @Test func settingValues() {
        #expect(AppLanguage(rawValue: "ja") == .ja)
        #expect(AppLanguage(rawValue: "en") == .en)
        #expect(AppLanguage(rawValue: "system") == nil)   // "system" leaves the choice to the Mac
    }

    /// A task added in one language is not suggested again after switching to the other.
    @Test func suggestionsSkipTasksAddedInTheOtherLanguage() {
        var m = ALSMetrics(); m.tempo = 120; m.audioTracks = 3; m.tracksWithAnyClips = 3; m.arrangementEndBeats = 120
        let added = [TaskItem(id: 1, projectID: 1, title: "アレンジを目標尺 3:00 まで伸ばす（現在 0:30）", stage: .arrange,
                              done: false, source: .auto, createdAt: Date())]
        L10n.$scoped.withValue(.en) {
            let all = TaskSuggester.suggest(metrics: m, targetSeconds: 180, existing: [])
            #expect(all.contains { $0.title.hasPrefix("Extend the arrangement") })
            #expect(!TaskSuggester.suggest(metrics: m, targetSeconds: 180, existing: added).contains { $0.title.hasPrefix("Extend the arrangement") })
            // English task with an older count: still the same task.
            let en = [TaskItem(id: 2, projectID: 1, title: "Extend the arrangement to the target length 3:00 (currently 0:10)", stage: .arrange,
                               done: false, source: .auto, createdAt: Date())]
            #expect(!TaskSuggester.suggest(metrics: m, targetSeconds: 180, existing: en).contains { $0.title.hasPrefix("Extend the arrangement") })
        }
    }
}
