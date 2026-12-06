import Foundation

/// Production stage of a track. Score boundaries: sketch < 25 ≤ arrange < 55 ≤ mix < 85 ≤ master.
public enum Stage: String, Codable, CaseIterable, Comparable, Sendable {
    case sketch, arrange, mix, master

    public static func forScore(_ score: Double) -> Stage {
        switch score {
        case ..<25: return .sketch
        case ..<55: return .arrange
        case ..<85: return .mix
        default: return .master
        }
    }

    public var order: Int { Stage.allCases.firstIndex(of: self)! }

    public var defaultTaskMinutes: Int {
        switch self {
        case .sketch: 60
        case .arrange: 90
        case .mix: 60
        case .master: 45
        }
    }
    public static func < (a: Stage, b: Stage) -> Bool { a.order < b.order }

    public var label: String {
        switch self {
        case .sketch: L("スケッチ", "Sketch")
        case .arrange: L("アレンジ", "Arrangement")
        case .mix: L("ミックス", "Mix")
        case .master: L("マスター", "Master")
        }
    }
}

/// Facts extracted from one .als file.
public struct ALSMetrics: Codable, Equatable, Sendable {
    public var creator = ""
    public var tempo: Double = 120
    public var audioTracks = 0
    public var midiTracks = 0
    public var returnTracks = 0
    public var groupTracks = 0
    public var trackNames: [String] = []
    public var arrangementClips = 0
    public var sessionClips = 0
    public var tracksWithArrangementClips = 0
    /// Audio/MIDI tracks holding at least one clip (arrangement or session).
    public var tracksWithAnyClips = 0
    public var arrangementEndBeats: Double = 0
    /// Device class name (e.g. "Eq8") or plugin name (e.g. "Pro-Q 3") → count, excluding the main track.
    public var devices: [String: Int] = [:]
    /// Audio/MIDI tracks with at least one EQ/dynamics/utility device.
    public var tracksWithMixDevices = 0
    public var mainTrackDevices: [String] = []
    public var automationEnvelopes = 0
    public var locators: [String] = []
    public var frozenTracks = 0
    public var scenes = 0

    public init() {}

    public var arrangementSeconds: Double { tempo > 0 ? arrangementEndBeats * 60 / tempo : 0 }
    public var contentTracks: Int { audioTracks + midiTracks }
}

public enum ProjectStatus: String, Codable, CaseIterable, Sendable {
    case active, completed, archived

    public var label: String {
        switch self {
        case .active: L("制作中", "In progress")
        case .completed: L("完成", "Done")
        case .archived: L("保留", "On hold")
        }
    }
}

/// What the project is meant to become (user-set).
public enum ProjectKind: String, Codable, CaseIterable, Sendable {
    case idea, demo, work, unclassified

    public var label: String {
        switch self {
        case .idea: L("アイデア", "Idea")
        case .demo: L("デモ", "Demo")
        case .work: L("作品", "Work")
        case .unclassified: L("未分類", "Unsorted")
        }
    }
}

public struct Project: Identifiable, Equatable, Sendable {
    public var id: Int64
    public var path: String
    public var name: String
    public var root: String
    public var startDate: Date?
    public var deadline: Date?
    public var status: ProjectStatus
    public var targetSeconds: Double
    public var createdAt: Date
    public var kind: ProjectKind = .unclassified
    public var tags: [String] = []
    /// Beast mode (no health limits) is on through this date.
    public var beastUntil: Date?
    /// Set when the project was copied or moved to an external disk.
    public var archive: ArchiveInfo? = nil
    /// Moved to an external disk (no longer on the main storage).
    public var isArchivedAway: Bool { archive?.mode == .move }
    /// Creation date of the project folder, recorded the first time it was scanned (Live creates the folder on the first save).
    public var folderCreated: Date? = nil
    /// Song title, separate from the folder (project) name. nil = not set.
    public var title: String? = nil
    /// What the UI shows: the song title when set, else the folder name.
    public var displayName: String { title ?? name }

    /// Start used for pace and planning: the date set by hand, else the earlier of the folder creation and the first save.
    /// A folder copied from another disk gets a new creation date, so a later creation date loses to the first save.
    public func start(firstSnapshot: Date?) -> StartDate? {
        if let s = startDate { return StartDate(date: s, source: .manual) }
        switch (folderCreated, firstSnapshot) {
        case let (f?, s?): return f < s ? StartDate(date: f, source: .folder) : StartDate(date: s, source: .firstSave)
        case let (f?, nil): return StartDate(date: f, source: .folder)
        case let (nil, s?): return StartDate(date: s, source: .firstSave)
        default: return nil
        }
    }
}

public enum StartSource: String, Sendable {
    case manual, folder, firstSave
    public var label: String {
        switch self {
        case .manual: L("手入力", "Manual")
        case .folder: L("フォルダ作成日", "Folder created")
        case .firstSave: L("最初の保存", "First save")
        }
    }
}

public struct StartDate: Equatable, Sendable {
    public var date: Date
    public var source: StartSource
}

public enum SnapshotSource: String, Codable, Sendable { case live, backup }

public struct Snapshot: Identifiable, Equatable, Sendable {
    public var id: Int64
    public var projectID: Int64
    public var filePath: String
    public var takenAt: Date
    public var sha256: String
    public var source: SnapshotSource
    public var metrics: ALSMetrics
    public var score: Double
    public var stage: Stage
    public var aiStage: Stage?
    public var aiConfidence: Double?
    public var confirmedStage: Stage?
    /// sha256 of the file content. A re-observation of earlier content is stored as "<sha>+<time>" (see Store.insertSnapshot).
    public var contentSHA: String { Snapshot.contentSHA(sha256) }
    public static func contentSHA(_ stored: String) -> String { String(stored.prefix { $0 != "+" }) }
}

public enum TaskSource: String, Codable, Sendable { case manual, auto, ai }

public struct TaskItem: Identifiable, Equatable, Sendable {
    public var id: Int64
    public var projectID: Int64
    public var title: String
    public var stage: Stage
    public var done: Bool
    public var source: TaskSource
    public var createdAt: Date
    /// User estimate; nil uses the stage default.
    public var estimateMinutes: Int?

    public init(id: Int64, projectID: Int64, title: String, stage: Stage, done: Bool, source: TaskSource, createdAt: Date,
                estimateMinutes: Int? = nil) {
        self.id = id; self.projectID = projectID; self.title = title; self.stage = stage
        self.done = done; self.source = source; self.createdAt = createdAt; self.estimateMinutes = estimateMinutes
    }

    public var minutes: Int { estimateMinutes ?? stage.defaultTaskMinutes }
}

public struct ProgressPoint: Equatable, Sendable {
    public var date: Date
    public var score: Double
    public init(date: Date, score: Double) { self.date = date; self.score = score }
}
