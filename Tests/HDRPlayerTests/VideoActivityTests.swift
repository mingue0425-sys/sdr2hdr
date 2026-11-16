import Foundation
import XCTest
@testable import HDRPlayerKit

final class VideoActivityTests: XCTestCase {
    // MARK: - PlaybackAssertions (dictionaries from the 2026-11-14 probe logs)

    private let safari: [AnyHashable: Any] = [
        NSNumber(value: 15840): [["AssertType": "PreventUserIdleDisplaySleep",
                                  "AssertName": "com.apple.WebCore: HTMLMediaElement playback"]],
    ]

    func testSafariOwnerHoldsPlayback() {
        XCTAssertTrue(PlaybackAssertions.holds(safari, pid: 15840))
    }

    func testChromeOwnerHoldsPlayback() {
        let chrome: [AnyHashable: Any] = [
            NSNumber(value: 5381): [["AssertType": "NoDisplaySleepAssertion", "AssertName": "Video Wake Lock"],
                                    ["AssertType": "NoIdleSleepAssertion", "AssertName": "Playing audio"]],
        ]
        XCTAssertTrue(PlaybackAssertions.holds(chrome, pid: 5381))
    }

    func testOtherPidOnly() {
        let runningboard: [AnyHashable: Any] = [
            NSNumber(value: 410): [["AssertType": "PreventUserIdleSystemSleep",
                                    "AssertName": "app<application.com.apple.Safari>410-15840-739906:WebKit Media Playback",
                                    "AssertOnBehalfOfPID": 15840]],
        ]
        XCTAssertFalse(PlaybackAssertions.holds(runningboard, pid: 15840))
    }

    func testEmptyIsNotPlaying() {
        XCTAssertFalse(PlaybackAssertions.holds([:], pid: 15840))
        XCTAssertFalse(PlaybackAssertions.holds([NSNumber(value: 15840): [[String: Any]]()], pid: 15840))
    }

    func testMalformedDictionaryIsNotPlaying() {
        XCTAssertFalse(PlaybackAssertions.holds([NSNumber(value: 15840): "x"], pid: 15840))
    }

    // MARK: - MotionMeter

    func testMotionThreshold() {
        var moving = MotionMeter()
        for index in 0..<15 { moving.record(at: Double(index) * 0.07) }
        XCTAssertTrue(moving.isMoving(at: 0.99))

        var still = MotionMeter()
        for index in 0..<14 { still.record(at: Double(index) * 0.07) }
        XCTAssertFalse(still.isMoving(at: 0.99))
    }

    // MARK: - VideoActivity

    /// Runs `activity` from `start` to `end` (inclusive) in 0.1 s steps.
    private func run(_ activity: inout VideoActivity, from start: Double, to end: Double,
                     playing: Bool, moving: Bool, check: ((Double, VideoPhase) -> Void)? = nil) {
        var tenths = Int((start * 10).rounded())
        let last = Int((end * 10).rounded())
        while tenths <= last {
            let time = Double(tenths) / 10
            let phase = activity.update(playing: playing, moving: moving, at: time)
            check?(time, phase)
            tenths += 1
        }
    }

    private func isActive(_ phase: VideoPhase) -> Bool { phase == .active }

    private func activeAt2(_ activity: inout VideoActivity) {
        run(&activity, from: 0, to: 2.0, playing: true, moving: true)
        XCTAssertEqual(activity.phase, .active)
    }

    func testEntersAfterTwoSeconds() {
        var activity = VideoActivity(mode: .video)
        run(&activity, from: 0, to: 1.9, playing: true, moving: true)
        XCTAssertEqual(activity.phase, .entering(since: 0))
        XCTAssertFalse(activity.wantsEffect)
        _ = activity.update(playing: true, moving: true, at: 2.0)
        XCTAssertEqual(activity.phase, .active)
        XCTAssertTrue(activity.wantsEffect)
    }

    func testPreviewBlipNeverActivates() {
        var activity = VideoActivity(mode: .video)
        let never: (Double, VideoPhase) -> Void = { time, phase in XCTAssertFalse(self.isActive(phase), "t \(time)") }
        run(&activity, from: 0, to: 1.5, playing: true, moving: true, check: never)
        run(&activity, from: 1.6, to: 5, playing: false, moving: true, check: never)
        XCTAssertEqual(activity.phase, .idle)
    }

    func testScrollWithoutPlayingNeverActivates() {
        var activity = VideoActivity(mode: .video)
        run(&activity, from: 0, to: 10, playing: false, moving: true) { time, phase in
            XCTAssertEqual(phase, .idle, "t \(time)")
        }
    }

    func testPlayingBreakDuringEntryRestarts() {
        var activity = VideoActivity(mode: .video)
        run(&activity, from: 0, to: 1.5, playing: true, moving: true)
        _ = activity.update(playing: false, moving: true, at: 1.6)
        run(&activity, from: 1.7, to: 3.6, playing: true, moving: true) { time, phase in
            XCTAssertFalse(self.isActive(phase), "t \(time)")
        }
        XCTAssertEqual(activity.phase, .entering(since: 1.7))
        _ = activity.update(playing: true, moving: true, at: 3.7)
        XCTAssertEqual(activity.phase, .active)
    }

    func testMotionBreakDuringEntryRestarts() {
        var activity = VideoActivity(mode: .video)
        run(&activity, from: 0, to: 1.5, playing: true, moving: true)
        _ = activity.update(playing: true, moving: false, at: 1.6)
        run(&activity, from: 1.7, to: 3.6, playing: true, moving: true)
        XCTAssertEqual(activity.phase, .entering(since: 1.7))
        _ = activity.update(playing: true, moving: true, at: 3.7)
        XCTAssertEqual(activity.phase, .active)
    }

    func testStillSceneStaysActive() {
        var activity = VideoActivity(mode: .video)
        activeAt2(&activity)
        run(&activity, from: 2.1, to: 20, playing: true, moving: false) { time, phase in
            XCTAssertEqual(phase, .active, "t \(time)")
        }
    }

    func testPauseHoldsThenFadesThenIdles() {
        var activity = VideoActivity(mode: .video)
        activeAt2(&activity)
        run(&activity, from: 2.1, to: 9.9, playing: true, moving: true)
        run(&activity, from: 10.0, to: 14.9, playing: false, moving: false) { time, phase in
            XCTAssertEqual(phase, .holding(since: 10.0), "t \(time)")
        }
        XCTAssertTrue(activity.wantsEffect)
        _ = activity.update(playing: false, moving: false, at: 15.0)
        XCTAssertEqual(activity.phase, .fadingOut(since: 15.0))
        XCTAssertFalse(activity.wantsEffect)
        _ = activity.update(playing: false, moving: false, at: 15.3)
        XCTAssertEqual(activity.phase, .fadingOut(since: 15.0))
        _ = activity.update(playing: false, moving: false, at: 15.4)
        XCTAssertEqual(activity.phase, .idle)
    }

    func testResumeDuringHold() {
        var activity = VideoActivity(mode: .video)
        activeAt2(&activity)
        run(&activity, from: 2.1, to: 9.9, playing: true, moving: true)
        run(&activity, from: 10.0, to: 13.9, playing: false, moving: false) { time, phase in
            XCTAssertNotEqual(phase, .idle, "t \(time)")
        }
        _ = activity.update(playing: true, moving: false, at: 14.0)
        XCTAssertEqual(activity.phase, .active)
    }

    func testResumeDuringFade() {
        var activity = VideoActivity(mode: .video)
        activeAt2(&activity)
        run(&activity, from: 2.1, to: 9.9, playing: true, moving: true)
        run(&activity, from: 10.0, to: 15.1, playing: false, moving: false) { time, phase in
            XCTAssertNotEqual(phase, .idle, "t \(time)")
        }
        _ = activity.update(playing: true, moving: false, at: 15.2)
        XCTAssertEqual(activity.phase, .active)
    }

    func testAlwaysMode() {
        var activity = VideoActivity(mode: .always)
        XCTAssertEqual(activity.phase, .active)
        XCTAssertTrue(activity.wantsEffect)
        XCTAssertTrue(activity.wantsCapture(playing: false))
        run(&activity, from: 0, to: 10, playing: false, moving: false) { time, phase in
            XCTAssertEqual(phase, .active, "t \(time)")
        }
        activity.reset()
        XCTAssertEqual(activity.phase, .active)
    }

    func testCaptureWantedOnlyWhenPlayingOrEffect() {
        var activity = VideoActivity(mode: .video)
        XCTAssertFalse(activity.wantsCapture(playing: false))
        XCTAssertTrue(activity.wantsCapture(playing: true))
        activeAt2(&activity)
        XCTAssertTrue(activity.wantsCapture(playing: false))
    }

    func testResetReturnsToIdle() {
        var activity = VideoActivity(mode: .video)
        activeAt2(&activity)
        activity.reset()
        XCTAssertEqual(activity.phase, .idle)
        XCTAssertFalse(activity.wantsEffect)
    }

    func testMotionAgesOut() {
        var meter = MotionMeter()
        for index in 0..<30 { meter.record(at: Double(index) / 60) }
        XCTAssertTrue(meter.isMoving(at: 0.5))
        XCTAssertFalse(meter.isMoving(at: 1.6))
    }
}

final class OverlayFadeTests: XCTestCase {
    func testFadeRampsUpInPointFourSeconds() {
        var fade = OverlayFade()
        XCTAssertEqual(fade.opacity, 0)
        XCTAssertEqual(fade.step(target: 1, at: 0), 0, accuracy: 1e-6)
        XCTAssertEqual(fade.step(target: 1, at: 0.2), 0.5, accuracy: 0.01)
        XCTAssertEqual(fade.step(target: 1, at: 0.4), 1.0, accuracy: 1e-6)
        XCTAssertEqual(fade.step(target: 1, at: 0.6), 1.0, accuracy: 1e-6)
    }

    func testFadeReversesMidway() {
        var fade = OverlayFade()
        _ = fade.step(target: 1, at: 0)
        XCTAssertEqual(fade.step(target: 1, at: 0.2), 0.5, accuracy: 0.01)
        XCTAssertEqual(fade.step(target: 0, at: 0.3), 0.25, accuracy: 0.01)
        XCTAssertEqual(fade.step(target: 0, at: 1.0), 0, accuracy: 1e-6)
    }

    func testSnapToOne() {
        var fade = OverlayFade()
        _ = fade.step(target: 0, at: 5)
        fade.snap(to: 1)
        XCTAssertEqual(fade.opacity, 1)
        XCTAssertEqual(fade.step(target: 1, at: 100), 1, accuracy: 1e-6)
        fade.snap(to: 0)
        XCTAssertEqual(fade.step(target: 1, at: 200), 0, accuracy: 1e-6, "first step after snap uses elapsed 0")
    }
}
