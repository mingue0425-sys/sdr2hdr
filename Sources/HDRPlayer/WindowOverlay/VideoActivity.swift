import Foundation

// When HDRWindow's effect is wanted in 영상 재생 중에만 mode.
// Spec: docs/superpowers/specs/2026-11-14-hdr-window-video-activation-design.md.

/// Whether a process holds a power assertion, from the dictionary
/// `IOPMCopyAssertionsByProcess` returns (pid → assertion dictionaries).
/// Players take one while they play (Safari: "HTMLMediaElement playback";
/// Chrome: "Video Wake Lock"). Only the process's own entry counts, of any
/// type: the type changes with the page's visibility, and runningboardd's
/// entries on behalf of helper processes linger after a pause.
public enum PlaybackAssertions {
    public static func holds(_ byProcess: [AnyHashable: Any], pid: Int32) -> Bool {
        let key = NSNumber(value: pid)
        guard let entry = byProcess[key] as? [Any] else { return false }
        return !entry.isEmpty
    }
}

/// 켜는 조건: only while a video plays (default) or always.
public enum ActivationMode: String, Sendable {
    case video
    case always
}

public enum VideoPhase: Equatable, Sendable {
    case idle
    /// Playing and moving since `since`, not yet long enough.
    case entering(since: TimeInterval)
    case active
    /// Playback stopped at `since`; the effect stays for the hold.
    case holding(since: TimeInterval)
    /// The hold ended at `since`; the overlay fades out.
    case fadingOut(since: TimeInterval)
}

/// When the effect is wanted. In `.video`: on after `enterDelay` of both
/// signals without a break; then only playback keeps it; `holdDelay` after
/// playback stops it fades out over `fadeDuration`, and playback returning
/// during the hold or the fade keeps it. In `.always` it is always active.
public struct VideoActivity {
    public let mode: ActivationMode
    public let enterDelay: TimeInterval
    public let holdDelay: TimeInterval
    public let fadeDuration: TimeInterval
    public private(set) var phase: VideoPhase

    /// Absorbs floating-point error in elapsed times.
    private static let tolerance: TimeInterval = 1e-9

    public init(mode: ActivationMode, enterDelay: TimeInterval = 2, holdDelay: TimeInterval = 5,
                fadeDuration: TimeInterval = 0.4) {
        self.mode = mode
        self.enterDelay = enterDelay
        self.holdDelay = holdDelay
        self.fadeDuration = fadeDuration
        phase = mode == .always ? .active : .idle
    }

    @discardableResult
    public mutating func update(playing: Bool, moving: Bool, at time: TimeInterval) -> VideoPhase {
        guard mode == .video else { return phase }
        func elapsed(_ since: TimeInterval, _ delay: TimeInterval) -> Bool { time - since >= delay - Self.tolerance }
        switch phase {
        case .idle:
            if playing && moving { phase = elapsed(time, enterDelay) ? .active : .entering(since: time) }
        case .entering(let since):
            if !(playing && moving) { phase = .idle } else if elapsed(since, enterDelay) { phase = .active }
        case .active:
            if !playing { phase = .holding(since: time) }
        case .holding(let since):
            if playing { phase = .active } else if elapsed(since, holdDelay) { phase = .fadingOut(since: time) }
        case .fadingOut(let since):
            if playing { phase = .active } else if elapsed(since, fadeDuration) { phase = .idle }
        }
        return phase
    }

    /// Active or holding (always in `.always`).
    public var wantsEffect: Bool {
        switch phase {
        case .active, .holding: return true
        case .idle, .entering, .fadingOut: return false
        }
    }

    /// The capture runs while playback is on or the overlay may show.
    public func wantsCapture(playing: Bool) -> Bool {
        if mode == .always || playing { return true }
        switch phase {
        case .idle: return false
        case .entering, .active, .holding, .fadingOut: return true
        }
    }

    public mutating func reset() { phase = mode == .always ? .active : .idle }
}

/// Whether the captured window is changing: at least `minimumFrames`
/// complete capture frames in the last `window` seconds (the capture sends
/// none while the picture is unchanged).
public struct MotionMeter {
    public let window: TimeInterval
    public let minimumFrames: Int
    private var times: [TimeInterval] = []

    public init(window: TimeInterval = 1, minimumFrames: Int = 15) {
        self.window = window
        self.minimumFrames = minimumFrames
    }

    public mutating func record(at time: TimeInterval) {
        times.append(time)
        times.removeAll { $0 <= time - window }
    }

    public func isMoving(at time: TimeInterval) -> Bool {
        times.reduce(0) { $1 > time - window && $1 <= time ? $0 + 1 : $0 } >= minimumFrames
    }

    public mutating func reset() { times.removeAll() }
}

/// The overlay's opacity, moving toward a target over `duration` (0 → 1 or
/// back). Stepped only while the overlay shows, so a fade-in starts with the
/// first shown frame.
public struct OverlayFade {
    public let duration: TimeInterval
    public private(set) var opacity: Float = 0
    private var lastTime: TimeInterval?

    public init(duration: TimeInterval = 0.4) { self.duration = duration }

    @discardableResult
    public mutating func step(target: Float, at time: TimeInterval) -> Float {
        let elapsed = lastTime.map { max(time - $0, 0) } ?? 0
        lastTime = time
        let delta = Float(elapsed / duration)
        opacity = target > opacity ? min(opacity + delta, target) : max(opacity - delta, target)
        opacity = min(max(opacity, 0), 1)
        return opacity
    }

    /// Sets the opacity at once; the next `step` starts from here with no elapsed time.
    public mutating func snap(to value: Float) {
        opacity = min(max(value, 0), 1)
        lastTime = nil
    }
}
