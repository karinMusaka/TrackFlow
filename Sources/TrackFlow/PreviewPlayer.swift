import AVFoundation
import Observation
import SwiftUI
import TrackFlowCore

@MainActor @Observable
final class AudioPreview {
    var url: URL?
    var playing = false
    var position: Double = 0
    var duration: Double = 0
    @ObservationIgnored private var player: AVPlayer?
    @ObservationIgnored private var observer: Any?

    func toggle(_ u: URL) {
        if url == u { playing ? pause() : play(); return }
        stop()
        url = u
        let p = AVPlayer(url: u)
        player = p
        observer = p.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.25, preferredTimescale: 600), queue: .main) { [weak self] t in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.position = t.seconds
                if let d = p.currentItem?.duration.seconds, d.isFinite { self.duration = d }
                if self.duration > 0, self.position >= self.duration - 0.05 { self.playing = false }
            }
        }
        play()
    }

    func play() { player?.play(); playing = true }
    func pause() { player?.pause(); playing = false }
    func seek(_ s: Double) { player?.seek(to: CMTime(seconds: s, preferredTimescale: 600)); position = s }

    func stop() {
        player?.pause()
        if let o = observer { player?.removeTimeObserver(o) }
        player = nil; observer = nil; url = nil; playing = false; position = 0; duration = 0
    }
}

/// Plays exports found next to / inside the project (Live itself is needed to render the arrangement).
struct PreviewSection: View {
    @Environment(AppModel.self) private var model
    let a: ProjectAnalysis
    /// Export files of this project; listed once per project (off the main thread), not on every render.
    @State private var files: [URL] = []

    var body: some View {
        let pv = model.preview
        VStack(alignment: .leading, spacing: 8) {
            Text(L("試聴", "Preview")).font(.headline)
            if files.isEmpty {
                Text(L("書き出した音源が見つかりません。Live で書き出したファイル（例：\(a.project.name)_mix.wav）をプロジェクトフォルダか、その隣に置くとここで再生できます。", "No exported audio found. Put a file exported from Live (e.g. \(a.project.name)_mix.wav) in the project folder or next to it to play it here."))
                    .font(.caption).foregroundStyle(.secondary)
            }
            ForEach(files.prefix(6), id: \.self) { u in
                HStack(spacing: 10) {
                    Button { pv.toggle(u) } label: {
                        Image(systemName: pv.url == u && pv.playing ? "pause.circle.fill" : "play.circle.fill").font(.title2)
                    }
                    .buttonStyle(.plain).foregroundStyle(Theme.series)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(u.lastPathComponent).lineLimit(1)
                        let m = (try? u.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
                        Text(L("書き出し \(Fmt.relative(m))", "Exported \(Fmt.relative(m))")).font(.caption2).foregroundStyle(.secondary)
                    }
                    .frame(width: 260, alignment: .leading)
                    if pv.url == u {
                        PreviewPositionControl(pv: pv)
                    }
                    Spacer()
                    Button { NSWorkspace.shared.activateFileViewerSelecting([u]) } label: { Image(systemName: "folder") }
                        .buttonStyle(.borderless).help(L("Finder で表示", "Show in Finder"))
                }
            }
        }
        .task(id: "\(a.project.path)|\(a.project.isArchivedAway)") {
            let project = a.project
            let found = await Task.detached { () -> [URL] in
                let folder: URL?
                if project.isArchivedAway {
                    // Same lookup as AppModel.archivedFolder, without touching the model off the main actor.
                    if let ar = project.archive, ar.mode == .move, let root = Archiver.mountedVolume(uuid: ar.volumeUUID) {
                        let u = root.appendingPathComponent(ar.relativePath)
                        folder = FileManager.default.fileExists(atPath: u.path) ? u : nil
                    } else { folder = nil }
                } else { folder = URL(fileURLWithPath: project.path) }
                return folder.map { AudioFinder.exports(projectFolder: $0, name: project.name) } ?? []
            }.value
            if !Task.isCancelled { files = found }
        }
        .onDisappear { if let u = pv.url, files.contains(u) { pv.stop() } }
    }
}

/// Position slider and time label in their own view: the 0.25 s position updates only re-render this, not the whole section.
private struct PreviewPositionControl: View {
    let pv: AudioPreview

    var body: some View {
        Slider(value: Binding(get: { pv.position }, set: { pv.seek($0) }), in: 0...max(1, pv.duration))
        Text("\(TaskSuggester.mmss(pv.position)) / \(TaskSuggester.mmss(pv.duration))").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
    }
}
