import SwiftUI
import TrackFlowCore

// EmbeddingGemma 2 extras: 似ているアイデア (Organize) and 似た過去作 (Plan tab).

extension AppModel {
    /// Pairs of projects whose latest saves look alike (centered snapshot vectors). Off the main thread.
    func refreshIdeaPairs() {
        let store = store, vectors = embeddings, projects = projects
        Task {
            let pairs = await Task.detached { () -> [IdeaPair] in
                var latest: [Int64: Snapshot] = [:]
                for s in (try? store.allSnapshots()) ?? [] where latest[s.projectID].map({ $0.takenAt < s.takenAt }) ?? true {
                    latest[s.projectID] = s
                }
                return SimilarIdeas.pairs(projects: projects, latest: latest, vectors: vectors, dismissed: (try? store.dismissedIdeaPairs()) ?? [])
            }.value
            ideaPairs = pairs
        }
    }

    func dismissIdeaPair(_ pair: IdeaPair) {
        perform { try store.dismissIdeaPair(pair.a, pair.b) }
        ideaPairs.removeAll { SimilarIdeas.key($0.a, $0.b) == SimilarIdeas.key(pair.a, pair.b) }
    }

    func findPastWorks(_ id: Int64) {
        guard aiEmbedReady, !pastWorksLoading.contains(id) else { return }
        pastWorksLoading.insert(id)
        Task {
            do {
                let works = try await ai.pastWorks(store: store, projectID: id)
                for w in works where plans[w.projectID] == nil { loadPlan(w.projectID) }   // rows read plans from memory, not the DB
                pastWorks[id] = works
            }
            catch { lastError = L("似た過去作を探せませんでした: ", "Couldn't look for similar past work: ") + error.localizedDescription }
            pastWorksLoading.remove(id)
        }
    }
}

struct SimilarIdeasSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L("似ているアイデア", "Ideas that look alike")).font(.title3.weight(.semibold))
            Text(L("最新の保存の中身（トラック・デバイス・テンポ・セクション）を EmbeddingGemma 2 で比べ、ほとんど同じアイデアを並べます。まとめるか、片方を削除するかの判断に使ってください。",
                   "EmbeddingGemma 2 compares what each latest save contains (tracks, devices, tempo, sections) and lists ideas that are nearly the same, so you can merge them or delete one."))
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if !model.aiEmbedReady {
                Text(L("EmbeddingGemma 2 が使えるようになると表示されます。", "Appears once EmbeddingGemma 2 is available.")).font(.callout).foregroundStyle(.secondary)
            } else if model.ideaPairs.isEmpty {
                Text(L("似ているアイデアはありません。", "No look-alike ideas.")).font(.callout).foregroundStyle(.secondary)
            }
            ForEach(Array(model.ideaPairs.enumerated()), id: \.offset) { _, pair in row(pair) }
        }
        .onAppear { model.refreshIdeaPairs() }
        .onChange(of: model.projects.count) { model.refreshIdeaPairs() }
        .onChange(of: model.aiEmbedReady) { model.refreshIdeaPairs() }
    }

    func row(_ pair: IdeaPair) -> some View {
        let a = model.projects.first { $0.id == pair.a }, b = model.projects.first { $0.id == pair.b }
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(pair.level == .nearDuplicate ? L("ほぼ同じ", "Nearly the same") : L("似ている", "Similar"))
                    .font(.caption.weight(.semibold)).padding(.horizontal, 8).padding(.vertical, 2)
                    .background((pair.level == .nearDuplicate ? Theme.warning : Theme.series).opacity(0.15), in: Capsule())
                Text(L("類似度 \(Fmt.num(pair.similarity, 2))", "Similarity \(Fmt.num(pair.similarity, 2))")).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                Spacer()
                Button(L("別の曲として扱う", "They're Different Songs")) { model.dismissIdeaPair(pair) }
                    .help(L("この組み合わせを今後表示しません", "Don't show this pair again"))
            }
            HStack(alignment: .top, spacing: 12) {
                if let a { side(a) }
                if let b { side(b) }
            }
            let reasons = [pair.sameTempo.map { L("同じテンポ \(Int($0)) BPM", "Same tempo \(Int($0)) BPM") },
                           pair.sharedTrackNames.isEmpty ? nil : L("共通のトラック名：", "Shared track names: ") + pair.sharedTrackNames.prefix(6).joined(separator: ", "),
                           pair.sharedDevices.isEmpty ? nil : L("共通のデバイス：", "Shared devices: ") + pair.sharedDevices.prefix(6).joined(separator: ", ")].compactMap { $0 }
            if !reasons.isEmpty {
                Text(reasons.joined(separator: L("・", " · "))).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(12)
        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 10))
    }

    func side(_ p: Project) -> some View {
        let an = model.analyses[p.id]
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(p.displayName).font(.callout.weight(.semibold)).lineLimit(1)
                Spacer()
                Text(Fmt.num(an?.pace.currentScore, 0)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            TimelineThumbnail(timeline: model.timeline(an?.latest), failed: an?.latest.map { model.timelineFailures.contains($0.id) } ?? false, compact: true)
                .frame(height: 44)
            Text([p.kind.label, an?.breakdown?.stage.label, Fmt.relative(an?.lastActivity)].compactMap { $0 }.joined(separator: L("・", " · ")))
                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            HStack {
                Button(L("開く", "Open")) { model.select(p.id) }
                Button(L("削除…", "Delete…")) { model.requestDelete(p) }
                    .disabled(model.deleteBlocker(p) != nil).help(model.deleteBlocker(p) ?? "")
            }
            .controlSize(.small)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct PastWorksSection: View {
    @Environment(AppModel.self) private var model
    let projectID: Int64

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(L("似た過去作", "Similar past work")).font(.headline)
                Text("EmbeddingGemma 2").font(.caption).foregroundStyle(.secondary)
                Spacer()
                if model.pastWorksLoading.contains(projectID) { ProgressView().controlSize(.small) }
                Button(L("探し直す", "Search Again")) { model.findPastWorks(projectID) }
                    .disabled(!model.aiEmbedReady || model.pastWorksLoading.contains(projectID))
            }
            Text(L("上の企画（どういう曲にしたいか・ジャンル・リファレンス）とセットの中身から、近いプロジェクトを探します。前にどう進めたかの参考にしてください。",
                   "Finds projects close to the plan above (concept, genre, references) and what the set contains — a reminder of how you approached similar songs."))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if !model.aiEmbedReady {
                Text(L("EmbeddingGemma 2 が使えるようになると探せます。", "Available once EmbeddingGemma 2 is ready.")).font(.callout).foregroundStyle(.secondary)
            } else if let works = model.pastWorks[projectID] {
                // Measured on the real library: without a plan, unrelated projects score within ±0.07; 0.10+ is a real match.
                let close = works.filter { $0.similarity >= 0.10 }
                if close.isEmpty {
                    Text(L("近いプロジェクトは見つかりませんでした。「どういう曲にしたいか」やジャンルを書くと見つかりやすくなります。", "No close projects found. Writing the concept or genre above makes matches easier to find."))
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                ForEach(close) { w in row(w) }
            }
        }
        .onAppear { if model.pastWorks[projectID] == nil { model.findPastWorks(projectID) } }
    }

    func row(_ w: PastWork) -> some View {
        let p = model.projects.first { $0.id == w.projectID }
        let an = model.analyses[w.projectID]
        let plan = model.plans[w.projectID]
        // Old builds could store an absurd BPM; Int() would trap on it.
        let tempo = (plan?.bpm).flatMap { ProjectPlan.bpmRange.contains($0) ? $0 : nil } ?? an?.latest?.metrics.tempo
        let days: Int? = {
            guard p?.status == .completed, let s = an?.pace.startDate, let e = an?.lastActivity else { return nil }
            return max(1, Calendar.current.dateComponents([.day], from: s, to: e).day ?? 0)
        }()
        let facts = [p?.kind.label, p.map { $0.status.label },
                     tempo.flatMap { ProjectPlan.bpmRange.contains($0) ? "\(Int($0.rounded())) BPM" : nil }, plan.flatMap { $0.key.isEmpty ? nil : $0.key },
                     days.map { L("完成まで \($0) 日", "\($0) days to finish") } ?? an.map { L("進捗 \(Fmt.num($0.pace.currentScore, 0)) 点", "progress \(Fmt.num($0.pace.currentScore, 0)) pts") },
                     plan.flatMap { $0.references.isEmpty ? nil : L("リファレンス \($0.references.count) 件", "\($0.references.count) references") }].compactMap { $0 }
        return HStack(alignment: .top, spacing: 10) {
            Text(Fmt.num(w.similarity, 2)).font(.caption.monospacedDigit()).foregroundStyle(.secondary).frame(width: 34, alignment: .trailing)
            VStack(alignment: .leading, spacing: 2) {
                Text(p?.displayName ?? "—").font(.callout.weight(.medium))
                Text(facts.joined(separator: L("・", " · "))).font(.caption).foregroundStyle(.secondary)
                if let c = plan?.concept, !c.isEmpty { Text(c).font(.caption).lineLimit(2) }
            }
            Spacer()
            Button(L("開く", "Open")) { model.select(w.projectID); model.tab = .plan }.controlSize(.small)
        }
        .padding(.vertical, 2)
    }
}

// MARK: - 音でリファレンスと比べる (EmbeddingGemma 2, 740m)

struct AudioComparison {
    var exports: [URL]
    var references: [URL]
    /// [export][reference] cosine; nil while not computed or unreadable.
    var cells: [[Double?]]
    /// Each export vs the one exported before it.
    var previous: [Double?]
}

extension AppModel {
    func compareAudio(_ a: ProjectAnalysis) {
        let id = a.project.id
        guard !audioComparing.contains(id) else { return }
        let exports = Array(AudioFinder.exports(projectFolder: URL(fileURLWithPath: a.project.path), name: a.project.name).prefix(6))
        let refs = (plans[id]?.references ?? []).filter { $0.kind == .file && FileManager.default.fileExists(atPath: $0.value) }.map { URL(fileURLWithPath: $0.value) }
        audioComparisons[id] = AudioComparison(exports: exports, references: refs, cells: exports.map { _ in refs.map { _ in nil } }, previous: exports.map { _ in nil })
        guard !exports.isEmpty else { return }
        audioComparing.insert(id)
        Task {
            var vec: [URL: [Float]] = [:]
            for u in exports + refs {
                do { vec[u] = try await ai.audioVector(store: store, url: u) }
                catch { lastError = L("音声の比較に失敗: ", "Audio comparison failed: ") + error.localizedDescription; break }
            }
            func cos(_ x: URL, _ y: URL) -> Double? { guard let a = vec[x], let b = vec[y] else { return nil }; return VectorMath.cosine(a, b) }
            audioComparisons[id] = AudioComparison(exports: exports, references: refs,
                                                   cells: exports.map { e in refs.map { cos(e, $0) } },
                                                   previous: exports.indices.map { i in i + 1 < exports.count ? cos(exports[i], exports[i + 1]) : nil })
            audioComparing.remove(id)
        }
    }
}

struct AudioCompareSection: View {
    @Environment(AppModel.self) private var model
    let analysis: ProjectAnalysis

    var body: some View {
        let id = analysis.project.id
        let cmp = model.audioComparisons[id]
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(L("音でリファレンスと比べる", "Compare the sound with references")).font(.headline)
                Text("EmbeddingGemma 2").font(.caption).foregroundStyle(.secondary)
                Spacer()
                if model.audioComparing.contains(id) { ProgressView().controlSize(.small) }
                Button(cmp == nil ? L("比べる", "Compare") : L("比べ直す", "Compare Again")) { model.compareAudio(analysis) }
                    .disabled(!model.hasModel(AIService.audioModel) || model.audioComparing.contains(id))
            }
            Text(L("書き出した音源と、上のリファレンス（手元の音声ファイル）を音そのもので比べます。数値が 1 に近いほど音の雰囲気が近く、0.85 以上を「近い」としています。書き出しのたびに近づいているかの目安にしてください（ミックスの良し悪しの判定ではありません）。",
                   "Compares your exports with the reference audio files above by their sound. Closer to 1 means a closer overall sound; 0.85 and up counts as “close”. Use it to see whether each export moves toward the references — it does not judge mix quality."))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if !model.hasModel(AIService.audioModel) {
                HStack { Text(AIService.audioModel).font(.caption.monospaced()).foregroundStyle(.secondary); ModelRow(name: AIService.audioModel) }
                Text(L("音声に対応した版（約1.3 GB）が必要です。", "Needs the audio-capable model (about 1.3 GB).")).font(.caption).foregroundStyle(.secondary)
            } else if let cmp {
                if cmp.exports.isEmpty {
                    Text(L("書き出した音源が見つかりません。プロジェクトフォルダか隣に「\(analysis.project.name)_mix.wav」のように書き出すと比べられます。", "No exports found. Export into the project folder or next to it (e.g. “\(analysis.project.name)_mix.wav”) to compare."))
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                } else {
                    table(cmp)
                    if cmp.references.isEmpty {
                        Text(L("リファレンスに手元の音声ファイルを追加すると、リファレンスとの近さも出ます。", "Add a local audio file as a reference to see how close each export is to it."))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    func table(_ c: AudioComparison) -> some View {
        ScrollView(.horizontal) {
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 6) {
                GridRow {
                    Text(L("書き出し（新しい順）", "Export (newest first)")).font(.caption.weight(.semibold))
                    ForEach(c.references, id: \.self) { r in Text(r.deletingPathExtension().lastPathComponent).font(.caption.weight(.semibold)).lineLimit(1).frame(maxWidth: 160, alignment: .leading) }
                    Text(L("ひとつ前の書き出しと", "vs previous export")).font(.caption.weight(.semibold))
                }
                ForEach(Array(c.exports.enumerated()), id: \.offset) { i, e in
                    GridRow {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(e.lastPathComponent).font(.callout).lineLimit(1)
                            Text(Fmt.relative((try? e.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate)).font(.caption2).foregroundStyle(.secondary)
                        }
                        ForEach(c.references.indices, id: \.self) { j in cell(c.cells[i][j], trend: i + 1 < c.exports.count ? delta(c.cells[i][j], c.cells[i + 1][j]) : nil) }
                        cell(c.previous[i], trend: nil)
                    }
                }
            }
        }
    }

    func delta(_ now: Double?, _ before: Double?) -> Double? { guard let now, let before else { return nil }; return now - before }

    func cell(_ v: Double?, trend: Double?) -> some View {
        HStack(spacing: 4) {
            if let v {
                let c = AudioCloseness(v)
                Text(Fmt.num(v, 2)).font(.callout.monospacedDigit())
                Text(c.label).font(.caption).foregroundStyle(c == .different ? Color.secondary : Theme.good)
                if let t = trend, abs(t) >= 0.01 {
                    Image(systemName: t > 0 ? "arrow.up.right" : "arrow.down.right").font(.caption)
                        .foregroundStyle(t > 0 ? Theme.good : Theme.warning)
                        .help(t > 0 ? L("前の書き出しより近づきました", "Closer than the previous export") : L("前の書き出しより離れました", "Farther than the previous export"))
                }
            } else {
                Text("—").foregroundStyle(.secondary)
            }
        }
    }
}
