import Foundation

public enum ALSParserError: Error { case invalidXML(String) }

/// Streams an Ableton Live set (.als = gzipped XML) and extracts a small, schema-tolerant set of counts.
public enum ALSParser {
    /// Bump when parsing changes so files that failed before are tried again.
    public static let version = 1
    static var failureMarker: String { "error:\(version)" }
    public static func parse(url: URL) throws -> ALSMetrics {
        try parse(data: Data(contentsOf: url, options: .mappedIfSafe))
    }

    public static func parse(data: Data) throws -> ALSMetrics {
        try parseDetailed(data: data).metrics
    }

    /// Metrics plus the arrangement timeline, from one pass over the XML.
    public static func parseDetailed(data: Data) throws -> (metrics: ALSMetrics, timeline: Timeline) {
        let xml = try Gzip.decompress(data)
        let delegate = Delegate()
        let parser = XMLParser(data: xml)
        parser.delegate = delegate
        guard parser.parse() else {
            throw ALSParserError.invalidXML(parser.parserError?.localizedDescription ?? "unknown")
        }
        return (delegate.m, Timeline(lengthBeats: delegate.m.arrangementEndBeats, tracks: delegate.tlTracks, locators: delegate.tlLocators))
    }

    static let trackKinds: Set<String> = ["AudioTrack", "MidiTrack", "ReturnTrack", "GroupTrack"]
    static let clipKinds: Set<String> = ["AudioClip", "MidiClip"]
    static let pluginDevices: Set<String> = ["PluginDevice", "AuPluginDevice"]
    static let pluginInfos: Set<String> = ["Vst3PluginInfo", "VstPluginInfo", "AuPluginInfo"]

    private final class Delegate: NSObject, XMLParserDelegate {
        var m = ALSMetrics()
        var stack: [String] = []

        // Current track
        var trackDepth: Int?
        var trackKind = ""
        var trackHasArr = false, trackHasAny = false, trackHasMix = false
        // Current clip
        var clipDepth: Int?
        var clipIsArrangement = false
        // Plugin devices being read (depth, owner) — racks can nest them.
        var pluginStack: [(depth: Int, name: String?)] = []
        var inMainTrack: Int?
        var locatorDepth: Int?
        // Timeline
        var tlTracks: [Timeline.Track] = []
        var tlLocators: [Timeline.Locator] = []
        var tlTrack: Timeline.Track?
        var tlClip: Timeline.Clip?
        var locatorTime: Double = 0

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                    qualifiedName: String?, attributes a: [String: String] = [:]) {
            let depth = stack.count
            let parent = stack.last ?? ""
            let value = a["Value"]

            if name == "Ableton" { m.creator = a["Creator"] ?? "" }

            if depth == 2, parent == "LiveSet", name == "MainTrack" || name == "MasterTrack" { inMainTrack = depth }

            if ALSParser.trackKinds.contains(name), parent == "Tracks", depth == 3 {
                trackDepth = depth; trackKind = name
                trackHasArr = false; trackHasAny = false; trackHasMix = false
                tlTrack = name == "AudioTrack" || name == "MidiTrack" ? Timeline.Track(name: "", color: 0, clips: []) : nil
                switch name {
                case "AudioTrack": m.audioTracks += 1
                case "MidiTrack": m.midiTracks += 1
                case "ReturnTrack": m.returnTracks += 1
                default: m.groupTracks += 1
                }
            }

            if let td = trackDepth {
                if name == "EffectiveName", depth == td + 2, stack[td + 1] == "Name" {
                    m.trackNames.append(value ?? "")
                    tlTrack?.name = value ?? ""
                }
                if name == "Color", depth == td + 1, let v = value.flatMap(Int.init) { tlTrack?.color = v }
                if name == "Freeze", depth == td + 1, value == "true" { m.frozenTracks += 1 }
                if ALSParser.clipKinds.contains(name), clipDepth == nil, stack[td...].contains("MainSequencer") {
                    if stack[td...].contains("ArrangerAutomation") {
                        clipDepth = depth; clipIsArrangement = true
                        m.arrangementClips += 1; trackHasArr = true; trackHasAny = true
                        tlClip = Timeline.Clip(start: 0, end: 0, color: 0, disabled: false)
                    } else if stack[td...].contains("ClipSlotList") {
                        clipDepth = depth; clipIsArrangement = false
                        m.sessionClips += 1; trackHasAny = true
                    }
                }
            }

            if let cd = clipDepth, clipIsArrangement, depth == cd + 1, let v = value {
                switch name {
                case "CurrentEnd":
                    if let d = Double(v) { m.arrangementEndBeats = max(m.arrangementEndBeats, d); tlClip?.end = d }
                case "CurrentStart": tlClip?.start = Double(v) ?? 0
                case "Color": tlClip?.color = Int(v) ?? 0
                case "Disabled": tlClip?.disabled = v == "true"
                default: break
                }
            }

            if parent == "Devices" {
                if ALSParser.pluginDevices.contains(name) {
                    pluginStack.append((depth, nil))
                } else {
                    registerDevice(name)
                }
            }
            if let last = pluginStack.last, last.name == nil, depth >= 2,
               ALSParser.pluginInfos.contains(parent), name == "Name" || name == "PlugName",
               let v = value, !v.isEmpty {
                pluginStack[pluginStack.count - 1].name = v
            }

            if name == "AutomationEnvelope", parent == "Envelopes" { m.automationEnvelopes += 1 }
            if name == "Manual", parent == "Tempo", inMainTrack != nil, let v = value.flatMap(Double.init) { m.tempo = v }
            if name == "Scene", parent == "Scenes", depth == 3 { m.scenes += 1 }
            if name == "Locator", parent == "Locators", depth >= 3, stack[depth - 2] == "Locators" { locatorDepth = depth }
            if let ld = locatorDepth, name == "Name", depth == ld + 1 {
                m.locators.append(value ?? "")
                tlLocators.append(Timeline.Locator(time: locatorTime, name: value ?? ""))
            }
            if let ld = locatorDepth, name == "Time", depth == ld + 1 { locatorTime = value.flatMap(Double.init) ?? 0 }

            stack.append(name)
        }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            stack.removeLast()
            let depth = stack.count

            if let last = pluginStack.last, last.depth == depth {
                pluginStack.removeLast()
                registerDevice(last.name ?? name)
            }
            if clipDepth == depth {
                clipDepth = nil
                if let c = tlClip { tlTrack?.clips.append(c); tlClip = nil }
            }
            if locatorDepth == depth { locatorDepth = nil }
            if inMainTrack == depth { inMainTrack = nil }
            if trackDepth == depth {
                if trackKind == "AudioTrack" || trackKind == "MidiTrack" {
                    if trackHasArr { m.tracksWithArrangementClips += 1 }
                    if trackHasAny { m.tracksWithAnyClips += 1 }
                    if trackHasMix { m.tracksWithMixDevices += 1 }
                }
                if let t = tlTrack { tlTracks.append(t); tlTrack = nil }
                trackDepth = nil
            }
        }

        func registerDevice(_ name: String) {
            if inMainTrack != nil {
                m.mainTrackDevices.append(name)
            } else if trackDepth != nil {
                m.devices[name, default: 0] += 1
                if ProgressScorer.isMixDevice(name) { trackHasMix = true }
            }
        }

    }
}
