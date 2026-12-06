import AppKit
import SwiftUI
import TrackFlowCore

struct SettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        TabView {
            Form {
                Section(L("言語", "Language")) {
                    Picker(L("表示する言語", "Display language"), selection: Binding(get: { model.languageSetting }, set: { model.setLanguage($0) })) {
                        Text(L("Mac の設定に合わせる（いまは", "Follow the Mac (now ") + (AppLanguage.system == .ja ? "日本語" : "English") + L("）", ")")).tag("system")
                        Text("日本語").tag("ja")
                        Text("English").tag("en")
                    }
                    Text(L("TrackFlow の表示はすぐに切り替わります。編集・ウインドウなどの標準メニューは、次に起動したときに切り替わります。Mac の言語は、システム設定 > 一般 > 言語と地域 で変えられます。",
                           "TrackFlow's own text switches right away; standard menus such as Edit and Window follow at the next launch. The Mac's language is in System Settings > General > Language & Region."))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section(L("追跡するフォルダ", "Tracked folders")) {
                    ForEach(model.roots, id: \.self) { r in
                        HStack {
                            Text(r).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            Button(L("削除", "Delete")) { model.removeRoot(r) }
                        }
                    }
                    Button(L("フォルダを追加…", "Add Folder…")) {
                        let panel = NSOpenPanel()
                        panel.canChooseDirectories = true
                        panel.canChooseFiles = false
                        if panel.runModal() == .OK, let url = panel.url { model.addRoot(url.path) }
                    }
                    Text(L("クラウドにしか実体がない .als は読み込みません（自動ダウンロードを避けるため）。", "Cloud-only .als files are not read (to avoid triggering automatic downloads).")).font(.caption).foregroundStyle(.secondary)
                }

                Section(L("平日の勤務（通勤込み）", "Weekday work (including commute)")) {
                    let wh = model.plannerSettings.workHours
                    Toggle(L("勤務・通勤の時間は作業に使わない", "Don't use work & commute hours for music"), isOn: workBinding(\.enabled))
                    if wh.enabled {
                        HStack {
                            Text(L("勤務する曜日", "Work days"))
                            Spacer()
                            ForEach([2, 3, 4, 5, 6, 7, 1], id: \.self) { w in
                                Toggle(ReportPrompt.weekdayLabel(w), isOn: Binding(get: { wh.weekdays.contains(w) }, set: { on in
                                    var d = wh.weekdays; if on { d.insert(w) } else { d.remove(w) }
                                    model.plannerSettings.workHours.weekdays = d; model.savePlannerSettings()
                                })).toggleStyle(.button)
                            }
                        }
                        clockStepper(L("家を出る時刻", "Leave home at"), \.leaveMinute)
                        clockStepper(L("帰宅する時刻", "Home by"), \.homeMinute)
                        Stepper(value: workBinding(\.commuteMinutes), in: 0...180, step: 15) {
                            HStack { Text(L("帰りの通勤時間", "Commute home")); Spacer(); Text(L("\(wh.commuteMinutes) 分", "\(wh.commuteMinutes) min")).monospacedDigit() }
                        }
                        Toggle(L("祝日・有給などの終日予定がある日は勤務なし", "No work on days with all-day events such as holidays or paid leave"), isOn: workBinding(\.holidaysOff))
                        Text(L("仕事の予定が帰宅時刻の \(wh.commuteMinutes) 分前より後まで続く日は、その予定の終わりから通勤時間ぶん後までを使いません。祝日は Mac のカレンダーの「日本の祝日」、有給は「不在」「有給」「休暇」などを含む終日予定で判定します。", "On days when a work event runs past \(wh.commuteMinutes) minutes before your home time, the time from the end of that event until the commute is over is not used. Holidays are detected from the Mac Calendar's \"Japan Holidays\"; paid leave from all-day events containing words like 不在, 有給 or 休暇."))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }

                Section(L("ポモドーロ", "Pomodoro")) {
                    let c = model.pomodoroConfig
                    Stepper(value: Binding(get: { c.workMinutes }, set: { var x = c; x.workMinutes = $0; model.setPomodoroConfig(x) }), in: 5...90, step: 5) {
                        HStack { Text(L("作業", "Work")); Spacer(); Text(L("\(c.workMinutes) 分", "\(c.workMinutes) min")).monospacedDigit() }
                    }
                    Stepper(value: Binding(get: { c.shortBreakMinutes }, set: { var x = c; x.shortBreakMinutes = $0; model.setPomodoroConfig(x) }), in: 1...30) {
                        HStack { Text(L("休憩", "Break")); Spacer(); Text(L("\(c.shortBreakMinutes) 分", "\(c.shortBreakMinutes) min")).monospacedDigit() }
                    }
                    Stepper(value: Binding(get: { c.longBreakMinutes }, set: { var x = c; x.longBreakMinutes = $0; model.setPomodoroConfig(x) }), in: 5...60, step: 5) {
                        HStack { Text(L("長い休憩", "Long break")); Spacer(); Text(L("\(c.longBreakMinutes) 分", "\(c.longBreakMinutes) min")).monospacedDigit() }
                    }
                    Stepper(value: Binding(get: { c.longBreakEvery }, set: { var x = c; x.longBreakEvery = $0; model.setPomodoroConfig(x) }), in: 2...8) {
                        HStack { Text(L("長い休憩の間隔", "Long break every")); Spacer(); Text(L("\(c.longBreakEvery) 回ごと", "every \(c.longBreakEvery)")).monospacedDigit() }
                    }
                }

                Section(L("作業時間と健康", "Work time and health")) {
                    hourStepper(L("活動を始める時刻", "Active from"), \.activeStartHour, 0...20)
                    hourStepper(L("作業を始めたい時刻", "Preferred start time"), \.preferredStartHour, 0...27)
                    minuteStepper(L("最低空き時間", "Minimum free time"), \.minFreeMinutes, 15...240, 15)
                    minuteStepper(L("予定の前後に空ける時間", "Buffer around events"), \.bufferMinutes, 0...60, 5)
                    minuteStepper(L("1回の作業時間（記録が少ないとき）", "Session length (when there's little history)"), \.defaultSessionMinutes, 30...480, 30)
                    policy(L("通常", "Normal"), \.normal)
                    policy(L("ビーストモード", "Beast Mode"), \.beast)
                }
            }
            .formStyle(.grouped)
            .tabItem { Label(L("一般", "General"), systemImage: "gearshape") }
            Form {
                Section(L("カレンダー（Mac のカレンダー → Google カレンダー）", "Calendar (Mac Calendar → Google Calendar)")) {
                    if !model.calendarAuthorized {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(model.calendarService.denied ? L("カレンダーへのアクセスが許可されていません。", "Calendar access has not been allowed.") : L("カレンダーへのアクセスが必要です。", "Calendar access is required."))
                            HStack {
                                Button(L("アクセスを許可", "Allow Access")) { model.requestCalendarAccess() }.disabled(model.calendarService.denied)
                                Button(L("許可をリセットしてもう一度", "Reset Permission and Retry")) { model.repairCalendarPermission() }
                                    .help(L("macOS に記録された TrackFlow の許可をリセットし、許可ダイアログを出し直します", "Resets the permission macOS has stored for TrackFlow and shows the permission dialog again"))
                                Button(L("システム設定を開く", "Open System Settings")) { CalendarService.openPrivacySettings() }
                            }
                        }
                    } else {
                        let cals = model.calendarService.calendars.sorted { ($0.source.title, $0.title) < ($1.source.title, $1.title) }
                        if !model.calendarService.hasGoogleSource {
                            Text(L("Google アカウントが Mac のカレンダーに見当たりません。システム設定 → インターネットアカウント → Google でカレンダーをオンにすると、Google カレンダーと同期されます。", "No Google account found in the Mac's Calendar. Turn on Calendars for Google in System Settings → Internet Accounts → Google to sync with Google Calendar."))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Picker(L("作業予定の登録先", "Add work sessions to"), selection: Binding(get: { model.targetCalendarID ?? "" }, set: { model.targetCalendarID = $0; model.saveCalendarSettings() })) {
                            ForEach(cals.filter(\.allowsContentModifications), id: \.calendarIdentifier) { c in
                                Text(c.title == c.source.title ? c.title : "\(c.title)（\(c.source.title)）").tag(c.calendarIdentifier)
                            }
                        }
                        HStack {
                            Button(L("接続テスト", "Test Connection")) { model.testCalendarConnection() }
                                .help(L("登録先に15分のテスト予定を作って読み戻し、すぐ削除します", "Creates a 15-minute test event in the target calendar, reads it back, and deletes it immediately"))
                            if let r = model.calendarTestResult { Text(r.message).font(.caption).foregroundStyle(r.ok ? Theme.good : Theme.critical) }
                        }
                        Toggle(L("すべてのアカウントの予定を避けて組む", "Plan around events from all accounts"), isOn: Binding(get: { model.calendarEnabled }, set: { model.calendarEnabled = $0; model.saveCalendarSettings() }))
                        if model.calendarEnabled {
                            Text(L("チェックを外したカレンダーの予定は無視します。祝日・誕生日など「空き時間」扱いの予定と、TrackFlow の作業予定は自動で除外します。", "Events from unchecked calendars are ignored. Events treated as free time (holidays, birthdays, etc.) and TrackFlow work sessions are excluded automatically."))
                                .font(.caption).foregroundStyle(.secondary)
                            ForEach(cals, id: \.calendarIdentifier) { c in
                                Toggle(c.title == c.source.title ? c.title : "\(c.title)（\(c.source.title)）", isOn: Binding(get: { !model.excludedCalendarIDs.contains(c.calendarIdentifier) }, set: { on in
                                    if on { model.excludedCalendarIDs.remove(c.calendarIdentifier) } else { model.excludedCalendarIDs.insert(c.calendarIdentifier) }
                                    model.saveCalendarSettings()
                                }))
                            }
                        }
                    }
                }
            }
            .formStyle(.grouped)
            .tabItem { Label(L("カレンダー", "Calendar"), systemImage: "calendar") }
            Form {
                MCPSettingsSection()

                Section(L("AI モデル（Ollama）", "AI model (Ollama)")) {
                    HStack { TextField(L("埋め込み", "Embedding"), text: $model.embedModel); ModelRow(name: model.embedModel) }
                    HStack { Text(L("音の比較", "Audio comparison")); Spacer(); Text(AIService.audioModel).font(.caption.monospaced()).foregroundStyle(.secondary); ModelRow(name: AIService.audioModel) }
                    if !model.aiOnline { Text(L("Ollama が起動していません。TrackFlow が自動で起動を試みます（Ollama アプリが必要です）。", "Ollama is not running. TrackFlow will try to start it automatically (the Ollama app is required).")).font(.caption).foregroundStyle(.secondary) }
                    Button(L("保存して再判定", "Save and Re-evaluate")) { model.saveModels() }
                }
            }
            .formStyle(.grouped)
            .tabItem { Label(L("AI・MCP", "AI & MCP"), systemImage: "cpu") }
            Form { DataSettingsSection() }
                .formStyle(.grouped)
                .tabItem { Label(L("データ", "Data"), systemImage: "externaldrive") }
        }
        .frame(width: 620, height: 720)
    }

    func workBinding<T>(_ key: WritableKeyPath<WorkHours, T>) -> Binding<T> {
        Binding(get: { model.plannerSettings.workHours[keyPath: key] },
                set: { model.plannerSettings.workHours[keyPath: key] = $0; model.savePlannerSettings() })
    }

    func clockStepper(_ label: String, _ key: WritableKeyPath<WorkHours, Int>) -> some View {
        Stepper(value: workBinding(key), in: 0...(24 * 60 - 15), step: 15) {
            let m = model.plannerSettings.workHours[keyPath: key]
            HStack { Text(label); Spacer(); Text(String(format: "%d:%02d", m / 60, m % 60)).monospacedDigit() }
        }
    }

    func hourStepper(_ label: String, _ key: WritableKeyPath<PlannerSettings, Int>, _ range: ClosedRange<Int>) -> some View {
        Stepper(value: Binding(get: { model.plannerSettings[keyPath: key] }, set: { model.plannerSettings[keyPath: key] = $0; model.savePlannerSettings() }), in: range) {
            HStack { Text(label); Spacer(); Text(clock(model.plannerSettings[keyPath: key])).monospacedDigit() }
        }
    }

    func minuteStepper(_ label: String, _ key: WritableKeyPath<PlannerSettings, Int>, _ range: ClosedRange<Int>, _ step: Int) -> some View {
        Stepper(value: Binding(get: { model.plannerSettings[keyPath: key] }, set: { model.plannerSettings[keyPath: key] = $0; model.savePlannerSettings() }),
                in: range, step: step) {
            HStack { Text(label); Spacer(); Text(L("\(model.plannerSettings[keyPath: key]) 分", "\(model.plannerSettings[keyPath: key]) min")).monospacedDigit() }
        }
    }

    func policy(_ title: String, _ key: WritableKeyPath<PlannerSettings, HealthPolicy>) -> some View {
        let p = model.plannerSettings[keyPath: key]
        func set(_ f: (inout HealthPolicy) -> Void) { var q = p; f(&q); model.plannerSettings[keyPath: key] = q; model.savePlannerSettings() }
        return VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.callout.weight(.semibold))
            Stepper(value: Binding(get: { p.dailyMaxMinutes }, set: { v in set { $0.dailyMaxMinutes = v } }), in: 30...960, step: 30) {
                HStack { Text(L("1日の作業上限", "Daily work limit")); Spacer(); Text(Fmt.num(Double(p.dailyMaxMinutes) / 60) + L(" 時間", " h")).monospacedDigit() }
            }
            Stepper(value: Binding(get: { p.latestEndHour }, set: { v in set { $0.latestEndHour = v } }), in: 18...28) {
                HStack { Text(L("作業の終了時刻", "Work ends at")); Spacer(); Text(clock(p.latestEndHour)).monospacedDigit() }
            }
            Toggle(L("連続作業日の上限を設ける", "Limit consecutive work days"), isOn: Binding(get: { p.maxConsecutiveDays != nil }, set: { on in set { $0.maxConsecutiveDays = on ? 6 : nil } }))
            if let n = p.maxConsecutiveDays {
                Stepper(value: Binding(get: { n }, set: { v in set { $0.maxConsecutiveDays = v } }), in: 1...13) {
                    HStack { Text(L("この日数続けたら1日休む", "Take a day off after this many days")); Spacer(); Text(L("\(n) 日", n == 1 ? "1 day" : "\(n) days")).monospacedDigit() }
                }
            }
        }
    }

    func clock(_ h: Int) -> String { h >= 24 ? L("翌 \(h - 24):00", "next day \(h - 24):00") : "\(h):00" }
}
