import Foundation
import Testing
@testable import TrackFlowCore

@Suite(.serialized) struct CollectorTests {
    struct Env {
        var root: URL
        var project: URL
        var set: URL
        var backups: URL
        var ext: URL
    }

    static func fileRef(type: Int, rel: String, path: String) -> String {
        """
        <SampleRef><FileRef>
          <RelativePathType Value="\(type)" />
          <RelativePath Value="\(rel)" />
          <Path Value="\(path)" />
          <Type Value="2" />
          <LivePackName Value="" />
        </FileRef><LastModDate Value="0" /></SampleRef>
        """
    }

    func makeEnv(resolved: Bool = false) throws -> Env {
        let fm = FileManager.default
        // `resolved` puts the tree under /private/var/… — the form real paths take after symlink resolution.
        let tmp = resolved ? URL(fileURLWithPath: String(cString: realpath(fm.temporaryDirectory.path, nil))) : fm.temporaryDirectory
        let root = tmp.appendingPathComponent("tf-collect-\(UUID().uuidString)")
        let project = root.appendingPathComponent("Song Project")
        let ext = root.appendingPathComponent("ext")
        for d in [project.appendingPathComponent("Samples/Imported"), ext, root.appendingPathComponent("ext2"),
                  root.appendingPathComponent("userlib"), root.appendingPathComponent("packs"), root.appendingPathComponent("backups")] {
            try fm.createDirectory(at: d, withIntermediateDirectories: true)
        }
        try Data("KICK-IN-PROJECT".utf8).write(to: project.appendingPathComponent("Samples/Imported/kick.wav"))
        try Data("VOX".utf8).write(to: ext.appendingPathComponent("vox.wav"))
        try Data("A&B".utf8).write(to: ext.appendingPathComponent("a&b.wav"))
        try Data("OTHER-KICK".utf8).write(to: root.appendingPathComponent("ext2/kick.wav"))
        try Data("LOOP".utf8).write(to: root.appendingPathComponent("userlib/loop.wav"))
        try Data("PAD".utf8).write(to: root.appendingPathComponent("packs/pad.wav"))

        let p = project.path, r = root.path
        let refs = [
            Self.fileRef(type: 3, rel: "Samples/Imported/kick.wav", path: "\(p)/Samples/Imported/kick.wav"),
            Self.fileRef(type: 1, rel: "../ext/vox.wav", path: "\(r)/ext/vox.wav"),
            Self.fileRef(type: 1, rel: "../ext/vox.wav", path: "\(r)/ext/vox.wav"),
            Self.fileRef(type: 6, rel: "loop.wav", path: "\(r)/userlib/loop.wav"),
            Self.fileRef(type: 5, rel: "pad.wav", path: "\(r)/packs/pad.wav"),
            Self.fileRef(type: 7, rel: "Devices/Audio Effects/Saturator", path: "/Applications/Ableton Live 12 Suite.app/Contents/App-Resources/Builtin/Devices/Audio Effects/Saturator"),
            Self.fileRef(type: 1, rel: "../ext/missing.wav", path: "\(r)/ext/missing.wav"),
            Self.fileRef(type: 1, rel: "../ext2/kick.wav", path: "\(r)/ext2/kick.wav"),
            Self.fileRef(type: 0, rel: "", path: "\(r)/ext/a&amp;b.wav"),
        ].joined(separator: "\n")
        let xml = Fixtures.smallSetXML.replacingOccurrences(of: "<Scenes>", with: "<SampleRefs>\(refs)</SampleRefs>\n<Scenes>")
        let set = project.appendingPathComponent("Song.als")
        try Fixtures.gzip(xml).write(to: set)
        return Env(root: root, project: project, set: set, backups: root.appendingPathComponent("backups"), ext: ext)
    }

    @Test func dryRunClassifiesAudioReferences() throws {
        let env = try makeEnv()
        let plan = try Collector.scan(setURL: env.set)
        func count(_ c: RefCategory) -> Int { plan.refs.filter { $0.category == c }.count }
        #expect(count(.project) == 1)
        #expect(count(.elsewhere) == 4)      // vox (deduped), missing, ext2/kick, a&b
        #expect(count(.userLibrary) == 1)
        #expect(count(.packs) == 1)
        #expect(count(.builtin) == 0)        // presets are not audio
        #expect(plan.refs.first { $0.path.hasSuffix("vox.wav") }?.occurrences == 2)
        #expect(plan.missing.map { URL(fileURLWithPath: $0.path).lastPathComponent } == ["missing.wav"])
        #expect(plan.refs.contains { $0.path == env.root.path + "/ext/a&b.wav" && $0.exists })
        #expect(plan.bytes(for: Collector.defaultCategories) == Int64("VOX".utf8.count + "LOOP".utf8.count + "OTHER-KICK".utf8.count + "A&B".utf8.count))
    }

    @Test func collectCopiesRewritesAndVerifies() throws {
        let env = try makeEnv()
        let before = try ALSParser.parse(url: env.set)
        let originalBytes = try Data(contentsOf: env.set)
        let plan = try Collector.scan(setURL: env.set)
        let result = try Collector.collect(plan: plan, categories: Collector.defaultCategories, backupRoot: env.backups)

        let imported = env.project.appendingPathComponent("Samples/Imported")
        let names = try FileManager.default.contentsOfDirectory(atPath: imported.path).sorted()
        #expect(names == ["a&b.wav", "kick (2).wav", "kick.wav", "loop.wav", "vox.wav"])
        #expect(try Data(contentsOf: imported.appendingPathComponent("kick (2).wav")) == Data("OTHER-KICK".utf8))
        #expect(try Data(contentsOf: imported.appendingPathComponent("kick.wav")) == Data("KICK-IN-PROJECT".utf8))
        #expect(result.copied.count == 4)
        #expect(result.rewrittenRefs == 5)   // vox ×2, loop, ext2/kick, a&b
        #expect(result.missing.count == 1)

        // Metrics unchanged, and nothing collectable is left outside the project.
        #expect(try ALSParser.parse(url: env.set) == before)
        let after = try Collector.scan(setURL: env.set)
        #expect(after.refs.filter { $0.category == .elsewhere && $0.exists }.isEmpty)
        #expect(after.refs.filter { $0.category == .userLibrary }.isEmpty)
        #expect(after.refs.filter { $0.category == .packs }.count == 1)
        let xml = String(decoding: try Gzip.decompress(Data(contentsOf: env.set)), as: UTF8.self)
        #expect(xml.contains("<Path Value=\"\(imported.path)/a&amp;b.wav\" />"))
        #expect(xml.contains("<RelativePath Value=\"Samples/Imported/kick (2).wav\" />"))

        // Backup holds the original bytes, outside the project.
        #expect(try Data(contentsOf: result.backupURL) == originalBytes)
        #expect(!result.backupURL.path.hasPrefix(env.project.path))
    }

    @Test func secondRunIsANoOp() throws {
        let env = try makeEnv()
        _ = try Collector.collect(plan: try Collector.scan(setURL: env.set), categories: Collector.defaultCategories, backupRoot: env.backups)
        let second = try Collector.scan(setURL: env.set)
        #expect(second.collectable(Collector.defaultCategories).isEmpty)
    }

    @Test func undoRestoresSetAndRemovesCopiedFiles() throws {
        let env = try makeEnv()
        let originalBytes = try Data(contentsOf: env.set)
        let result = try Collector.collect(plan: try Collector.scan(setURL: env.set), categories: Collector.defaultCategories, backupRoot: env.backups)
        try Collector.undo(result.manifestURL)
        #expect(try Data(contentsOf: env.set) == originalBytes)
        let names = try FileManager.default.contentsOfDirectory(atPath: env.project.appendingPathComponent("Samples/Imported").path)
        #expect(names == ["kick.wav"])                // pre-existing file untouched
        #expect(FileManager.default.fileExists(atPath: env.ext.appendingPathComponent("vox.wav").path))  // sources untouched
    }

    @Test func undoRefusesWhenSetWasSavedAfterCollect() throws {
        let env = try makeEnv()
        let result = try Collector.collect(plan: try Collector.scan(setURL: env.set), categories: Collector.defaultCategories, backupRoot: env.backups)
        let edited = try Fixtures.gzip(Fixtures.smallSetXML + "<!-- edited in Live -->")
        try edited.write(to: env.set)
        #expect(throws: CollectError.self) { try Collector.undo(result.manifestURL) }
        #expect(try Data(contentsOf: env.set) == edited)   // the newer save is kept
    }

    @Test func packsAreCollectedOnlyWhenChosen() throws {
        let env = try makeEnv()
        let result = try Collector.collect(plan: try Collector.scan(setURL: env.set), categories: [.packs], backupRoot: env.backups)
        #expect(result.copied.map { $0.to.lastPathComponent } == ["pad.wav"])
        #expect(result.rewrittenRefs == 1)
    }

    @Test func xmlEntities() {
        #expect(Collector.unescape("a&amp;b &quot;c&quot; &#x41;&#66;") == "a&b \"c\" AB")
        #expect(Collector.escape("a&b <\"c\">") == "a&amp;b &lt;&quot;c&quot;&gt;")
    }

    // MARK: Review fixes

    @Test func saveDuringCollectAbortsAndKeepsTheNewerSet() throws {
        let env = try makeEnv()
        let newer = try Fixtures.gzip(Fixtures.smallSetXML + "<!-- saved in Live meanwhile -->")
        #expect(throws: CollectError.self) {
            try Collector.collect(plan: try Collector.scan(setURL: env.set), categories: Collector.defaultCategories,
                                  backupRoot: env.backups, beforeReplace: { try newer.write(to: env.set) })
        }
        #expect(try Data(contentsOf: env.set) == newer)
        let names = try FileManager.default.contentsOfDirectory(atPath: env.project.appendingPathComponent("Samples/Imported").path)
        #expect(names == ["kick.wav"])                                   // copies rolled back
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: env.project.path).filter { $0.hasPrefix(".trackflow") }
        #expect(leftovers.isEmpty)
    }

    @Test func undoKeepsSamplesUsedByAnotherSet() throws {
        let env = try makeEnv()
        let other = env.project.appendingPathComponent("Song v2.als")
        try FileManager.default.copyItem(at: env.set, to: other)
        let first = try Collector.collect(plan: try Collector.scan(setURL: env.set), categories: Collector.defaultCategories, backupRoot: env.backups)
        let second = try Collector.collect(plan: try Collector.scan(setURL: other), categories: Collector.defaultCategories, backupRoot: env.backups)
        #expect(second.copied.isEmpty && second.reused == 4)
        try Collector.undo(first.manifestURL)
        // Song v2 still points at the collected copies, so they must survive the undo of Song.
        #expect(try Collector.scan(setURL: other).refs.filter { $0.category == .project }.allSatisfy(\.exists))
    }

    @Test func caseOnlyNameCollisionGetsSuffix() throws {
        let env = try makeEnv()
        try FileManager.default.createDirectory(at: env.root.appendingPathComponent("ext3"), withIntermediateDirectories: true)
        try Data("UPPER".utf8).write(to: env.root.appendingPathComponent("ext3/Vox.wav"))
        let xml = String(decoding: try Gzip.decompress(Data(contentsOf: env.set)), as: UTF8.self)
            .replacingOccurrences(of: "</SampleRefs>", with: Self.fileRef(type: 1, rel: "../ext3/Vox.wav", path: env.root.path + "/ext3/Vox.wav") + "</SampleRefs>")
        try Fixtures.gzip(xml).write(to: env.set)
        let r = try Collector.collect(plan: try Collector.scan(setURL: env.set), categories: Collector.defaultCategories, backupRoot: env.backups)
        let names = Set(r.copied.map { $0.to.lastPathComponent })
        #expect(names.contains("vox.wav") && names.contains("Vox (2).wav"))
    }

    @Test func fileRefWithoutRelativePathAbortsWithoutChanges() throws {
        let env = try makeEnv()
        let original = try Data(contentsOf: env.set)
        let broken = "<SampleRef><FileRef><RelativePathType Value=\"1\" /><Path Value=\"\(env.root.path)/ext/vox.wav\" /></FileRef></SampleRef>"
        let xml = String(decoding: try Gzip.decompress(original), as: UTF8.self).replacingOccurrences(of: "</SampleRefs>", with: broken + "</SampleRefs>")
        try Fixtures.gzip(xml).write(to: env.set)
        let before = try Data(contentsOf: env.set)
        #expect(throws: CollectError.self) {
            try Collector.collect(plan: try Collector.scan(setURL: env.set), categories: Collector.defaultCategories, backupRoot: env.backups)
        }
        #expect(try Data(contentsOf: env.set) == before)
    }

    @Test func dotDotPathsAreNormalised() throws {
        let env = try makeEnv()
        let dotted = Self.fileRef(type: 1, rel: "../ext/vox.wav", path: env.project.path + "/../ext/vox.wav")
        let xml = String(decoding: try Gzip.decompress(Data(contentsOf: env.set)), as: UTF8.self)
            .replacingOccurrences(of: "</SampleRefs>", with: dotted + "</SampleRefs>")
        try Fixtures.gzip(xml).write(to: env.set)
        let plan = try Collector.scan(setURL: env.set)
        #expect(plan.refs.allSatisfy { !$0.path.contains("/../") })
        #expect(plan.refs.first { $0.path.hasSuffix("/ext/vox.wav") }?.occurrences == 3)   // same file as the other two refs
        #expect(plan.refs.first { $0.path.hasSuffix("/ext/vox.wav") }?.category == .elsewhere)
    }

    @Test func worksUnderPrivatePaths() throws {
        let env = try makeEnv(resolved: true)
        #expect(env.root.path.hasPrefix("/private/"))
        let r = try Collector.collect(plan: try Collector.scan(setURL: env.set), categories: Collector.defaultCategories, backupRoot: env.backups)
        #expect(r.copied.count == 4)
        #expect(try Collector.scan(setURL: env.set).refs.allSatisfy { $0.path.hasPrefix("/private/") })
    }

    @Test func lexicalNormalisation() {
        #expect(Collector.normalize("/private/tmp/a/../b.wav") == "/private/tmp/b.wav")
        #expect(Collector.normalize("/a/./b//c.wav") == "/a/b/c.wav")
    }

    @Test func projectFileReferencedThroughPrivatePathIsInsideProject() throws {
        let env = try makeEnv()   // project opened as /var/folders/…
        let real = String(cString: realpath(env.project.appendingPathComponent("Samples/Imported/kick.wav").path, nil))
        #expect(real.hasPrefix("/private/"))
        let xml = String(decoding: try Gzip.decompress(Data(contentsOf: env.set)), as: UTF8.self)
            .replacingOccurrences(of: "</SampleRefs>", with: Self.fileRef(type: 1, rel: "x", path: real) + "</SampleRefs>")
        try Fixtures.gzip(xml).write(to: env.set)
        let plan = try Collector.scan(setURL: env.set)
        #expect(plan.refs.first { $0.path == real }?.category == .project)
    }
}
