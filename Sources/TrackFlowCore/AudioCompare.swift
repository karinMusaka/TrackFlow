import Foundation

// 音でリファレンスと比べる: EmbeddingGemma 2 (740m, the audio-capable tag) embeds exported mixes and reference files
// through Ollama's /api/embed ({"audio": base64 WAV}); verified on Ollama 0.40.3, 2026-10-12.

/// What a cosine between two audio embeddings means. Measured on one 20 s export (2026-10-12):
/// same clip −6 dB 0.99, low-passed 0.95, with noise 0.92, half mixed with another clip 0.75, another clip 0.72 —
/// and 10 s of silence 0.76, so anything under 0.85 is not called "close".
public enum AudioCloseness: Sendable, Equatable {
    case nearlySame, close, different

    public init(_ cosine: Double) {
        switch cosine {
        case 0.95...: self = .nearlySame
        case 0.85..<0.95: self = .close
        default: self = .different
        }
    }

    public var label: String {
        switch self {
        case .nearlySame: L("ほぼ同じ音", "Nearly the same sound")
        case .close: L("近い", "Close")
        case .different: L("別物", "Different")
        }
    }
}

public enum AudioPrep {
    /// The model takes mono 16 kHz audio at 25 tokens/s in an 8,192-token context (≈ 327 s); longer files are split.
    public static let maxSeconds = 300

    /// Converts any audio file Core Audio can read into 16 kHz mono 16-bit WAV pieces of at most `maxSeconds` each.
    public static func chunks(of url: URL, maxSeconds: Int = maxSeconds) throws -> [Data] {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("tf-audio-\(UUID()).wav")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/afconvert")
        p.arguments = ["-f", "WAVE", "-d", "LEI16@16000", "-c", "1", url.path, tmp.path]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try p.run(); p.waitUntilExit()
        guard p.terminationStatus == 0 else { throw AudioPrepError.unreadable(url.lastPathComponent) }
        let pcm = try pcmData(Data(contentsOf: tmp))
        let step = maxSeconds * 16000 * 2
        return stride(from: 0, to: pcm.count, by: step).map { wav(pcm: pcm.subdata(in: $0..<min($0 + step, pcm.count)), sampleRate: 16000, channels: 1) }
    }

    /// The samples of the WAV's "data" chunk (afconvert may add other chunks before it).
    static func pcmData(_ d: Data) throws -> Data {
        var i = 12
        while i + 8 <= d.count {
            let id = String(decoding: d.subdata(in: i..<i + 4), as: UTF8.self)
            let size = Int(d.subdata(in: i + 4..<i + 8).withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) })
            if id == "data" { return d.subdata(in: i + 8..<min(d.count, i + 8 + size)) }
            i += 8 + size + (size & 1)
        }
        throw AudioPrepError.unreadable("WAV")
    }

    public static func wav(pcm: Data, sampleRate: Int, channels: Int) -> Data {
        var d = Data()
        func u32(_ v: Int) { var x = UInt32(v).littleEndian; withUnsafeBytes(of: &x) { d.append(contentsOf: $0) } }
        func u16(_ v: Int) { var x = UInt16(v).littleEndian; withUnsafeBytes(of: &x) { d.append(contentsOf: $0) } }
        d.append(contentsOf: Array("RIFF".utf8)); u32(36 + pcm.count); d.append(contentsOf: Array("WAVE".utf8))
        d.append(contentsOf: Array("fmt ".utf8)); u32(16); u16(1); u16(channels); u32(sampleRate)
        u32(sampleRate * channels * 2); u16(channels * 2); u16(16)
        d.append(contentsOf: Array("data".utf8)); u32(pcm.count); d.append(pcm)
        return d
    }

    /// Mean of the pieces' vectors, back to unit length.
    public static func mean(_ vs: [[Float]]) -> [Float] {
        guard let n = vs.first?.count else { return [] }
        var m = [Float](repeating: 0, count: n)
        for v in vs where v.count == n { for i in 0..<n { m[i] += v[i] } }
        let len = m.reduce(0) { $0 + $1 * $1 }.squareRoot()
        return len > 0 ? m.map { $0 / len } : m
    }
}

public enum AudioPrepError: LocalizedError {
    case unreadable(String)
    public var errorDescription: String? {
        switch self { case .unreadable(let f): L("音声ファイルを読めませんでした: \(f)", "Couldn't read the audio file: \(f)") }
    }
}

/// A file's identity for the vector cache: a re-export (new size or date) is embedded again.
public struct AudioKey: Sendable, Equatable {
    public var path: String
    public var size: Int64
    public var modified: Date

    public init(path: String, size: Int64, modified: Date) { self.path = path; self.size = size; self.modified = modified }

    public init?(_ url: URL) {
        guard let v = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]),
              let size = v.fileSize, let m = v.contentModificationDate else { return nil }
        self.init(path: url.path, size: Int64(size), modified: m)
    }
}

extension Store {
    func createAudioTable() throws {
        try sync {
            try run("""
            CREATE TABLE IF NOT EXISTS audio_embeddings(
              path TEXT PRIMARY KEY, size INTEGER NOT NULL, modified REAL NOT NULL, model TEXT NOT NULL, vector BLOB NOT NULL)
            """, [])
        }
    }

    public func saveAudioEmbedding(_ k: AudioKey, model: String, vector: [Float]) throws {
        let blob = vector.withUnsafeBufferPointer { Data(buffer: $0) }
        try sync { try run("INSERT OR REPLACE INTO audio_embeddings(path, size, modified, model, vector) VALUES(?,?,?,?,?)",
                           [k.path, k.size, k.modified.timeIntervalSince1970, model, blob]) }
    }

    public func audioEmbedding(_ k: AudioKey, model: String) throws -> [Float]? {
        try sync {
            try query("SELECT vector FROM audio_embeddings WHERE path=? AND size=? AND abs(modified-?)<0.001 AND model=?",
                      [k.path, k.size, k.modified.timeIntervalSince1970, model]) { Self.floats($0.blob(0)) }.first
        }
    }
}

extension OllamaClient {
    /// One vector per WAV (16 kHz mono); Ollama takes `{"audio": "<base64>"}` items in `input`.
    public func embedAudio(model: String, wavs: [Data]) async throws -> [[Float]] {
        try await embedItems(model: model, items: wavs.map { ["audio": $0.base64EncodedString()] })
    }
}

extension AIService {
    /// The audio-capable EmbeddingGemma 2 tag (the 270m tag is text-only).
    public static let audioModel = "embeddinggemma-2:740m"

    /// Embedding of a whole file (pieces averaged), cached until the file changes.
    public func audioVector(store: Store, url: URL, model: String = AIService.audioModel) async throws -> [Float] {
        guard let key = AudioKey(url) else { throw AudioPrepError.unreadable(url.lastPathComponent) }
        if let v = try store.audioEmbedding(key, model: model) { return v }
        let pieces = try await Task.detached { try AudioPrep.chunks(of: url) }.value
        var vs: [[Float]] = []
        for p in pieces { vs += try await client.embedAudio(model: model, wavs: [p]) }
        let v = AudioPrep.mean(vs)
        try store.saveAudioEmbedding(key, model: model, vector: v)
        return v
    }
}
