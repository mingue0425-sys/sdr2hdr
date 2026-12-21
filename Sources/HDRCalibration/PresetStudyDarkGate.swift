import Foundation
import Metal

/// calibrated-v8-youtube's dark gate
/// (docs/superpowers/specs/2026-11-15-calibrated-v8-youtube-design.md).
extension PresetStudy {
    public struct PairDarkMetrics: Codable, Sendable, Equatable {
        public var darkSlopeLoss: Double?
        public var darkSlopeScoredShare: Double
        public var blackCrushRatio: Double

        public init(darkSlopeLoss: Double?, darkSlopeScoredShare: Double, blackCrushRatio: Double) {
            self.darkSlopeLoss = darkSlopeLoss
            self.darkSlopeScoredShare = darkSlopeScoredShare
            self.blackCrushRatio = blackCrushRatio
        }
    }

    /// v6's pooled dark slope loss per split, frozen before the search.
    public struct DarkGate: Codable, Sendable {
        public var manifestSHA256: String
        public var anchor: String
        public var tuneLoss: Double
        public var validationLoss: Double
        public var multiplier = 1.05
        public var offset = 0.005
        /// No scored window may have more black crush than this (the
        /// candidate-independent `BLACK_CRUSH` flag).
        public var crushBackstop = 0.05

        public init(manifestSHA256: String, anchor: String, tuneLoss: Double, validationLoss: Double) {
            self.manifestSHA256 = manifestSHA256
            self.anchor = anchor
            self.tuneLoss = tuneLoss
            self.validationLoss = validationLoss
        }

        public func limit(split: String) -> Double {
            (split == "tune" ? tuneLoss : validationLoss) * multiplier + offset
        }
    }

    public struct DarkMetricValidation: Codable, Sendable {
        public var tuneCoverage: Double
        public var anchorLoss: Double?
        public var anchorSlope: Double?
        public var anchorClipSlope: Double?
        public var plainDecodeLoss: Double?
        public var plainDecodeSlope: Double?
        /// Reported, not gated: at or above 1, the tone trim (which steepens
        /// the dark end) could only fail the gate.
        public var anchorSlopeAtLeastOne: Bool
        public var passed: Bool
        public var reasons: [String]
    }

    static let darkCoverageMinimum = 0.70
    static let darkClipSlopeMaximumRatio = 0.75

    /// Checks on no candidate: the metric has a value in at least 70% of Tune
    /// windows, and clipping v6's output at its own band median lowers v6's
    /// pooled signed slope by at least a quarter.
    static func validateDarkMetric(anchorTune: Row, plainTune: Row) -> DarkMetricValidation {
        let windows = anchorTune.pairDarkMetrics ?? [:]
        let coverage = windows.isEmpty ? 0 : Double(windows.values.filter { $0.darkSlopeScoredShare > 0 }.count) / Double(windows.count)
        let slope = anchorTune.metrics.darkSlope()
        let clip = anchorTune.metrics.darkSlope(.clip)
        var reasons: [String] = []
        if coverage < darkCoverageMinimum {
            reasons.append(String(format: "coverage %.3f below %.2f", coverage, darkCoverageMinimum))
        }
        if let slope, let clip {
            if clip > darkClipSlopeMaximumRatio * slope {
                reasons.append(String(format: "clip lowers the slope only to %.4f of %.4f (needs at most %.2f×)", clip, slope,
                                      darkClipSlopeMaximumRatio))
            }
        } else {
            reasons.append("no dark slope value for the anchor")
        }
        return DarkMetricValidation(
            tuneCoverage: coverage, anchorLoss: anchorTune.metrics.darkSlopeLoss, anchorSlope: slope, anchorClipSlope: clip,
            plainDecodeLoss: plainTune.metrics.darkSlopeLoss, plainDecodeSlope: plainTune.metrics.darkSlope(),
            anchorSlopeAtLeastOne: (slope ?? 0) >= 1, passed: reasons.isEmpty, reasons: reasons
        )
    }

    /// The frozen gate; refuses a gate written for another manifest.
    static func loadDarkGate(_ url: URL, manifestURL: URL) throws -> DarkGate {
        let gate = try JSONDecoder().decode(DarkGate.self, from: Data(contentsOf: url))
        let hash = try ReproducibilityV2.sha256(url: manifestURL)
        guard gate.manifestSHA256 == hash else {
            throw CalibrationError.invalidManifest(
                "dark gate \(url.path) was written for manifest \(gate.manifestSHA256), not \(hash)")
        }
        return gate
    }

    /// Validates the metric on the anchor and the plain decode (Tune), and
    /// writes the anchor's per-split losses as the gate when it passes. Each
    /// split's rows are recorded in `dark-gate.progress.jsonl` (`--resume`);
    /// a split that lost a window for a reason other than alignment is not
    /// recorded and the phase stops.
    static func darkGate(manifestURL: URL, output: URL, device: MTLDevice, anchor anchorName: String, resume: Bool = false) async throws {
        let manifest = try PresetStudyManifest.load(from: manifestURL)
        let (anchorID, anchor) = try anchorRow(anchorName)
        let manifestSHA256 = try ReproducibilityV2.sha256(url: manifestURL)
        var progress = try PresetStudyProgress(
            url: output.appendingPathComponent("dark-gate.progress.jsonl"),
            header: darkGateProgressHeader(manifestSHA256: manifestSHA256, anchor: anchorName), resume: resume)
        let repository = V2PreparedRepository(manifestURL: manifestURL, device: device, configuration: preparationConfiguration())
        log("dark-gate: prepare Tune, then Validation; Test is not read")
        let engines = makeEngines(device: device, manifest: manifest)
        let anchorParameters = anchor.parameters(paperWhiteNits: scoringPaperWhiteNits, decode: decode)
        var anchorRows: [String: Row] = [:]
        var plainTuneRow: Row?
        for split in ["tune", "validation"] {
            var plan = [PlannedRow(id: anchorID, stage: "dark-gate", parameters: anchorParameters, shape: anchor)]
            if split == "tune" {
                plan.append(PlannedRow(id: "decode-at-reference-white", stage: "dark-gate", parameters: declaredParameters(), shape: nil))
            }
            let rows = try await runSplit(
                split: split, phase: "dark-gate", progress: &progress, nextStage: { index, _ in index == 0 ? plan : nil },
                prepare: { try await prepareSplit(repository, manifest, split: split, manifestURL: manifestURL, engines: engines) },
                finish: { $1 }, release: engines.releaseEvaluators
            ).rows
            anchorRows[split] = rows.first { $0.id == anchorID }
            if split == "tune" { plainTuneRow = rows.first { $0.id == "decode-at-reference-white" } }
        }
        let anchorTune = anchorRows["tune"]!, anchorValidation = anchorRows["validation"]!, plainTune = plainTuneRow!
        try write([anchorTune, anchorValidation, plainTune], to: output.appendingPathComponent("dark-gate-rows.json"))
        let result = validateDarkMetric(anchorTune: anchorTune, plainTune: plainTune)
        try write(result, to: output.appendingPathComponent("dark-metric-validation.json"))
        log(String(format: "dark metric: coverage %.3f, %@ slope %.4f (clip %.4f), loss %.4f; plain decode slope %.4f loss %.4f",
                   result.tuneCoverage, anchorID, result.anchorSlope ?? .nan, result.anchorClipSlope ?? .nan,
                   result.anchorLoss ?? .nan, result.plainDecodeSlope ?? .nan, result.plainDecodeLoss ?? .nan))
        if result.anchorSlopeAtLeastOne {
            log("NOTE: \(anchorID)'s dark slope is at or above 1; a tone trim that steepens the dark end can only fail this gate")
        }
        guard result.passed else {
            throw CalibrationError.incompleteEvaluation("dark metric failed validation: " + result.reasons.joined(separator: "; "))
        }
        guard let tuneLoss = anchorTune.metrics.darkSlopeLoss, let validationLoss = anchorValidation.metrics.darkSlopeLoss else {
            throw CalibrationError.incompleteEvaluation("dark metric failed validation: no anchor loss on a split")
        }
        let gate = DarkGate(manifestSHA256: manifestSHA256, anchor: anchorName,
                            tuneLoss: tuneLoss, validationLoss: validationLoss)
        try write(gate, to: output.appendingPathComponent("dark-gate.json"))
        log(String(format: "dark gate written: Tune limit %.5f, Validation limit %.5f", gate.limit(split: "tune"), gate.limit(split: "validation")))
    }
}
