import SwiftUI
import TrackFlowCore

struct TasksView: View {
    @Environment(AppModel.self) private var model
    let a: ProjectAnalysis
    @State private var draft = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack {
                TextField(L("タスクを追加（Enter で登録・工程は EmbeddingGemma 2 が推定）", "Add a task (Enter to save · EmbeddingGemma 2 guesses the stage)"), text: $draft)
                    .textFieldStyle(.roundedBorder)
                    .focused($focused)
                    .onSubmit { model.addTask(draft); draft = "" }
                Button(L("追加", "Add")) { model.addTask(draft); draft = "" }.disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .onChange(of: model.focusNewTask, initial: true) { _, v in if v { focused = true; model.focusNewTask = false } }

            ForEach(Stage.allCases, id: \.self) { stage in
                let items = a.tasks.filter { $0.stage == stage }
                if !items.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(stage.label).font(.headline)
                        ForEach(items) { TaskRow(task: $0) }
                    }
                }
            }
            if a.tasks.isEmpty { Text(L("タスクはまだありません。下の提案から追加できます。", "No tasks yet. You can add some from the suggestions below.")).foregroundStyle(.secondary) }

            Divider()
            suggestions(title: L("不足している作業（計測から自動提案）", "Missing work (auto-suggested from measurements)"), items: a.suggestions)
        }
    }

    func suggestions(title: String, items: [TaskSuggestion]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline)
            if items.isEmpty { Text(L("なし", "None")).foregroundStyle(.secondary) }
            ForEach(items, id: \.self) { SuggestionRow(s: $0) }
        }
    }
}

struct TaskRow: View {
    @Environment(AppModel.self) private var model
    let task: TaskItem

    var body: some View {
        HStack {
            Toggle(isOn: Binding(get: { task.done }, set: { _ in model.toggleTask(task) })) {
                Text(task.title).strikethrough(task.done).foregroundStyle(task.done ? .secondary : .primary)
            }
            .toggleStyle(.checkbox)
            if task.source != .manual {
                Text(task.source == .ai ? "AI" : L("自動", "Auto")).font(.caption2).foregroundStyle(.secondary)
            }
            Spacer()
            Menu(L("\(task.minutes)分", "\(task.minutes) min")) {
                ForEach([15, 30, 45, 60, 90, 120, 180, 240], id: \.self) { m in Button(L("\(m)分", "\(m) min")) { model.setTaskEstimate(task, m) } }
                Divider()
                Button(L("工程の既定（\(task.stage.defaultTaskMinutes)分）", "Stage default (\(task.stage.defaultTaskMinutes) min)")) { model.setTaskEstimate(task, nil) }
            }
            .menuStyle(.borderlessButton).fixedSize().font(.caption)
            .help(L("見積もり時間：スケジュールの空き枠に合う作業の提案に使います", "Estimated time: used to suggest work that fits the free slots in your schedule"))
            Menu(task.stage.label) {
                ForEach(Stage.allCases, id: \.self) { s in Button(s.label) { model.setTaskStage(task, s) } }
            }
            .menuStyle(.borderlessButton).fixedSize().font(.caption)
            Button { model.deleteTask(task) } label: { Image(systemName: "trash") }.buttonStyle(.borderless).foregroundStyle(.secondary)
        }
    }
}

struct SuggestionRow: View {
    @Environment(AppModel.self) private var model
    let s: TaskSuggestion

    var body: some View {
        HStack {
            Button { model.addTask(s.title, stage: s.stage, source: s.source) } label: { Image(systemName: "plus.circle") }
                .buttonStyle(.borderless)
            Text(s.title)
            Spacer()
            Text(s.stage.label).font(.caption).foregroundStyle(.secondary)
        }
    }
}


struct ReportView: View {
    @Environment(AppModel.self) private var model
    let a: ProjectAnalysis

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text(L("計測データから組み立てた進捗レポートです。開くたびに最新の値で作り直します。", "A progress report assembled from the measurements, rebuilt from the latest values every time you open it."))
                    .font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button { model.copyReport(a) } label: { Label(L("コピー", "Copy"), systemImage: "doc.on.doc") }
            }
            MarkdownText(ProgressReport.build(a))
                .textSelection(.enabled)
            DisclosureGroup(L("計測データ（MCP の get_report で AI にも渡せます）", "Measurement data (also available to AI clients via MCP get_report)")) {
                Text(ReportPrompt.facts(a)).font(.caption.monospaced()).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .font(.callout)
            Text(L("文章での相談は、MCP でつないだ Claude・Codex・Grok に「この曲の進み具合をまとめて」と頼めます。", "For a written summary, ask Claude, Codex or Grok connected over MCP, e.g. “summarise how this song is going”."))
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// Renders "## heading" lines as headings and other lines as inline Markdown.
struct MarkdownText: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(text.components(separatedBy: "\n").enumerated()), id: \.offset) { _, line in
                if line.hasPrefix("#") {
                    Text(line.drop(while: { $0 == "#" }).trimmingCharacters(in: .whitespaces))
                        .font(.headline).padding(.top, 8)
                } else if !line.trimmingCharacters(in: .whitespaces).isEmpty {
                    Text((try? AttributedString(markdown: line, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(line))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}


/// Install state of one Ollama model with an in-app download button.
struct ModelRow: View {
    @Environment(AppModel.self) private var model
    let name: String
    static var knownSizes: [String: String] { ["embeddinggemma-2:270m": L("約380 MB", "about 380 MB"), "embeddinggemma-2:740m": L("約1.3 GB", "about 1.3 GB")] }

    var body: some View {
        HStack {
            if model.hasModel(name) {
                Label(L("取得済み", "Downloaded"), systemImage: "checkmark.circle.fill").foregroundStyle(Theme.good)
            } else if let p = model.pulls[name] {
                ProgressView(value: p.total > 0 ? Double(p.done) / Double(p.total) : 0).frame(width: 160)
                Text(p.total > 0 ? "\(ByteCountFormatter.string(fromByteCount: p.done, countStyle: .file)) / \(ByteCountFormatter.string(fromByteCount: p.total, countStyle: .file))" : p.status)
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            } else {
                Label(L("未取得", "Not downloaded"), systemImage: "arrow.down.circle").foregroundStyle(.secondary)
                Button(L("ダウンロード（\(Self.knownSizes[name] ?? "サイズは開始後に表示")）", "Download (\(Self.knownSizes[name] ?? "size shown after starting"))")) { model.pullModel(name) }
                    .disabled(!model.aiOnline)
            }
        }
        .font(.caption)
    }
}
