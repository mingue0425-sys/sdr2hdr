import Metal
import simd
import XCTest
@testable import HDRCore

/// `calibrated-v9-youtube`: `lut_t095_l1150` of the v9 static-LUT search
/// (`results/youtube-lut-v1/selected.json`), which beat v6 and v8 on the v9
/// one-shot Test (`results/youtube-lut-v1/test.json`).
final class YouTubeV9PresetTests: XCTestCase {
    private let decode = HDRTransferFunction.youtubeHLGInverseLuminanceGain

    /// The largest channel the core emits over a sweep of SDR codes (knots of
    /// the 17^3 table and three points between each pair of them), at
    /// temporal adaptation 1. The darkest scene average the state reaches
    /// (0.001) adapts to just below 1, so no scene raises the highlight
    /// strength above this. Scene statistics move only the shadow band, and
    /// the area and skin reductions only lower the output.
    private func observedPeak(_ preset: HDRConfiguration, steps: Int = 64) -> Float {
        var configuration = preset
        configuration.sdrTransferInterpretation = .youtubeHLGDerivedInverseLuminanceGain
        let strongest: Float = 1
        XCTAssertLessThanOrEqual(HDRTemporalControlState.adaptation(for: 0.001), strongest)
        var peak: Float = 0
        for r in 0...steps { for g in 0...steps { for b in 0...steps {
            let code = SIMD3<Float>(Float(r), Float(g), Float(b)) / Float(steps)
            let out = HDRReference.process(signalRGB: code, configuration: configuration, temporalAdaptation: strongest)
            peak = max(peak, max(out.x, max(out.y, out.z)))
        } } }
        return peak
    }

    func testV9IsLutT095L1150OnV6() throws {
        let name = "calibrated-v9-youtube"
        XCTAssertTrue(HDRPresetResolver.supportedPresetNames.contains(name))
        XCTAssertTrue(HDRPresetResolver.youtubeDecodePresets.contains(name))
        XCTAssertTrue(HDRPresetResolver.youtubeTrimPresets.contains(name))
        let preset = try XCTUnwrap(HDRPresetResolver.configuration(for: name)).validated()
        XCTAssertEqual(preset, .calibratedV9YouTube)
        XCTAssertEqual(preset.youtubeOutputLevel, 6.8148537)
        XCTAssertEqual(preset.youtubeToneTrim, 0.95)
        XCTAssertEqual(preset.youtubeChromaTrim, 1)
        XCTAssertEqual(preset.youtubeTrimTable, .lut)
        var rest = preset
        rest.youtubeOutputLevel = HDRConfiguration.calibratedV6YouTube.youtubeOutputLevel
        rest.youtubeToneTrim = 0
        rest.youtubeChromaTrim = 0
        rest.youtubeTrimTable = .grid
        rest.youtubePeakScale = 1
        XCTAssertEqual(rest, .calibratedV6YouTube, "v6's seven curve values")
    }

    /// Like v7 and v8 it belongs to youtube-hlg-v2.
    func testV9FollowsTheDecode() {
        let name = "calibrated-v9-youtube"
        XCTAssertEqual(HDRPresetResolver.configuration(for: name, decode: .youtubeHLGDerivedInverseLuminanceGain), .calibratedV9YouTube)
        XCTAssertEqual(HDRPresetResolver.configuration(for: " Calibrated-V9-YouTube ", decode: .youtubeHLGDerivedInverseLuminanceGain),
                       .calibratedV9YouTube)
        XCTAssertEqual(HDRPresetResolver.configuration(for: name, decode: .youtubeHLGDerivedInverse), .calibratedV6YouTube)
        XCTAssertEqual(HDRPresetResolver.configuration(for: name, decode: .default), .calibratedV5)
    }

    /// The LUT only darkens, by different amounts per colour, so level x
    /// headroom (8.03x SDR white) overstates v9's peak: the brightest output
    /// is a slightly yellow white near 5.73x. The presentation maps from the
    /// real peak; the core's own ceiling (what Test scored) is unchanged.
    func testV9PresentationPeakIsItsRealPeak() {
        let v9 = HDRConfiguration.calibratedV9YouTube
        let peak = v9.effectivePresentationPeak(for: decode)
        let observed = observedPeak(v9)
        XCTAssertLessThanOrEqual(observed, peak)
        XCTAssertGreaterThan(observed, peak * 0.99)
        XCTAssertEqual(v9.effectiveOutputCeiling(for: decode), 8.03, accuracy: 0.01)
        XCTAssertEqual(peak, 5.74, accuracy: 0.02)
        // Without the trim (the other decodes, the SDR fallback) the scale does not apply.
        XCTAssertEqual(v9.effectivePresentationPeak(for: .youtubeHLGInverse), v9.effectiveOutputCeiling(for: .youtubeHLGInverse))
        var untrimmed = v9
        untrimmed.youtubeToneTrim = 0
        XCTAssertEqual(untrimmed.effectivePresentationPeak(for: decode), untrimmed.effectiveOutputCeiling(for: decode))
    }

    /// The GPU path at v9's brightest codes (the near-white knot (1, 1, 0.875)
    /// and white) stays at or under the presentation peak.
    func testV9GPUPeakStaysUnderThePresentationPeak() throws {
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        var v9 = HDRConfiguration.calibratedV9YouTube
        v9.sdrTransferInterpretation = .youtubeHLGDerivedInverseLuminanceGain
        let peak = v9.effectivePresentationPeak(for: decode)
        for bgr: (UInt8, UInt8, UInt8) in [(223, 255, 255), (255, 255, 255), (239, 255, 255)] {
            let processor = try HDRProcessor(device: device, configuration: v9)
            let gpu = try TrimTestSupport.firstPixel(processor, try TrimTestSupport.makeBGRA(size: 2, bgr: bgr), device: device)
            XCTAssertLessThanOrEqual(max(gpu[0], max(gpu[1], gpu[2])), peak, "bgr=\(bgr)")
            XCTAssertGreaterThan(max(gpu[0], max(gpu[1], gpu[2])), 4.5, "bgr=\(bgr): bright output")
        }
    }

    /// The grid presets reach within 1% of level x headroom: their peak is their ceiling.
    func testGridPresetsPresentTheirCeiling() {
        for preset in [HDRConfiguration.calibratedV6YouTube, .calibratedV7YouTube, .calibratedV8YouTube, .experimentalYouTubeToneTrim] {
            XCTAssertEqual(preset.youtubePeakScale, 1)
            let ceiling = preset.effectiveOutputCeiling(for: decode)
            XCTAssertEqual(preset.effectivePresentationPeak(for: decode), ceiling)
            let observed = observedPeak(preset, steps: 32)
            XCTAssertLessThanOrEqual(observed, ceiling)
            XCTAssertGreaterThan(observed, ceiling * 0.98)
        }
    }

    /// The experimental LUT preset (full strength at v6's level) gets its real peak too.
    func testExperimentalLUTPresentationPeakIsItsRealPeak() {
        let preset = HDRConfiguration.experimentalYouTubeLUT
        let peak = preset.effectivePresentationPeak(for: decode)
        let observed = observedPeak(preset)
        XCTAssertLessThanOrEqual(observed, peak)
        XCTAssertGreaterThan(observed, peak * 0.99)
    }

    func testPeakScaleIsValidated() {
        var preset = HDRConfiguration.calibratedV9YouTube
        preset.youtubePeakScale = 0
        XCTAssertThrowsError(try preset.validated())
        preset.youtubePeakScale = 1.01
        XCTAssertThrowsError(try preset.validated())
    }
}
