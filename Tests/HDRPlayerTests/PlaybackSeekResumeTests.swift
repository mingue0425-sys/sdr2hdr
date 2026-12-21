import AVFoundation
import Metal
import XCTest
@testable import HDRPlayerKit
import HDRCore

/// Arrow-key seeks (seek(by:)) during playback must keep playing; a seek
/// while paused must stay paused. Uses a synthetic 12 s clip made with ffmpeg.
@MainActor
final class PlaybackSeekResumeTests: XCTestCase {
    private static func ffmpeg() -> String? {
        ["/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg", "/usr/bin/ffmpeg"]
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    private func makeClip() throws -> URL {
        guard let ffmpeg = Self.ffmpeg() else { throw XCTSkip("ffmpeg unavailable") }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("sdr2hdr-seek-resume-12s.mp4")
        if FileManager.default.fileExists(atPath: url.path) { return url }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: ffmpeg)
        process.arguments = ["-hide_banner", "-loglevel", "error", "-y", "-f", "lavfi", "-i", "testsrc2=size=64x36:rate=24",
                             "-t", "12", "-an", "-c:v", "libx264", "-g", "24", "-pix_fmt", "yuv420p",
                             "-color_primaries", "bt709", "-color_trc", "bt709", "-colorspace", "bt709", "-color_range", "tv",
                             url.path]
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw XCTSkip("ffmpeg could not make the clip") }
        return url
    }

    private func wait(seconds: Double, until condition: () -> Bool = { false }) async {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end, !condition() { try? await Task.sleep(nanoseconds: 20_000_000) }
    }

    private func readyController() async throws -> PlaybackController {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("Metal unavailable") }
        let controller = try await PlaybackController.make(url: try makeClip(), configuration: .calibratedV4, device: device)
        controller.prepare()
        await wait(seconds: 5) { controller.isReady }
        XCTAssertTrue(controller.isReady)
        return controller
    }

    func testArrowSeekWhilePlayingKeepsPlaying() async throws {
        let controller = try await readyController()
        defer { controller.stop() }
        controller.play()
        await wait(seconds: 0.6)
        XCTAssertTrue(controller.isPlaying)
        let before = controller.currentSeconds
        controller.seek(by: 5)
        await wait(seconds: 3) { controller.isPlaying && controller.currentSeconds > before + 4 }
        XCTAssertGreaterThan(controller.currentSeconds, before + 4)
        XCTAssertTrue(controller.isPlaying, "playback stopped after an arrow-key seek")
        controller.seek(by: -5)
        await wait(seconds: 3) { controller.isPlaying && controller.currentSeconds < before + 3 }
        XCTAssertTrue(controller.isPlaying, "playback stopped after a backward arrow-key seek")
    }

    func testArrowSeekWhilePausedStaysPaused() async throws {
        let controller = try await readyController()
        defer { controller.stop() }
        controller.seek(by: 5)
        await wait(seconds: 1.5)
        XCTAssertFalse(controller.isPlaying)
        XCTAssertEqual(controller.currentSeconds, 5, accuracy: 0.1)
    }

    func testVolumeMuteAndSpeakerSymbol() async throws {
        let controller = try await readyController()
        defer { controller.stop() }
        var reports: [(Float, Bool)] = []
        controller.onVolumeChanged = { reports.append(($0, $1)) }
        controller.setVolume(1.7)
        XCTAssertEqual(controller.volume, 1)
        controller.setVolume(0.4)
        controller.toggleMute()
        XCTAssertTrue(controller.isMuted)
        XCTAssertEqual(PlaybackBarView.speakerSymbol(volume: controller.volume, muted: true), "speaker.slash.fill")
        // Up from a mute brings the kept volume back, not 0.05.
        controller.setVolume(delta: 0.05)
        XCTAssertFalse(controller.isMuted)
        XCTAssertEqual(controller.volume, 0.4, accuracy: 0.0001)
        controller.setVolume(delta: -0.05)
        XCTAssertEqual(controller.volume, 0.35, accuracy: 0.0001)
        XCTAssertEqual(reports.count, 5)
        XCTAssertEqual(PlaybackBarView.speakerSymbol(volume: 0.35, muted: false), "speaker.wave.2.fill")
        XCTAssertEqual(PlaybackBarView.speakerSymbol(volume: 0, muted: false), "speaker.slash.fill")
    }

    func testSpeedSurvivesASeekAndStaysInRange() async throws {
        let controller = try await readyController()
        defer { controller.stop() }
        controller.changePlaybackRate(steps: 2)
        XCTAssertEqual(controller.playbackRate, 1.5)
        controller.play()
        await wait(seconds: 0.4)
        XCTAssertEqual(controller.player.rate, 1.5)
        controller.seek(by: 3)
        await wait(seconds: 3) { controller.player.rate != 0 }
        XCTAssertEqual(controller.player.rate, 1.5, "a seek must keep the chosen speed")
        controller.changePlaybackRate(steps: 20)
        XCTAssertEqual(controller.playbackRate, 2)
        controller.changePlaybackRate(steps: -20)
        XCTAssertEqual(controller.playbackRate, 0.25)
        controller.setPlaybackRate(1)
        XCTAssertEqual(controller.player.rate, 1)
    }

    func testFrameStepPausesAndMovesOneFrame() async throws {
        let controller = try await readyController()
        defer { controller.stop() }
        controller.seek(toSeconds: 2)
        await wait(seconds: 1.5)
        let start = controller.currentSeconds
        controller.step(frames: 1)
        await wait(seconds: 1.5) { controller.currentSeconds > start + 0.01 }
        XCTAssertEqual(controller.currentSeconds - start, 1.0 / 24, accuracy: 0.01)
        XCTAssertFalse(controller.isPlaying)
        controller.step(frames: -1)
        await wait(seconds: 1.5) { controller.currentSeconds < start + 0.01 }
        XCTAssertEqual(controller.currentSeconds, start, accuracy: 0.01)
    }
}
