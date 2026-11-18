import Metal
import simd
import XCTest
@testable import HDRCore

/// The two frozen v10 candidates, both of which beat v6 and v9 on the v10
/// one-shot Test (`results/youtube-lut-v2/test.json`, `CANDIDATE_BEATS_V9`).
/// Until the owner chooses one by eye, both are opt-in experimental presets:
/// - `experimental-youtube-v10-selected`: `lut-v2-offsets_t100_l1150`
///   (`results/youtube-lut-v2/selected.json`);
/// - `experimental-youtube-v10-rival709`: `lut-v2-709_t100_l1150`
///   (`results/youtube-lut-v2/rival-709.json`).
final class YouTubeV10PresetTests: XCTestCase {
    private let decode = HDRTransferFunction.youtubeHLGInverseLuminanceGain

    private struct Candidate {
        let name: String
        let preset: HDRConfiguration
        let table: HDRYouTubeTrimTable
        /// The pinned presentation peak, in SDR-white multiples.
        let peak: Float
    }

    private let selected = Candidate(name: "experimental-youtube-v10-selected", preset: .experimentalYouTubeV10Selected,
                                     table: .lutV2Offsets, peak: 5.382)
    private let rival709 = Candidate(name: "experimental-youtube-v10-rival709", preset: .experimentalYouTubeV10Rival709,
                                     table: .lutV2Chroma709, peak: 5.251)

    // MARK: - Frozen shape

    func testV10SelectedIsItsFrozenShapeOnV6() throws { try assertFrozenShapeOnV6(selected) }
    func testV10Rival709IsItsFrozenShapeOnV6() throws { try assertFrozenShapeOnV6(rival709) }

    /// v6's seven curve values plus the frozen level, tone 1, chroma 1 and table.
    private func assertFrozenShapeOnV6(_ candidate: Candidate, file: StaticString = #filePath, line: UInt = #line) throws {
        let name = candidate.name
        XCTAssertTrue(HDRPresetResolver.supportedPresetNames.contains(name), file: file, line: line)
        XCTAssertTrue(HDRPresetResolver.youtubeDecodePresets.contains(name), file: file, line: line)
        XCTAssertTrue(HDRPresetResolver.youtubeTrimPresets.contains(name), file: file, line: line)
        let preset = try XCTUnwrap(HDRPresetResolver.configuration(for: name), file: file, line: line).validated()
        XCTAssertEqual(preset, candidate.preset, file: file, line: line)
        XCTAssertEqual(preset.youtubeOutputLevel, 6.933975, file: file, line: line)
        XCTAssertEqual(preset.youtubeToneTrim, 1, file: file, line: line)
        XCTAssertEqual(preset.youtubeChromaTrim, 1, file: file, line: line)
        XCTAssertEqual(preset.youtubeTrimTable, candidate.table, file: file, line: line)
        XCTAssertLessThan(preset.youtubePeakScale, 1, "the LUT darkens bright colours", file: file, line: line)
        var rest = preset
        rest.youtubeOutputLevel = HDRConfiguration.calibratedV6YouTube.youtubeOutputLevel
        rest.youtubeToneTrim = 0
        rest.youtubeChromaTrim = 0
        rest.youtubeTrimTable = .grid
        rest.youtubePeakScale = 1
        XCTAssertEqual(rest, .calibratedV6YouTube, "v6's seven curve values", file: file, line: line)
    }

    // MARK: - Decode

    func testV10SelectedFollowsTheDecode() { assertFollowsTheDecode(selected) }
    func testV10Rival709FollowsTheDecode() { assertFollowsTheDecode(rival709) }

    /// Like v7, v8 and v9 it belongs to youtube-hlg-v2.
    private func assertFollowsTheDecode(_ candidate: Candidate, file: StaticString = #filePath, line: UInt = #line) {
        let name = candidate.name
        XCTAssertEqual(HDRPresetResolver.configuration(for: name, decode: .youtubeHLGDerivedInverseLuminanceGain), candidate.preset,
                       file: file, line: line)
        XCTAssertEqual(HDRPresetResolver.configuration(for: " \(name.uppercased()) ", decode: .youtubeHLGDerivedInverseLuminanceGain),
                       candidate.preset, file: file, line: line)
        XCTAssertEqual(HDRPresetResolver.configuration(for: name, decode: .youtubeHLGDerivedInverse), .calibratedV6YouTube,
                       file: file, line: line)
        XCTAssertEqual(HDRPresetResolver.configuration(for: name, decode: .default), .calibratedV5, file: file, line: line)
        XCTAssertEqual(HDRPresetResolver.configuration(for: name, decode: .bt709InverseOETFShadowToe), .calibratedV5,
                       file: file, line: line)
    }

    // MARK: - Peak

    func testV10SelectedPresentationPeakIsItsRealPeak() { assertPresentationPeakIsItsRealPeak(selected) }
    func testV10Rival709PresentationPeakIsItsRealPeak() { assertPresentationPeakIsItsRealPeak(rival709) }

    /// The presentation maps from the real 65^3 peak (colour step and P3
    /// limit included): the scale is the smallest three-decimal value whose
    /// peak is at or above the observed one. The core's ceiling, level x
    /// headroom (8.17x, what Test scored), is unchanged.
    /// Printed observed peaks (2026-11-18): selected 5.3774714 (0.65846 of
    /// the ceiling, scale 0.659), rival709 5.2468963 (0.64248, scale 0.643),
    /// both at the code (1, 1, 0.75); white reaches 5.1696 in both.
    private func assertPresentationPeakIsItsRealPeak(_ candidate: Candidate, file: StaticString = #filePath, line: UInt = #line) {
        let preset = candidate.preset
        let ceiling = preset.effectiveOutputCeiling(for: decode)
        let peak = preset.effectivePresentationPeak(for: decode)
        let observed = TrimTestSupport.observedPeak(preset)
        XCTAssertEqual(ceiling, 8.17, accuracy: 0.01, file: file, line: line)
        XCTAssertLessThanOrEqual(observed, peak, file: file, line: line)
        XCTAssertLessThan(ceiling * (preset.youtubePeakScale - 0.001), observed, "smallest three-decimal scale", file: file, line: line)
        XCTAssertEqual(preset.youtubePeakScale * 1000, (preset.youtubePeakScale * 1000).rounded(), accuracy: 1e-3,
                       "three decimals", file: file, line: line)
        XCTAssertEqual(peak, candidate.peak, accuracy: 0.005, file: file, line: line)
        // Without the trim (the other decodes, the SDR fallback) the scale does not apply.
        XCTAssertEqual(preset.effectivePresentationPeak(for: .youtubeHLGInverse), preset.effectiveOutputCeiling(for: .youtubeHLGInverse),
                       file: file, line: line)
        var untrimmed = preset
        untrimmed.youtubeToneTrim = 0
        XCTAssertEqual(untrimmed.effectivePresentationPeak(for: decode), untrimmed.effectiveOutputCeiling(for: decode),
                       file: file, line: line)
    }

    // MARK: - GPU

    func testV10SelectedGPUPeakStaysUnderThePresentationPeak() throws { try assertGPUPeakStaysUnderThePresentationPeak(selected) }
    func testV10Rival709GPUPeakStaysUnderThePresentationPeak() throws { try assertGPUPeakStaysUnderThePresentationPeak(rival709) }

    /// The GPU path at the brightest codes stays at or under the presentation
    /// peak: the yellow-white (1, 1, 0.75) where the 65^3 sweep peaks (blue
    /// 191, the table's knot 12), the knots beside it, and white. The peak
    /// code comes within 1% of it.
    private func assertGPUPeakStaysUnderThePresentationPeak(_ candidate: Candidate,
                                                            file: StaticString = #filePath, line: UInt = #line) throws {
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice(), file: file, line: line)
        var preset = candidate.preset
        preset.sdrTransferInterpretation = .youtubeHLGDerivedInverseLuminanceGain
        let peak = preset.effectivePresentationPeak(for: decode)
        for bgr: (UInt8, UInt8, UInt8) in [(191, 255, 255), (175, 255, 255), (207, 255, 255), (223, 255, 255), (255, 255, 255)] {
            let processor = try HDRProcessor(device: device, configuration: preset)
            let gpu = try TrimTestSupport.firstPixel(processor, try TrimTestSupport.makeBGRA(size: 2, bgr: bgr), device: device)
            let brightest = max(gpu[0], max(gpu[1], gpu[2]))
            XCTAssertLessThanOrEqual(brightest, peak, "bgr=\(bgr)", file: file, line: line)
            XCTAssertGreaterThan(brightest, 4.5, "bgr=\(bgr): bright output", file: file, line: line)
            if bgr == (191, 255, 255) {
                XCTAssertGreaterThan(brightest, peak * 0.99, "the sweep's brightest code", file: file, line: line)
            }
        }
    }

    // MARK: - Defaults

    /// Neither candidate becomes a default.
    func testProductionDefaultIsStillV5() {
        XCTAssertEqual(HDRPresetResolver.productionDefault, "calibrated-v5")
    }
}
