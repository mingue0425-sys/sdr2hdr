import CoreVideo
import Metal
import simd
import XCTest
@testable import HDRCore

/// Area-aware highlights: small bright lights keep their expansion, broad
/// bright surfaces keep only part of it.
final class AreaAwareHighlightTests: XCTestCase {
    private func config(_ awareness: Float) -> HDRConfiguration {
        var configuration = HDRConfiguration.calibratedV5
        // No output clamp at white: the assertions are about the curve's expansion.
        configuration.masteringHeadroom = max(configuration.masteringHeadroom,
                                              configuration.peakNits / configuration.paperWhiteNits)
        configuration.highlightAreaAwareness = awareness
        return configuration
    }

    private func luminance(_ output: SIMD4<Float>) -> Float {
        simd_dot(simd_inverse(HDRColorMath.bt709ToBT2020) * SIMD3(output.x, output.y, output.z), HDRColorMath.bt709Luminance)
    }

    // MARK: - Setting

    func testPresetsLeaveItOff() {
        for name in HDRPresetResolver.supportedPresetNames {
            XCTAssertEqual(HDRPresetResolver.configuration(for: name)?.highlightAreaAwareness, 0, name)
        }
        XCTAssertThrowsError(try config(1.5).validated())
        XCTAssertThrowsError(try config(-0.1).validated())
        XCTAssertNoThrow(try config(1).validated())
    }

    // MARK: - CPU reference

    func testMaskSizeClampsToSmallFrames() {
        XCTAssertTrue(HDRReference.highlightAreaMaskSize(width: 1920, height: 1080) == (121, 68))
        XCTAssertTrue(HDRReference.highlightAreaMaskSize(width: 320, height: 180) == (121, 68))
        XCTAssertTrue(HDRReference.highlightAreaMaskSize(width: 16, height: 16) == (16, 16))
        XCTAssertTrue(HDRReference.highlightAreaMaskSize(width: 8, height: 4) == (8, 4))
        XCTAssertEqual(HDRReference.highlightAreaMaskSize(width: 7680, height: 1080).width, 256)
    }

    func testZeroAwarenessOrZeroMaskChangesNothing() {
        for v: Float in [0.1, 0.5, 0.8, 1.0] {
            let s = SIMD3<Float>(repeating: v)
            let base = HDRReference.process(signalRGB: s, configuration: config(0))
            XCTAssertEqual(HDRReference.process(signalRGB: s, configuration: config(0), highlightArea: 1), base)
            XCTAssertEqual(HDRReference.process(signalRGB: s, configuration: config(1), highlightArea: 0), base)
        }
    }

    func testBroadWhiteKeepsAQuarterOfItsExpansion() {
        let white = SIMD3<Float>(repeating: 1)
        let off = luminance(HDRReference.process(signalRGB: white, configuration: config(0)))
        let on = luminance(HDRReference.process(signalRGB: white, configuration: config(1), highlightArea: 1))
        XCTAssertGreaterThan(off, 2, "the fixture must exercise expansion")
        XCTAssertEqual(off, HDRReference.toneExpand(1, configuration: config(0)), accuracy: 1e-3,
                       "the fixture must not clamp white")
        // Expansion above the bright knee is what gets reduced.
        let knee = HDRReference.toneExpand(HDRReference.highlightAreaKnee(configuration: config(0)), configuration: config(0))
        XCTAssertLessThan(knee, off * 0.5, "most of white's expansion lies above the knee")
        XCTAssertEqual(on, knee + (off - knee) * 0.25, accuracy: 0.02)
        let half = luminance(HDRReference.process(signalRGB: white, configuration: config(0.5), highlightArea: 1))
        XCTAssertEqual(half, knee + (off - knee) * 0.625, accuracy: 0.02)
    }

    func testMidtonesAndShadowsInsideABroadAreaAreUntouched() {
        for v: Float in [0.02, 0.2, 0.5] {
            let s = SIMD3<Float>(repeating: v)
            XCTAssertEqual(HDRReference.process(signalRGB: s, configuration: config(1), highlightArea: 1),
                           HDRReference.process(signalRGB: s, configuration: config(0)), "\(v)")
        }
    }

    /// Letterbox bars next to a broad white picture stay exactly black.
    func testBlackBarsNextToABroadWhiteAreaStayBlack() {
        XCTAssertEqual(HDRReference.process(signalRGB: .zero, configuration: config(1), highlightArea: 1),
                       HDRReference.process(signalRGB: .zero, configuration: config(0)))
    }

    /// A broad surface never gets darker than its SDR value, and brighter
    /// source pixels never come out darker than dimmer ones.
    func testScaledExpansionStaysAboveSDRAndKeepsOrder() {
        var previous: Float = 0
        for step in 0...100 {
            let v = Float(step) / 100
            let s = SIMD3<Float>(repeating: v)
            let y = luminance(HDRReference.process(signalRGB: s, configuration: config(1), highlightArea: 1))
            XCTAssertGreaterThanOrEqual(y + 1e-5, HDRColorMath.inverseTransfer(v, function: .bt709), "\(v)")
            XCTAssertGreaterThanOrEqual(y + 1e-5, previous, "\(v)")
            previous = y
        }
    }

    /// 480x270 linear-luminance plane: mid grey 0.18 with a white square.
    private func squareMask(side: Int) -> (centre: Float, edge: Float, far: Float) {
        let width = 480, height = 270
        let left = 200, top = (height - side) / 2
        var plane = [Float](repeating: 0.18, count: width * height)
        for y in top..<(top + side) { for x in left..<(left + side) { plane[y * width + x] = 1 } }
        let configuration = config(1)
        let mask = HDRReference.highlightAreaMask(luminance: plane, width: width, height: height, configuration: configuration)
        let size = HDRReference.highlightAreaMaskSize(width: width, height: height)
        XCTAssertEqual(mask.count, size.width * size.height)
        func sample(_ x: Int, _ y: Int) -> Float {
            HDRReference.sampleHighlightAreaMask(mask, maskWidth: size.width, maskHeight: size.height,
                                                 x: x, y: y, width: width, height: height)
        }
        return (sample(left + side / 2, top + side / 2), sample(left, top + side / 2), sample(2, 2))
    }

    func testMaskSeparatesSpotsFromSurfacesWithoutARim() {
        XCTAssertLessThan(squareMask(side: 3).centre, 0.05, "about 1% of the height is a specular")
        let broad = squareMask(side: 135)
        XCTAssertGreaterThan(broad.centre, 0.95)
        // No rim: the border pixel gets the same reduction as the centre.
        XCTAssertGreaterThan(broad.edge, 0.9)
        XCTAssertEqual(HDRReference.highlightAreaReduction(mask: broad.edge, configuration: config(1)),
                       HDRReference.highlightAreaReduction(mask: broad.centre, configuration: config(1)), accuracy: 1e-4)
        XCTAssertEqual(HDRReference.highlightAreaReduction(mask: broad.centre, configuration: config(1)), 0.75, accuracy: 1e-4)
        XCTAssertEqual(HDRReference.highlightAreaReduction(mask: squareMask(side: 3).centre, configuration: config(1)), 0)
        XCTAssertLessThan(broad.far, 0.01)
        var previous: Float = 0
        for side in [3, 6, 12, 24, 48, 96, 135] {
            let m = squareMask(side: side).centre
            XCTAssertGreaterThanOrEqual(m, previous - 1e-6, "side \(side)")
            previous = m
        }
    }
}
