import Foundation
import Testing
@testable import TrackFlowCore

@Suite struct AudioCompareTests {
    func tmp() throws -> URL {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("tf-audio-\(UUID())")
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    /// A 44.1 kHz stereo 16-bit WAV of `seconds` (a 440 Hz tone).
    func tone(_ url: URL, seconds: Double) throws {
        let rate = 44100, frames = Int(Double(rate) * seconds)
        var pcm = Data(capacity: frames * 4)
        for i in 0..<frames {
            var s = Int16(sin(Double(i) * 2 * .pi * 440 / Double(rate)) * 8000).littleEndian
            withUnsafeBytes(of: &s) { pcm.append(contentsOf: $0) }
            withUnsafeBytes(of: &s) { pcm.append(contentsOf: $0) }
        }
        try AudioPrep.wav(pcm: pcm, sampleRate: rate, channels: 2).write(to: url)
    }

    @Test func convertsTo16kMonoAndSplitsLongAudio() throws {
        let d = try tmp(), src = d.appendingPathComponent("mix.wav")
        try tone(src, seconds: 5)
        let chunks = try AudioPrep.chunks(of: src, maxSeconds: 2)
        #expect(chunks.count == 3)                                   // 2 s + 2 s + 1 s
        for c in chunks {
            #expect(String(decoding: c.prefix(4), as: UTF8.self) == "RIFF")
            #expect(c.subdata(in: 22..<24).withUnsafeBytes { $0.load(as: UInt16.self) } == 1)       // mono
            #expect(c.subdata(in: 24..<28).withUnsafeBytes { $0.load(as: UInt32.self) } == 16000)   // 16 kHz
        }
        let pcmBytes = chunks.map { $0.count - 44 }.reduce(0, +)
        #expect(abs(pcmBytes - 5 * 16000 * 2) < 16000)              // ≈ 5 s of 16-bit mono
        #expect(try AudioPrep.chunks(of: src, maxSeconds: 300).count == 1)
    }

    @Test func audioVectorsAreCachedByFileState() throws {
        let s = try Store(path: try tmp().appendingPathComponent("tf.sqlite").path)
        let key = AudioKey(path: "/x/mix.wav", size: 10, modified: Date(timeIntervalSince1970: 100))
        try s.saveAudioEmbedding(key, model: "m", vector: [0.5, 0.5])
        #expect(try s.audioEmbedding(key, model: "m") == [0.5, 0.5])
        var changed = key; changed.modified = Date(timeIntervalSince1970: 200)   // re-exported → re-embed
        #expect(try s.audioEmbedding(changed, model: "m") == nil)
        #expect(try s.audioEmbedding(key, model: "other") == nil)
    }

    @Test func meanOfChunksIsUnitLength() {
        let v = AudioPrep.mean([[1, 0], [0, 1]])
        #expect(abs(Double(v[0]) - 0.7071) < 0.001 && abs(Double(v[1]) - 0.7071) < 0.001)
    }

    @Test func closenessLabels() {
        #expect(AudioCloseness(0.97) == .nearlySame)
        #expect(AudioCloseness(0.90) == .close)
        #expect(AudioCloseness(0.80) == .different)   // silence vs music scored 0.76
        #expect(AudioCloseness(0.70) == .different)
    }
}
