import AppKit
import SwiftUI
import TrackFlowCore

@main
struct TrackFlowApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model = AppModel()

    var body: some Scene {
        WindowGroup("TrackFlow") {
            ContentView()
                .id(model.languageRevision)   // a language change redraws every string
                .environment(model)
                .frame(minWidth: 980, minHeight: 640)
                .task { model.start() }
        }
        .commands {
            // One window only: ⌘N belongs to 新規プロジェクト, not to a second window.
            CommandGroup(replacing: .newItem) {}
            // 表示 menu: every global screen in sidebar order (⌃⌘1–5; ⌥⌘4/5 are taken by other apps on this Mac);
            // ⌘0 stays as the way home to the dashboard.
            CommandGroup(before: .sidebar) {
                ForEach(GlobalView.allCases) { g in
                    Button(g.label) { model.globalView = g }.keyboardShortcut(KeyEquivalent(g.shortcut), modifiers: [.command, .control])
                }
                Button(L("ダッシュボードに戻る", "Back to Dashboard")) { model.globalView = .dashboard }.keyboardShortcut("0")
                Button(L("プロジェクトを検索", "Search Projects")) { model.focusSearch = true }.keyboardShortcut("f")
                Divider()
            }
            CommandMenu(L("プロジェクト", "Project")) {
                Button(L("新規プロジェクト…", "New Project…")) { model.showNewProject = true }.keyboardShortcut("n")
                Button(L("再スキャン", "Rescan")) { model.rescan() }.keyboardShortcut("r")
                Divider()
                ForEach(Array(DetailTab.allCases.enumerated()), id: \.element) { i, tab in
                    Button(tab.label) { model.globalView = nil; model.tab = tab }
                        .keyboardShortcut(KeyEquivalent(Character("\(i + 1)")))
                        .disabled(model.selected == nil)
                }
                Divider()
                Button(L("タスクを追加", "Add Task")) { model.globalView = nil; model.tab = .tasks; model.focusNewTask = true }
                    .keyboardShortcut("t").disabled(model.selected == nil)
                Button(model.selected?.project.deadline == nil ? L("締切を設定", "Set Deadline") : L("締切を解除", "Clear Deadline")) { model.toggleDeadline() }
                    .keyboardShortcut("d").disabled(model.selected == nil)
                Button(model.pomodoro.isRunning ? L("ポモドーロを停止", "Stop Pomodoro") : L("ポモドーロを開始", "Start Pomodoro")) {
                    if model.pomodoro.isRunning { model.stopPomodoro() } else { model.startPomodoro(projectID: model.selectedID) }
                }
                .keyboardShortcut("p", modifiers: [.command, .shift])
                // No shortcut: ⌘⌫ would fire while deleting a line in a text field.
                Button(L("プロジェクトを削除…", "Delete Project…")) { if let p = model.selected?.project { model.requestDelete(p) } }
                    .disabled(model.selected.map { model.deleteBlocker($0.project) != nil } ?? true)
                Divider()
                Button(L("進捗レポートを開く", "Open Progress Report")) { model.openReport() }.keyboardShortcut("g").disabled(!model.projectDetailShown)
            }
            CommandGroup(replacing: .help) {
                Button(L("TrackFlow チュートリアル", "TrackFlow Tutorial")) { model.openTutorial() }
            }
        }
        Settings {
            SettingsView().id(model.languageRevision).environment(model)
        }
        MenuBarExtra {
            PomodoroMenu().environment(model)
        } label: {
            PomodoroMenuLabel().environment(model)
        }
        .menuBarExtraStyle(.window)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Running as a bare SwiftPM executable: make it a regular foreground app.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}
