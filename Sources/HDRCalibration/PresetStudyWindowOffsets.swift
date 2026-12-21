import CoreMedia
import Foundation
import Metal

/// One Tune or Validation window's alignment as the study's own preparation
/// measures it: whether the aligner accepted it, its coarse offset, and the
/// first decoded HDR and SDR timestamps. `dataset/analysis/v10_pair_quality.py`
/// reads these (`load_offsets`, `sdr_seconds`) to fetch matching frames.
public struct WindowOffset: Codable, Equatable, Sendable {
    public var pairID: String
    public var video: String
    public var split: String
    public var accepted: Bool
    /// Why the window was not accepted (the preparation's error); nil when accepted.
    public var reason: String?
    public var coarseOffsetSeconds: Double?
    public var hdrFirstSeconds: Double?
    public var sdrFirstSeconds: Double?
    /// The manifest's `sdrMinusHDRStartSeconds`, reported beside the aligner's offset.
    public var manifestSDRMinusHDRStartSeconds: Double?

    /// SDR content time of the frame at HLG content time `hlg`:
    /// hlg + hdrFirst − coarseOffset − sdrFirst. Nil unless accepted.
    public func sdrContentSeconds(hlg: Double) -> Double? {
        guard accepted, let coarseOffsetSeconds, let hdrFirstSeconds, let sdrFirstSeconds else { return nil }
        return hlg + hdrFirstSeconds - coarseOffsetSeconds - sdrFirstSeconds
    }
}

public struct WindowOffsetsReport: Codable, Sendable {
    public var generatedAt: String
    public var manifest: String
    public var manifestSHA256: String
    public var windows: [WindowOffset]
}

extension PresetStudy {
    static let windowOffsetSplits = ["tune", "validation"]

    static func windowOffsetsProgressKey(split: String) -> String { "split/\(split)" }

    /// The progress header: the manifest and the preparation settings the offsets depend on.
    static func windowOffsetsHeader(manifestSHA256: String) -> PresetStudyProgress.Header {
        let configuration = preparationConfiguration()
        return PresetStudyProgress.Header(
            phase: "window-offsets", manifestSHA256: manifestSHA256,
            fingerprint: [
                "searchSeed": String(configuration.searchSeed),
                "maxFramesPerScene": String(configuration.maxFramesPerScene),
                "referenceTargetPeakNits": String(configuration.referenceTargetPeakNits),
                "alignmentSearchThreshold": String(configuration.alignmentSearchThreshold),
            ]
        )
    }

    /// `--phase window-offsets`: prepares Tune, then Validation (never Test),
    /// one split at a time, and records each window's offsets. Each prepared
    /// window is reduced to its `WindowOffset` inside the group that prepared
    /// it, before its decoded samples are released. A finished split is
    /// appended to `window-offsets.progress.jsonl`; with `resume` it is not
    /// prepared again. A split with a window that failed for a reason other
    /// than alignment is not recorded and the phase stops.
    static func windowOffsets(manifestURL: URL, output: URL, device: MTLDevice, resume: Bool) async throws {
        let manifest = try PresetStudyManifest.load(from: manifestURL)
        let pairByID = Dictionary(uniqueKeysWithValues: manifest.pairs.map { ($0.id, $0) })
        let configuration = preparationConfiguration()
        try await windowOffsets(manifestURL: manifestURL, output: output, resume: resume) { _, splitRecords in
            let repository = V2PreparedRepository(manifestURL: manifestURL, device: device, configuration: configuration)
            var excluded: [String: String] = [:]
            let measured = try await prepareInGroups(
                splitRecords, excluded: &excluded,
                prepare: { chunk in
                    try await repository.prepare(records: chunk).map { prepared in
                        windowOffset(prepared, pair: pairByID[prepared.record.id])
                    }
                },
                releaseCache: { repository.releaseCache() }
            )
            repository.releaseCache()
            return (measured, excluded)
        }
    }

    /// The phase with the preparation passed in as `measure` (one split's
    /// records -> measured windows and the excluded reasons), so tests run it
    /// without media.
    static func windowOffsets(
        manifestURL: URL, output: URL, resume: Bool,
        measure: (String, [PairRecord]) async throws -> (measured: [WindowOffset], excluded: [String: String])
    ) async throws {
        let manifest = try PresetStudyManifest.load(from: manifestURL)
        let manifestSHA256 = try ReproducibilityV2.sha256(url: manifestURL)
        var progress = try PresetStudyProgress(
            url: output.appendingPathComponent("window-offsets.progress.jsonl"),
            header: windowOffsetsHeader(manifestSHA256: manifestSHA256), resume: resume)
        var windows: [WindowOffset] = []
        log("window-offsets: prepare Tune, then Validation; Test is not read")
        for split in windowOffsetSplits {
            let key = windowOffsetsProgressKey(split: split)
            if let done = try progress.decodedValue([WindowOffset].self, key: key) {
                log("window-offsets: \(split) already recorded (\(done.filter(\.accepted).count) of \(done.count) accepted); skipped")
                windows += done
                continue
            }
            let (measured, excluded) = try await measure(split, records(manifest, split: split, manifestURL: manifestURL))
            let splitWindows = windowOffsets(
                manifest.pairs.filter { $0.split == split }, measured: measured, excluded: excluded)
            for window in splitWindows where !window.accepted {
                let kind = (window.reason ?? "").hasPrefix("alignmentFailed") ? "aligner rejected" : "NOT an alignment failure"
                log("window-offsets: \(window.pairID) not accepted (\(kind)): \(window.reason ?? "?")")
            }
            // Only aligner rejections are recorded as not accepted. Any other
            // failure (decode, IOSurface, a prepared window without first
            // timestamps) may be transient: the split stays unrecorded so
            // `--resume` prepares it again.
            let failed = splitWindows.filter { !$0.accepted && !($0.reason ?? "").hasPrefix("alignmentFailed") }
            guard failed.isEmpty else {
                let list = failed.map { "\($0.pairID): \($0.reason ?? "?")" }.joined(separator: "; ")
                throw CalibrationError.incompleteEvaluation(
                    "window-offsets: \(split) not recorded; windows failed for a reason other than alignment (\(list))")
            }
            try progress.append(key: key, splitWindows)
            log("window-offsets: \(split) \(splitWindows.filter(\.accepted).count) of \(splitWindows.count) accepted")
            windows += splitWindows
        }
        let report = WindowOffsetsReport(
            generatedAt: ISO8601DateFormatter().string(from: Date()), manifest: manifestURL.path,
            manifestSHA256: manifestSHA256, windows: windows
        )
        try write(report, to: output.appendingPathComponent("window-offsets.json"))
        log("window-offsets: wrote \(windows.count) windows")
    }

    /// One prepared window's offsets, read while its decoded samples are
    /// still held (`prepareTolerant` strips them). A window without finite
    /// first timestamps is not accepted: it could give no SDR time.
    static func windowOffset(_ prepared: PreparedPair, pair: PresetStudyManifest.Pair?) -> WindowOffset {
        let hdrFirst = prepared.hdrSequence.samples.first?.timestamp.seconds
        let sdrFirst = prepared.sdrSequence.samples.first?.timestamp.seconds
        let coarse = prepared.alignment.coarseOffsetSeconds
        var entry = WindowOffset(
            pairID: prepared.record.id, video: pair?.video ?? "", split: pair?.split ?? "", accepted: true, reason: nil,
            coarseOffsetSeconds: coarse, hdrFirstSeconds: hdrFirst, sdrFirstSeconds: sdrFirst,
            manifestSDRMinusHDRStartSeconds: pair?.sdrMinusHDRStartSeconds
        )
        if !(hdrFirst?.isFinite ?? false) || !(sdrFirst?.isFinite ?? false) || !coarse.isFinite {
            entry.accepted = false
            entry.reason = "no finite first HDR/SDR timestamp or coarse offset"
            entry.coarseOffsetSeconds = coarse.isFinite ? coarse : nil
            entry.hdrFirstSeconds = hdrFirst.flatMap { $0.isFinite ? $0 : nil }
            entry.sdrFirstSeconds = sdrFirst.flatMap { $0.isFinite ? $0 : nil }
        }
        return entry
    }

    /// The split's windows in manifest order: measured ones as measured,
    /// excluded ones not accepted with the preparation's reason.
    static func windowOffsets(
        _ pairs: [PresetStudyManifest.Pair], measured: [WindowOffset], excluded: [String: String]
    ) -> [WindowOffset] {
        let byID = Dictionary(measured.map { ($0.pairID, $0) }, uniquingKeysWith: { _, last in last })
        return pairs.map { pair in
            if let entry = byID[pair.id] { return entry }
            return WindowOffset(
                pairID: pair.id, video: pair.video, split: pair.split, accepted: false,
                reason: excluded[pair.id] ?? "not prepared", coarseOffsetSeconds: nil, hdrFirstSeconds: nil,
                sdrFirstSeconds: nil, manifestSDRMinusHDRStartSeconds: pair.sdrMinusHDRStartSeconds
            )
        }
    }
}
