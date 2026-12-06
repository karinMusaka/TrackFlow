import Foundation

public enum VectorMath {
    public static func cosine(_ a: [Float], _ b: [Float]) -> Double {
        guard a.count == b.count, !a.isEmpty else { return 0 }
        var dot: Float = 0, na: Float = 0, nb: Float = 0
        for i in a.indices { dot += a[i] * b[i]; na += a[i] * a[i]; nb += b[i] * b[i] }
        let d = (na * nb).squareRoot()
        return d > 0 ? Double(dot / d) : 0
    }

    public static func mean(_ vectors: [[Float]]) -> [Float] {
        guard let first = vectors.first else { return [] }
        var acc = [Float](repeating: 0, count: first.count)
        for v in vectors where v.count == acc.count { for i in v.indices { acc[i] += v[i] } }
        return acc.map { $0 / Float(vectors.count) }
    }

    /// Subtracts the corpus mean. Embeddings of Live-set summaries share a large common component;
    /// removing it is what makes neighbours discriminative (measured: 0.82 vs 0.28 stage agreement).
    public static func center(_ v: [Float], _ mean: [Float]) -> [Float] {
        guard v.count == mean.count else { return v }
        return zip(v, mean).map { $0 - $1 }
    }
}

/// Embedding-space stage judgement: weighted kNN over labelled vectors.
/// Snapshots are judged against other projects' snapshots (confirmed stage, else score stage);
/// task titles against short example phrases per stage plus the user's own tasks.
public enum StageClassifier {
    /// Minimum labelled snapshots from other projects before kNN replaces the prototype fallback.
    public static let minNeighbours = 10

    /// Short task-like phrases per stage (task-title stage inference; measured 11/14 on a held-out set).
    public static let taskExamples: [Stage: [String]] = [
        .sketch: ["メロディを考える", "コードを決める", "リフを作る", "ビートを打ち込む", "音色を探す", "ループを組む",
                  "デモを作る", "テンポとキーを決める", "シンセのフレーズを作る", "サンプルを選ぶ"],
        .arrange: ["曲の構成を決める", "イントロを作る", "間奏を作る", "展開をつける", "フィルを入れる", "トランジションを作る",
                   "ボーカルを配置する", "アウトロを作る", "セクションを並べる", "コーラスを追加する"],
        .mix: ["音量バランスを取る", "コンプをかける", "パンを振る", "EQで濁りを取る", "サイドチェインをかける", "ボーカルを処理する",
               "ディレイを調整する", "オートメーションを書く", "低域を整理する", "ディエッサーをかける"],
        .master: ["音圧を上げる", "ラウドネスを測る", "マスタリングする", "最終書き出しをする", "リファレンスと聴き比べる",
                  "マキシマイザーを調整する", "配信用に書き出す", "マスターチェーンを組む", "トゥルーピークを確認する", "データを納品する"],
    ]

    /// Bilingual descriptions of each stage; fallback anchors while there is too little labelled history.
    public static let prototypes: [Stage: String] = [
        .sketch: "Sketch / idea stage: a few tracks, loops and clips in session view, drum loop, chord idea, melody idea, no song structure yet. スケッチ、アイデア出し、ループ作り、コード進行、メロディ作り、ビート作り。",
        .arrange: "Arrangement stage: full song structure laid out in arrangement view, intro verse chorus bridge outro, transitions, fills, risers, vocal placement. アレンジ、構成、イントロ、Aメロ、Bメロ、サビ、展開、フィル、ライザー、ボーカル配置。",
        .mix: "Mixing stage: EQ, compressors on many tracks, level balance, panning, sends to reverb and delay returns, volume automation, sidechain, vocal processing. ミックス、EQ、コンプ、音量バランス、パン、リバーブ、ディレイ、オートメーション、ボーカル処理。",
        .master: "Mastering stage: limiter and maximizer on the master bus, loudness, LUFS, final bounce and export, delivery. マスタリング、リミッター、音圧、ラウドネス、書き出し、納品。",
    ]

    public struct Result: Equatable, Sendable {
        public var stage: Stage
        public var confidence: Double
    }

    public static func classify(vector: [Float], prototypes: [Stage: [Float]], exemplars: [(Stage, [Float])], k: Int = 7) -> Result {
        var labelled = prototypes.map { ($0.key, $0.value) }
        labelled += exemplars
        let neighbours = labelled
            .map { (stage: $0.0, sim: VectorMath.cosine(vector, $0.1)) }
            .sorted { $0.sim > $1.sim }
            .prefix(k)
        var votes: [Stage: Double] = [:]
        for n in neighbours { votes[n.stage, default: 0] += pow(max(0, n.sim), 2) }
        let total = votes.values.reduce(0, +)
        guard total > 0, let best = votes.max(by: { $0.value < $1.value }) else { return Result(stage: .sketch, confidence: 0) }
        return Result(stage: best.key, confidence: best.value / total)
    }
}

/// Turns metrics into the short text that gets embedded.
public enum SnapshotSummarizer {
    public static func summary(_ m: ALSMetrics) -> String {
        let secs = Int(m.arrangementSeconds.rounded())
        let topDevices = m.devices.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
            .prefix(15).map { "\($0.key)×\($0.value)" }
        var lines = [
            "Ableton Live set at \(Int(m.tempo)) BPM, arrangement length \(secs / 60):\(String(format: "%02d", secs % 60)).",
            "Tracks: \(m.audioTracks) audio, \(m.midiTracks) MIDI, \(m.groupTracks) groups, \(m.returnTracks) returns; \(m.tracksWithAnyClips) with clips, \(m.tracksWithArrangementClips) placed in arrangement.",
            "Clips: \(m.arrangementClips) in arrangement, \(m.sessionClips) in session. Automation envelopes: \(m.automationEnvelopes). Frozen: \(m.frozenTracks).",
            "Tracks with EQ/compression: \(m.tracksWithMixDevices) of \(m.contentTracks).",
            "Master chain: \(m.mainTrackDevices.isEmpty ? "empty" : m.mainTrackDevices.joined(separator: ", ")).",
            "Devices: \(topDevices.isEmpty ? "none" : topDevices.joined(separator: ", ")).",
        ]
        if !m.locators.isEmpty { lines.append("Sections: \(m.locators.joined(separator: ", ")).") }
        lines.append("Track names: \(m.trackNames.prefix(40).joined(separator: ", ")).")
        return lines.joined(separator: "\n")
    }
}
