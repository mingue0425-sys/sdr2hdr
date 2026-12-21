import HDRCore
@testable import HDRPlayerKit
import Metal
import XCTest

/// `--shoulder bt2390`: the BT.2390 EETF of `dataset/analysis/v10_onscreen.py`
/// as an opt-in presentation shoulder, and `--blind-ab-shoulder` to compare it.
final class BT2390ShoulderTests: XCTestCase {
    private func bt2390(_ y: Float, _ mastering: Float, _ display: Float) -> Float {
        EDRDisplayMapper.bt2390Luminance(y, mastering: mastering, display: display)
    }

    private func shown(_ y: Float, _ mastering: Float, _ display: Float, _ shoulder: HDRShoulder) -> Float {
        EDRDisplayMapper.mapLuminance(y, masteringHeadroom: mastering, displayHeadroom: display,
                                      perceptualImpact: HDRImpact.vivid.strength, shoulder: shoulder)
    }

    /// Values from `eetf()` in v10_onscreen.py (float64), so the port is the measured curve.
    func testMatchesTheSpikeImplementation() {
        let cases: [(Float, Float, Float, [Float])] = [
            (4.569, 2.0, 1.314566, [0.5, 0.9, 1.0, 1.2, 1.480249, 1.767244, 1.967284, 1.998952, 2.0]),
            (6.933975, 2.0, 1.059168, [0.5, 0.9, 1.0, 1.190561, 1.414059, 1.659155, 1.888083, 1.967545, 2.0]),
            (4.569, 1.5, 0.846625, [0.5, 0.89809, 0.98468, 1.124052, 1.268013, 1.399789, 1.486231, 1.499561, 1.5]),
        ]
        for (mastering, display, knee, expected) in cases {
            let inputs: [Float] = [0.5, 0.9, 1.0, 1.2, 1.5, 2.0, 3.0, 4.0, mastering]
            XCTAssertEqual(EDRDisplayMapper.bt2390Knee(mastering: mastering, display: display), knee, accuracy: 2e-4)
            for (input, value) in zip(inputs, expected) {
                XCTAssertEqual(bt2390(input, mastering, display), value, accuracy: 5e-4, "M \(mastering) D \(display) y \(input)")
            }
        }
    }

    func testIsMonotonicMapsThePeakToTheDisplayAndClipsAbove() {
        for mastering: Float in [4.569, 5.382, 6.933975] {
            for display: Float in [1.25, 1.5, 2.0, 3.5] {
                var previous: Float = -1
                for step in 0...400 {
                    let y = Float(step) / 400 * mastering
                    let mapped = bt2390(y, mastering, display)
                    XCTAssertGreaterThanOrEqual(mapped, previous - 1e-5)
                    XCTAssertLessThanOrEqual(mapped, min(y, display) + 1e-4)
                    previous = mapped
                }
                XCTAssertEqual(bt2390(mastering, mastering, display), display, accuracy: 1e-3)
                XCTAssertEqual(bt2390(mastering * 2, mastering, display), display, accuracy: 1e-3)
            }
        }
    }

    /// The paste's complaint about the standard/vivid shoulder: its slope
    /// jumps at SDR white. BT.2390 has unit slope at its knee on both sides.
    func testSlopeIsContinuousAtTheKnee() {
        for (mastering, display) in [(Float(5.382), Float(2.0)), (6.933975, 2.0), (5.382, 1.5)] {
            let knee = EDRDisplayMapper.bt2390Knee(mastering: mastering, display: display)
            let h: Float = 0.01
            let below = (bt2390(knee, mastering, display) - bt2390(knee - h, mastering, display)) / h
            let above = (bt2390(knee + h, mastering, display) - bt2390(knee, mastering, display)) / h
            XCTAssertEqual(below, 1, accuracy: 0.01)
            XCTAssertEqual(above, 1, accuracy: 0.03, "M \(mastering) D \(display)")
        }
        // The vivid rational/log blend for comparison: about 1 below SDR white, about 0.71 above.
        let vivid = HDRImpact.vivid.strength
        let above = (EDRDisplayMapper.mapLuminance(1.01, masteringHeadroom: 5.382, displayHeadroom: 2, perceptualImpact: vivid) - 1) / 0.01
        XCTAssertLessThan(above, 0.8)
    }

    /// As in the spike the knee is not clamped: at 2.0x against v10's peak it
    /// sits above SDR white, at 1.5x below it (the top of the SDR range dims).
    func testKneePositionIsTheSpikes() {
        XCTAssertGreaterThan(EDRDisplayMapper.bt2390Knee(mastering: 5.382, display: 2.0), 1)
        XCTAssertLessThan(EDRDisplayMapper.bt2390Knee(mastering: 5.382, display: 1.5), 1)
        XCTAssertEqual(bt2390(0.5, 5.382, 2.0), 0.5)
        XCTAssertLessThan(bt2390(1.0, 5.382, 1.5), 1)
    }

    func testStandardShoulderIsUnchangedAndDisplayAboveThePeakIsIdentity() {
        for y: Float in [0.5, 1.0, 1.5, 3.0, 5.0] {
            XCTAssertEqual(
                EDRDisplayMapper.mapLuminance(y, masteringHeadroom: 5.382, displayHeadroom: 2, perceptualImpact: 0.65, shoulder: .standard),
                EDRDisplayMapper.mapLuminance(y, masteringHeadroom: 5.382, displayHeadroom: 2, perceptualImpact: 0.65))
            XCTAssertEqual(shown(y, 5.382, 8, .bt2390), min(y, 5.382))
        }
    }

    /// The shoulder on screen never dims the SDR range or falls below the
    /// standard one, and stays monotonic and inside the display.
    func testBT2390ModeNeverDimsBelowStandard() {
        for mastering: Float in [4.569, 5.382, 6.933975] {
            for display: Float in [1, 1.05, 1.1, 1.3, 1.5, 1.7, 1.8, 2, 3.5] {
                var previous: Float = -1
                for step in 0...700 {
                    let y = Float(step) / 100
                    let mapped = shown(y, mastering, display, .bt2390)
                    if y <= 1 { XCTAssertEqual(mapped, y) }
                    XCTAssertGreaterThanOrEqual(mapped, shown(y, mastering, display, .standard))
                    XCTAssertGreaterThanOrEqual(mapped, previous - 1e-4)
                    XCTAssertLessThanOrEqual(mapped, min(y, display) + 1e-4)
                    previous = mapped
                }
            }
        }
        // Where the headroom allows it, the highlights are the BT.2390 ones.
        XCTAssertEqual(shown(2, 5.382, 2, .bt2390), bt2390(2, 5.382, 2))
        XCTAssertGreaterThan(shown(2, 5.382, 2, .bt2390), shown(2, 5.382, 2, .standard) + 0.2)
    }

    func testGPUMatchesTheScalarMapper() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("Metal unavailable") }
        let renderer = try HDRPresentationRenderer(device: device)
        let values: [Float] = [0.25, 0.9, 1.0, 1.2, 1.5, 2.0, 3.0, 4.5]
        let width = values.count
        let srcDesc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: width, height: 1, mipmapped: false)
        srcDesc.usage = [.shaderRead]
        srcDesc.storageMode = .shared
        let dstDesc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: width, height: 1, mipmapped: false)
        dstDesc.usage = [.renderTarget, .shaderRead]
        dstDesc.storageMode = .shared
        let source = try XCTUnwrap(device.makeTexture(descriptor: srcDesc))
        let target = try XCTUnwrap(device.makeTexture(descriptor: dstDesc))
        let queue = try XCTUnwrap(device.makeCommandQueue())
        // Neutral pixels: luminance = value, so the chroma step does nothing.
        var input = values.flatMap { [Float16($0), Float16($0), Float16($0), Float16(1)] }
        source.replace(region: MTLRegionMake2D(0, 0, width, 1), mipmapLevel: 0, withBytes: &input, bytesPerRow: width * 8)
        for display: Float in [1.3, 2.0] { for shoulder in HDRShoulder.allCases {
            let cmd = try XCTUnwrap(queue.makeCommandBuffer())
            renderer.encodeOffscreen(
                texture: source, to: target, commandBuffer: cmd,
                sourceSize: CGSize(width: width, height: 1), drawableSize: CGSize(width: width, height: 1),
                orientation: .identity, fallbackToSDR: false,
                masteringHeadroom: 5.382, displayHeadroom: display,
                perceptualImpact: HDRImpact.vivid.strength, shoulder: shoulder)
            cmd.commit()
            cmd.waitUntilCompleted()
            var out = [Float16](repeating: 0, count: width * 4)
            target.getBytes(&out, bytesPerRow: width * 8, from: MTLRegionMake2D(0, 0, width, 1), mipmapLevel: 0)
            for (i, value) in values.enumerated() {
                // The source is half float too: map the value the shader saw.
                let expected = EDRDisplayMapper.mapLuminance(Float(Float16(value)), masteringHeadroom: 5.382, displayHeadroom: display,
                                                             perceptualImpact: HDRImpact.vivid.strength, shoulder: shoulder)
                XCTAssertEqual(Float(out[i * 4 + 1]), expected, accuracy: 2e-3, "\(shoulder) D \(display) y \(value)")
            }
        } }
    }

    func testOptions() throws {
        let plain = try PlayerOptions.parse(arguments: ["HDRPlayer", "/tmp/video.mp4"])
        XCTAssertEqual(plain.shoulder, .standard)
        let chosen = try PlayerOptions.parse(arguments: ["HDRPlayer", "/tmp/video.mp4", "--shoulder", "BT2390"])
        XCTAssertEqual(chosen.shoulder, .bt2390)
        // Presentation only: the converted picture's configuration is the same.
        XCTAssertEqual(try chosen.baseConfiguration(), try plain.baseConfiguration())
        XCTAssertThrowsError(try PlayerOptions.parse(arguments: ["HDRPlayer", "/tmp/video.mp4", "--shoulder", "hermite"]))

        let log = FileManager.default.temporaryDirectory.appendingPathComponent("bt2390-blind-\(UUID().uuidString)").path
        let blind = try PlayerOptions.parse(arguments: ["HDRPlayer", "/tmp/video.mp4", "--blind-ab-shoulder", "standard,bt2390", "--blind-ab-log", log])
        XCTAssertTrue(blind.blindABComparesShoulders)
        XCTAssertEqual(blind.blindAB, BlindABPair(first: "standard", second: "bt2390"))
        XCTAssertThrowsError(try PlayerOptions.parse(arguments: ["HDRPlayer", "/tmp/video.mp4", "--blind-ab-shoulder", "bt2390,bt2390", "--blind-ab-log", log]))
        XCTAssertThrowsError(try PlayerOptions.parse(arguments: ["HDRPlayer", "/tmp/video.mp4", "--blind-ab-shoulder", "standard,vivid", "--blind-ab-log", log]))
        XCTAssertThrowsError(try PlayerOptions.parse(arguments: [
            "HDRPlayer", "/tmp/video.mp4", "--blind-ab", "calibrated-v10-youtube,calibrated-v9-youtube",
            "--blind-ab-shoulder", "standard,bt2390", "--blind-ab-log", log]))
        try? FileManager.default.removeItem(atPath: log)
    }

    @MainActor
    func testBlindShoulderSessionPicksAShoulder() throws {
        let log = FileManager.default.temporaryDirectory.appendingPathComponent("bt2390-app-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: log) }
        let options = try PlayerOptions.parse(arguments: ["HDRPlayer", "/tmp/video.mp4", "--blind-ab-shoulder", "standard,bt2390",
                                                          "--blind-ab-log", log, "--blind-ab-seed", "7"])
        let app = HDRPlayerApplication(options: options)
        XCTAssertEqual(app.options.preset, options.preset)
        let session = BlindABSession(presets: try XCTUnwrap(options.blindAB), seed: 7,
                                     logDirectory: URL(fileURLWithPath: log, isDirectory: true), now: { Date() })
        XCTAssertEqual(app.options.shoulder.rawValue, session.activePreset)
    }
}
