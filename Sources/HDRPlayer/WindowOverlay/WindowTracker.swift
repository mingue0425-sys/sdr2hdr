import CoreGraphics
import Foundation

/// One reading of the target window: its CoreGraphics global frame (nil once
/// the window is closed) and whether it is on screen (false when minimised or
/// on another Space).
public struct WindowSample: Equatable, Sendable {
    public var frame: CGRect?
    public var isOnScreen: Bool

    public init(frame: CGRect?, isOnScreen: Bool) {
        self.frame = frame
        self.isOnScreen = isOnScreen
    }
}

public enum WindowTrackerState: Equatable, Sendable {
    case tracking(CGRect)
    case moving
    case hidden
    case closed
}

/// Follows the target window, read on every display refresh. A frame that
/// differs from the settled one hides the overlay (`moving`) until it has
/// stayed the same for `settleInterval`; the overlay then takes the new
/// frame.
public struct WindowTracker {
    public let settleInterval: TimeInterval
    public private(set) var settledFrame: CGRect?
    private var pendingFrame: CGRect?
    private var pendingSince: TimeInterval = 0

    public init(settleInterval: TimeInterval = 0.150) {
        self.settleInterval = settleInterval
    }

    public mutating func update(_ sample: WindowSample, at time: TimeInterval) -> WindowTrackerState {
        guard let frame = sample.frame else {
            pendingFrame = nil
            return .closed
        }
        guard sample.isOnScreen else {
            pendingFrame = nil
            return .hidden
        }
        guard let settled = settledFrame else {
            settledFrame = frame
            return .tracking(frame)
        }
        if frame == settled {
            pendingFrame = nil
            return .tracking(frame)
        }
        if frame != pendingFrame {
            pendingFrame = frame
            pendingSince = time
            return .moving
        }
        if time - pendingSince >= settleInterval {
            settledFrame = frame
            pendingFrame = nil
            return .tracking(frame)
        }
        return .moving
    }
}

/// How often to read the target window's frame. Each read is a window-server
/// round trip (about 1 ms while a capture runs, profile 2026-11-14), so a
/// still window is read every `calmInterval`-th refresh; for
/// `activeDuration` after any change, every refresh.
public struct WindowSamplingPolicy {
    public static let calmInterval: UInt64 = 2
    public static let activeDuration: TimeInterval = 1

    public private(set) var lastSample: WindowSample?
    private var changedAt = -TimeInterval.infinity

    public init() {}

    public func shouldSample(tick: UInt64, at time: TimeInterval) -> Bool {
        guard lastSample != nil else { return true }
        if time - changedAt < Self.activeDuration { return true }
        return tick % Self.calmInterval == 0
    }

    public mutating func record(_ sample: WindowSample, at time: TimeInterval) {
        if sample != lastSample { changedAt = time }
        lastSample = sample
    }
}
