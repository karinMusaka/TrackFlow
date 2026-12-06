import Foundation

/// Finds already-exported audio for a project (rendering the arrangement without Live is not possible).
public enum AudioFinder {
    static let audio: Set<String> = ["wav", "aif", "aiff", "mp3", "m4a", "flac", "aac", "caf"]
    static let skip: Set<String> = ["Samples", "Backup", "Ableton Project Info"]

    /// Audio inside the project folder (outside Samples/Backup) plus files next to it whose name contains the project name; newest first.
    public static func exports(projectFolder: URL, name: String) -> [URL] {
        let fm = FileManager.default
        var out: [URL] = []
        if let e = fm.enumerator(at: projectFolder, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) {
            for case let u as URL in e {
                if (try? u.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                    if skip.contains(u.lastPathComponent) { e.skipDescendants() }
                    continue
                }
                if audio.contains(u.pathExtension.lowercased()) { out.append(u) }
            }
        }
        let parent = projectFolder.deletingLastPathComponent()
        let base = name.lowercased()
        for u in (try? fm.contentsOfDirectory(at: parent, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        where audio.contains(u.pathExtension.lowercased()) && u.lastPathComponent.lowercased().contains(base) {
            out.append(u)
        }
        func mtime(_ u: URL) -> Date { (try? u.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast }
        return out.sorted { mtime($0) > mtime($1) }
    }
}
