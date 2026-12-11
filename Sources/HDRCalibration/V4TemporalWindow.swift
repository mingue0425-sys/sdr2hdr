import Foundation

// Temporal window policy: how many decoded frames a pair needs and why a
// window is accepted or rejected. Moved unchanged from V5Preflight.swift.

/// The temporal-window contract is fixed before any V5 search.  A window may
/// be shorter than the target only when it has at least the preregistered
/// minimum paired frames; zero-frame and below-minimum windows are rejected.
public enum V4TemporalWindowAcceptanceReason: String, Codable, Sendable {
    case fullTargetLength = "FULL_TARGET_LENGTH"
    case validShortWindowAboveMinimum = "VALID_SHORT_WINDOW_ABOVE_MINIMUM"
    case rejectedBelowMinimum = "REJECTED_BELOW_MINIMUM"
    case decodeFailure = "DECODE_FAILURE"
    case noAlignedAnchor = "NO_ALIGNED_ANCHOR"
}

public struct V4TemporalWindowDecision: Codable, Sendable, Equatable, Hashable {
    public let targetFrameCount: Int
    public let minimumRequiredFrameCount: Int
    public let actualDecodedFrameCount: Int
    public let warmupFrameCount: Int
    public let measuredFrameCount: Int
    public let fullLength: Bool
    public let accepted: Bool
    public let acceptanceReason: V4TemporalWindowAcceptanceReason

    public init(
        targetFrameCount: Int,
        minimumRequiredFrameCount: Int,
        actualDecodedFrameCount: Int,
        warmupFrameCount: Int,
        measuredFrameCount: Int,
        fullLength: Bool,
        accepted: Bool,
        acceptanceReason: V4TemporalWindowAcceptanceReason
    ) {
        self.targetFrameCount = targetFrameCount
        self.minimumRequiredFrameCount = minimumRequiredFrameCount
        self.actualDecodedFrameCount = actualDecodedFrameCount
        self.warmupFrameCount = warmupFrameCount
        self.measuredFrameCount = measuredFrameCount
        self.fullLength = fullLength
        self.accepted = accepted
        self.acceptanceReason = acceptanceReason
    }
}

public struct V4TemporalWindowPolicy: Codable, Sendable, Equatable {
    public let targetFrameCount: Int
    public let minimumRequiredFrameCount: Int
    public let warmupFrameCount: Int
    /// Windows are equally weighted at the scene/window level.  Frames only
    /// contribute within their own window, so a 16-frame window cannot drown
    /// out an 11-frame window merely by having more samples.
    public let weightingPolicy: String

    public init(
        targetFrameCount: Int = 16,
        minimumRequiredFrameCount: Int = 8,
        warmupFrameCount: Int = 1,
        weightingPolicy: String = "EQUAL_SCENE_WINDOW_WEIGHT;FRAMES_WITHIN_WINDOW_ONLY"
    ) {
        self.targetFrameCount = targetFrameCount
        self.minimumRequiredFrameCount = minimumRequiredFrameCount
        self.warmupFrameCount = warmupFrameCount
        self.weightingPolicy = weightingPolicy
        precondition(targetFrameCount > 0)
        precondition(minimumRequiredFrameCount > 0 && minimumRequiredFrameCount <= targetFrameCount)
        precondition(warmupFrameCount >= 0 && warmupFrameCount < targetFrameCount)
    }

    public static let v5 = V4TemporalWindowPolicy()

    public func decision(actualDecodedFrameCount: Int) -> V4TemporalWindowDecision {
        let actual = max(actualDecodedFrameCount, 0)
        let full = actual >= targetFrameCount
        let accepted = actual >= minimumRequiredFrameCount
        let reason: V4TemporalWindowAcceptanceReason
        if full {
            reason = .fullTargetLength
        } else if accepted {
            reason = .validShortWindowAboveMinimum
        } else {
            reason = .rejectedBelowMinimum
        }
        return V4TemporalWindowDecision(
            targetFrameCount: targetFrameCount,
            minimumRequiredFrameCount: minimumRequiredFrameCount,
            actualDecodedFrameCount: actual,
            warmupFrameCount: min(warmupFrameCount, actual),
            measuredFrameCount: max(actual - warmupFrameCount, 0),
            fullLength: full,
            accepted: accepted,
            acceptanceReason: reason
        )
    }
}
