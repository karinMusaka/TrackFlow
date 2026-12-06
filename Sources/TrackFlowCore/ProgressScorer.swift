import Foundation

/// Turns extracted facts into a 0–100 progress score. Weights: sketch 25, arrange 30, mix 30, master 15.
public enum ProgressScorer {
    public struct Breakdown: Equatable, Sendable {
        public var sketch: Double      // 0...1 each
        public var arrange: Double
        public var mix: Double
        public var master: Double
        public var total: Double       // 0...100
        public var stage: Stage
    }

    public static let defaultTargetSeconds: Double = 180

    public static func score(_ m: ALSMetrics, targetSeconds: Double = defaultTargetSeconds) -> Breakdown {
        let content = Double(m.tracksWithAnyClips)
        let clips = Double(m.arrangementClips + m.sessionClips)

        let sketch = min(1, content / 6) * 0.6 + min(1, clips / 20) * 0.4

        let length = min(1, m.arrangementSeconds / max(30, targetSeconds))
        let coverage = content > 0 ? min(1, Double(m.tracksWithArrangementClips) / content) : 0
        let arrange = length * 0.6 + coverage * 0.4

        let mixRatio = content > 0 ? min(1, Double(m.tracksWithMixDevices) / content / 0.6) : 0
        let automation = min(1, Double(m.automationEnvelopes) / max(4, content * 0.3))
        let returns = min(1, Double(m.returnTracks) / 2)
        let mixRaw = mixRatio * 0.6 + automation * 0.3 + returns * 0.1

        let masterRaw = m.mainTrackDevices.contains(where: isMasteringDevice)
            ? 1.0 : min(1, Double(m.mainTrackDevices.count) / 3) * 0.6

        // Template devices and default returns must not count before there is music to mix.
        let gate = min(1, (sketch * 25 + arrange * 30) / 40)
        let mix = mixRaw * gate
        let master = masterRaw * gate

        let total = (sketch * 25 + arrange * 30 + mix * 30 + master * 15).rounded(toPlaces: 1)
        return Breakdown(sketch: sketch, arrange: arrange, mix: mix, master: master, total: total, stage: Stage.forScore(total))
    }

    static let mixNative: Set<String> = ["Eq8", "ChannelEq", "FilterEQ3", "Compressor2", "GlueCompressor",
                                         "MultibandDynamics", "Limiter", "Gate", "StereoGain"]
    static let mixTokens: Set<String> = ["eq", "comp", "compressor", "limiter", "gate", "deesser", "channel", "dynamics", "dyn"]
    static let mixFragments = ["pro-q", "pro-c", "pro-mb", "pro-ds", "de-ess", "1176", "la-2a", "neutron", "soothe", "ssl"]

    public static func isMixDevice(_ name: String) -> Bool {
        if mixNative.contains(name) { return true }
        let lower = name.lowercased()
        if mixFragments.contains(where: lower.contains) { return true }
        return tokens(lower).contains(where: mixTokens.contains)
    }

    static let masterFragments = ["pro-l", "ozone", "maximizer", "limiter", "elevate", "clipper", "standard clip", "loudness"]

    public static func isMasteringDevice(_ name: String) -> Bool {
        if name == "Limiter" { return true }
        let lower = name.lowercased()
        return masterFragments.contains(where: lower.contains) || tokens(lower).contains("l2")
    }

    static func tokens(_ s: String) -> [String] {
        s.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
    }
}

extension Double {
    func rounded(toPlaces p: Int) -> Double {
        let f = pow(10, Double(p))
        return (self * f).rounded() / f
    }
}
