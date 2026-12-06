import AppKit
import SwiftUI
import TrackFlowCore

/// "すべてを集めて保存": dry-run breakdown → category choice → confirmation → collect → undo.
struct FilesView: View {
    @Environment(AppModel.self) private var model
    let a: ProjectAnalysis
    @State private var categories = Collector.defaultCategories
    @State private var confirming = false
    @State private var showMissing = false

    var setURL: URL? {
        // The live set (not a Backup copy) is what gets collected.
        guard let s = a.latestLive else { return nil }
        return URL(fileURLWithPath: s.filePath)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            if let url = setURL {
                HStack {
                    Text(L("対象のセット", "Target set")).foregroundStyle(.secondary)
                    Text(url.lastPathComponent).font(.body.weight(.medium))
                    Spacer()
                    Button(L("再確認", "Recheck")) { model.scanCollect(url, force: true) }
                }
                if let plan = model.collectPlans[url.path] {
                    breakdown(plan)
                    actions(plan, url: url)
                } else if let err = model.collectErrors[url.path] {
                    Text(L("読み込めませんでした: \(err)", "Couldn't load: \(err)")).foregroundStyle(Theme.critical)
                } else {
                    ProgressView(L("音源の参照を確認中…", "Checking audio references…")).controlSize(.small)
                        .task(id: url.path) { model.scanCollect(url) }
                }
            } else {
                Text(L("このプロジェクトのセットファイル（.als）が見つかりません。", "No set file (.als) found for this project.")).foregroundStyle(.secondary)
            }
        }
    }

    func breakdown(_ plan: CollectPlan) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L("音源の置き場所", "Audio locations")).font(.headline)
            Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 6) {
                GridRow {
                    Text(L("集める", "Collect")).foregroundStyle(.secondary)
                    Text(L("置き場所", "Location")).foregroundStyle(.secondary)
                    Text(L("ファイル", "Files")).foregroundStyle(.secondary)
                    Text(L("参照", "References")).foregroundStyle(.secondary)
                    Text(L("サイズ", "Size")).foregroundStyle(.secondary)
                    Text(L("見つからない", "Missing")).foregroundStyle(.secondary)
                }
                .font(.caption)
                ForEach(RefCategory.allCases, id: \.self) { c in
                    let rs = plan.refs.filter { $0.category == c }
                    if !rs.isEmpty {
                        GridRow {
                            if c == .project {
                                Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.good).help(L("すでにプロジェクト内", "Already inside the project"))
                            } else {
                                Toggle("", isOn: Binding(get: { categories.contains(c) },
                                                         set: { on in if on { categories.insert(c) } else { categories.remove(c) } }))
                                    .labelsHidden().accessibilityLabel(c.label)
                            }
                            Text(c.label)
                            Text("\(rs.count)").monospacedDigit()
                            Text("\(rs.reduce(0) { $0 + $1.occurrences })").monospacedDigit().foregroundStyle(.secondary)
                            Text(ByteCountFormatter.string(fromByteCount: rs.reduce(0) { $0 + $1.size }, countStyle: .file)).monospacedDigit()
                            let miss = rs.filter { !$0.exists }.count
                            Text(miss == 0 ? "—" : "\(miss)").foregroundStyle(miss == 0 ? Color.secondary : Theme.critical)
                        }
                    }
                }
            }
            .font(.callout)
            Text(L("既定では Live と同じく「その他の場所」と「User Library」を集め、Core Library・パックと Live 本体の音源は集めません。", "Like Live, this collects \"Other locations\" and \"User Library\" by default, and skips Core Library, Packs and audio bundled with Live."))
                .font(.caption).foregroundStyle(.secondary)
            if !plan.missing.isEmpty {
                DisclosureGroup(L("見つからない音源（\(plan.missing.count)）", "Missing audio (\(plan.missing.count))"), isExpanded: $showMissing) {
                    ForEach(plan.missing, id: \.path) { Text($0.path).font(.caption.monospaced()).textSelection(.enabled) }
                }
                .foregroundStyle(Theme.critical)
            }
        }
    }

    func actions(_ plan: CollectPlan, url: URL) -> some View {
        let targets = plan.collectable(categories)
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Button { confirming = true } label: { Label(L("すべてを集めて保存…", "Collect All and Save…"), systemImage: "tray.and.arrow.down") }
                    .disabled(targets.isEmpty || model.collecting)
                if model.collecting { ProgressView().controlSize(.small) }
                if targets.isEmpty { Text(L("集める音源はありません", "No audio to collect")).foregroundStyle(.secondary) }
                Spacer()
                if let manifest = model.undoManifests[url.path] {
                    Button(L("元に戻す", "Undo")) { model.undoCollect(manifest, set: url) }
                        .help(L("集める前の .als に戻し、コピーした音源を削除します（その後に Live で保存していた場合は戻しません）", "Restores the .als from before collecting and deletes the copied audio (won't undo if you saved in Live afterwards)"))
                }
            }
            if let r = model.collectResults[url.path] {
                Label(L("\(r.copied.count) 件をコピー・\(r.reused) 件は既存を再利用・参照 \(r.rewrittenRefs) か所を書き換えました。バックアップ: \(r.backupURL.lastPathComponent)", "Copied \(r.copied.count), reused \(r.reused) existing, rewrote \(r.rewrittenRefs) references. Backup: \(r.backupURL.lastPathComponent)"),
                      systemImage: "checkmark.circle").font(.callout).foregroundStyle(Theme.good)
                Button(L("Live で開いて確認", "Open in Live to Check")) { NSWorkspace.shared.open(url) }
            }
        }
        .sheet(isPresented: $confirming) {
            ConfirmCollectSheet(plan: plan, categories: categories, targets: targets) {
                confirming = false
                model.collect(plan, categories: categories)
            } cancel: { confirming = false }
        }
    }
}

struct ConfirmCollectSheet: View {
    let plan: CollectPlan
    let categories: Set<RefCategory>
    let targets: [SampleRef]
    let run: () -> Void
    let cancel: () -> Void

    var body: some View {
        let liveRunning = !NSRunningApplication.runningApplications(withBundleIdentifier: "com.ableton.live").isEmpty
        let cloud = targets.contains { $0.path.contains("/Library/CloudStorage/") }
        VStack(alignment: .leading, spacing: 12) {
            Text(L("すべてを集めて保存", "Collect All and Save")).font(.title2.weight(.semibold))
            Text(L("\(targets.count) 件・\(ByteCountFormatter.string(fromByteCount: plan.bytes(for: categories), countStyle: .file)) を `Samples/Imported` にコピーし、\(plan.setURL.lastPathComponent) の参照先を書き換えます。", "Copies \(targets.count) \(targets.count == 1 ? "file" : "files") (\(ByteCountFormatter.string(fromByteCount: plan.bytes(for: categories), countStyle: .file))) to `Samples/Imported` and rewrites the references in \(plan.setURL.lastPathComponent)."))
            VStack(alignment: .leading, spacing: 4) {
                Text(L("・元の .als は先に TrackFlow のバックアップフォルダへ保存します（プロジェクト内には置きません）", "• The original .als is saved to TrackFlow's backup folder first (not inside the project)"))
                Text(L("・書き換え後のファイルが正しく読めて、内容が元と同じことを確認してから置き換えます", "• The rewritten file is checked to be readable and identical in content before it replaces the original"))
                Text(L("・コピー元の音源は変更しません。あとから「元に戻す」で戻せます", "• Source audio is left untouched. You can revert later with \"Undo\""))
            }
            .font(.callout).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            if liveRunning {
                Label(L("Live が起動しています。このセットを開いている場合は、閉じてから実行してください（開いたまま保存すると、書き換えが元に戻ります）。", "Live is running. If this set is open, close it before continuing (saving while it's open will undo the rewrite)."),
                      systemImage: "exclamationmark.triangle.fill").foregroundStyle(Theme.critical).font(.callout)
            }
            if cloud {
                Label(L("クラウドにある音源が含まれます。コピーのためにダウンロードが発生します。", "Some audio is in the cloud. It will be downloaded in order to copy it."), systemImage: "icloud.and.arrow.down")
                    .font(.callout).foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button(L("キャンセル", "Cancel"), action: cancel).keyboardShortcut(.cancelAction)
                Button(L("集めて保存", "Collect and Save"), role: .destructive, action: run)
                    .buttonStyle(.borderedProminent).tint(Theme.critical)
            }
        }
        .padding(20)
        .frame(width: 520)
    }
}
