import SwiftUI
import TrackFlowCore

/// Guided tour over the real window: the screen dims, the part being explained is cut out and outlined,
/// and a callout next to it says what it does. Each stop can switch screens first (dashboard, a project, a tab).
/// Parts register their on-screen frame with `.coachMark(_:)`; a stop whose part isn't on screen shows a centred callout.
@MainActor @Observable
final class CoachFrames {
    static let shared = CoachFrames()
    var frames: [String: CGRect] = [:]

    func set(_ id: String, _ f: CGRect) { if frames[id] != f { frames[id] = f } }
    func remove(_ id: String) { frames[id] = nil }

    /// "nav" / "proj" are the unions of every "nav.*" / "proj.*" frame (the sidebar rows are separate views).
    func rect(_ id: String) -> CGRect? {
        if let f = frames[id] { return f }
        let parts = frames.filter { $0.key.hasPrefix(id + ".") }.map(\.value)
        guard let first = parts.first else { return nil }
        return parts.dropFirst().reduce(first) { $0.union($1) }
    }
}

extension View {
    func coachMark(_ id: String) -> some View {
        background(GeometryReader { g in
            Color.clear
                .onAppear { CoachFrames.shared.set(id, g.frame(in: .global)) }
                .onChange(of: g.frame(in: .global)) { _, f in CoachFrames.shared.set(id, f) }
                .onDisappear { CoachFrames.shared.remove(id) }
        })
    }
}

struct TourStop {
    let target: String?
    let title: String
    let body: String
    var needsProject = false
    var enter: @MainActor (AppModel) -> Void = { _ in }

    @MainActor static func all(_ model: AppModel) -> [TourStop] {
        let hasProject = !model.projects.isEmpty
        let stops = [
            TourStop(target: "proj", title: L("プロジェクトの一覧", "Your projects"),
                     body: L("見つかったプロジェクトが並びます。曲名・進捗バー・工程・最後に触った日が見られます。↑↓で移動、右クリックで Finder 表示や削除。⌘F で検索、⌘N で新規プロジェクトです。",
                             "Every project TrackFlow found. Each row shows the song title, a progress bar, the stage and when you last touched it. ↑↓ to move, right-click for Show in Finder or Delete. ⌘F searches, ⌘N creates a new project."),
                     enter: { $0.globalView = .dashboard }),
            TourStop(target: "nav", title: L("全体を見る画面", "Screens for the big picture"),
                     body: L("ダッシュボード・整理・作業記録・プラグイン・退避。⌃⌘1〜5 で切り替えられます。",
                             "Dashboard, Organize, Work Log, Plug-ins and Archive. Switch with ⌃⌘1–5."),
                     enter: { $0.globalView = .dashboard }),
            TourStop(target: "rank", title: L("現在地", "Your Rank"),
                     body: L("作業の頻度・新しい曲の数・完成までの速さから、いまの制作者クラスを判定します（ちょっとしたお遊びです）。次のクラスに上がるためのヒントも出ます。",
                             "A playful producer rank from how often you work, how many songs you start and how quickly you finish. It also tells you what would get you to the next rank."),
                     enter: { $0.globalView = .dashboard }),
            TourStop(target: "header", title: L("プロジェクトの状態", "Project at a glance"),
                     body: L("曲名と、締切に対するペースの判定（余裕・順調・遅れ）です。「Live で開く」でセットを開き、… から Finder 表示や削除ができます。",
                             "The song title and the pace verdict against the deadline (Ahead, On track, Behind). “Open in Live” opens the set; … holds Show in Finder and Delete."),
                     needsProject: true, enter: { m in openProject(m, tab: .overview) }),
            TourStop(target: "deadline", title: L("締切を決める", "Set a deadline"),
                     body: L("締切を入れると、完成日の予測と間に合う確率が出て、スケジュールが組まれます。⌘D でも設定できます。作業日の記録が5日分たまるまでは「暫定」と表示されます。",
                             "With a deadline, TrackFlow predicts the finish date and the chance of making it, and plans your sessions. ⌘D works too. Until five work days are recorded the verdict is marked “Provisional”."),
                     needsProject: true, enter: { m in openProject(m, tab: .overview) }),
            TourStop(target: "tabs", title: L("プロジェクトのタブ", "Project tabs"),
                     body: L("概要・タスク・スケジュール・AI 報告・ファイル・企画・プラグイン。⌘1〜7 で切り替えます。",
                             "Overview, Tasks, Schedule, AI Report, Files, Plan and Plug-ins. Switch with ⌘1–7."),
                     needsProject: true, enter: { m in openProject(m, tab: .overview) }),
            TourStop(target: "scheduleTiles", title: L("スケジュール", "Schedule"),
                     body: L("カレンダーの予定と勤務時間を避けて、空いている時間に作業を入れた計画です。複数の曲は締切が近い順に時間を分け合います。下の「カレンダーに登録」で Google カレンダーに書き込めます。",
                             "Your plan, placed in free time around calendar events and work hours. Several songs share the time, nearest deadline first. “Add to Calendar” below writes the sessions to Google Calendar."),
                     needsProject: true, enter: { m in openProject(m, tab: .schedule) }),
            TourStop(target: "status", title: L("ステータスバー", "Status bar"),
                     body: L("スキャンの状況と AI の状態です。Live で保存すると2分以内にここで取り込まれます。緑の丸は AI が使える状態です。",
                             "Scan progress and AI status. A save in Live is picked up here within two minutes. A green dot means the AI is ready."),
                     enter: { $0.globalView = .dashboard }),
            TourStop(target: nil, title: L("準備ができました", "You're all set"),
                     body: L("あとは Live で曲を作って保存するだけです。ポモドーロはメニューバー（⇧⌘P）、細かい設定は ⌘, にあります。この案内は ヘルプ → TrackFlow チュートリアル でいつでも見直せます。",
                             "Now just make music in Live and save. The Pomodoro timer lives in the menu bar (⇧⌘P) and the details are in Settings (⌘,). Reopen this tour any time from Help → TrackFlow Tutorial."),
                     enter: { $0.globalView = .dashboard }),
        ]
        return stops.filter { hasProject || !$0.needsProject }
    }

    @MainActor private static func openProject(_ m: AppModel, tab: DetailTab) {
        if m.globalView != nil || m.selected == nil {
            let first = m.sortedProjects(.active).first ?? m.projects.first
            m.select(first?.id)
        }
        m.tab = tab
    }
}

struct CoachOverlay: View {
    @Environment(AppModel.self) private var model
    @State private var bubbleSize = CGSize(width: 360, height: 180)
    private let frames = CoachFrames.shared

    var body: some View {
        let stops = TourStop.all(model)
        let i = min(model.tourIndex, stops.count - 1)
        let stop = stops[i]
        GeometryReader { g in
            let origin = g.frame(in: .global).origin
            let target = stop.target.flatMap { frames.rect($0) }.map { $0.offsetBy(dx: -origin.x, dy: -origin.y).insetBy(dx: -6, dy: -6) }
            ZStack(alignment: .topLeading) {
                Path { p in
                    p.addRect(CGRect(origin: .zero, size: g.size))
                    if let t = target { p.addRoundedRect(in: t, cornerSize: CGSize(width: 10, height: 10)) }
                }
                .fill(Color.black.opacity(0.5), style: FillStyle(eoFill: true))
                .contentShape(Rectangle())
                .onTapGesture {}   // the tour owns the window until it ends

                if let t = target {
                    RoundedRectangle(cornerRadius: 10).stroke(Theme.series, lineWidth: 2.5)
                        .frame(width: t.width, height: t.height).offset(x: t.minX, y: t.minY)
                        .allowsHitTesting(false)
                }

                bubble(stop, index: i, count: stops.count)
                    .frame(width: 360)
                    .fixedSize(horizontal: false, vertical: true)
                    .background(GeometryReader { b in Color.clear.onAppear { bubbleSize = b.size }.onChange(of: b.size) { _, s in bubbleSize = s } })
                    .offset(place(target, in: g.size))
            }
            .animation(.easeInOut(duration: 0.25), value: i)
            .animation(.easeInOut(duration: 0.25), value: target)
        }
        .ignoresSafeArea()
        .onAppear { stop.enter(model) }
        .onChange(of: model.tourIndex) { _, n in TourStop.all(model)[min(n, TourStop.all(model).count - 1)].enter(model) }
    }

    private func bubble(_ stop: TourStop, index i: Int, count: Int) -> some View {
        let last = i == count - 1
        return VStack(alignment: .leading, spacing: 10) {
            Text(stop.title).font(.headline)
            Text(stop.body).fixedSize(horizontal: false, vertical: true)
            HStack {
                Text("\(i + 1) / \(count)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                Spacer()
                if !last {
                    Button(L("終了", "End Tour")) { model.finishTutorial() }.keyboardShortcut(.cancelAction)
                }
                Button(L("戻る", "Back")) { model.tourIndex -= 1 }.disabled(i == 0)
                    .keyboardShortcut(.leftArrow, modifiers: [])
                Button(last ? L("始める", "Get Started") : L("次へ", "Next")) {
                    if last { model.finishTutorial() } else { model.tourIndex += 1 }
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(16)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.series.opacity(0.6), lineWidth: 1))
        .shadow(radius: 12, y: 4)
        .background(Button("") { if !last { model.tourIndex += 1 } }.keyboardShortcut(.rightArrow, modifiers: []).hidden())
    }

    /// Right of the target when there's room (sidebar parts), otherwise below, otherwise above; centred without a target.
    private func place(_ t: CGRect?, in size: CGSize) -> CGSize {
        let w = 360.0, h = bubbleSize.height, gap = 14.0, m = 12.0
        func clampX(_ x: Double) -> Double { min(max(m, x), size.width - w - m) }
        func clampY(_ y: Double) -> Double { min(max(m, y), size.height - h - m) }
        guard let t else { return CGSize(width: (size.width - w) / 2, height: (size.height - h) / 2) }
        if t.maxX + gap + w + m <= size.width, t.width < size.width * 0.5 {
            return CGSize(width: t.maxX + gap, height: clampY(t.minY))
        }
        if t.maxY + gap + h + m <= size.height { return CGSize(width: clampX(t.minX), height: t.maxY + gap) }
        if t.minY - gap - h >= m { return CGSize(width: clampX(t.minX), height: t.minY - gap - h) }
        return CGSize(width: clampX(t.minX), height: clampY(t.maxY - h - m))
    }
}
