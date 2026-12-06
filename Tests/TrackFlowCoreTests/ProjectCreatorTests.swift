import Foundation
import Testing
@testable import TrackFlowCore

@Suite struct ProjectCreatorTests {
    let fm = FileManager.default

    func setup() throws -> (Store, URL, URL) {
        let base = fm.temporaryDirectory.appendingPathComponent("tf-create-\(UUID())")
        let root = base.appendingPathComponent("root")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        let template = base.appendingPathComponent("Template.als")
        try Fixtures.gzip(Fixtures.smallSetXML).write(to: template)
        let store = try Store(path: base.appendingPathComponent("tf.sqlite").path)
        return (store, root, template)
    }

    func request(_ name: String, root: URL, template: URL?, kind: ProjectKind = .work) -> NewProjectRequest {
        NewProjectRequest(name: name, kind: kind, deadline: Fixtures.day("2026-12-01 00:00"), root: root.path,
                          template: template?.path, now: Fixtures.day("2026-10-12 12:00"))
    }

    @Test func createsFolderSetAndProjectRow() throws {
        let (store, root, template) = try setup()
        let created = try ProjectCreator.create(request("夜の歌", root: root, template: template), store: store)
        let folder = root.appendingPathComponent("Works/2026/夜の歌 Project")
        #expect(fm.fileExists(atPath: folder.appendingPathComponent("夜の歌.als").path))
        #expect(try Data(contentsOf: folder.appendingPathComponent("夜の歌.als")) == Data(contentsOf: template))
        let p = try #require(try store.projects().first { $0.id == created })
        #expect(p.path == folder.standardizedFileURL.path)
        #expect(p.kind == .work && p.deadline == Fixtures.day("2026-12-01 00:00") && p.startDate == Fixtures.day("2026-10-12 00:00"))
        // The scanner finds the same folder and does not create a second project.
        let found = Scanner.discover(roots: [root])
        #expect(found.count == 1 && found[0].folder.path == p.path)
        // Default checklist for a work.
        #expect(try store.planItems(projectID: created).map(\.title).contains("作詞"))
    }

    @Test func rescanFindsTheSameProjectEvenWithPrivatePrefix() throws {
        // macOS shows /var and /tmp both with and without /private; the stored path must match what the scanner records.
        let (store, root, template) = try setup()
        let privateRoot = root.path.hasPrefix("/private/") ? root.path : "/private" + root.path
        let r = NewProjectRequest(name: "p", kind: .idea, deadline: nil, root: privateRoot, template: template.path, now: Fixtures.day("2026-10-12 12:00"))
        let id = try ProjectCreator.create(r, store: store)
        _ = try Ingestor.ingest(store: store, roots: [URL(fileURLWithPath: privateRoot)])
        let all = try store.projects()
        #expect(all.count == 1)
        #expect(all.first?.id == id)
        #expect(try store.snapshots(projectID: id).count == 1)
        #expect(try store.snapshots(projectID: id).first?.takenAt == Fixtures.day("2026-10-12 12:00"))   // not the template's date
    }

    @Test func refusesBadNamesCollisionsAndCloud() throws {
        let (store, root, template) = try setup()
        for bad in ["", "  ", "a/b", "..", ".hidden", "x:y"] {
            #expect(throws: ProjectCreatorError.self) { try ProjectCreator.create(request(bad, root: root, template: template), store: store) }
        }
        _ = try ProjectCreator.create(request("song", root: root, template: template), store: store)
        #expect(throws: ProjectCreatorError.self) { try ProjectCreator.create(request("song", root: root, template: template), store: store) }
        #expect(throws: ProjectCreatorError.self) { try ProjectCreator.create(request("Song", root: root, template: template), store: store) }   // case-insensitive volume
        let cloud = NewProjectRequest(name: "c", kind: .idea, deadline: nil, root: "/Users/x/Library/CloudStorage/GoogleDrive-a/My Drive",
                                      template: template.path, now: Date())
        #expect(throws: ProjectCreatorError.self) { try ProjectCreator.create(cloud, store: store) }
        #expect(try store.projects().count == 1)
    }

    @Test func templateMustBeAnALSFile() throws {
        let (store, root, _) = try setup()
        let bogus = root.deletingLastPathComponent().appendingPathComponent("notes.txt")
        try Data("x".utf8).write(to: bogus)
        #expect(throws: ProjectCreatorError.self) { try ProjectCreator.create(self.request("a", root: root, template: bogus), store: store) }
        #expect(!fm.fileExists(atPath: root.appendingPathComponent("Works/2026/a Project").path))
    }

    @Test func folderOnlyWithoutTemplate() throws {
        let (store, root, _) = try setup()
        let id = try ProjectCreator.create(request("sketch", root: root, template: nil, kind: .idea), store: store)
        #expect(fm.fileExists(atPath: root.appendingPathComponent("Ideas/2026/sketch Project").path))
        #expect(try store.projects().contains { $0.id == id })
    }

    @Test func planRoundTripAndChecklist() throws {
        let (store, root, template) = try setup()
        let id = try ProjectCreator.create(request("p", root: root, template: template, kind: .demo), store: store)
        var plan = ProjectPlan()
        plan.concept = "雨の夜に聴くローファイ"
        plan.genre = "Lo-fi"; plan.bpm = 82; plan.key = "Am"; plan.mood = "切ない"
        plan.references = [PlanReference(kind: .url, value: "https://example.com/ref", note: "ドラムの質感")]
        try store.savePlan(projectID: id, plan)
        #expect(try store.plan(projectID: id) == plan)

        let item = try store.addPlanItem(projectID: id, title: "ベースを録る")
        try store.setPlanItemDone(item, true)
        let taskID = try store.promotePlanItem(item)
        #expect(try store.tasks(projectID: id).contains { $0.id == taskID && $0.title == "ベースを録る" })
        #expect(try store.planItems(projectID: id).first { $0.id == item }?.taskID == taskID)
        try store.deletePlanItem(item)
        #expect(try !store.planItems(projectID: id).contains { $0.id == item })
    }

    @Test func templateListIncludesUserAndBuiltIn() throws {
        let base = fm.temporaryDirectory.appendingPathComponent("tf-tpl-\(UUID())")
        let user = base.appendingPathComponent("User Library/Templates")
        try fm.createDirectory(at: user, withIntermediateDirectories: true)
        try Data().write(to: user.appendingPathComponent("Mine.als"))
        try Data().write(to: user.appendingPathComponent("readme.txt"))
        let list = ProjectCreator.templates(userTemplates: user, liveApps: [])
        #expect(list.map(\.name) == ["Mine"])
        #expect(list[0].group == "User Library")
    }
}
