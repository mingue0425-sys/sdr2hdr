import Foundation
import CoreMedia
import CoreVideo
import HDRCore
import Metal
import simd

// Public result types of the v4 correctness review. The review itself and its
// private JSON artifacts stay in CorrectnessReview.swift.
// Moved unchanged from CorrectnessReview.swift.

public struct V4StructuralPairCheck: Codable, Sendable {
    public let pairID: String
    public let split: DatasetSplit
    public let requested: Bool
    public let prepared: Bool
    public let matchedFrameCount: Int
    public let sceneCount: Int
    public let coveredSceneCount: Int
    public let requestedTemporalWindowCount: Int
    public let preparedTemporalWindowCount: Int
    public let validTemporalWindowCount: Int
    public let decodedTemporalFrameCount: Int
    public let temporalWindows: [V4TemporalWindowEvidence]
    public let missingSceneIDs: [String]
    public let error: String?

    public var evaluable: Bool {
        prepared && matchedFrameCount > 0 && sceneCount > 0 &&
            coveredSceneCount == sceneCount && validTemporalWindowCount > 0
    }

    public var temporalWindowCount: Int { validTemporalWindowCount }
    public var temporalFrameCount: Int { decodedTemporalFrameCount }
}

public struct V4TemporalWindowEvidence: Codable, Sendable, Equatable {
    public let sceneID: String
    public let requestedFrameCount: Int
    public let preparedSDRFrameCount: Int
    public let preparedHDRFrameCount: Int
    public let validContiguousFrameCount: Int
    public let startSeconds: Double
    public let error: String?
    public let targetFrameCount: Int
    public let minimumRequiredFrameCount: Int
    public let actualDecodedFrameCount: Int
    public let warmupFrameCount: Int
    public let measuredFrameCount: Int
    public let fullLength: Bool
    public let accepted: Bool
    public let acceptanceReason: String

    public init(
        sceneID: String,
        requestedFrameCount: Int,
        preparedSDRFrameCount: Int,
        preparedHDRFrameCount: Int,
        validContiguousFrameCount: Int,
        startSeconds: Double,
        error: String?,
        decision: V4TemporalWindowDecision? = nil
    ) {
        let resolved = decision ?? V4TemporalWindowPolicy.v5.decision(
            actualDecodedFrameCount: validContiguousFrameCount
        )
        self.sceneID = sceneID
        self.requestedFrameCount = requestedFrameCount
        self.preparedSDRFrameCount = preparedSDRFrameCount
        self.preparedHDRFrameCount = preparedHDRFrameCount
        self.validContiguousFrameCount = validContiguousFrameCount
        self.startSeconds = startSeconds
        self.error = error
        self.targetFrameCount = resolved.targetFrameCount
        self.minimumRequiredFrameCount = resolved.minimumRequiredFrameCount
        self.actualDecodedFrameCount = resolved.actualDecodedFrameCount
        self.warmupFrameCount = resolved.warmupFrameCount
        self.measuredFrameCount = resolved.measuredFrameCount
        self.fullLength = resolved.fullLength
        self.accepted = error == nil && resolved.accepted
        self.acceptanceReason = error == nil
            ? resolved.acceptanceReason.rawValue
            : (validContiguousFrameCount > 0 && !resolved.accepted
                ? V4TemporalWindowAcceptanceReason.rejectedBelowMinimum.rawValue
                : (error?.contains("aligned scene anchor") == true
                ? V4TemporalWindowAcceptanceReason.noAlignedAnchor.rawValue
                : V4TemporalWindowAcceptanceReason.decodeFailure.rawValue))
    }

    private enum CodingKeys: String, CodingKey {
        case sceneID, requestedFrameCount, preparedSDRFrameCount, preparedHDRFrameCount
        case validContiguousFrameCount, startSeconds, error
        case targetFrameCount, minimumRequiredFrameCount, actualDecodedFrameCount
        case warmupFrameCount, measuredFrameCount, fullLength, accepted, acceptanceReason
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        sceneID = try container.decode(String.self, forKey: .sceneID)
        requestedFrameCount = try container.decodeIfPresent(Int.self, forKey: .requestedFrameCount) ?? 16
        preparedSDRFrameCount = try container.decodeIfPresent(Int.self, forKey: .preparedSDRFrameCount) ?? 0
        preparedHDRFrameCount = try container.decodeIfPresent(Int.self, forKey: .preparedHDRFrameCount) ?? 0
        validContiguousFrameCount = try container.decodeIfPresent(Int.self, forKey: .validContiguousFrameCount) ?? 0
        startSeconds = try container.decodeIfPresent(Double.self, forKey: .startSeconds) ?? 0
        error = try container.decodeIfPresent(String.self, forKey: .error)
        let decision = V4TemporalWindowPolicy.v5.decision(actualDecodedFrameCount: validContiguousFrameCount)
        let target = try container.decodeIfPresent(Int.self, forKey: .targetFrameCount) ?? decision.targetFrameCount
        let minimum = try container.decodeIfPresent(Int.self, forKey: .minimumRequiredFrameCount) ?? decision.minimumRequiredFrameCount
        targetFrameCount = target
        minimumRequiredFrameCount = minimum
        let decodedCount = try container.decodeIfPresent(Int.self, forKey: .actualDecodedFrameCount) ?? validContiguousFrameCount
        actualDecodedFrameCount = decodedCount
        warmupFrameCount = try container.decodeIfPresent(Int.self, forKey: .warmupFrameCount) ?? decision.warmupFrameCount
        measuredFrameCount = try container.decodeIfPresent(Int.self, forKey: .measuredFrameCount) ?? decision.measuredFrameCount
        let encodedFullLength: Bool? = try container.decodeIfPresent(Bool.self, forKey: .fullLength)
        let encodedAccepted: Bool? = try container.decodeIfPresent(Bool.self, forKey: .accepted)
        fullLength = encodedFullLength ?? (decodedCount >= target)
        accepted = encodedAccepted ?? (error == nil && decodedCount >= minimum)
        acceptanceReason = try container.decodeIfPresent(String.self, forKey: .acceptanceReason) ??
            (error == nil
                ? (accepted ? (fullLength ? V4TemporalWindowAcceptanceReason.fullTargetLength.rawValue : V4TemporalWindowAcceptanceReason.validShortWindowAboveMinimum.rawValue) : V4TemporalWindowAcceptanceReason.rejectedBelowMinimum.rawValue)
                : (decodedCount > 0 && !accepted
                    ? V4TemporalWindowAcceptanceReason.rejectedBelowMinimum.rawValue
                    : V4TemporalWindowAcceptanceReason.decodeFailure.rawValue))
    }
}

public struct V4StructuralSplitCheck: Codable, Sendable {
    public let split: DatasetSplit
    public let requestedPairIDs: [String]
    public let evaluatedPairIDs: [String]
    public let requestedVideoCount: Int
    public let evaluatedVideoCount: Int
    public let complete: Bool
    public let pairs: [V4StructuralPairCheck]
}

public struct V4CorrectnessEvidence: Codable, Sendable, Equatable {
    public let summary: String
    public let numerical: [String: Double]
    public let counts: [String: Int]
    public let booleans: [String: Bool]

    public init(
        summary: String,
        numerical: [String: Double] = [:],
        counts: [String: Int] = [:],
        booleans: [String: Bool] = [:]
    ) {
        self.summary = summary
        self.numerical = numerical
        self.counts = counts
        self.booleans = booleans
    }
}

public struct V4CorrectnessCheck: Codable, Sendable {
    public let id: String
    public let required: Bool
    public let executed: Bool
    public let status: String
    public let evidence: V4CorrectnessEvidence

    public init(
        id: String,
        required: Bool = true,
        executed: Bool = true,
        status: String,
        evidence: V4CorrectnessEvidence
    ) {
        self.id = id
        self.required = required
        self.executed = executed
        self.status = status
        self.evidence = evidence
    }

    /// Source compatibility for existing checks while making execution state
    /// explicit in the encoded artifact.
    public init(id: String, status: String, evidence: String) {
        self.init(
            id: id,
            required: true,
            executed: status != "NOT_RUN" && status != "NOT_MEASURED" && status != "SKIPPED",
            status: status,
            evidence: V4CorrectnessEvidence(summary: evidence)
        )
    }

    public init(id: String, required: Bool = true, executed: Bool, status: String, evidence: String) {
        self.init(
            id: id, required: required, executed: executed, status: status,
            evidence: V4CorrectnessEvidence(summary: evidence)
        )
    }

    private enum CodingKeys: String, CodingKey {
        case id, required, executed, status, evidence
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        status = try container.decode(String.self, forKey: .status)
        required = try container.decodeIfPresent(Bool.self, forKey: .required) ?? true
        executed = try container.decodeIfPresent(Bool.self, forKey: .executed) ??
            (status != "NOT_RUN" && status != "NOT_MEASURED" && status != "SKIPPED")
        if let object = try? container.decode(V4CorrectnessEvidence.self, forKey: .evidence) {
            evidence = object
        } else {
            let summary = (try? container.decode(String.self, forKey: .evidence)) ?? "missing evidence"
            evidence = V4CorrectnessEvidence(summary: summary)
        }
    }
}

public struct V4CorrectnessReviewReport: Codable, Sendable {
    public let version: String
    public let generatedAt: String
    public let manifestPath: String
    public let manifestHash: String
    public let datasetLockHash: String
    public let auditArtifactHash: String
    public let tune: V4StructuralSplitCheck
    public let validation: V4StructuralSplitCheck
    public let virginFrozenObjectiveEvaluated: Bool
    public let checks: [V4CorrectnessCheck]
    public let verdict: String
}
