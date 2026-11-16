import CoreVideo
import Metal
import simd
import XCTest
@testable import HDRCore

/// The YouTube decode trim's second table (`HDRConfiguration.youtubeTrimTable = .lut`):
/// youtube-hlg-lut-v1, 17^3 knots over SDR R'G'B', in the slot of the 13x3
/// grid (`dataset/analysis/fit_youtube_lut.py`). The grid stays the default.
final class YouTubeTrimLUTTests: XCTestCase {
    private let youtube = HDRSDRTransferInterpretation.youtubeHLGDerivedInverseLuminanceGain

    private func configuration(tone: Float = 1, chroma: Float = 1, table: HDRYouTubeTrimTable = .lut) -> HDRConfiguration {
        var value = HDRConfiguration.calibratedV6YouTube
        value.sdrTransferInterpretation = youtube
        value.youtubeToneTrim = tone
        value.youtubeChromaTrim = chroma
        value.youtubeTrimTable = table
        return value
    }

    private func knot(_ r: Int, _ g: Int, _ b: Int) -> SIMD2<Float> {
        let n = HDRColorMath.youtubeTrimLUTKnots
        return HDRColorMath.youtubeTrimLUT[(r * n + g) * n + b]
    }

    func testTableMatchesTheFitRecord() throws {
        struct Record: Decodable {
            var knots: Int, luminance: [Float], chroma: [Float]
            var limits: [String: [Float]]
        }
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let record = try JSONDecoder().decode(
            Record.self, from: Data(contentsOf: root.appendingPathComponent("dataset/analysis/youtube-hlg-lut-v1.json")))
        XCTAssertEqual(record.knots, HDRColorMath.youtubeTrimLUTKnots)
        XCTAssertEqual(HDRColorMath.youtubeTrimLUT.count, 17 * 17 * 17)
        for (i, value) in HDRColorMath.youtubeTrimLUT.enumerated() {
            XCTAssertEqual(value.x, record.luminance[i], accuracy: 1e-6, "luminance \(i)")
            XCTAssertEqual(value.y, record.chroma[i], accuracy: 1e-6, "chroma \(i)")
        }
        let luminance = HDRColorMath.youtubeTrimLUT.map(\.x), chroma = HDRColorMath.youtubeTrimLUT.map(\.y)
        // Luminance: clipped to its limits, then shifted so its largest value is 0 (it never brightens).
        XCTAssertEqual(luminance.max(), 0)
        XCTAssertGreaterThanOrEqual(luminance.min() ?? -9, record.limits["luminance"]![0] - record.limits["luminance"]![1])
        XCTAssertGreaterThanOrEqual(chroma.min() ?? -9, record.limits["chroma"]![0])
        XCTAssertLessThanOrEqual(chroma.max() ?? 9, record.limits["chroma"]![1])
        XCTAssertLessThan(luminance.min() ?? 0, -0.05, "a table of zeros is no fit")
        // The black corner (every channel below 1/16) is the neutral knot's luminance and no chroma change.
        for r in 0...1 { for g in 0...1 { for b in 0...1 {
            XCTAssertEqual(knot(r, g, b), SIMD2(knot(1, 1, 1).x, 0), "(\(r), \(g), \(b))")
        } } }
    }

    func testCorrectionIsTrilinearAtAndBetweenKnots() {
        let at = HDRColorMath.youtubeTrimCorrection(SIMD3(4, 9, 12) / 16, table: .lut)
        XCTAssertEqual(at.x, knot(4, 9, 12).x, accuracy: 1e-5)
        XCTAssertEqual(at.y, knot(4, 9, 12).y, accuracy: 1e-5)
        let between = HDRColorMath.youtubeTrimCorrection(SIMD3(4, 9, 12.5) / 16, table: .lut)
        XCTAssertEqual(between.x, (knot(4, 9, 12).x + knot(4, 9, 13).x) / 2, accuracy: 1e-5)
        let corner = HDRColorMath.youtubeTrimCorrection(SIMD3(4.25, 9.5, 12.75) / 16, table: .lut)
        var expected = SIMD2<Float>.zero
        for (dr, wr) in [(0, Float(0.75)), (1, 0.25)] { for (dg, wg) in [(0, Float(0.5)), (1, 0.5)] {
            for (db, wb) in [(0, Float(0.25)), (1, 0.75)] { expected += knot(4 + dr, 9 + dg, 12 + db) * wr * wg * wb }
        } }
        XCTAssertEqual(corner.x, expected.x, accuracy: 1e-5)
        XCTAssertEqual(corner.y, expected.y, accuracy: 1e-5)
        // Out-of-range signal is clamped to the cube.
        XCTAssertEqual(HDRColorMath.youtubeTrimCorrection(SIMD3(1.4, -0.2, 2), table: .lut),
                       HDRColorMath.youtubeTrimCorrection(SIMD3(1, 0, 1), table: .lut))
    }

    func testGridStaysTheDefaultAndUnchanged() {
        XCTAssertEqual(HDRConfiguration().youtubeTrimTable, .grid)
        for preset: HDRConfiguration in [.calibratedV5, .calibratedV6YouTube, .calibratedV7YouTube, .experimentalYouTubeToneTrim] {
            XCTAssertEqual(preset.youtubeTrimTable, .grid)
        }
        for signal: SIMD3<Float> in [SIMD3(0.6, 0.5, 0.4), SIMD3(0.1, 0.8, 0.2), SIMD3(1, 1, 1)] {
            XCTAssertEqual(HDRColorMath.youtubeTrimCorrection(signal, table: .grid), HDRColorMath.youtubeTrimCorrection(signal))
        }
        let linear = SIMD3<Float>(0.2, 0.3, 0.1), signal = SIMD3<Float>(0.6, 0.5, 0.4)
        XCTAssertEqual(HDRColorMath.youtubeTrim(linear, signal: signal, tone: 1, chroma: 1, table: .grid),
                       HDRColorMath.youtubeTrim(linear, signal: signal, tone: 1, chroma: 1))
        XCTAssertNotEqual(HDRColorMath.youtubeTrim(linear, signal: signal, tone: 1, chroma: 1, table: .lut),
                          HDRColorMath.youtubeTrim(linear, signal: signal, tone: 1, chroma: 1))
    }

    /// `experimental-youtube-lut`: v6 with the LUT at full strength. Like the
    /// other trim presets it belongs to youtube-hlg-v2.
    func testExperimentalLUTPresetFollowsTheDecode() throws {
        let name = "experimental-youtube-lut"
        XCTAssertTrue(HDRPresetResolver.supportedPresetNames.contains(name))
        XCTAssertTrue(HDRPresetResolver.youtubeDecodePresets.contains(name))
        let preset = try XCTUnwrap(HDRPresetResolver.configuration(for: name)).validated()
        XCTAssertEqual(preset, .experimentalYouTubeLUT)
        XCTAssertEqual(preset.youtubeTrimTable, .lut)
        XCTAssertEqual(preset.youtubeToneTrim, 1)
        XCTAssertEqual(preset.youtubeChromaTrim, 1)
        var rest = preset
        rest.youtubeTrimTable = .grid
        rest.youtubeToneTrim = 0
        rest.youtubeChromaTrim = 0
        rest.youtubePeakScale = 1
        rest.youtubeOutputLevel = HDRConfiguration.calibratedV6YouTube.youtubeOutputLevel
        XCTAssertEqual(rest, .calibratedV6YouTube, "everything else is v6")
        XCTAssertEqual(HDRPresetResolver.configuration(for: name, decode: youtube), .experimentalYouTubeLUT)
        XCTAssertEqual(HDRPresetResolver.configuration(for: name, decode: .youtubeHLGDerivedInverse), .calibratedV6YouTube)
        XCTAssertEqual(HDRPresetResolver.configuration(for: name, decode: .default), .calibratedV5)
    }

    func testRampsStayMonotonic() {
        let lut = configuration()
        let ramps: [(String, (Float) -> SIMD3<Float>)] = [
            ("neutral", { SIMD3(repeating: $0) }), ("half red", { SIMD3($0, $0 / 2, $0 / 2) }), ("red", { SIMD3($0, 0, 0) }),
            ("green", { SIMD3(0, $0, 0) }), ("blue", { SIMD3(0, 0, $0) }), ("half blue", { SIMD3($0 / 2, $0 / 2, $0) })
        ]
        for (name, ramp) in ramps {
            var previous: Float = -1
            for code in 0...255 {
                let output = HDRReference.process(signalRGB: ramp(Float(code) / 255), configuration: lut)
                let value = simd_dot(SIMD3(output.x, output.y, output.z), HDRColorMath.bt2020Luminance)
                XCTAssertGreaterThanOrEqual(value, previous - 1e-6, "\(name) code \(code)")
                previous = value
            }
        }
    }

    // MARK: - GPU

    func testGPUMatchesTheCPUReference() throws {
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let lut = configuration()
        for bgr: (UInt8, UInt8, UInt8) in [(40, 90, 210), (180, 120, 60), (128, 160, 217), (250, 250, 250),
                                           (20, 22, 25), (30, 30, 200), (5, 3, 60)] {
            let processor = try HDRProcessor(device: device, configuration: lut)
            let signal = SIMD3<Float>(Float(bgr.2), Float(bgr.1), Float(bgr.0)) / 255
            let gpu = try TrimTestSupport.firstPixel(processor, try TrimTestSupport.makeBGRA(size: 2, bgr: bgr), device: device)
            let cpu = HDRReference.process(signalRGB: signal, configuration: lut)
            XCTAssertNotEqual(cpu, HDRReference.process(signalRGB: signal, configuration: configuration(table: .grid)),
                              "bgr=\(bgr): the table changes this colour")
            for channel in 0..<3 {
                XCTAssertEqual(gpu[channel], cpu[channel], accuracy: max(abs(cpu[channel]) * 0.01, 2e-3),
                               "bgr=\(bgr) channel \(channel)")
            }
        }
    }

    func testNV12AndP010MatchTheCPUReference() throws {
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let lut = configuration()
        for tenBit in [false, true] {
            for code: (y: UInt8, cb: UInt8, cr: UInt8) in [(120, 128, 128), (90, 110, 160), (180, 140, 110), (40, 150, 120)] {
                let processor = try HDRProcessor(device: device, configuration: lut)
                let y = (Float(code.y) - 16) / 219, cb = (Float(code.cb) - 128) / 224, cr = (Float(code.cr) - 128) / 224
                let signal = SIMD3<Float>(y + 1.5748 * cr, y - 0.1873 * cb - 0.4681 * cr, y + 1.8556 * cb)
                let gpu = try TrimTestSupport.firstPixel(
                    processor, try TrimTestSupport.makeYUV(size: 16, tenBit: tenBit, code: code), device: device)
                let cpu = HDRReference.process(signalRGB: signal, configuration: lut)
                for channel in 0..<3 {
                    XCTAssertEqual(gpu[channel], cpu[channel], accuracy: max(abs(cpu[channel]) * 0.015, 3e-3),
                                   "tenBit=\(tenBit) code=\(code) channel \(channel)")
                }
            }
        }
    }

    /// Each table has its own kernels, built only when a frame needs them.
    func testEachTableBuildsOnlyItsOwnKernels() throws {
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let buffer = try TrimTestSupport.makeBGRA(size: 2, bgr: (128, 160, 217))
        let grid = try HDRProcessor(device: device, configuration: configuration(table: .grid))
        _ = try TrimTestSupport.firstPixel(grid, buffer, device: device)
        XCTAssertTrue(grid.trimKernelsLoaded(table: .grid))
        XCTAssertFalse(grid.trimKernelsLoaded(table: .lut))
        let lut = try HDRProcessor(device: device, configuration: configuration())
        _ = try TrimTestSupport.firstPixel(lut, buffer, device: device)
        XCTAssertTrue(lut.trimKernelsLoaded(table: .lut))
        XCTAssertFalse(lut.trimKernelsLoaded(table: .grid))
        let off = try HDRProcessor(device: device, configuration: configuration(tone: 0, chroma: 0))
        _ = try TrimTestSupport.firstPixel(off, buffer, device: device)
        XCTAssertFalse(off.trimKernelsLoaded)
    }
}
