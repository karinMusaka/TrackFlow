import Foundation
import Testing
@testable import TrackFlowCore

@Suite struct ProgressScorerTests {
    @Test func emptyTemplateScoresNearZero() {
        var m = ALSMetrics()
        m.tempo = 120
        m.returnTracks = 2
        m.audioTracks = 2
        let s = ProgressScorer.score(m)
        #expect(s.total < 3)
        #expect(s.stage == .sketch)
    }

    @Test func sketchStage() {
        var m = ALSMetrics()
        m.tempo = 120; m.midiTracks = 4
        m.tracksWithAnyClips = 4; m.sessionClips = 10
        let s = ProgressScorer.score(m)
        #expect(s.stage == .sketch)
        #expect(s.total > 10 && s.total < 25)
    }

    @Test func fullyArrangedUnmixedIsArrangementStage() {
        var m = ALSMetrics()
        m.tempo = 120; m.audioTracks = 10
        m.tracksWithAnyClips = 10; m.tracksWithArrangementClips = 10
        m.arrangementClips = 80; m.arrangementEndBeats = 400  // 200 s
        let s = ProgressScorer.score(m)
        #expect(s.total >= 50 && s.total < 60)
        #expect(s.stage == .arrange || s.stage == .mix)
    }

    @Test func masteredSetScoresHigh() {
        var m = ALSMetrics()
        m.tempo = 120; m.audioTracks = 10; m.returnTracks = 2
        m.tracksWithAnyClips = 10; m.tracksWithArrangementClips = 10
        m.arrangementClips = 80; m.arrangementEndBeats = 400
        m.tracksWithMixDevices = 8; m.automationEnvelopes = 10
        m.mainTrackDevices = ["Eq8", "Limiter"]
        let s = ProgressScorer.score(m)
        #expect(s.total > 95)
        #expect(s.stage == .master)
    }

    @Test func masterPluginByNameCountsAsLimiter() {
        #expect(ProgressScorer.isMasteringDevice("FabFilter Pro-L 2"))
        #expect(ProgressScorer.isMasteringDevice("Ozone 11 Maximizer"))
        #expect(!ProgressScorer.isMasteringDevice("Serum"))
    }

    @Test func scoreIsMonotonicInArrangementLength() {
        var a = ALSMetrics(); a.tempo = 120; a.audioTracks = 5; a.tracksWithAnyClips = 5; a.tracksWithArrangementClips = 5
        var b = a
        a.arrangementEndBeats = 100; b.arrangementEndBeats = 300
        #expect(ProgressScorer.score(b).total > ProgressScorer.score(a).total)
    }

    @Test func stageThresholds() {
        #expect(Stage.forScore(0) == .sketch)
        #expect(Stage.forScore(24.9) == .sketch)
        #expect(Stage.forScore(25) == .arrange)
        #expect(Stage.forScore(55) == .mix)
        #expect(Stage.forScore(85) == .master)
    }
}
