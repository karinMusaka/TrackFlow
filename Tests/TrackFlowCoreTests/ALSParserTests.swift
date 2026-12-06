import Foundation
import Testing
@testable import TrackFlowCore

@Suite struct ALSParserTests {
    @Test func gunzipRoundTrip() throws {
        let gz = try Fixtures.gzip("hello ableton")
        let out = try Gzip.decompress(gz)
        #expect(String(decoding: out, as: UTF8.self) == "hello ableton")
    }

    @Test func rejectsNonGzip() {
        #expect(throws: (any Error).self) { try Gzip.decompress(Data("plain".utf8)) }
    }

    @Test func parsesSmallSet() throws {
        let m = try ALSParser.parse(data: try Fixtures.gzip(Fixtures.smallSetXML))
        #expect(m.creator == "Ableton Live 12.4.15b6")
        #expect(m.tempo == 120)
        #expect(m.audioTracks == 1)
        #expect(m.midiTracks == 1)
        #expect(m.groupTracks == 1)
        #expect(m.returnTracks == 2)
        #expect(m.trackNames == ["DRUMS", "Bass", "Vox", "A-Reverb", "B-Delay"])
        #expect(m.arrangementClips == 2)            // freeze sequencer clip must not count
        #expect(m.sessionClips == 1)
        #expect(m.tracksWithArrangementClips == 1)
        #expect(m.tracksWithAnyClips == 2)
        #expect(m.arrangementEndBeats == 256)
        #expect(abs(m.arrangementSeconds - 128) < 0.001)  // 256 beats @ 120 bpm
        #expect(m.devices["Eq8"] == 1)
        #expect(m.devices["Pro-C 2"] == 1)
        #expect(m.devices["Saturator"] == 1)
        #expect(m.devices["Reverb"] == 1)
        #expect(m.tracksWithMixDevices == 1)        // Bass has Eq8 + Pro-C; Saturator alone is not mixing
        #expect(m.mainTrackDevices == ["GlueCompressor", "Limiter"])
        #expect(m.automationEnvelopes == 1)
        #expect(m.frozenTracks == 1)
        #expect(m.scenes == 2)
        #expect(m.locators == ["Intro", "Chorus"])
    }

    @Test func parsesRealProjectWhenPresent() throws {
        let url = URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent("Documents/Ableton Projects/Vocaduo Δ/Play it remake Project/Play it remake_1.als")
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        let m = try ALSParser.parse(url: url)
        #expect(m.tempo == 128)
        #expect(m.returnTracks == 2)
        #expect(m.arrangementClips > 1000)
        #expect(abs(m.arrangementEndBeats - 396.31) < 0.01)
        #expect(m.mainTrackDevices.contains("GlueCompressor"))
        #expect(m.devices["Melodyne"] != nil)
    }
}

@Suite struct TimelineTests {
    @Test func extractsArrangementTimeline() throws {
        let xml = Fixtures.smallSetXML
            .replacingOccurrences(of: "<MidiClip Id=\"1\" Time=\"64\">", with: "<MidiClip Id=\"1\" Time=\"64\"><Color Value=\"16\" /><Disabled Value=\"true\" />")
            .replacingOccurrences(of: "<Freeze Value=\"true\" />", with: "<Freeze Value=\"true\" /><Color Value=\"5\" />")
        let (m, t) = try ALSParser.parseDetailed(data: try Fixtures.gzip(xml))
        #expect(m.arrangementClips == 2)
        #expect(t.tracks.map(\.name) == ["Bass", "Vox"])        // audio/MIDI only, in set order
        #expect(t.tracks[0].color == 5)
        #expect(t.tracks[0].clips.count == 2)
        #expect(t.tracks[0].clips[1] == Timeline.Clip(start: 64, end: 256, color: 16, disabled: true))
        #expect(t.tracks[1].clips.isEmpty)                         // session clips are not on the timeline
        #expect(t.lengthBeats == 256)
        #expect(t.locators == [Timeline.Locator(time: 0, name: "Intro"), Timeline.Locator(time: 32, name: "Chorus")])
    }

    @Test func liveColorIndexMapsToDistinctHues() {
        #expect(LiveColor.rgb(0) != LiveColor.rgb(1))
        #expect(LiveColor.rgb(-1) == LiveColor.rgb(0))   // out of range clamps
        #expect(LiveColor.rgb(500) == LiveColor.rgb(69))
    }
}
