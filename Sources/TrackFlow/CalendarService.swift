import AppKit
import EventKit
import Foundation
import TrackFlowCore

/// macOS Calendar (EventKit). A Google account added under System Settings → Internet Accounts syncs both ways.
@MainActor
final class CalendarService {
    let store = EKEventStore()
    static let titlePrefix = "🎵 "

    var authorized: Bool { EKEventStore.authorizationStatus(for: .event) == .fullAccess }
    var denied: Bool { [.denied, .restricted].contains(EKEventStore.authorizationStatus(for: .event)) }

    func requestAccess() async -> Bool {
        (try? await store.requestFullAccessToEvents()) ?? false
    }

    var calendars: [EKCalendar] { authorized ? store.calendars(for: .event) : [] }
    var hasGoogleSource: Bool {
        store.sources.contains { $0.sourceType == .calDAV && $0.title.localizedCaseInsensitiveContains("google") || $0.title.contains("@gmail.com") }
    }

    /// Busy events from the chosen calendars, excluding TrackFlow's own work events.
    func busyEvents(calendarIDs: Set<String>, from: Date, to: Date, ownIDs: Set<String>) -> [CalendarEvent] {
        let cals = calendars.filter { calendarIDs.contains($0.calendarIdentifier) }
        guard authorized, !cals.isEmpty else { return [] }
        let predicate = store.predicateForEvents(withStart: from, end: to, calendars: cals)
        let raw = store.events(matching: predicate)
        return raw.compactMap { e in
            if ownIDs.contains(e.eventIdentifier ?? "") || (e.title ?? "").hasPrefix(Self.titlePrefix) { return nil }
            // Google holidays/birthdays come through as all-day with no availability → not busy.
            let busy: Bool
            switch e.availability {
            case .busy, .unavailable, .tentative: busy = true
            case .free: busy = false
            default: busy = !e.isAllDay
            }
            return CalendarEvent(start: e.startDate, end: e.endDate, isAllDay: e.isAllDay, isBusy: busy,
                                 title: "\(e.title ?? L("予定", "Event"))（\(e.calendar.title)）", calendar: e.calendar.title)
        }
    }

    /// Creates or updates one work event; returns its identifier.
    /// `assigned`: identifiers already mapped to other sessions, never reused for this one.
    func upsert(_ w: WorkEvent, existingID: String?, calendarID: String, project: String, assigned: Set<String> = []) throws -> String {
        guard let cal = store.calendar(withIdentifier: calendarID) else { throw CalendarError.noCalendar }
        let event = existingID.flatMap { store.event(withIdentifier: $0) }
            ?? findOwn(project: project, on: w.start, in: cal, excluding: assigned)
            ?? EKEvent(eventStore: store)
        event.calendar = cal
        event.title = w.title
        event.notes = w.notes
        event.startDate = w.start
        event.endDate = w.end
        event.availability = .busy
        try store.save(event, span: .thisEvent, commit: false)
        return event.eventIdentifier
    }

    func delete(_ id: String) throws {
        if let e = store.event(withIdentifier: id) { try store.remove(e, span: .thisEvent, commit: false) }
    }

    func commit() throws { try store.commit() }

    /// Clears macOS's stored decision for TrackFlow so the permission dialog can be shown again.
    static func resetPermission() {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
        p.arguments = ["reset", "Calendar", Bundle.main.bundleIdentifier ?? "local.trackflow.app"]
        try? p.run()
        p.waitUntilExit()
    }

    static func openPrivacySettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars")!)
    }

    /// Creates a 15-minute test event in the target calendar, reads it back and deletes it.
    func connectionTest(calendarID: String) -> (ok: Bool, message: String) {
        do {
            let start = Date().addingTimeInterval(3600)
            let w = WorkEvent(title: "\(Self.titlePrefix)" + L("TrackFlow接続テスト：自動で削除されます", "TrackFlow connection test：Deleted automatically"), notes: L("TrackFlow の接続テスト", "TrackFlow connection test"),
                              start: start, end: start.addingTimeInterval(15 * 60))
            let id = try upsert(w, existingID: nil, calendarID: calendarID, project: "TrackFlow接続テスト")
            try commit()
            let readBack = store.event(withIdentifier: id)?.title == w.title
            try delete(id)
            try commit()
            let gone = store.event(withIdentifier: id) == nil
            let cal = store.calendar(withIdentifier: calendarID)?.title ?? "?"
            return (readBack && gone, readBack && gone ? L("成功：「\(cal)」に書き込み・読み取り・削除ができました", "Success: wrote, read and deleted in “\(cal)”") : L("失敗：読み戻し \(readBack ? "OK" : "NG")・削除 \(gone ? "OK" : "NG")", "Failed: read-back \(readBack ? "OK" : "NG") · delete \(gone ? "OK" : "NG")"))
        } catch {
            return (false, L("失敗：\(error.localizedDescription)", "Failed: \(error.localizedDescription)"))
        }
    }

    /// An event TrackFlow wrote earlier for this project and day whose identifier changed after a server sync.
    private func findOwn(project: String, on start: Date, in cal: EKCalendar, excluding: Set<String>) -> EKEvent? {
        let day = Calendar.current.startOfDay(for: start)
        let p = store.predicateForEvents(withStart: day, end: day.addingTimeInterval(86400 * 2), calendars: [cal])
        let events = store.events(matching: p)
        let own = events.map { CalendarRules.OwnEvent(id: $0.eventIdentifier, title: $0.title ?? "", start: $0.startDate) }
        guard let id = CalendarRules.ownEventToReuse(own, prefix: "\(Self.titlePrefix)\(project)：", start: start, excluding: excluding) else { return nil }
        return events.first { $0.eventIdentifier == id }
    }

    enum CalendarError: LocalizedError {
        case noCalendar
        var errorDescription: String? { L("登録先のカレンダーが見つかりません。設定（⌘,）で選び直してください。", "The calendar to write to wasn't found. Choose one again in Settings (⌘,).") }
    }
}
