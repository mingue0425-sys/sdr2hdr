import Foundation

/// Why the overlay shows nothing, in priority order (the first that applies
/// is reported).
public enum OverlayOffReason: Equatable, Sendable {
    case disabled
    case noPermission
    case error(String)
    case closed
    case hidden
    case moving
    /// 영상 재생 중에만: no video playing in the window.
    case waitingForVideo
    case hdrOnScreen
    case noHeadroom
    /// Hidden while captures are checked for HDR already on screen.
    case checkingHDR
}

public enum OverlayState: Equatable, Sendable {
    case showing
    case off(OverlayOffReason)
}

public enum OverlayStateDecider {
    /// Below this headroom the display shows no EDR, and the overlay is off.
    public static let minimumHeadroom: Float = 1.01

    public static func decide(
        enabled: Bool, hasPermission: Bool, error: String?, tracker: WindowTrackerState,
        videoActive: Bool, hdrPresent: Bool, hdrChecked: Bool, displayHeadroom: Float
    ) -> OverlayState {
        guard enabled else { return .off(.disabled) }
        guard hasPermission else { return .off(.noPermission) }
        if let error { return .off(.error(error)) }
        switch tracker {
        case .closed: return .off(.closed)
        case .hidden: return .off(.hidden)
        case .moving: return .off(.moving)
        case .tracking: break
        }
        guard videoActive else { return .off(.waitingForVideo) }
        if hdrPresent { return .off(.hdrOnScreen) }
        guard displayHeadroom >= minimumHeadroom else { return .off(.noHeadroom) }
        guard hdrChecked else { return .off(.checkingHDR) }
        return .showing
    }
}

/// Counts frames the engine could not process. A long run (`limit` in a
/// row) reports an error, which turns the overlay off; after `cooldown`
/// the error clears and frames are tried again, so a passing problem (every
/// output texture briefly in flight) does not switch the overlay off for good.
public struct ProcessingFailureGate: Sendable {
    public let limit: Int
    public let cooldown: Double
    public private(set) var failures = 0
    private var message: String?
    private var trippedAt: Double?

    public init(limit: Int = 60, cooldown: Double = 1) {
        self.limit = limit
        self.cooldown = cooldown
    }

    public mutating func succeeded() { failures = 0 }

    public mutating func failed(_ message: String, at time: Double) {
        failures += 1
        if failures >= limit, trippedAt == nil {
            self.message = message
            trippedAt = time
        }
    }

    /// The error to report now, or nil (also once the cooldown has passed).
    public mutating func error(at time: Double) -> String? {
        if let trippedAt, time - trippedAt >= cooldown { reset() }
        return message
    }

    public mutating func reset() {
        failures = 0
        message = nil
        trippedAt = nil
    }
}
