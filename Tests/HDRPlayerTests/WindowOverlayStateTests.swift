import CoreGraphics
import XCTest
@testable import HDRPlayerKit

final class WindowOverlayStateTests: XCTestCase {
    private let a = CGRect(x: 100, y: 100, width: 800, height: 600)
    private let b = CGRect(x: 140, y: 120, width: 800, height: 600)

    // MARK: - WindowTracker

    func testStillWindowTracks() {
        var tracker = WindowTracker()
        XCTAssertEqual(tracker.update(WindowSample(frame: a, isOnScreen: true), at: 0), .tracking(a))
        XCTAssertEqual(tracker.update(WindowSample(frame: a, isOnScreen: true), at: 0.016), .tracking(a))
        XCTAssertEqual(tracker.settledFrame, a)
    }

    func testMoveHidesUntilSettled() {
        var tracker = WindowTracker()
        _ = tracker.update(WindowSample(frame: a, isOnScreen: true), at: 0)
        XCTAssertEqual(tracker.update(WindowSample(frame: b, isOnScreen: true), at: 0.1), .moving)
        XCTAssertEqual(tracker.update(WindowSample(frame: b, isOnScreen: true), at: 0.2), .moving)
        XCTAssertEqual(tracker.settledFrame, a)
        XCTAssertEqual(tracker.update(WindowSample(frame: b, isOnScreen: true), at: 0.251), .tracking(b))
        XCTAssertEqual(tracker.settledFrame, b)
    }

    func testContinuousMotionStaysMoving() {
        var tracker = WindowTracker()
        _ = tracker.update(WindowSample(frame: a, isOnScreen: true), at: 0)
        for step in 1...60 {
            let frame = a.offsetBy(dx: CGFloat(step), dy: 0)
            XCTAssertEqual(tracker.update(WindowSample(frame: frame, isOnScreen: true), at: Double(step) * 0.016), .moving, "step \(step)")
        }
    }

    func testMinimisedOrOtherSpaceIsHidden() {
        var tracker = WindowTracker()
        _ = tracker.update(WindowSample(frame: a, isOnScreen: true), at: 0)
        XCTAssertEqual(tracker.update(WindowSample(frame: a, isOnScreen: false), at: 1), .hidden)
        XCTAssertEqual(tracker.update(WindowSample(frame: a, isOnScreen: true), at: 2), .tracking(a))
        // Back on screen somewhere else: settles first.
        _ = tracker.update(WindowSample(frame: a, isOnScreen: false), at: 3)
        XCTAssertEqual(tracker.update(WindowSample(frame: b, isOnScreen: true), at: 4), .moving)
    }

    func testClosedWindow() {
        var tracker = WindowTracker()
        _ = tracker.update(WindowSample(frame: a, isOnScreen: true), at: 0)
        XCTAssertEqual(tracker.update(WindowSample(frame: nil, isOnScreen: false), at: 1), .closed)
    }

    // MARK: - HDRPresence

    func testPresenceNeedsThreeFrames() {
        var presence = HDRPresence()
        XCTAssertFalse(presence.update(brightShare: 0.002, at: 0))
        XCTAssertFalse(presence.update(brightShare: 0.002, at: 0.016))
        XCTAssertTrue(presence.update(brightShare: 0.002, at: 0.033))
        XCTAssertTrue(presence.isPresent)
    }

    func testPresenceIgnoresTinyShares() {
        var presence = HDRPresence()
        for frame in 0..<10 { XCTAssertFalse(presence.update(brightShare: 0.0009, at: Double(frame) / 60)) }
    }

    func testPresenceTurnsOffAfterOneSecond() {
        var presence = HDRPresence()
        for frame in 0..<3 { _ = presence.update(brightShare: 0.01, at: Double(frame) / 60) }
        let t = 2.0 / 60
        XCTAssertTrue(presence.update(brightShare: 0, at: t + 0.5))
        XCTAssertFalse(presence.update(brightShare: 0, at: t + 1.01))
    }

    func testPresenceDoesNotFlapOnAlternatingFrames() {
        var presence = HDRPresence()
        for frame in 0..<120 {
            XCTAssertFalse(presence.update(brightShare: frame % 2 == 0 ? 0.002 : 0, at: Double(frame) / 60), "frame \(frame)")
        }
    }

    func testCheckNeedsThreeHiddenFrames() {
        var presence = HDRPresence()
        XCTAssertFalse(presence.isChecked)
        _ = presence.update(brightShare: 0, at: 0)
        _ = presence.update(brightShare: 0, at: 0.016)
        XCTAssertFalse(presence.isChecked)
        _ = presence.update(brightShare: 0, at: 0.033)
        XCTAssertTrue(presence.isChecked)
        XCTAssertFalse(presence.isPresent)
    }

    func testCheckWaitsWhileBrightFramesAreUndecided() {
        var presence = HDRPresence()
        _ = presence.update(brightShare: 0, at: 0)
        _ = presence.update(brightShare: 0, at: 0.016)
        _ = presence.update(brightShare: 0.01, at: 0.033)
        XCTAssertFalse(presence.isChecked, "one bright frame: not yet known")
        _ = presence.update(brightShare: 0.01, at: 0.050)
        _ = presence.update(brightShare: 0.01, at: 0.066)
        XCTAssertTrue(presence.isPresent)
        XCTAssertTrue(presence.isChecked)
    }

    func testResetCheckStartsOver() {
        var presence = HDRPresence()
        for frame in 0..<3 { _ = presence.update(brightShare: 0, at: Double(frame) / 60) }
        XCTAssertTrue(presence.isChecked)
        presence.resetCheck()
        XCTAssertFalse(presence.isChecked)
        for frame in 3..<6 { _ = presence.update(brightShare: 0, at: Double(frame) / 60) }
        XCTAssertTrue(presence.isChecked)
    }

    // MARK: - WindowSamplingPolicy

    func testSamplingIsEveryTickRightAfterAChange() {
        var policy = WindowSamplingPolicy()
        XCTAssertTrue(policy.shouldSample(tick: 1, at: 0))
        policy.record(WindowSample(frame: a, isOnScreen: true), at: 0)
        for tick in 2...20 { XCTAssertTrue(policy.shouldSample(tick: UInt64(tick), at: Double(tick) / 60), "tick \(tick)") }
    }

    func testSamplingIsEveryOtherTickWhenStill() {
        var policy = WindowSamplingPolicy()
        policy.record(WindowSample(frame: a, isOnScreen: true), at: 0)
        policy.record(WindowSample(frame: a, isOnScreen: true), at: 0.5)
        XCTAssertTrue(policy.shouldSample(tick: 100, at: 1.2))
        XCTAssertFalse(policy.shouldSample(tick: 101, at: 1.21))
        XCTAssertTrue(policy.shouldSample(tick: 102, at: 1.23))
        // A change brings back every tick.
        policy.record(WindowSample(frame: b, isOnScreen: true), at: 1.23)
        XCTAssertTrue(policy.shouldSample(tick: 103, at: 1.25))
        XCTAssertEqual(policy.lastSample, WindowSample(frame: b, isOnScreen: true))
    }

    // MARK: - CaptureScaleTimeline

    func testTimelineStartsInPeakMode() {
        XCTAssertEqual(CaptureScaleTimeline().mode(forCaptureAt: 5), .peakAtOne)
    }

    func testTimelineSwitchesAfterSettle() {
        var timeline = CaptureScaleTimeline()
        timeline.setOverlayVisible(true, at: 10)
        XCTAssertEqual(timeline.mode(forCaptureAt: 9.99), .peakAtOne)
        XCTAssertEqual(timeline.mode(forCaptureAt: 10.1), .unknown)
        XCTAssertEqual(timeline.mode(forCaptureAt: 10.15), .sdrWhiteAtOne)
        timeline.setOverlayVisible(true, at: 10.5)
        XCTAssertEqual(timeline.mode(forCaptureAt: 10.2), .sdrWhiteAtOne, "same visibility again is not a change")
        // Hiding: macOS keeps the clipped scale for about 0.28 s (self-test 2026-11-14).
        timeline.setOverlayVisible(false, at: 20)
        XCTAssertEqual(timeline.mode(forCaptureAt: 19.9), .sdrWhiteAtOne)
        XCTAssertEqual(timeline.mode(forCaptureAt: 20.3), .unknown)
        XCTAssertEqual(timeline.mode(forCaptureAt: 20.5), .peakAtOne)
    }

    func testTimelineWhiteScale() {
        XCTAssertEqual(CaptureScaleTimeline.whiteScale(for: .sdrWhiteAtOne, currentHeadroom: 2), 1)
        XCTAssertEqual(CaptureScaleTimeline.whiteScale(for: .peakAtOne, currentHeadroom: 2), 2)
        XCTAssertEqual(CaptureScaleTimeline.whiteScale(for: .peakAtOne, currentHeadroom: 0.9), 1)
        XCTAssertNil(CaptureScaleTimeline.whiteScale(for: .unknown, currentHeadroom: 2))
    }

    // MARK: - OverlayMetrics

    func testMetricsMedian() {
        var metrics = OverlayMetrics(capacity: 3)
        XCTAssertNil(metrics.medianLatency)
        XCTAssertNil(metrics.medianGPUTime)
        metrics.record(latency: 0.010, gpuTime: 0.001)
        metrics.record(latency: 0.030, gpuTime: 0.003)
        metrics.record(latency: 0.020, gpuTime: 0.002)
        XCTAssertEqual(metrics.medianLatency, 0.020)
        XCTAssertEqual(metrics.medianGPUTime, 0.002)
        // Capacity 3: the oldest (10 ms) drops out.
        metrics.record(latency: 0.040, gpuTime: 0.004)
        XCTAssertEqual(metrics.medianLatency, 0.030)
    }

    // MARK: - OverlayStateDecider

    private func decide(enabled: Bool = true, permission: Bool = true, error: String? = nil,
                        tracker: WindowTrackerState? = nil, hdr: Bool = false, checked: Bool = true,
                        headroom: Float = 2, video: Bool = true) -> OverlayState {
        OverlayStateDecider.decide(enabled: enabled, hasPermission: permission, error: error,
                                   tracker: tracker ?? .tracking(a), videoActive: video, hdrPresent: hdr, hdrChecked: checked,
                                   displayHeadroom: headroom)
    }

    func testDeciderShowsOnlyWhenEverythingAllows() {
        XCTAssertEqual(decide(), .showing)
    }

    func testDeciderReasonPriority() {
        XCTAssertEqual(decide(enabled: false), .off(.disabled))
        XCTAssertEqual(decide(permission: false), .off(.noPermission))
        XCTAssertEqual(decide(error: "boom"), .off(.error("boom")))
        XCTAssertEqual(decide(tracker: .closed), .off(.closed))
        XCTAssertEqual(decide(tracker: .hidden), .off(.hidden))
        XCTAssertEqual(decide(tracker: .moving), .off(.moving))
        XCTAssertEqual(decide(hdr: true), .off(.hdrOnScreen))
        XCTAssertEqual(decide(headroom: 1.0), .off(.noHeadroom))
        XCTAssertEqual(decide(headroom: 1.01), .showing)
        XCTAssertEqual(decide(enabled: false, hdr: true), .off(.disabled))
        XCTAssertEqual(decide(tracker: .moving, hdr: true), .off(.moving))
        XCTAssertEqual(decide(permission: false, tracker: .closed), .off(.noPermission))
        XCTAssertEqual(decide(checked: false), .off(.checkingHDR))
        XCTAssertEqual(decide(hdr: true, checked: false), .off(.hdrOnScreen))
        XCTAssertEqual(decide(checked: false, headroom: 1.0), .off(.noHeadroom))
    }

    func testWaitingForVideoReason() {
        XCTAssertEqual(decide(video: false), .off(.waitingForVideo))
        XCTAssertEqual(decide(hdr: true, video: false), .off(.waitingForVideo))
        XCTAssertEqual(decide(checked: false, headroom: 1.0, video: false), .off(.waitingForVideo))
    }

    func testTrackerReasonsWinOverWaiting() {
        XCTAssertEqual(decide(tracker: .moving, video: false), .off(.moving))
        XCTAssertEqual(decide(tracker: .hidden, video: false), .off(.hidden))
        XCTAssertEqual(decide(enabled: false, video: false), .off(.disabled))
    }

    func testVideoActiveKeepsOldResults() {
        XCTAssertEqual(decide(video: true), .showing)
        XCTAssertEqual(decide(hdr: true, video: true), .off(.hdrOnScreen))
    }
}

final class ProcessingFailureGateTests: XCTestCase {
    func testALongRunOfFailuresReportsAnErrorThatClearsAfterTheCooldown() {
        var gate = ProcessingFailureGate(limit: 3, cooldown: 1)
        gate.failed("busy", at: 10.0)
        gate.failed("busy", at: 10.1)
        XCTAssertNil(gate.error(at: 10.1))
        gate.failed("busy", at: 10.2)
        XCTAssertEqual(gate.error(at: 10.5), "busy")
        // Off for the cooldown, then frames are tried again.
        XCTAssertNil(gate.error(at: 11.2))
        XCTAssertEqual(gate.failures, 0)
    }

    func testASuccessBreaksTheRun() {
        var gate = ProcessingFailureGate(limit: 2, cooldown: 1)
        gate.failed("busy", at: 0)
        gate.succeeded()
        gate.failed("busy", at: 0.1)
        XCTAssertNil(gate.error(at: 0.1))
    }

    func testTheErrorTimeIsTheFirstTrip() {
        var gate = ProcessingFailureGate(limit: 1, cooldown: 1)
        gate.failed("busy", at: 0)
        gate.failed("busy", at: 0.9)
        XCTAssertNil(gate.error(at: 1.0))
    }
}
