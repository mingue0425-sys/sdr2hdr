import CoreVideo
import CryptoKit
import Foundation
import HDRCore
import Metal

// v4 promotion gates: verdicts, thresholds, gate results and the runtime gate.
// Moved unchanged from V4Calibration.swift.

public enum CalibrationV4Verdict: String, Codable, Sendable {
    case promote = "PROMOTE_CALIBRATED_V4"
    case keepV2 = "KEEP_CALIBRATED_V2"
    case relativeShadowInsufficient = "RELATIVE_SHADOW_MODEL_INSUFFICIENT"
    case validationFail = "VALIDATION_FAIL"
    case transferGeneralizationFail = "TRANSFER_GENERALIZATION_FAIL"
    case virginFrozenFail = "VIRGIN_FROZEN_FAIL"
    case shadowGeneralizationFail = "SHADOW_GENERALIZATION_FAIL"
    case runtimeRegression = "RUNTIME_REGRESSION"
    case identifiabilityFail = "IDENTIFIABILITY_FAIL"
    case incompleteEvaluation = "INCOMPLETE_EVALUATION"
}

public struct V4RuntimeThresholds: Codable, Sendable {
    public var width: Int = 1_920
    public var height: Int = 1_080
    public var warmupFrames: Int = 30
    public var measuredFrames: Int = 300
    public var gpuP50RelativeTolerance: Double = 0.08
    public var gpuP95RelativeTolerance: Double = 0.10
    public var cpuP95RelativeTolerance: Double = 0.15
    public var absoluteToleranceMilliseconds: Double = 0.10

    public var isValid: Bool {
        width > 0 && height > 0 && warmupFrames >= 0 && measuredFrames > 0 &&
            gpuP50RelativeTolerance.isFinite && gpuP50RelativeTolerance >= 0 &&
            gpuP95RelativeTolerance.isFinite && gpuP95RelativeTolerance >= 0 &&
            cpuP95RelativeTolerance.isFinite && cpuP95RelativeTolerance >= 0 &&
            absoluteToleranceMilliseconds.isFinite && absoluteToleranceMilliseconds >= 0
    }

    public init() {}
}

public struct V4SafetyThresholds: Codable, Sendable {
    public var shadowErrorTolerance: Double = 0.01
    public var shadowLiftTolerance: Double = 0.005
    public var temporalFlickerRelativeTolerance: Double = 0.05
    public var temporalFlickerAbsoluteTolerance: Double = 0.002
    public var highlightRelativeTolerance: Double = 0.05
    public var midtoneRelativeTolerance: Double = 0.05
    public var hueRelativeTolerance: Double = 0.05
    public var catastrophicSceneRegression: Double = 0.20
    public var frozenMinimumImprovement: Double = 0.05
    public var frozenPerVideoRegressionTolerance: Double = 0.02
    public var zeroTolerance: Double = 0.000001
    public var runtime: V4RuntimeThresholds? = V4RuntimeThresholds()
    /// nil = historical absolute gate (blackCrushRatio <= zeroTolerance).
    /// `blackCrushIntroducedOverV2`: crush beyond the V2 baseline's on the same
    /// pixels must stay <= zeroTolerance. Crush already present in the SDR
    /// grade (code black where the HDR master has detail) is produced by every
    /// mapping and is not attributable to a candidate.
    public var blackCrushPolicy: String? = V4SafetyThresholds.blackCrushIntroducedOverV2

    public static let blackCrushIntroducedOverV2 = "black-crush-introduced-over-v2-v1"

    public var runtimeThresholds: V4RuntimeThresholds { runtime ?? V4RuntimeThresholds() }

    /// Unknown policies fail closed.
    public func blackCrushFails(candidate: Double, baseline: Double) -> Bool {
        switch blackCrushPolicy {
        case nil: return candidate > zeroTolerance
        case Self.blackCrushIntroducedOverV2?: return candidate > baseline + zeroTolerance
        default: return true
        }
    }

    public init() {}
}

public enum V4GateStatus: String, Codable, Sendable {
    case pass = "PASS"
    case fail = "FAIL"
    case notMeasured = "NOT_MEASURED"
}

public enum V4PromotionMath {
    /// Internal promotion values are ratios: 0.05 means 5 percent.
    public static func improvementRatio(baseline: Double, candidate: Double) -> Double {
        guard baseline.isFinite, candidate.isFinite, baseline > 0 else { return -.infinity }
        return (baseline - candidate) / baseline
    }

    public static func improvementPercent(baseline: Double, candidate: Double) -> Double {
        improvementRatio(baseline: baseline, candidate: candidate) * 100
    }

    public static func passesMinimumImprovement(baseline: Double, candidate: Double, minimumRatio: Double) -> Bool {
        improvementRatio(baseline: baseline, candidate: candidate) >= minimumRatio
    }
}

public struct V4PromotionGateResult: Codable, Sendable {
    public var completeness: V4GateStatus
    public var datasetIntegrity: V4GateStatus
    public var identifiability: V4GateStatus
    public var relativeShadow: V4GateStatus
    public var overall: V4GateStatus
    public var shadow: V4GateStatus
    public var temporal: V4GateStatus
    public var transfer: V4GateStatus
    public var family: V4GateStatus
    public var runtime: V4GateStatus
    public var frozen: V4GateStatus
    public var hardSafety: V4GateStatus

    public init(
        completeness: V4GateStatus = .notMeasured,
        datasetIntegrity: V4GateStatus = .notMeasured,
        identifiability: V4GateStatus = .notMeasured,
        relativeShadow: V4GateStatus = .notMeasured,
        overall: V4GateStatus = .notMeasured,
        shadow: V4GateStatus = .notMeasured,
        temporal: V4GateStatus = .notMeasured,
        transfer: V4GateStatus = .notMeasured,
        family: V4GateStatus = .notMeasured,
        runtime: V4GateStatus = .notMeasured,
        frozen: V4GateStatus = .notMeasured,
        hardSafety: V4GateStatus = .notMeasured
    ) {
        self.completeness = completeness
        self.datasetIntegrity = datasetIntegrity
        self.identifiability = identifiability
        self.relativeShadow = relativeShadow
        self.overall = overall
        self.shadow = shadow
        self.temporal = temporal
        self.transfer = transfer
        self.family = family
        self.runtime = runtime
        self.frozen = frozen
        self.hardSafety = hardSafety
    }
}

public enum V4FrozenStatus: String, Codable, Sendable {
    case notOpened = "NOT_OPENED"
    case openedAndEvaluated = "OPENED_AND_EVALUATED"
    case notEvaluatedDuePrecondition = "NOT_EVALUATED_DUE_PRECONDITION"
}

public struct V4PreFrozenGateResult: Codable, Sendable {
    public var datasetIntegrity: V4GateStatus
    public var identifiability: V4GateStatus
    public var validationOverall: V4GateStatus
    public var validationShadow: V4GateStatus
    public var validationTemporal: V4GateStatus
    public var transferCoverage: V4GateStatus
    /// Minimum Virgin Frozen pair-count gate. Kept separate from family
    /// diversity so a 2-family/2-pair holdout reports family=PASS while still
    /// remaining ineligible to open Frozen until the preregistered count is met.
    public var pairCoverage: V4GateStatus
    public var familyCoverage: V4GateStatus
    public var runtime: V4GateStatus
    /// Leave-one-family-out readiness under a preregistered decision
    /// protocol. `nil` when the run uses the historical selection.
    public var leaveOneFamilyOut: V4GateStatus?

    public init(
        datasetIntegrity: V4GateStatus = .notMeasured,
        identifiability: V4GateStatus = .notMeasured,
        validationOverall: V4GateStatus = .notMeasured,
        validationShadow: V4GateStatus = .notMeasured,
        validationTemporal: V4GateStatus = .notMeasured,
        transferCoverage: V4GateStatus = .notMeasured,
        pairCoverage: V4GateStatus = .notMeasured,
        familyCoverage: V4GateStatus = .notMeasured,
        runtime: V4GateStatus = .notMeasured,
        leaveOneFamilyOut: V4GateStatus? = nil
    ) {
        self.leaveOneFamilyOut = leaveOneFamilyOut
        self.datasetIntegrity = datasetIntegrity
        self.identifiability = identifiability
        self.validationOverall = validationOverall
        self.validationShadow = validationShadow
        self.validationTemporal = validationTemporal
        self.transferCoverage = transferCoverage
        self.pairCoverage = pairCoverage
        self.familyCoverage = familyCoverage
        self.runtime = runtime
    }

    private enum CodingKeys: String, CodingKey {
        case datasetIntegrity, identifiability, validationOverall, validationShadow, validationTemporal
        case transferCoverage, pairCoverage, familyCoverage, runtime, leaveOneFamilyOut
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        datasetIntegrity = try container.decode(V4GateStatus.self, forKey: .datasetIntegrity)
        identifiability = try container.decode(V4GateStatus.self, forKey: .identifiability)
        validationOverall = try container.decode(V4GateStatus.self, forKey: .validationOverall)
        validationShadow = try container.decode(V4GateStatus.self, forKey: .validationShadow)
        validationTemporal = try container.decode(V4GateStatus.self, forKey: .validationTemporal)
        transferCoverage = try container.decode(V4GateStatus.self, forKey: .transferCoverage)
        // Older pre-v5 artifacts predate the independent pair-count gate.
        // Decode them fail-closed rather than treating family coverage as a
        // proxy for pair-count completeness.
        pairCoverage = try container.decodeIfPresent(V4GateStatus.self, forKey: .pairCoverage) ?? .notMeasured
        familyCoverage = try container.decode(V4GateStatus.self, forKey: .familyCoverage)
        runtime = try container.decode(V4GateStatus.self, forKey: .runtime)
        leaveOneFamilyOut = try container.decodeIfPresent(V4GateStatus.self, forKey: .leaveOneFamilyOut)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(datasetIntegrity, forKey: .datasetIntegrity)
        try container.encode(identifiability, forKey: .identifiability)
        try container.encode(validationOverall, forKey: .validationOverall)
        try container.encode(validationShadow, forKey: .validationShadow)
        try container.encode(validationTemporal, forKey: .validationTemporal)
        try container.encode(transferCoverage, forKey: .transferCoverage)
        try container.encode(pairCoverage, forKey: .pairCoverage)
        try container.encode(familyCoverage, forKey: .familyCoverage)
        try container.encode(runtime, forKey: .runtime)
        try container.encodeIfPresent(leaveOneFamilyOut, forKey: .leaveOneFamilyOut)
    }

    public var coverageReady: Bool {
        transferCoverage == .pass &&
        pairCoverage == .pass &&
        familyCoverage == .pass
    }

    public var failures: [String] {
        [
            ("datasetIntegrity", datasetIntegrity),
            ("identifiability", identifiability),
            ("validationOverall", validationOverall),
            ("validationShadow", validationShadow),
            ("validationTemporal", validationTemporal),
            ("transferCoverage", transferCoverage),
            ("pairCoverage", pairCoverage),
            ("familyCoverage", familyCoverage),
            ("runtime", runtime)
        ].compactMap { name, status in
            status == .pass ? nil : "\(name)=\(status.rawValue)"
        } + (leaveOneFamilyOut.map { $0 == .pass ? [] : ["leaveOneFamilyOut=\($0.rawValue)"] } ?? [])
    }

    public var canOpenVirginFrozen: Bool { failures.isEmpty }
}

public enum V4PromotionGateMachine {
    public static func verdict(_ gates: V4PromotionGateResult) -> CalibrationV4Verdict {
        // Hard-safety and frozen-holdout failures are more informative than a
        // runtime failure and must never be masked by an unmeasured runtime.
        if gates.hardSafety == .fail { return .keepV2 }
        if gates.completeness == .fail || gates.datasetIntegrity == .fail { return .validationFail }
        if gates.identifiability == .fail { return .identifiabilityFail }
        if gates.relativeShadow == .fail { return .relativeShadowInsufficient }
        if gates.overall == .fail { return .validationFail }
        if gates.shadow == .fail { return .shadowGeneralizationFail }
        if gates.temporal == .fail { return .validationFail }
        if gates.transfer == .fail { return .transferGeneralizationFail }
        if gates.family == .fail { return .validationFail }
        if gates.frozen == .fail { return .virginFrozenFail }
        if gates.runtime == .fail { return .runtimeRegression }

        let statuses = [
            gates.completeness, gates.datasetIntegrity, gates.identifiability,
            gates.relativeShadow, gates.overall, gates.shadow, gates.temporal,
            gates.transfer, gates.family, gates.runtime, gates.frozen, gates.hardSafety
        ]
        if statuses.contains(.notMeasured) { return .incompleteEvaluation }
        return .promote
    }
}

public struct V4RuntimeMeasurement: Codable, Sendable {
    public var gpuP50Milliseconds: Double
    public var gpuP95Milliseconds: Double
    public var gpuP99Milliseconds: Double
    public var cpuSubmissionP50Milliseconds: Double
    public var cpuSubmissionP95Milliseconds: Double
    public var cpuSubmissionP99Milliseconds: Double

    public init(
        gpuP50Milliseconds: Double,
        gpuP95Milliseconds: Double,
        gpuP99Milliseconds: Double,
        cpuSubmissionP50Milliseconds: Double,
        cpuSubmissionP95Milliseconds: Double,
        cpuSubmissionP99Milliseconds: Double
    ) {
        self.gpuP50Milliseconds = gpuP50Milliseconds
        self.gpuP95Milliseconds = gpuP95Milliseconds
        self.gpuP99Milliseconds = gpuP99Milliseconds
        self.cpuSubmissionP50Milliseconds = cpuSubmissionP50Milliseconds
        self.cpuSubmissionP95Milliseconds = cpuSubmissionP95Milliseconds
        self.cpuSubmissionP99Milliseconds = cpuSubmissionP99Milliseconds
    }

    public var isValid: Bool {
        let finite = [gpuP50Milliseconds, gpuP95Milliseconds, gpuP99Milliseconds,
                      cpuSubmissionP50Milliseconds, cpuSubmissionP95Milliseconds,
                      cpuSubmissionP99Milliseconds].allSatisfy { $0.isFinite }
        return finite &&
            gpuP50Milliseconds > 0 && gpuP50Milliseconds <= gpuP95Milliseconds && gpuP95Milliseconds <= gpuP99Milliseconds &&
            cpuSubmissionP50Milliseconds >= 0 && cpuSubmissionP50Milliseconds <= cpuSubmissionP95Milliseconds &&
            cpuSubmissionP95Milliseconds <= cpuSubmissionP99Milliseconds
    }
}

public struct V4RuntimeBenchmarkResult: Codable, Sendable {
    public var status: V4GateStatus
    public var deviceName: String
    public var width: Int
    public var height: Int
    public var warmupFrames: Int
    public var measuredFrames: Int
    public var thresholds: V4RuntimeThresholds
    public var baseline: V4RuntimeMeasurement?
    public var candidate: V4RuntimeMeasurement?
    public var reasons: [String]

    public init(
        status: V4GateStatus,
        deviceName: String,
        width: Int,
        height: Int,
        warmupFrames: Int,
        measuredFrames: Int,
        thresholds: V4RuntimeThresholds,
        baseline: V4RuntimeMeasurement?,
        candidate: V4RuntimeMeasurement?,
        reasons: [String]
    ) {
        self.status = status
        self.deviceName = deviceName
        self.width = width
        self.height = height
        self.warmupFrames = warmupFrames
        self.measuredFrames = measuredFrames
        self.thresholds = thresholds
        self.baseline = baseline
        self.candidate = candidate
        self.reasons = reasons
    }
}

public enum V4RuntimeGate {
    public static func status(
        baseline: V4RuntimeMeasurement,
        candidate: V4RuntimeMeasurement,
        thresholds: V4RuntimeThresholds
    ) -> (V4GateStatus, [String]) {
        guard baseline.isValid, candidate.isValid, thresholds.isValid else {
            return (.notMeasured, ["runtime measurement or benchmark configuration is invalid"])
        }
        func allowed(_ baselineValue: Double, _ relative: Double) -> Double {
            baselineValue * (1 + relative) + thresholds.absoluteToleranceMilliseconds
        }
        var reasons: [String] = []
        if candidate.gpuP50Milliseconds > allowed(baseline.gpuP50Milliseconds, thresholds.gpuP50RelativeTolerance) {
            reasons.append(String(format: "GPU p50 regression: V2 %.3f ms, V4 %.3f ms", baseline.gpuP50Milliseconds, candidate.gpuP50Milliseconds))
        }
        if candidate.gpuP95Milliseconds > allowed(baseline.gpuP95Milliseconds, thresholds.gpuP95RelativeTolerance) {
            reasons.append(String(format: "GPU p95 regression: V2 %.3f ms, V4 %.3f ms", baseline.gpuP95Milliseconds, candidate.gpuP95Milliseconds))
        }
        if candidate.cpuSubmissionP95Milliseconds > allowed(baseline.cpuSubmissionP95Milliseconds, thresholds.cpuP95RelativeTolerance) {
            reasons.append(String(format: "CPU submission p95 regression: V2 %.3f ms, V4 %.3f ms", baseline.cpuSubmissionP95Milliseconds, candidate.cpuSubmissionP95Milliseconds))
        }
        if reasons.isEmpty {
            reasons.append(String(format: "runtime within tolerance: GPU p50 %.3f→%.3f ms, GPU p95 %.3f→%.3f ms, CPU p95 %.3f→%.3f ms", baseline.gpuP50Milliseconds, candidate.gpuP50Milliseconds, baseline.gpuP95Milliseconds, candidate.gpuP95Milliseconds, baseline.cpuSubmissionP95Milliseconds, candidate.cpuSubmissionP95Milliseconds))
            return (.pass, reasons)
        }
        return (.fail, reasons)
    }
}
