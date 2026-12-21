import Foundation

/// Whether HDR is already on screen in the captured region, with hysteresis:
/// present after `onFrames` consecutive frames in which more than
/// `minimumShare` of the pixels are brighter than SDR white (a channel above
/// `CaptureConversion.brightThreshold`), absent again once no such frame has
/// come for `offDelay`. Fed only with captures taken while the overlay is
/// hidden: while it shows, macOS clips the capture at SDR white (self-test
/// 2026-11-14), so HDR under the overlay cannot be seen. `isChecked` says
/// whether enough hidden captures have been seen since `resetCheck()` to
/// show the overlay.
public struct HDRPresence {
    public let onFrames: Int
    public let minimumShare: Double
    public let offDelay: TimeInterval
    public private(set) var isPresent = false
    public private(set) var checkedFrames = 0
    private var consecutive = 0
    private var lastBright: TimeInterval = 0

    public init(onFrames: Int = 3, minimumShare: Double = 0.001, offDelay: TimeInterval = 1.0) {
        self.onFrames = onFrames
        self.minimumShare = minimumShare
        self.offDelay = offDelay
    }

    /// At least `onFrames` captures seen and none of the latest still
    /// undecided (a bright run shorter than `onFrames`), or HDR present.
    public var isChecked: Bool { isPresent || (checkedFrames >= onFrames && consecutive == 0) }

    /// The overlay was hidden: check again before showing it.
    public mutating func resetCheck() {
        checkedFrames = 0
        consecutive = 0
    }

    public mutating func update(brightShare: Double, at time: TimeInterval) -> Bool {
        checkedFrames += 1
        if brightShare > minimumShare {
            consecutive += 1
            lastBright = time
            if consecutive >= onFrames { isPresent = true }
        } else {
            consecutive = 0
            if isPresent && time - lastBright > offDelay { isPresent = false }
        }
        return isPresent
    }
}
