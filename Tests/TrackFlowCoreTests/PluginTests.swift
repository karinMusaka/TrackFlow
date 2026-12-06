import Foundation
import SQLite3
import Testing
@testable import TrackFlowCore

enum PluginFixtures {
    static let xml = """
    <Ableton><LiveSet><Tracks><AudioTrack><DeviceChain><DeviceChain><Devices>
      <PluginDevice Id="1"><PluginDesc><Vst3PluginInfo Id="0">
        <Name Value="" />
        <Uid><Fields.0 Value="1448301645" /><Fields.1 Value="1819305837" /><Fields.2 Value="1701605220" /><Fields.3 Value="2037277984" /></Uid>
        <DeviceType Value="2" /><Name Value="Melodyne" />
      </Vst3PluginInfo></PluginDesc></PluginDevice>
      <PluginDevice Id="2"><PluginDesc><Vst3PluginInfo Id="0">
        <Uid><Fields.0 Value="-1344721038" /><Fields.1 Value="-1710995529" /><Fields.2 Value="-1243033131" /><Fields.3 Value="1759422853" /></Uid>
        <Name Value="Pro-L 2" />
      </Vst3PluginInfo></PluginDesc></PluginDevice>
      <PluginDevice Id="3"><PluginDesc><Vst3PluginInfo Id="0">
        <Uid><Fields.0 Value="-1344721038" /><Fields.1 Value="-1710995529" /><Fields.2 Value="-1243033131" /><Fields.3 Value="1759422853" /></Uid>
        <Name Value="Pro-L 2" />
      </Vst3PluginInfo></PluginDesc></PluginDevice>
      <PluginDevice Id="4"><PluginDesc><AuPluginInfo Id="0">
        <ComponentType Value="1635085670" /><ComponentSubType Value="1179726704" /><ComponentManufacturer Value="1180787270" />
        <Name Value="Pro-Q 3" /><Manufacturer Value="FabFilter" />
      </AuPluginInfo></PluginDesc></PluginDevice>
      <PluginDevice Id="5"><PluginDesc><VstPluginInfo Id="0">
        <Path Value="/Library/Audio/Plug-Ins/VST/OldSynth.vst" /><PlugName Value="OldSynth" /><UniqueId Value="1234" />
      </VstPluginInfo></PluginDesc></PluginDevice>
      <Eq8 Id="6" />
    </Devices></DeviceChain></DeviceChain></AudioTrack></Tracks></LiveSet></Ableton>
    """

    /// A plug-ins folder with AU / VST3 / VST bundles and a Live plug-in database pointing at the VST3 ones.
    static func installTree() throws -> (dirs: [URL], liveDB: URL) {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("tf-plug-\(UUID())")
        let comps = base.appendingPathComponent("Components"), vst3 = base.appendingPathComponent("VST3"), vst = base.appendingPathComponent("VST")
        func bundle(_ dir: URL, _ name: String, _ plist: [String: Any]) throws {
            let c = dir.appendingPathComponent(name).appendingPathComponent("Contents")
            try FileManager.default.createDirectory(at: c.appendingPathComponent("MacOS"), withIntermediateDirectories: true)
            try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: c.appendingPathComponent("Info.plist"))
            try Data(count: 2048).write(to: c.appendingPathComponent("MacOS/bin"))
        }
        try bundle(comps, "FabFilter Pro-Q 3.component", ["CFBundleIdentifier": "com.fabfilter.Pro-Q.AU.3", "CFBundleShortVersionString": "3.25",
            "AudioComponents": [["name": "FabFilter: Pro-Q 3", "manufacturer": "FabF", "subtype": "FQ3p", "type": "aumf"]]])
        try bundle(vst3, "FabFilter Pro-Q 3.vst3", ["CFBundleIdentifier": "com.fabfilter.Pro-Q.Vst3.3", "CFBundleShortVersionString": "3.25"])
        try bundle(vst3, "FabFilter Pro-L 2.vst3", ["CFBundleIdentifier": "com.fabfilter.Pro-L.Vst3.2", "CFBundleShortVersionString": "2.20"])
        try bundle(vst3, "Melodyne.vst3", ["CFBundleIdentifier": "com.celemony.Melodyne.vst3", "CFBundleShortVersionString": "5.4"])
        try bundle(vst3, "Unused Reverb.vst3", ["CFBundleIdentifier": "com.acme.UnusedReverb.vst3", "CFBundleShortVersionString": "1.0"])
        try bundle(comps, "Unused Reverb.component", ["CFBundleIdentifier": "com.acme.UnusedReverb.au",
            "AudioComponents": [["name": "Acme: Unused Reverb", "manufacturer": "Acme", "subtype": "UnRv", "type": "aufx"]]])
        try bundle(vst, "OldSynth.vst", ["CFBundleIdentifier": "com.old.synth"])
        try bundle(comps, "ASAF Panner.component", ["CFBundleIdentifier": "com.apple.audio.ASAFPanner",
            "AudioComponents": [["name": "Apple: ASAF Panner", "manufacturer": "appl", "subtype": "asfp", "type": "aumx"]]])
        let db = base.appendingPathComponent("Live-plugins-1.db")
        var h: OpaquePointer?
        sqlite3_open(db.path, &h)
        let sql = """
        CREATE TABLE plugin_modules (module_id INTEGER PRIMARY KEY AUTOINCREMENT, path TEXT, arch INTEGER DEFAULT 0, processor INTEGER DEFAULT 0, scanstate INTEGER DEFAULT 0, fingerprint TEXT);
        CREATE TABLE plugins (plugin_id INTEGER PRIMARY KEY AUTOINCREMENT, module_id INTEGER DEFAULT 0, dev_identifier TEXT, name TEXT, vendor TEXT, version TEXT, sdk_version TEXT, flags INTEGER DEFAULT 0, scanstate INTEGER DEFAULT 0, subcategories TEXT, enabled INTEGER DEFAULT 0);
        INSERT INTO plugin_modules(module_id, path) VALUES (1, '\(vst3.path)/FabFilter Pro-L 2.vst3'), (2, '\(vst3.path)/Melodyne.vst3'), (3, '\(vst3.path)/Unused Reverb.vst3'), (4, '\(vst3.path)/FabFilter Pro-Q 3.vst3');
        INSERT INTO plugins(module_id, dev_identifier, name, vendor, version, enabled) VALUES
          (1, 'device:vst3:audiofx:afd92f72-9a04-47b7-b5e8-d1d568dea985', 'Pro-L 2', 'FabFilter', '2.2.0', 1),
          (2, 'device:vst3:audiofx:5653544d-6c70-676d-656c-6f64796e6520', 'Melodyne', 'Celemony', '5.4.0', 1),
          (3, 'device:vst3:audiofx:11111111-2222-3333-4444-555555555555', 'Unused Reverb', 'Acme', '1.0', 1),
          (4, 'device:vst3:audiofx:72c4db71-7a4d-459a-b97e-51745d84b39d', 'Pro-Q 3', 'FabFilter', '3.2.5', 1);
        """
        sqlite3_exec(h, sql, nil, nil, nil)
        sqlite3_close(h)
        return ([comps, vst3, vst], db)
    }
}

@Suite struct PluginTests {
    @Test func extractsThirdPartyPluginsFromASet() {
        let refs = PluginExtractor.extract(xml: PluginFixtures.xml)
        #expect(refs.count == 4)   // Pro-L 2 twice counts once with 2 instances; native Eq8 is not a plug-in
        let melodyne = refs.first { $0.key.name == "Melodyne" }
        #expect(melodyne?.key.format == .vst3)
        #expect(melodyne?.key.uid == "5653544d-6c70-676d-656c-6f64796e6520")
        #expect(refs.first { $0.key.name == "Pro-L 2" }?.value == 2)
        let au = refs.first { $0.key.format == .au }
        #expect(au?.key.name == "Pro-Q 3" && au?.key.vendor == "FabFilter" && au?.key.uid == "aumf:FQ3p:FabF")
        #expect(refs.first { $0.key.format == .vst2 }?.key.name == "OldSynth")
    }

    @Test func scansInstalledBundlesWithVendorsAndIDs() throws {
        let (dirs, db) = try PluginFixtures.installTree()
        let installed = PluginCatalog.scanInstalled(dirs: dirs, liveDatabase: db)
        #expect(installed.count == 8)
        let q3au = try #require(installed.first { $0.format == .au && $0.bundleName == "FabFilter Pro-Q 3" })
        #expect(q3au.vendor == "FabFilter" && q3au.names == ["Pro-Q 3"] && q3au.version == "3.25")
        let mel = try #require(installed.first { $0.bundleName == "Melodyne" })
        #expect(mel.vendor == "Celemony" && mel.vst3IDs == ["5653544d-6c70-676d-656c-6f64796e6520"])
        #expect(installed.first { $0.format == .vst2 }?.vendor == "old")   // from the bundle id when nothing better exists
    }

    @Test func usedProductsAreProtectedInEveryFormat() throws {
        let (dirs, db) = try PluginFixtures.installTree()
        let installed = PluginCatalog.scanInstalled(dirs: dirs, liveDatabase: db)
        let refs = PluginExtractor.extract(xml: PluginFixtures.xml)
        let usage = refs.map { PluginUse(projectID: 1, snapshotTakenAt: Fixtures.day("2026-10-01 20:00"), latest: true, ref: $0.key, instances: $0.value) }
            + [PluginUse(projectID: 2, snapshotTakenAt: Fixtures.day("2026-09-01 20:00"), latest: false,
                         ref: PluginRef(format: .vst3, uid: "afd92f72-9a04-47b7-b5e8-d1d568dea985", name: "Pro-L 2", vendor: ""), instances: 1)]
        let products = PluginCatalog.products(installed: installed, uses: usage)
        let q3 = try #require(products.first { $0.name == "FabFilter Pro-Q 3" })
        #expect(q3.installs.count == 2 && q3.isUsed)            // AU used in a set → VST3 of the same product is protected too
        let proL = try #require(products.first { $0.name == "FabFilter Pro-L 2" })
        #expect(proL.usage.projectIDs == [1, 2])
        #expect(proL.usage.lastUsed == Fixtures.day("2026-10-01 20:00"))
        let unused = try #require(products.first { $0.name == "Unused Reverb" })
        #expect(!unused.isUsed && unused.installs.count == 2)
        #expect(PluginCatalog.candidates(products).map(\.name) == ["Unused Reverb"])   // Apple's ASAF Panner is part of macOS
        #expect(products.first { $0.name == "ASAF Panner" }?.isSystem == true)
        // A plug-in used by a set but not installed shows up as missing.
        #expect(PluginCatalog.missing(uses: usage, installed: installed).isEmpty)
        let ghost = PluginUse(projectID: 3, snapshotTakenAt: Date(), latest: true, ref: PluginRef(format: .vst3, uid: "dead", name: "Ghost Synth", vendor: ""), instances: 1)
        #expect(PluginCatalog.missing(uses: usage + [ghost], installed: installed).map(\.name) == ["Ghost Synth"])
    }

    @Test func trashRefusesUsedProductsAndForeignPaths() throws {
        let (dirs, db) = try PluginFixtures.installTree()
        let installed = PluginCatalog.scanInstalled(dirs: dirs, liveDatabase: db)
        let products = PluginCatalog.products(installed: installed, uses: [
            PluginUse(projectID: 1, snapshotTakenAt: Date(), latest: true, ref: PluginRef(format: .vst3, uid: "5653544d-6c70-676d-656c-6f64796e6520", name: "Melodyne", vendor: ""), instances: 1)])
        let melodyne = products.first { $0.name == "Melodyne" }!
        #expect(throws: PluginError.self) { try PluginCatalog.checkRemovable([melodyne.installs[0]], products: products, pluginDirs: dirs) }
        let unused = products.first { $0.name == "Unused Reverb" }!
        try PluginCatalog.checkRemovable(unused.installs, products: products, pluginDirs: dirs)
        var outside = unused.installs[0]; outside.path = "/Applications/Ableton Live 12 Suite.app"
        #expect(throws: PluginError.self) { try PluginCatalog.checkRemovable([outside], products: products, pluginDirs: dirs) }
    }

    @Test func vendorGuidance() {
        #expect(VendorGuide.manager(for: "Native Instruments")?.app == "Native Access")
        #expect(VendorGuide.manager(for: "iZotope")?.app == "iZotope Product Portal")
        #expect(VendorGuide.manager(for: "Waves")?.app == "Waves Central")
        #expect(VendorGuide.manager(for: "FabFilter") == nil)
        let apps = FileManager.default.temporaryDirectory.appendingPathComponent("apps-\(UUID())")
        try? FileManager.default.createDirectory(at: apps.appendingPathComponent("Arturia/Arturia Software Center.app"), withIntermediateDirectories: true)
        #expect(VendorGuide.appURL("Arturia Software Center", applications: apps)?.lastPathComponent == "Arturia Software Center.app")
        #expect(VendorGuide.appURL("Native Access", applications: apps) == nil)
    }

    @Test func storeKeepsPerSnapshotPluginsAndScanMarkers() throws {
        let store = try Store(path: FileManager.default.temporaryDirectory.appendingPathComponent("tf-\(UUID()).sqlite").path)
        let p = try store.upsertProject(path: "/x/a Project", name: "a", root: "/x")
        let s1 = try #require(try store.insertSnapshot(projectID: p, filePath: "/x/a Project/a.als", takenAt: Fixtures.day("2026-10-01 20:00"), sha256: "1",
                                                      source: .live, metrics: ALSMetrics(), score: 1, stage: .sketch))
        let s2 = try #require(try store.insertSnapshot(projectID: p, filePath: "/x/a Project/a.als", takenAt: Fixtures.day("2026-10-02 20:00"), sha256: "2",
                                                      source: .live, metrics: ALSMetrics(), score: 2, stage: .sketch))
        #expect(Set(try store.snapshotsMissingPluginScan().map(\.id)) == [s1, s2])
        try store.savePlugins(snapshotID: s1, PluginExtractor.extract(xml: PluginFixtures.xml))
        try store.savePlugins(snapshotID: s2, [:])   // scanned, no plug-ins
        #expect(try store.snapshotsMissingPluginScan().isEmpty)
        let uses = try store.pluginUses()
        #expect(uses.count == 4)
        #expect(uses.allSatisfy { !$0.latest })   // s2 (no plug-ins) is the project's latest snapshot
    }
}

@Suite struct PluginIngestTests {
    @Test func ingestRecordsPluginsAndBackfillReadsOldSnapshots() throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("tf-pi-\(UUID())")
        let folder = base.appendingPathComponent("root/song Project")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let gz = try Fixtures.gzip(PluginFixtures.xml)
        try gz.write(to: folder.appendingPathComponent("song.als"))
        let store = try Store(path: base.appendingPathComponent("tf.sqlite").path)
        _ = try Ingestor.ingest(store: store, roots: [base.appendingPathComponent("root")])
        #expect(try store.pluginUses().count == 4)

        // A snapshot recorded before plug-in tracking: backfill reads its file; a vanished file becomes "unknown".
        let p = try store.projects()[0].id
        let oldData = try Fixtures.gzip(PluginFixtures.xml + "<!-- an earlier save -->")
        let old = folder.appendingPathComponent("old.als"); try oldData.write(to: old)
        let sid = try #require(try store.insertSnapshot(projectID: p, filePath: old.path, takenAt: Date(timeIntervalSince1970: 1), sha256: Scanner.sha256(oldData),
                                                       source: .backup, metrics: ALSMetrics(), score: 0, stage: .sketch))
        _ = try store.insertSnapshot(projectID: p, filePath: folder.appendingPathComponent("gone.als").path, takenAt: Date(timeIntervalSince1970: 2),
                                     sha256: "x", source: .backup, metrics: ALSMetrics(), score: 0, stage: .sketch)
        let r = try PluginCatalog.backfill(store: store)
        #expect(r.read == 1 && r.unknown == 1)
        #expect(try store.pluginUses().filter { $0.snapshotTakenAt == Date(timeIntervalSince1970: 1) }.count == 4)
        #expect(try store.snapshotsMissingPluginScan().isEmpty)
        // The vanished file is "unknown", not "no plug-ins".
        #expect(try store.unknownPluginSnapshots().map(\.snapshotID).count == 1)
        _ = sid
    }
}
