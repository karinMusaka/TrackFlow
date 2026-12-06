import AppKit
import SwiftUI
import TrackFlowCore

/// First-launch walkthrough, part 1: setup pages (folders, calendar, AI models) the user acts on in place.
/// The last page hands over to the on-screen tour (CoachTour.swift), which points at the real window.
/// Shown once (until `tutorial.version` is stored), reopened from Help → TrackFlow Tutorial.
enum TutorialStep: Int, CaseIterable {
    case welcome, folders, progress, schedule, ai

    var symbol: String {
        switch self {
        case .welcome: "waveform.path.ecg"
        case .folders: "folder.badge.plus"
        case .progress: "chart.line.uptrend.xyaxis"
        case .schedule: "calendar.badge.clock"
        case .ai: "cpu"
        }
    }
}

struct TutorialSheet: View {
    @Environment(AppModel.self) private var model

    private var step: TutorialStep { TutorialStep(rawValue: model.tutorialStep) ?? .welcome }
    private var isLast: Bool { step == TutorialStep.allCases.last }

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 18) {
                Image(systemName: step.symbol)
                    .font(.system(size: 34, weight: .semibold))
                    .foregroundStyle(Theme.series)
                    .frame(width: 56, height: 56)
                    .background(Theme.series.opacity(0.12), in: RoundedRectangle(cornerRadius: 14))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 12) {
                    Text(title).font(.title2.weight(.semibold))
                    content
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(28)
            .frame(maxHeight: .infinity, alignment: .top)

            Divider()
            HStack {
                Button(L("スキップ", "Skip")) { model.finishTutorial() }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                HStack(spacing: 6) {
                    ForEach(TutorialStep.allCases, id: \.self) { s in
                        Circle().fill(s == step ? Theme.series : Color.secondary.opacity(0.3)).frame(width: 7, height: 7)
                    }
                }
                .accessibilityElement()
                .accessibilityLabel(L("\(step.rawValue + 1) / \(TutorialStep.allCases.count) ページ", "Page \(step.rawValue + 1) of \(TutorialStep.allCases.count)"))
                Spacer()
                Button(L("戻る", "Back")) { model.tutorialStep -= 1 }
                    .keyboardShortcut(.leftArrow, modifiers: [])
                    .disabled(step == .welcome)
                Button(isLast ? L("画面の案内へ", "Tour the Screen") : L("次へ", "Next")) {
                    if isLast { model.startTour() } else { model.tutorialStep += 1 }
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
            }
            .padding(.horizontal, 20).padding(.vertical, 14)
        }
        .frame(width: 640, height: 500)
        // → also advances, so the whole tour works from the arrow keys.
        .background(Button("") { if !isLast { model.tutorialStep += 1 } }.keyboardShortcut(.rightArrow, modifiers: []).hidden())
    }

    private var title: String {
        switch step {
        case .welcome: L("TrackFlow へようこそ", "Welcome to TrackFlow")
        case .folders: L("Ableton のプロジェクトはどこにありますか？", "Where are your Ableton projects?")
        case .progress: L("保存するだけで進み具合を記録", "Progress is recorded every time you save")
        case .schedule: L("空いている時間に作業を入れます", "Work goes into your free time")
        case .ai: L("AI はこの Mac の中で動きます", "The AI runs on this Mac")
        }
    }

    @ViewBuilder private var content: some View {
        switch step {
        case .welcome:
            para(L("TrackFlow は Ableton Live のプロジェクトを読み取り、曲づくりの進み具合を管理するアプリです。",
                   "TrackFlow reads your Ableton Live projects and keeps track of how each song is coming along."))
            bullets([
                L("いまどこまでできているか（0〜100点と工程）", "How far along each song is (a 0–100 score and its stage)"),
                L("このペースで締切に間に合うか", "Whether you're on pace for the deadline"),
                L("いつ、何を作業すればいいか", "When to work, and on what"),
            ])
            Picker(L("表示する言語", "Display language"), selection: Binding(get: { model.languageSetting }, set: { model.setLanguage($0) })) {
                Text(L("Mac に合わせる", "Follow the Mac")).tag("system")
                Text("日本語").tag("ja")
                Text("English").tag("en")
            }
            .frame(maxWidth: 320)
            note(L("数ページの設定と画面の案内で、約2分です。あとから ヘルプ → TrackFlow チュートリアル でいつでも見直せます。",
                   "A few setup pages, then a tour of the screen — about two minutes. You can reopen it any time from Help → TrackFlow Tutorial."))

        case .folders:
            para(L("Live のプロジェクトフォルダが入っているフォルダを追加してください。中のプロジェクトを自動で探します。",
                   "Add the folders that hold your Live project folders. TrackFlow finds the projects inside automatically."))
            VStack(alignment: .leading, spacing: 4) {
                if model.roots.isEmpty {
                    Text(L("まだフォルダがありません", "No folders yet")).foregroundStyle(.secondary)
                }
                ForEach(model.roots, id: \.self) { r in
                    HStack {
                        Image(systemName: "folder").foregroundStyle(.secondary)
                        Text(Self.short(r)).lineLimit(1).truncationMode(.middle).help(r)
                        Spacer()
                        Button(L("外す", "Remove")) { model.removeRoot(r) }.controlSize(.small)
                    }
                }
            }
            .padding(10)
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
            HStack {
                Button(L("フォルダを追加…", "Add Folder…")) {
                    let panel = NSOpenPanel()
                    panel.canChooseDirectories = true
                    panel.canChooseFiles = false
                    panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Music")
                    if panel.runModal() == .OK, let url = panel.url { model.addRoot(url.path); model.rescan() }
                }
                if model.scanning { ProgressView().controlSize(.small) }
                Text(L("見つかったプロジェクト：\(model.projects.count) 件", "Projects found: \(model.projects.count)"))
                    .foregroundStyle(.secondary).monospacedDigit()
            }
            note(L("Live の Backup フォルダに残る過去の保存も取り込みます。Google Drive などでクラウドにしか実体がないファイルは、勝手にダウンロードされないよう読み込みません。",
                   "Older saves left in Live's Backup folders are imported too. Files that exist only in the cloud (Google Drive and similar) are skipped so nothing gets downloaded behind your back."))

        case .progress:
            para(L("Live でいつもどおり保存してください。2分以内に TrackFlow が .als を読み、進み具合を記録します。",
                   "Just save in Live as usual. Within two minutes TrackFlow reads the .als and records your progress."))
            bullets([
                L("トラック・クリップ・曲の長さ・エフェクト・オートメーション・マスターの処理から 0〜100点で採点", "A 0–100 score from tracks, clips, length, effects, automation and master processing"),
                L("スケッチ → アレンジ → ミックス → マスター のどこにいるかを判定", "Which stage you're in: Sketch → Arrangement → Mix → Master"),
                L("アレンジ全体を1枚のタイムラインで表示", "The whole arrangement as one timeline thumbnail"),
            ])
            note(L("曲名・種別（作品／デモ／アイデア）・タグは、プロジェクト画面の上部で設定できます。",
                   "Set the song title, kind (Work / Demo / Idea) and tags at the top of each project."))

        case .schedule:
            para(L("Mac のカレンダー（Google カレンダーを含む）の予定と、平日の勤務・通勤時間を避けて、空いている夜に作業を入れます。複数の曲は締切が近い順に時間を分け合います。",
                   "TrackFlow plans around your Mac Calendar events (including Google Calendar) and your weekday work and commute, putting sessions into free evenings. Several songs share that time, nearest deadline first."))
            HStack {
                if model.calendarAuthorized {
                    Label(L("カレンダーを読めます", "Calendar access allowed"), systemImage: "checkmark.circle.fill").foregroundStyle(Theme.good)
                } else {
                    Button(L("カレンダーへのアクセスを許可", "Allow Calendar Access")) { model.requestCalendarAccess() }
                        .disabled(model.calendarService.denied)
                    if model.calendarService.denied {
                        Button(L("システム設定を開く", "Open System Settings")) { CalendarService.openPrivacySettings() }
                    }
                }
            }
            let wh = model.plannerSettings.workHours
            Toggle(isOn: Binding(get: { wh.enabled }, set: { model.plannerSettings.workHours.enabled = $0; model.savePlannerSettings() })) {
                Text(L("平日 \(Self.clock(wh.leaveMinute))〜\(Self.clock(wh.homeMinute)) は勤務・通勤で作業しない",
                       "Weekdays \(Self.clock(wh.leaveMinute))–\(Self.clock(wh.homeMinute)) are work and commute time"))
            }
            note(L("カレンダーは読むだけです。作業予定の書き込みは、スケジュール画面で「カレンダーに登録」を押したときだけ行います。時刻や上限は 設定（⌘,）で変えられます。",
                   "The calendar is only read. Sessions are written to it only when you press “Add to Calendar” in the Schedule tab. Times and limits are in Settings (⌘,)."))

        case .ai:
            para(L("AI は Ollama を使って手元で動き、プロジェクトの情報を外部に送りません。なくても TrackFlow は使えます。",
                   "The AI runs locally through Ollama and sends nothing about your projects anywhere. TrackFlow works without it, too."))
            VStack(alignment: .leading, spacing: 8) {
                modelLine(L("工程の判定（EmbeddingGemma 2）", "Stage detection (EmbeddingGemma 2)"), model.embedModel)
                modelLine(L("音でリファレンスと比べる（EmbeddingGemma 2 音声対応版・任意）", "Comparing audio with references (EmbeddingGemma 2 audio, optional)"), AIService.audioModel)
            }
            if !model.aiOnline {
                note(L("Ollama が起動していません。Ollama アプリ（無料）を入れると、TrackFlow が自動で起動してここからモデルを取得できます。",
                       "Ollama isn't running. Install the free Ollama app; TrackFlow starts it automatically and you can download the models from here."))
            } else {
                note(L("ダウンロードは裏で進みます。終わるのを待たずに次へ進めます。", "Downloads continue in the background — no need to wait here."))
            }
            note(L("次は、実際の画面を指しながら使い方を案内します。", "Next, a quick tour that points at the real screen."))

        }
    }

    // MARK: pieces

    private func para(_ s: String) -> some View {
        Text(s).fixedSize(horizontal: false, vertical: true)
    }

    private func note(_ s: String) -> some View {
        Text(s).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    private func bullets(_ items: [String]) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            ForEach(items, id: \.self) { s in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Circle().fill(Theme.series).frame(width: 5, height: 5).accessibilityHidden(true)
                    Text(s).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func modelLine(_ label: String, _ name: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.callout)
            HStack { Text(name).font(.caption.monospaced()).foregroundStyle(.secondary); ModelRow(name: name) }
        }
    }

    static func clock(_ m: Int) -> String { String(format: "%d:%02d", m / 60, m % 60) }

    static func short(_ path: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return path.hasPrefix(home) ? "~" + path.dropFirst(home.count) : path
    }
}
