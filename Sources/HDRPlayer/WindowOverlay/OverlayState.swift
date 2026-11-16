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
