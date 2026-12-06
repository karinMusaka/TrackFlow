import SwiftUI
import TrackFlowCore

/// Arrangement overview drawn from the .als: one row per audio/MIDI track that has clips, clips in Live's (approximate) colours.
struct TimelineThumbnail: View {
    let timeline: Timeline?
    var failed = false
    var compact = false

    var body: some View {
        Group {
            if let t = timeline, t.lengthBeats > 0, t.tracks.contains(where: { !$0.clips.isEmpty }) {
                Canvas { ctx, size in draw(t, in: &ctx, size: size) }
                    .help(L("\(t.tracks.filter { !$0.clips.isEmpty }.count) トラック・\(Int(t.lengthBeats / 4)) 小節（色は Live の色番号からの近似）", "\(t.tracks.filter { !$0.clips.isEmpty }.count) tracks · \(Int(t.lengthBeats / 4)) bars (colors approximated from Live color indexes)"))
            } else {
                ZStack {
                    RoundedRectangle(cornerRadius: 6).fill(.quaternary.opacity(0.5))
                    Text(failed ? L("読み込めませんでした（再スキャンで再試行）", "Couldn't load (rescan to retry)") : timeline == nil ? L("読み込み中…", "Loading…") : L("アレンジにクリップがありません", "No clips in the arrangement")).font(.caption2).foregroundStyle(.secondary)
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: compact ? 4 : 6))
    }

    func draw(_ t: Timeline, in ctx: inout GraphicsContext, size: CGSize) {
        let rows = t.tracks.filter { !$0.clips.isEmpty }
        let top: CGFloat = compact || t.locators.isEmpty ? 0 : 14
        ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.secondary.opacity(0.08)))
        let rowH = max(1, (size.height - top) / CGFloat(rows.count))
        let gap: CGFloat = rowH >= 4 ? 1 : 0
        func x(_ beat: Double) -> CGFloat { CGFloat(beat / t.lengthBeats) * size.width }

        for (i, track) in rows.enumerated() {
            let y = top + CGFloat(i) * rowH
            for c in track.clips where c.end > c.start {
                let rgb = LiveColor.rgb(c.color)
                let color = Color(red: rgb.r, green: rgb.g, blue: rgb.b).opacity(c.disabled ? 0.25 : 1)
                let rect = CGRect(x: x(c.start), y: y, width: max(1, x(c.end) - x(c.start) - (compact ? 0 : 0.5)), height: rowH - gap)
                ctx.fill(Path(roundedRect: rect, cornerRadius: rowH >= 6 ? 1.5 : 0), with: .color(color))
            }
        }
        // Bar grid every 16 bars, locators on top.
        if !compact {
            var beat = 64.0
            while beat < t.lengthBeats {
                ctx.stroke(Path { $0.move(to: .init(x: x(beat), y: top)); $0.addLine(to: .init(x: x(beat), y: size.height)) },
                           with: .color(.secondary.opacity(0.25)), lineWidth: 0.5)
                beat += 64
            }
            for l in t.locators {
                ctx.stroke(Path { $0.move(to: .init(x: x(l.time), y: 0)); $0.addLine(to: .init(x: x(l.time), y: size.height)) },
                           with: .color(.primary.opacity(0.6)), lineWidth: 1)
                ctx.draw(Text(l.name).font(.system(size: 9)).foregroundStyle(.secondary), at: .init(x: x(l.time) + 3, y: 6), anchor: .leading)
            }
        }
    }
}
