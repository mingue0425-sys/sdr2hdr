import Foundation

/// How a `.hdrLocalDisplay` capture is scaled (self-test 2026-11-14).
public enum CaptureScaleMode: Equatable, Sendable {
    /// The overlay (kept out of captures) was on screen: SDR white reads 1.0
    /// and anything brighter is clipped to 1.0.
    case sdrWhiteAtOne
    /// No excluded window on screen: 1.0 is the display's current peak, so
    /// SDR white reads 1 / current headroom and HDR stays visible.
    case peakAtOne
    /// Too close to a change of the overlay's visibility to tell.
    case unknown
}

/// The overlay's visibility over time, to tell each capture's scale from its
/// display time (seconds on the `CACurrentMediaTime` clock).
public struct CaptureScaleTimeline: Sendable {
    /// Captures this soon after the overlay is shown are not trusted.
    public static let settleAfterShow: TimeInterval = 0.15
    /// After it is hidden macOS keeps the clipped scale for about 0.28 s
    /// (self-test 2026-11-14); captures this soon after are not trusted.
    public static let settleAfterHide: TimeInterval = 0.5

    public private(set) var overlayVisible = false
    private var previousVisible = false
    private var changedAt = -TimeInterval.infinity

    public init() {}

    public mutating func setOverlayVisible(_ visible: Bool, at time: TimeInterval) {
        guard visible != overlayVisible else { return }
        previousVisible = overlayVisible
        overlayVisible = visible
        changedAt = time
    }

    public func mode(forCaptureAt time: TimeInterval) -> CaptureScaleMode {
        let settle = overlayVisible ? Self.settleAfterShow : Self.settleAfterHide
        if time >= changedAt + settle { return overlayVisible ? .sdrWhiteAtOne : .peakAtOne }
        if time < changedAt { return previousVisible ? .sdrWhiteAtOne : .peakAtOne }
        return .unknown
    }

    /// The factor that brings SDR white to 1.0, or nil for `.unknown`.
    public static func whiteScale(for mode: CaptureScaleMode, currentHeadroom: Float) -> Float? {
        switch mode {
        case .sdrWhiteAtOne: return 1
        case .peakAtOne: return max(currentHeadroom, 1)
        case .unknown: return nil
        }
    }
}
