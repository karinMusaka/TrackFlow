import Foundation
import Testing
@testable import TrackFlowCore

@Suite struct AudioFinderTests {
    @Test func findsExportsButNotSamples() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("tf-audio-\(UUID())")
        let proj = root.appendingPathComponent("Song/Song Project")
        for d in ["Samples/Imported", "Backup", "Exports"] { try fm.createDirectory(at: proj.appendingPathComponent(d), withIntermediateDirectories: true) }
        func touch(_ path: String, _ ago: TimeInterval) throws {
            let u = root.appendingPathComponent(path)
            try Data("x".utf8).write(to: u)
            try fm.setAttributes([.modificationDate: Date().addingTimeInterval(-ago)], ofItemAtPath: u.path)
        }
        try touch("Song/Song Project/Song.als", 0)
        try touch("Song/Song Project/Samples/Imported/kick.wav", 0)
        try touch("Song/Song Project/Backup/old.wav", 0)
        try touch("Song/Song Project/Exports/Song master.wav", 100)
        try touch("Song/Song Project/Song mix v2.mp3", 10)
        try touch("Song/song_MixDown.wav", 50)          // sibling with the project name
        try touch("Song/other.wav", 0)                  // unrelated sibling
        let found = AudioFinder.exports(projectFolder: proj, name: "Song").map(\.lastPathComponent)
        #expect(found == ["Song mix v2.mp3", "song_MixDown.wav", "Song master.wav"])   // newest first
    }
}
