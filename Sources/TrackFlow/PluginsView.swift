import AppKit
import SwiftUI
import TrackFlowCore

// MARK: Model

extension AppModel {
    /// Backfills old snapshots, then builds the installed-plug-in catalog against every recorded use. Runs in the background.
    func loadPlugins(force: Bool = false) {
        guard !pluginsLoading, force || pluginProducts.isEmpty else { return }
        pluginsLoading = true
        let store = store
        Task {
            let result = await Task.detached { () -> (installed: [InstalledPlugin], uses: [PluginUse], products: [PluginProduct], daws: [String])? in
                _ = try? PluginCatalog.backfill(store: store) { done, total in
                    Task { @MainActor in self.pluginProgress = total > 0 ? L("保存記録を読んでいます \(done)/\(total)", "Reading save history \(done)/\(total)") : "" }
                }
                guard let uses = try? store.pluginUses() else { return nil }
                let installed = PluginCatalog.scanInstalled()
                return (installed, uses, PluginCatalog.products(installed: installed, uses: uses), PluginCatalog.otherDAWs())
            }.value
            if let r = result {
                installedPlugins = r.installed; pluginUses = r.uses; pluginProducts = r.products; otherDAWs = r.daws
            }
            pluginProgress = ""
            pluginsLoading = false
            measurePluginSizes()
            refreshUnknownPlugins()
        }
    }

    /// Bundle sizes (slow on big bundles) are filled in afterwards.
    func measurePluginSizes() {
        let paths = installedPlugins.map(\.path).filter { pluginSizes[$0] == nil }
        guard !paths.isEmpty else { return }
        Task {
            let sizes = await Task.detached { Dictionary(uniqueKeysWithValues: paths.map { ($0, PluginCatalog.size(of: $0)) }) }.value
            pluginSizes.merge(sizes) { a, _ in a }
        }
    }

    func productSize(_ p: PluginProduct) -> Int64? {
        let xs = p.installs.map { pluginSizes[$0.path] }
        return xs.contains(where: { $0 == nil }) ? nil : xs.compactMap { $0 }.reduce(0, +)
    }

    /// Plug-ins of a project's latest snapshot, resolved against what is installed.
    func projectPlugins(_ projectID: Int64) -> [(ref: PluginRef, instances: Int, product: PluginProduct?)] {
        let latest = pluginUses.filter { $0.projectID == projectID && $0.latest }
        let resolve = PluginCatalog.resolverPublic(installedPlugins)
        let byKey = Dictionary(uniqueKeysWithValues: pluginProducts.map { ($0.key, $0) })
        return latest.map { u in (u.ref, u.instances, resolve(u.ref).compactMap { byKey[$0] }.first) }
            .sorted { $0.ref.name.lowercased() < $1.ref.name.lowercased() }
    }
}

enum Bytes {
    static func label(_ b: Int64?) -> String {
        guard let b else { return L("計測中", "Measuring…") }
        return ByteCountFormatter.string(fromByteCount: b, countStyle: .file)
    }
}

// MARK: Plug-ins (all)

struct PluginsView: View {
    @Environment(AppModel.self) private var model
    @State private var filter: Filter = .candidates
    @State private var search = ""
    @State private var selection: Set<String> = []   // install paths
    @State private var guideFor: PluginProduct?
    @State private var confirmTrash = false

    enum Filter: String, CaseIterable, Identifiable {
        case candidates, used, all
        var id: String { rawValue }
        var label: String {
            switch self {
            case .candidates: L("不要候補（未使用）", "Removal candidates (unused)")
            case .used: L("使用中", "In use")
            case .all: L("すべて", "All")
            }
        }
        /// The order the list is shown in.
        var sortLabel: String {
            switch self {
            case .candidates: L("容量の大きい順", "largest first")
            case .used: L("使用プロジェクト数順", "most projects first")
            case .all: L("名前順", "by name")
            }
        }
    }

    var body: some View {
        let products = model.pluginProducts
        let filtered = products.filter { p in
            (filter == .all || (filter == .used ? p.isUsed : (!p.isUsed && !p.isSystem)))
                && (search.isEmpty || p.name.localizedCaseInsensitiveContains(search) || p.vendor.localizedCaseInsensitiveContains(search))
        }
        // Sizes once per render, not once per comparison (hundreds of rows).
        let size = Dictionary(filtered.map { ($0.key, model.productSize($0) ?? -1) }, uniquingKeysWith: { a, _ in a })
        let shown = filtered.sorted { a, b in
            switch filter {
            case .used: return (a.usage.projectIDs.count, b.name) > (b.usage.projectIDs.count, a.name)
            // Biggest first: freeing space is the usual reason to clean up.
            case .candidates: return (size[a.key] ?? -1, b.name) > (size[b.key] ?? -1, a.name)
            case .all: return a.name.lowercased() < b.name.lowercased()
            }
        }
        let totalProjects = max(1, model.projects.count)
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    Text(L("プラグイン", "Plug-ins")).font(.title.weight(.semibold))
                    Spacer()
                    if model.pluginsLoading { ProgressView().controlSize(.small); Text(model.pluginProgress).font(.caption).foregroundStyle(.secondary) }
                    Button(L("読み直す", "Reload")) { model.loadPlugins(force: true) }.disabled(model.pluginsLoading)
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 170), spacing: 12)], spacing: 12) {
                    Tile(title: L("インストール済み", "Installed"), value: "\(products.count)", unit: L("製品", "products"), note: L("\(model.installedPlugins.count) ファイル（AU・VST3・VST・CLAP）", "\(model.installedPlugins.count) files (AU, VST3, VST, CLAP)"))
                    Tile(title: L("使用中", "In use"), value: "\(products.filter(\.isUsed).count)", unit: L("製品", "products"), note: L("TrackFlow が記録したすべての保存で判定", "Based on every save TrackFlow has recorded"))
                    Tile(title: L("不要候補", "Removal candidates"), value: "\(PluginCatalog.candidates(products).count)", unit: L("製品", "products"), note: L("Ableton のプロジェクトで一度も使っていない", "Never used in an Ableton project"))
                    Tile(title: L("見つからない", "Missing"), value: "\(PluginCatalog.missing(uses: model.pluginUses, installed: model.installedPlugins).count)", unit: "",
                         note: L("セットで使っているがインストールされていない", "Used in a set but not installed"))
                }
                notices()
                HStack {
                    Picker("", selection: $filter) { ForEach(Filter.allCases) { Text($0.label).tag($0) } }
                        .pickerStyle(.segmented).labelsHidden().frame(maxWidth: 420)
                    TextField(L("名前・メーカーで絞り込み", "Filter by name or vendor"), text: $search).textFieldStyle(.roundedBorder).frame(maxWidth: 260)
                    Spacer()
                    Text(L("\(shown.count) 件・\(filter.sortLabel)", shown.count == 1 ? "1 item · \(filter.sortLabel)" : "\(shown.count) items · \(filter.sortLabel)")).foregroundStyle(.secondary)
                }
                let removable = shown.filter { !$0.isUsed && !$0.isSystem }
                HStack {
                    Button(L("表示中の候補をすべて選択", "Select All Shown Candidates")) { selection.formUnion(removable.flatMap { $0.installs.map(\.path) }) }
                        .disabled(removable.isEmpty)
                    Button(L("選択を解除", "Clear Selection")) { selection = [] }.disabled(selection.isEmpty)
                }
                if !selection.isEmpty {
                    let hosts = model.runningPluginHosts()
                    HStack {
                        Text(L("\(selection.count) 件を選択中", "\(selection.count) selected")).font(.callout)
                        Button(L("選んだものをゴミ箱へ…", "Move Selected to Trash…")) { confirmTrash = true }.disabled(!hosts.isEmpty || model.pluginsLoading)
                        if !hosts.isEmpty { Text(L("\(hosts.joined(separator: "・")) の起動中は実行できません", "Can't run while \(hosts.joined(separator: ", ")) is running")).font(.caption).foregroundStyle(Theme.critical) }
                    }
                }
                LazyVStack(spacing: 0) {
                    ForEach(shown) { p in row(p, totalProjects: totalProjects) }
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onAppear { model.loadPlugins(); model.refreshUnknownPlugins() }
        .sheet(item: $guideFor) { p in UninstallGuideSheet(product: p) }
        .sheet(isPresented: $confirmTrash) {
            let items = model.installedPlugins.filter { selection.contains($0.path) }
            ConfirmPluginTrashSheet(items: items) { model.trashPlugins(selection); selection = [] }.environment(model)
        }
    }

    /// Informational notices in one compact card; red is reserved for things that block an action.
    func notices() -> some View {
        let m = PluginCatalog.missing(uses: model.pluginUses, installed: model.installedPlugins)
        let byName = Dictionary(grouping: model.pluginUses.filter { u in m.contains { $0 == u.ref } }, by: { $0.ref.name })
        let unknown = model.unknownPluginCount
        return Group {
            if unknown > 0 || !model.otherDAWs.isEmpty || !m.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    if !model.otherDAWs.isEmpty {
                        Label(L("\(model.otherDAWs.joined(separator: "・")) も入っています。「未使用」は Ableton のプロジェクトでの話で、それらの DAW で使っている可能性があります。", "\(model.otherDAWs.joined(separator: ", ")) is also installed. \"Unused\" refers to Ableton projects only; you may be using these plug-ins in other DAWs."),
                              systemImage: "exclamationmark.triangle")
                            .foregroundStyle(Theme.warning)
                    }
                    if unknown > 0 {
                        Label(L("中身を読めなかった保存が \(unknown) 件あります。そこで使ったプラグインは「使用中」に含まれていません。", unknown == 1 ? "1 save could not be read. Plug-ins used there are not counted as \"In use\"." : "\(unknown) saves could not be read. Plug-ins used there are not counted as \"In use\"."),
                              systemImage: "questionmark.circle")
                            .foregroundStyle(Theme.warning)
                    }
                    if !m.isEmpty {
                        DisclosureGroup {
                            VStack(alignment: .leading, spacing: 4) {
                                ForEach(m, id: \.self) { r in
                                    let names = Set(byName[r.name]?.map(\.projectID) ?? []).compactMap { id in model.projects.first { $0.id == id }?.name }
                                    Text("\(r.name)（\(r.format.label)）— \(names.joined(separator: ", "))").foregroundStyle(.secondary)
                                }
                            }
                            .padding(.top, 4)
                        } label: {
                            Label(L("見つからないプラグインが \(m.count) 件あります（セットで使っているがインストールされていない）", m.count == 1 ? "1 plug-in is missing (used in a set but not installed)" : "\(m.count) plug-ins are missing (used in sets but not installed)"), systemImage: "puzzlepiece.extension")
                                .foregroundStyle(Theme.warning)
                        }
                    }
                }
                .font(.callout)
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.08)))
            }
        }
    }

    func row(_ p: PluginProduct, totalProjects: Int) -> some View {
        let removable = !p.isUsed && !p.isSystem
        let paths = p.installs.map(\.path)
        return HStack(alignment: .top, spacing: 12) {
            // One checkbox per product: it selects every install path of the product.
            Group {
                if removable {
                    Toggle("", isOn: Binding(
                        get: { !paths.isEmpty && paths.allSatisfy { selection.contains($0) } },
                        set: { on in if on { selection.formUnion(paths) } else { selection.subtract(paths) } }))
                        .toggleStyle(.checkbox).labelsHidden().accessibilityLabel(p.name)
                }
            }
            .frame(width: 20, alignment: .leading)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(p.name).font(.body.weight(.medium))
                    Text(p.vendor).foregroundStyle(.secondary)
                    Text(p.installs.map { "\($0.format.label)\($0.version.isEmpty ? "" : " \($0.version)")" }.joined(separator: " / "))
                        .font(.caption).foregroundStyle(.secondary)
                }
                if p.isUsed {
                    let names = p.usage.projectIDs.compactMap { id in model.projects.first { $0.id == id }?.name }.sorted()
                    Text(L("使用 \(p.usage.projectIDs.count) プロジェクト（\(Int(Double(p.usage.projectIDs.count) / Double(totalProjects) * 100))%）・最後に使った日 \(p.usage.lastUsed.map(Fmt.date) ?? "—")・\(names.prefix(4).joined(separator: "、"))\(names.count > 4 ? " ほか" : "")",
                             "Used in \(p.usage.projectIDs.count) \(p.usage.projectIDs.count == 1 ? "project" : "projects") (\(Int(Double(p.usage.projectIDs.count) / Double(totalProjects) * 100))%) · last used \(p.usage.lastUsed.map(Fmt.date) ?? "—") · \(names.prefix(4).joined(separator: ", "))\(names.count > 4 ? " and more" : "")"))
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    Text(L("どのプロジェクトでも未使用・\(Bytes.label(model.productSize(p)))", "Unused in every project · \(Bytes.label(model.productSize(p)))")).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            Group {
                if p.isUsed {
                    Label(L("使用中のため削除不可", "In use, can't be removed"), systemImage: "lock.fill").font(.caption).foregroundStyle(.secondary)
                } else if p.isSystem {
                    Label(L("macOS の一部のため削除不可", "Part of macOS, can't be removed"), systemImage: "lock.fill").font(.caption).foregroundStyle(.secondary)
                } else {
                    Menu {
                        Button(L("アンインストール方法", "How to Uninstall")) { guideFor = p }
                        Button(L("Finder で表示", "Show in Finder")) { NSWorkspace.shared.activateFileViewerSelecting(paths.map { URL(fileURLWithPath: $0) }) }
                    } label: { Image(systemName: "ellipsis.circle") }
                        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                }
            }
            .frame(width: 180, alignment: .trailing)
        }
        .padding(.vertical, 7)
        .overlay(alignment: .bottom) { Divider() }
    }
}

// MARK: Guidance

struct UninstallGuideSheet: View {
    @Environment(\.dismiss) private var dismiss
    let product: PluginProduct

    var body: some View {
        let manager = VendorGuide.manager(for: product.vendor)
        VStack(alignment: .leading, spacing: 12) {
            Text(L("\(product.name) のアンインストール", "Uninstall \(product.name)")).font(.title3.weight(.semibold))
            if let m = manager {
                Text(L("このメーカーの製品は「\(m.app)」で管理されています。プラグインのファイルを消すだけだと、ライセンス・プリセット・音源ライブラリが残り、管理アプリ上はインストール済みのままになります。", "This vendor's products are managed by \"\(m.app)\". Deleting only the plug-in files leaves licenses, presets and sound libraries behind, and the manager app will still show them as installed."))
                Text(L("手順：\(m.howTo)", "Steps: \(m.howTo)")).font(.callout)
                if let url = VendorGuide.appURL(m.app) {
                    Button(L("\(m.app) を開く", "Open \(m.app)")) { NSWorkspace.shared.open(url) }
                } else {
                    Text(L("\(m.app) はこの Mac に見当たりません。メーカーのサイトから入手できます。", "\(m.app) was not found on this Mac. You can get it from the vendor's website.")).font(.caption).foregroundStyle(.secondary)
                }
            } else {
                Text(L("このメーカー用の管理アプリは見つかりませんでした。次のどちらかで外せます。", "No manager app was found for this vendor. You can remove it in either of these ways."))
                Text(L("・TrackFlow の一覧でチェックして「ゴミ箱へ移す」（プラグイン本体のみ。ゴミ箱を空にするまでは戻せます）", "• Check it in the TrackFlow list and choose \"Move to Trash\" (plug-in files only; you can undo until you empty the Trash)"))
                Text(L("・メーカーのアンインストーラー（/Applications やメーカーのフォルダに入っていることがあります）を使う", "• Use the vendor's uninstaller (it may be in /Applications or in the vendor's folder)"))
            }
            Divider()
            Text(L("ファイルの場所", "File locations")).font(.headline)
            ForEach(product.installs) { i in
                HStack {
                    Text(i.path).font(.caption.monospaced()).textSelection(.enabled).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button(L("Finder で表示", "Show in Finder")) { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: i.path)]) }.controlSize(.small)
                }
            }
            Text(L("プリセットやサポートファイルは、/Library/Application Support/<メーカー名> や ~/Library/Application Support/<メーカー名> に残ることがあります。", "Presets and support files may remain in /Library/Application Support/<vendor name> or ~/Library/Application Support/<vendor name>."))
                .font(.caption).foregroundStyle(.secondary)
            HStack { Spacer(); Button(L("閉じる", "Close")) { dismiss() }.keyboardShortcut(.cancelAction) }
        }
        .padding(20)
        .frame(width: 600)
    }
}

// MARK: Project tab

struct ProjectPluginsView: View {
    @Environment(AppModel.self) private var model
    let a: ProjectAnalysis

    var body: some View {
        let rows = model.projectPlugins(a.project.id)
        VStack(alignment: .leading, spacing: 10) {
            Text(L("このプロジェクトのプラグイン（サードパーティ製）", "Plug-ins in this project (third-party)")).font(.headline)
            Text(L("最新の保存（\(a.latest.map { Fmt.date($0.takenAt) } ?? "—")）で使っているものです。Ableton 純正のデバイスと Max for Live は含みません。", "Plug-ins used in the latest save (\(a.latest.map { Fmt.date($0.takenAt) } ?? "—")). Ableton's built-in devices and Max for Live are not included."))
                .font(.caption).foregroundStyle(.secondary)
            let latestUnknown = model.unknownPluginLatestProjects.contains(a.project.id)
            if model.pluginsLoading && rows.isEmpty { ProgressView(model.pluginProgress) }
            else if latestUnknown { Text(L("最新の保存を読めていません（Google Drive 上にしかない、またはファイルが変わった）。", "The latest save could not be read (it exists only on Google Drive, or the file changed).")).foregroundStyle(.secondary) }
            else if rows.isEmpty { Text(L("サードパーティ製のプラグインは使っていません。", "No third-party plug-ins are used.")).foregroundStyle(.secondary) }
            ForEach(Array(rows.enumerated()), id: \.offset) { _, r in
                HStack(spacing: 12) {
                    Image(systemName: r.product == nil ? "exclamationmark.triangle.fill" : "puzzlepiece.extension")
                        .foregroundStyle(r.product == nil ? Theme.critical : .secondary)
                    Text(r.ref.name).font(.body.weight(.medium))
                    Text(r.product?.vendor ?? r.ref.vendor).foregroundStyle(.secondary)
                    Text(r.ref.format.label).font(.caption).foregroundStyle(.secondary)
                    if let v = r.product?.installs.first(where: { $0.format == r.ref.format })?.version, !v.isEmpty {
                        Text("v\(v)").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(L("\(r.instances) 個", "\(r.instances)×")).monospacedDigit()
                    if r.product == nil { Text(L("インストールされていません", "Not installed")).font(.caption).foregroundStyle(Theme.critical) }
                }
                .padding(.vertical, 4)
                Divider()
            }
        }
        .onAppear { model.loadPlugins(); model.refreshUnknownPlugins() }
    }
}

// MARK: Moving plug-ins to the Trash

extension AppModel {
    /// Apps that may have the plug-in loaded right now (Live and the other DAWs on this Mac).
    func runningPluginHosts() -> [String] {
        NSWorkspace.shared.runningApplications.compactMap { app in
            let name = app.localizedName ?? ""
            if (app.bundleIdentifier ?? "").hasPrefix(Self.liveBundlePrefix) || (app.bundleIdentifier ?? "").hasPrefix("com.ableton.live") { return name }
            return otherDAWs.contains { name.hasPrefix($0) } ? name : nil
        }
    }

    /// Moves the chosen bundles to the Trash. "Used" is re-checked from the database right before anything moves.
    func trashPlugins(_ paths: Set<String>) {
        guard !pluginsLoading, !scanning else { lastError = L("プラグインやプロジェクトを読み込み中です。終わってからもう一度実行してください。", "Plug-ins or projects are still loading. Try again when it finishes."); return }
        let hosts = runningPluginHosts()
        guard hosts.isEmpty else { lastError = L("\(hosts.joined(separator: "・")) が起動中です。終了してから実行してください。", "\(hosts.joined(separator: ", ")) is running. Quit it and try again."); return }
        let store = store
        pluginsLoading = true
        pluginProgress = L("最新の使用状況で確認しています…", "Checking the latest usage…")
        Task {
            let outcome = await Task.detached { () -> Result<(direct: [InstalledPlugin], admin: [InstalledPlugin]), Error> in
                Result {
                    let installed = PluginCatalog.scanInstalled()
                    let products = PluginCatalog.products(installed: installed, uses: try store.pluginUses())
                    let items = installed.filter { paths.contains($0.path) }
                    try PluginCatalog.checkRemovable(items, products: products)
                    return (items.filter { !PluginCatalog.needsAdmin($0.path) }, items.filter { PluginCatalog.needsAdmin($0.path) })
                }
            }.value
            var failed: [String] = []
            switch outcome {
            case .failure(let e):
                lastError = e.localizedDescription
            case .success(let plan):
                for i in plan.direct {
                    do { try FileManager.default.trashItem(at: URL(fileURLWithPath: i.path), resultingItemURL: nil) }
                    catch { failed.append(L("\(i.bundleName)（\(error.localizedDescription)）", "\(i.bundleName) (\(error.localizedDescription))")) }
                }
                if !plan.admin.isEmpty {
                    // The plug-in folders belong to the system; the Finder asks for the administrator password.
                    let list = plan.admin.map { "POSIX file \"\($0.path.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\""))\"" }.joined(separator: ", ")
                    var err: NSDictionary?
                    NSAppleScript(source: "tell application \"Finder\" to delete {\(list)}")?.executeAndReturnError(&err)
                    if let err, (err[NSAppleScript.errorNumber] as? Int) == -128 { failed.append(L("管理者パスワードの入力がキャンセルされました", "The administrator password prompt was cancelled")) }
                    else if let err { failed.append(L("Finder：\(err[NSAppleScript.errorMessage] as? String ?? "\(err)")", "Finder: \(err[NSAppleScript.errorMessage] as? String ?? "\(err)")")) }
                }
                let left = (plan.direct + plan.admin).filter { FileManager.default.fileExists(atPath: $0.path) }
                let moved = plan.direct.count + plan.admin.count - left.count
                statusMessage = L("プラグイン \(moved) 件をゴミ箱へ移しました", moved == 1 ? "Moved 1 plug-in to the Trash" : "Moved \(moved) plug-ins to the Trash") + (left.isEmpty ? "" : L("（\(left.count) 件は移せませんでした）", " (\(left.count) could not be moved)"))
                if !left.isEmpty || !failed.isEmpty {
                    lastError = L("移せなかったもの：", "Could not move: ") + (left.map(\.bundleName) + failed).joined(separator: L("、", ", "))
                }
            }
            pluginsLoading = false
            pluginProgress = ""
            loadPlugins(force: true)
        }
    }
}

struct ConfirmPluginTrashSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let items: [InstalledPlugin]
    let run: () -> Void

    var body: some View {
        let sizes = items.map { model.pluginSizes[$0.path] }
        let total = sizes.compactMap { $0 }.reduce(0, +)
        let admin = items.contains { PluginCatalog.needsAdmin($0.path) }
        let unknown = model.unknownPluginCount
        VStack(alignment: .leading, spacing: 10) {
            Text(L("\(items.count) 件のプラグインをゴミ箱へ", items.count == 1 ? "Move 1 Plug-in to the Trash" : "Move \(items.count) Plug-ins to the Trash")).font(.title3.weight(.semibold))
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(items) { i in
                        HStack {
                            Text(L("\(i.bundleName)（\(i.format.label)）", "\(i.bundleName) (\(i.format.label))")).font(.callout)
                            Spacer()
                            Text(Bytes.label(model.pluginSizes[i.path])).font(.caption).foregroundStyle(.secondary)
                        }
                        Text(i.path).font(.caption2.monospaced()).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    }
                }
            }
            .frame(maxHeight: 240)
            Text(L("合計 \(ByteCountFormatter.string(fromByteCount: total, countStyle: .file))", "Total \(ByteCountFormatter.string(fromByteCount: total, countStyle: .file))")).font(.callout)
            VStack(alignment: .leading, spacing: 4) {
                Text(L("・プラグインのファイルだけを移します。ライセンス・プリセット・音源ライブラリは残ります。", "• Only the plug-in files are moved. Licenses, presets and sound libraries remain."))
                Text(L("・ゴミ箱を空にするまでは、Finder の「戻す」で元の場所に戻せます。", "• Until you empty the Trash, you can use \"Put Back\" in Finder to restore them."))
                if admin { Text(L("・/Library にあるものは Finder が管理者パスワードを求めます。初回は「TrackFlow が Finder を操作」する許可も求められます。", "• Items in /Library make Finder ask for an administrator password. The first time, you will also be asked to allow \"TrackFlow to control Finder\".")) }
                if unknown > 0 {
                    Label(L("中身を読めなかった保存が \(unknown) 件あります（Google Drive 上だけにあるもの、消えた Backup など）。そこで使ったプラグインは「使用中」の判定に含まれていません。", unknown == 1 ? "1 save could not be read (e.g. only on Google Drive, or a deleted Backup). Plug-ins used there are not counted as \"In use\"." : "\(unknown) saves could not be read (e.g. only on Google Drive, or deleted Backups). Plug-ins used there are not counted as \"In use\"."),
                          systemImage: "exclamationmark.triangle")
                        .font(.callout).foregroundStyle(Theme.warning)
                }
                if !model.otherDAWs.isEmpty { Text(L("・\(model.otherDAWs.joined(separator: "・")) で使っている場合、そちらで読み込めなくなります。", "• If you use them in \(model.otherDAWs.joined(separator: ", ")), they will no longer load there.")).foregroundStyle(Theme.warning) }
                Text(L("・実行の直前に、最新の保存記録で「使っていないこと」をもう一度確かめます。", "• Right before running, the latest save history is checked again to confirm they are unused."))
            }
            .font(.caption)
            HStack {
                Spacer()
                Button(L("キャンセル", "Cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(L("ゴミ箱へ移す", "Move to Trash"), role: .destructive) { run(); dismiss() }
                    .buttonStyle(.borderedProminent).tint(Theme.critical)
            }
        }
        .padding(20)
        .frame(width: 620)
    }
}
