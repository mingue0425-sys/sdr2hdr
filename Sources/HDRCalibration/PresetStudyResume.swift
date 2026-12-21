import Foundation
import HDRCore

/// Resuming `search`, `check` and `dark-gate` (`--resume`) from their `*.progress.jsonl` (`PresetStudyProgress`).
///
/// Each phase scores planned rows on Tune, then Validation, one split at a time. Every scored row is appended as
/// `row/<split>/<id>` (after its gates), and the split's exclusions as `excluded/<split>` once it is prepared. A
/// resumed split reads its recorded rows back and scores only the rest; a split whose planned rows are all recorded
/// is not prepared at all. Following the window-offsets phase, a split is recorded only when every window it lost was
/// an aligner rejection: any other failure (decode, IOSurface) may be transient, so the phase stops with the split
/// unrecorded and `--resume` prepares it again.
extension PresetStudy {
    /// One row a phase plans to score on a split.
    struct PlannedRow {
        var id: String
        var stage: String
        var parameters: CalibrationParameters
        var shape: PresetStudyShape?
    }

    /// A prepared split: the windows the preparation left out (pair ID -> reason), and a scorer valid until the
    /// split is released.
    struct PreparedSplit {
        var excluded: [String: String]
        var score: (PlannedRow) throws -> Row
    }

    static func excludedKey(split: String) -> String { "excluded/\(split)" }

    /// The planned rows of `split` not yet recorded in `progress`.
    static func pending(_ plan: [PlannedRow], progress: PresetStudyProgress, split: String) -> [PlannedRow] {
        plan.filter { !progress.contains(PresetStudyProgress.rowKey(split: split, id: $0.id)) }
    }

    /// Whether `split` must be prepared for `plan`: its exclusions are not recorded, or a planned row is not.
    static func splitNeedsPreparation(_ plan: [PlannedRow], progress: PresetStudyProgress, split: String) -> Bool {
        !progress.contains(excludedKey(split: split)) || !pending(plan, progress: progress, split: split).isEmpty
    }

    /// The preparation settings every phase's rows depend on (the window-offsets header's).
    static func preparationFingerprint() -> [String: String] {
        let configuration = preparationConfiguration()
        return [
            "searchSeed": String(configuration.searchSeed),
            "maxFramesPerScene": String(configuration.maxFramesPerScene),
            "referenceTargetPeakNits": String(configuration.referenceTargetPeakNits),
            "alignmentSearchThreshold": String(configuration.alignmentSearchThreshold),
        ]
    }

    /// `search.progress.jsonl`'s header: the manifest, the dark gate file, the table and colour forms, the anchor and
    /// beat presets, the v2 table record, the search settings and the preparation. `--resume` is not in it.
    static func searchProgressHeader(manifestSHA256: String, darkGateSHA256: String?, options: Options) -> PresetStudyProgress.Header {
        // In the selection's challenger order (every colour-step form `--colour-forms` takes is one), so the order
        // typed does not matter; any other form follows as given.
        let orderedForms: [HDRYouTubeTrimTable] = challengerOrder.filter { options.colourForms.contains($0) }
        let otherForms: [HDRYouTubeTrimTable] = options.colourForms.filter { !challengerOrder.contains($0) }
        let colourForms: String = (orderedForms + otherForms).map(\.studyName).joined(separator: ",")
        let settings: [String: String] = [
            "darkGateSHA256": darkGateSHA256 ?? "none",
            "trimTable": options.trimTable.studyName,
            "colourForms": colourForms,
            "anchor": options.anchor,
            "beat": options.beat ?? "none",
            "youtubeTrimLUTV2RecordSHA256": HDRColorMath.youtubeTrimLUTV2RecordSHA256,
            "searchGrid": String(options.searchGrid),
            "searchTrim": String(options.searchTrim),
            "globalCount": String(options.globalCount),
            "localCount": String(options.localCount),
            "localRounds": String(options.localRounds),
        ]
        let fingerprint = preparationFingerprint().merging(settings) { _, new in new }
        return PresetStudyProgress.Header(phase: "search", manifestSHA256: manifestSHA256, fingerprint: fingerprint)
    }

    /// `check.progress.jsonl`'s header: the manifest, the anchor, each candidate file's SHA-256 by label, the v2
    /// table record and the preparation.
    static func checkProgressHeader(manifestSHA256: String, anchor: String, candidateSHA256: [String: String]) -> PresetStudyProgress.Header {
        var fingerprint = preparationFingerprint()
        fingerprint["anchor"] = anchor
        fingerprint["youtubeTrimLUTV2RecordSHA256"] = HDRColorMath.youtubeTrimLUTV2RecordSHA256
        fingerprint["candidates"] = candidateSHA256.isEmpty ? "none" : candidateSHA256.keys.sorted().joined(separator: ",")
        for (label, sha) in candidateSHA256 { fingerprint["candidate.\(label)"] = sha }
        return PresetStudyProgress.Header(phase: "check", manifestSHA256: manifestSHA256, fingerprint: fingerprint)
    }

    /// `dark-gate.progress.jsonl`'s header: the manifest, the anchor and the preparation.
    static func darkGateProgressHeader(manifestSHA256: String, anchor: String) -> PresetStudyProgress.Header {
        var fingerprint = preparationFingerprint()
        fingerprint["anchor"] = anchor
        return PresetStudyProgress.Header(phase: "dark-gate", manifestSHA256: manifestSHA256, fingerprint: fingerprint)
    }

    /// One split's rows, stage after stage. `nextStage(index, rows)` gives stage `index`'s planned rows from the
    /// rows so far (nil: no more stages), so a later stage may depend on an earlier one (the form shortlists on the
    /// grid). Recorded rows are read back. When a planned row or the split's exclusions are not recorded, the split
    /// is prepared once: its exclusions must all be aligner rejections and equal any recorded ones (else it throws,
    /// leaving the split as it was), then each row not recorded is scored, passed through `finish` (the gates, given
    /// the split's rows so far) and appended before the next. `release` runs after a prepared split.
    ///
    /// Phases run their splits through this one after another, so a split's prepared windows are dropped before the
    /// next is prepared: a window keeps its frames in IOSurface-backed buffers, a process can create only 16,384, and
    /// Tune and Validation together do not fit (youtube-4k-v3: 183 windows; about 162 fit). `release` drops the
    /// engines' per-window evaluators, which keep those buffers alive through their processors (dark-gate run,
    /// 2026-11-15).
    static func runSplit(
        split: String, phase: String, progress: inout PresetStudyProgress,
        nextStage: (Int, [Row]) throws -> [PlannedRow]?,
        prepare: () async throws -> PreparedSplit,
        finish: ([Row], Row) -> Row,
        release: () -> Void,
        scored: (Row, [Row]) -> Void = { _, _ in }
    ) async throws -> (rows: [Row], excluded: [String: String]) {
        let excludedKey = excludedKey(split: split)
        if let excluded = try progress.decodedValue([String: String].self, key: excludedKey),
           let rows = try recordedRows(split: split, progress: progress, nextStage: nextStage) {
            log("\(phase): \(split) already recorded (\(rows.count) rows); not prepared")
            return (rows, excluded)
        }
        let prepared = try await prepare()
        let others = prepared.excluded.filter { !$0.value.hasPrefix("alignmentFailed") }
        guard others.isEmpty else {
            let list = others.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" }.joined(separator: "; ")
            throw CalibrationError.incompleteEvaluation(
                "\(phase): \(split) not scored; windows failed to prepare for a reason other than alignment (\(list))")
        }
        if let recorded = try progress.decodedValue([String: String].self, key: excludedKey) {
            guard Set(recorded.keys) == Set(prepared.excluded.keys) else {
                throw CalibrationError.incompleteEvaluation(
                    "\(phase): \(split) excluded \(prepared.excluded.keys.sorted()) now, but its recorded rows were scored " +
                        "with \(recorded.keys.sorted()) excluded; refusing to mix them")
            }
        } else {
            try progress.append(key: excludedKey, prepared.excluded)
        }
        var rows: [Row] = []
        var index = 0
        while let stage = try nextStage(index, rows) {
            for item in stage {
                let key = PresetStudyProgress.rowKey(split: split, id: item.id)
                if let row = try progress.decodedValue(Row.self, key: key) {
                    rows.append(row)
                    continue
                }
                let row = finish(rows, try prepared.score(item))
                try progress.append(key: key, row)
                rows.append(row)
                scored(row, rows)
            }
            index += 1
        }
        release()
        return (rows, prepared.excluded)
    }

    /// Every planned row of the split from `progress`, or nil when one is missing.
    private static func recordedRows(
        split: String, progress: PresetStudyProgress, nextStage: (Int, [Row]) throws -> [PlannedRow]?
    ) throws -> [Row]? {
        var rows: [Row] = []
        var index = 0
        while let stage = try nextStage(index, rows) {
            for item in stage {
                guard let row = try progress.decodedValue(Row.self, key: PresetStudyProgress.rowKey(split: split, id: item.id)) else {
                    return nil
                }
                rows.append(row)
            }
            index += 1
        }
        return rows
    }

    /// The split's windows in manifest order, less the excluded ones (the order `prepareTolerant` returns them in).
    static func scoredPairIDs(_ manifest: PresetStudyManifest, split: String, excluded: [String: String]) -> [String] {
        manifest.pairs.filter { $0.split == split && excluded[$0.id] == nil }.map(\.id)
    }

    /// Prepares one split of `manifest` with `prepareTolerant` and scores planned rows on it with `engines`.
    static func prepareSplit(
        _ repository: V2PreparedRepository, _ manifest: PresetStudyManifest, split: String, manifestURL: URL,
        engines: Engines
    ) async throws -> PreparedSplit {
        var excluded: [String: String] = [:]
        let prepared = try await prepareTolerant(repository, records(manifest, split: split, manifestURL: manifestURL),
                                                 excluded: &excluded)
        repository.releaseCache()
        let datasetSplit: DatasetSplit = split == "tune" ? .tune : .validation
        return PreparedSplit(excluded: excluded) { item in
            try evaluate(engines, prepared, item.parameters, id: item.id, stage: item.stage, split: datasetSplit, shape: item.shape)
        }
    }
}
