import Foundation

/// Arrangement overview of one set: audio/MIDI tracks in set order with their arrangement clips, plus locators.
public struct Timeline: Codable, Equatable, Sendable {
    public struct Clip: Codable, Equatable, Sendable {
        public var start: Double
        public var end: Double
        public var color: Int
        public var disabled: Bool
        public init(start: Double, end: Double, color: Int, disabled: Bool) {
            self.start = start; self.end = end; self.color = color; self.disabled = disabled
        }
    }

    public struct Track: Codable, Equatable, Sendable {
        public var name: String
        public var color: Int
        public var clips: [Clip]
        public init(name: String, color: Int, clips: [Clip]) { self.name = name; self.color = color; self.clips = clips }
    }

    public struct Locator: Codable, Equatable, Sendable {
        public var time: Double
        public var name: String
        public init(time: Double, name: String) { self.time = time; self.name = name }
    }

    public var lengthBeats: Double
    public var tracks: [Track]
    public var locators: [Locator]

    public init(lengthBeats: Double, tracks: [Track], locators: [Locator]) {
        self.lengthBeats = lengthBeats; self.tracks = tracks; self.locators = locators
    }
}

/// Approximation of Live's 70-slot clip palette (14 columns × 5 rows). Not Ableton's exact hex values.
public enum LiveColor {
    public struct RGB: Equatable, Sendable { public var r, g, b: Double }

    public static func rgb(_ index: Int) -> RGB {
        let i = min(69, max(0, index))
        let col = i % 14, row = i / 14
        if col == 13 {  // last column: greys from light to dark
            let v = [0.92, 0.75, 0.55, 0.38, 0.22][row]
            return RGB(r: v, g: v, b: v)
        }
        let hue = Double(col) / 13.0 * 0.92
        let (s, v): (Double, Double) = [(0.75, 0.95), (0.35, 0.98), (0.55, 0.80), (0.30, 0.70), (0.65, 0.55)][row]
        return hsv(hue, s, v)
    }

    static func hsv(_ h: Double, _ s: Double, _ v: Double) -> RGB {
        let i = Int(h * 6) % 6, f = h * 6 - Double(Int(h * 6))
        let p = v * (1 - s), q = v * (1 - f * s), t = v * (1 - (1 - f) * s)
        switch i {
        case 0: return RGB(r: v, g: t, b: p)
        case 1: return RGB(r: q, g: v, b: p)
        case 2: return RGB(r: p, g: v, b: t)
        case 3: return RGB(r: p, g: q, b: v)
        case 4: return RGB(r: t, g: p, b: v)
        default: return RGB(r: v, g: p, b: q)
        }
    }
}
