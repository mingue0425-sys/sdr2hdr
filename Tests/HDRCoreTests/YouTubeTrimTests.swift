import CoreVideo
import Metal
import simd
import XCTest
@testable import HDRCore

/// YouTube decode trim (`HDRConfiguration.youtubeToneTrim`, `youtubeChromaTrim`):
/// two fitted 13x3 grids over code luma and saturation correct the
/// `youtube-hlg-v2` decode's luminance and chroma. At strength 0, and under
/// every other decode, output is unchanged.
final class YouTubeTrimTests: XCTestCase {
    private let youtube = HDRSDRTransferInterpretation.youtubeHLGDerivedInverseLuminanceGain

    /// v6 under the YouTube decode, with the trim strengths given.
    private func configuration(tone: Float = 0, chroma: Float = 0,
                               decode: HDRSDRTransferInterpretation? = nil) -> HDRConfiguration {
        var value = HDRConfiguration.calibratedV6YouTube
        value.sdrTransferInterpretation = decode ?? youtube
        value.youtubeToneTrim = tone
        value.youtubeChromaTrim = chroma
        return value
    }

    private func decoded(_ signal: SIMD3<Float>) -> SIMD3<Float> {
        HDRColorMath.youtubeHLGLuminanceGain(SIMD3(
            HDRColorMath.inverseYouTubeHLGDerived(signal.x),
            HDRColorMath.inverseYouTubeHLGDerived(signal.y),
            HDRColorMath.inverseYouTubeHLGDerived(signal.z)))
    }

    private func luminance(_ output: SIMD4<Float>) -> Float {
        simd_dot(SIMD3(output.x, output.y, output.z), HDRColorMath.bt2020Luminance)
    }

    func testPresetsLeaveItOffAndValidationBoundsIt() {
        for preset: HDRConfiguration in [.natural, .hdr, .vivid, .calibratedV1, .calibratedV2, .calibratedV4,
                                         .calibratedV5, .calibratedV6YouTube, HDRConfiguration()] {
            XCTAssertEqual(preset.youtubeToneTrim, 0)
            XCTAssertEqual(preset.youtubeChromaTrim, 0)
        }
        // Seven presets have a trim: calibrated-v7/v8/v9-youtube, the experimental tone-trim and LUT ones and the two v10 ones.
        let trimmed = ["calibrated-v7-youtube", "calibrated-v8-youtube", "calibrated-v9-youtube", "experimental-youtube-tone-trim",
                       "experimental-youtube-lut", "experimental-youtube-v10-selected", "experimental-youtube-v10-rival709"]
        for name in trimmed {
            XCTAssertGreaterThan(HDRPresetResolver.configuration(for: name)?.youtubeToneTrim ?? 0, 0, name)
            XCTAssertGreaterThan(HDRPresetResolver.configuration(for: name)?.youtubeChromaTrim ?? 0, 0, name)
        }
        for name in HDRPresetResolver.supportedPresetNames where !trimmed.contains(name) {
            let preset = HDRPresetResolver.configuration(for: name)
            XCTAssertEqual(preset?.youtubeToneTrim, 0, name)
            XCTAssertEqual(preset?.youtubeChromaTrim, 0, name)
        }
        for value: Float in [-0.1, 1.1, .nan] {
            var invalid = HDRConfiguration.calibratedV5
            invalid.youtubeToneTrim = value
            XCTAssertThrowsError(try invalid.validated(), "tone \(value)")
            invalid = .calibratedV5
            invalid.youtubeChromaTrim = value
            XCTAssertThrowsError(try invalid.validated(), "chroma \(value)")
        }
        XCTAssertNoThrow(try configuration(tone: 1, chroma: 1).validated())
    }

    /// The constants are the fitted record, and the luminance grid never brightens.
    func testGridsMatchTheFitRecord() throws {
        struct Record: Decodable {
            var lumaKnots: Int, saturationKnots: Int, saturationFloor: Float
            var luminanceGrid: [[Float]], chromaGrid: [[Float]]
        }
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let record = try JSONDecoder().decode(
            Record.self, from: Data(contentsOf: root.appendingPathComponent("dataset/analysis/youtube-hlg-trim-v1.json")))
        XCTAssertEqual(record.lumaKnots, HDRColorMath.youtubeTrimLumaKnots)
        XCTAssertEqual(record.saturationKnots, HDRColorMath.youtubeTrimSaturationKnots)
        XCTAssertEqual(record.saturationFloor, HDRColorMath.youtubeTrimSaturationFloor)
        XCTAssertEqual(HDRColorMath.youtubeTrimLuminanceGrid.count, 39)
        XCTAssertEqual(HDRColorMath.youtubeTrimChromaGrid.count, 39)
        for (constants, rows) in [(HDRColorMath.youtubeTrimLuminanceGrid, record.luminanceGrid),
                                  (HDRColorMath.youtubeTrimChromaGrid, record.chromaGrid)] {
            let flat = rows.flatMap { $0 }
            XCTAssertEqual(flat.count, constants.count)
            for (a, b) in zip(constants, flat) { XCTAssertEqual(a, b, accuracy: 5e-5) }
        }
        XCTAssertLessThanOrEqual(HDRColorMath.youtubeTrimLuminanceGrid.max() ?? 1, 0)
        XCTAssertLessThan(HDRColorMath.youtubeTrimLuminanceGrid.min() ?? 0, -0.05, "a grid of zeros is no fit")
    }

    func testCorrectionIsBilinearAtAndBetweenKnots() {
        let lum = HDRColorMath.youtubeTrimLuminanceGrid, chroma = HDRColorMath.youtubeTrimChromaGrid
        let atKnot = HDRColorMath.youtubeTrimCorrection(SIMD3(repeating: 6.0 / 12))
        XCTAssertEqual(atKnot.x, lum[6 * 3], accuracy: 1e-5)
        XCTAssertEqual(atKnot.y, chroma[6 * 3], accuracy: 1e-5)
        let between = HDRColorMath.youtubeTrimCorrection(SIMD3(repeating: 6.5 / 12))
        XCTAssertEqual(between.x, (lum[6 * 3] + lum[7 * 3]) / 2, accuracy: 1e-5)
        // (1, 0.5, 0.5): code luma 0.6063, saturation 0.5 (the middle column).
        let coordinates = HDRColorMath.youtubeTrimCoordinates(SIMD3(1, 0.5, 0.5))
        XCTAssertEqual(coordinates.x, 0.6063, accuracy: 1e-4)
        XCTAssertEqual(coordinates.y, 0.5, accuracy: 1e-6)
        let t = 0.6063 * 12 - 7 as Float
        let coloured = HDRColorMath.youtubeTrimCorrection(SIMD3(1, 0.5, 0.5))
        XCTAssertEqual(coloured.x, lum[7 * 3 + 1] * (1 - t) + lum[8 * 3 + 1] * t, accuracy: 1e-4)
        XCTAssertEqual(coloured.y, chroma[7 * 3 + 1] * (1 - t) + chroma[8 * 3 + 1] * t, accuracy: 1e-4)
    }

    func testChromaStepKeepsLuminanceAndStaysInGamut() {
        let signals: [SIMD3<Float>] = [SIMD3(0.9, 0.2, 0.2), SIMD3(0.2, 0.9, 0.3), SIMD3(0.1, 0.1, 0.95),
                                       SIMD3(0.6, 0.5, 0.4), SIMD3(1, 0, 0), SIMD3(0.2, 0.9, 0), SIMD3(0.5, 0.5, 0.5)]
        for signal in signals {
            let linear = decoded(signal)
            for tone: Float in [0, 1] {
                let toneOnly = HDRColorMath.youtubeTrim(linear, signal: signal, tone: tone, chroma: 0)
                let both = HDRColorMath.youtubeTrim(linear, signal: signal, tone: tone, chroma: 1)
                let expected = simd_dot(toneOnly, HDRColorMath.bt709Luminance)
                XCTAssertEqual(simd_dot(both, HDRColorMath.bt709Luminance), expected,
                               accuracy: max(expected * 1e-5, 1e-7), "\(signal) tone \(tone)")
                XCTAssertGreaterThanOrEqual(both.min(), 0, "\(signal) tone \(tone)")
            }
        }
        // Tone alone scales luminance by exp2(L) and keeps the colour.
        let signal = SIMD3<Float>(0.6, 0.5, 0.4)
        let linear = decoded(signal)
        let gain = exp2(HDRColorMath.youtubeTrimCorrection(signal).x)
        let toned = HDRColorMath.youtubeTrim(linear, signal: signal, tone: 1, chroma: 0)
        for channel in 0..<3 { XCTAssertEqual(toned[channel], linear[channel] * gain, accuracy: 1e-6) }
        XCTAssertEqual(HDRColorMath.youtubeTrim(linear, signal: signal, tone: 0, chroma: 0), linear)
    }

    func testRampsStayMonotonic() {
        let trimmed = configuration(tone: 1, chroma: 1)
        let ramps: [(String, (Float) -> SIMD3<Float>)] = [
            ("neutral", { SIMD3(repeating: $0) }), ("half", { SIMD3($0, $0 / 2, $0 / 2) }), ("pure", { SIMD3($0, 0, 0) })
        ]
        for (name, ramp) in ramps {
            var previous: Float = -1
            for code in 0...255 {
                let value = luminance(HDRReference.process(signalRGB: ramp(Float(code) / 255), configuration: trimmed))
                XCTAssertGreaterThanOrEqual(value, previous - 1e-6, "\(name) code \(code)")
                previous = value
            }
        }
    }

    func testOnlyTheV2DecodeIsTrimmed() {
        let on = configuration(tone: 0.7, chroma: 0.4)
        let trim = on.effectiveYouTubeTrim(for: .youtubeHLGInverseLuminanceGain)
        XCTAssertEqual(trim.tone, 0.7)
        XCTAssertEqual(trim.chroma, 0.4)
        for decode: HDRTransferFunction in [.youtubeHLGInverse, .bt709, .sRGB, .gamma(2.2), .linear, .bt1886, .bt709ShadowToe] {
            let other = on.effectiveYouTubeTrim(for: decode)
            XCTAssertEqual(other.tone, 0, "\(decode)")
            XCTAssertEqual(other.chroma, 0, "\(decode)")
        }
        let signals: [SIMD3<Float>] = [SIMD3(repeating: 0.3), SIMD3(0.7, 0.5, 0.3), SIMD3(0.1, 0.2, 0.9)]
        for decode: HDRSDRTransferInterpretation in [.youtubeHLGDerivedInverse, .default, .bt709InverseOETFShadowToe] {
            for signal in signals {
                XCTAssertEqual(HDRReference.process(signalRGB: signal, configuration: configuration(tone: 1, chroma: 1, decode: decode)),
                               HDRReference.process(signalRGB: signal, configuration: configuration(decode: decode)), "\(decode)")
            }
        }
        // An sRGB still under the YouTube decode setting is not YouTube-decoded.
        XCTAssertEqual(HDRReference.process(signalRGB: signals[1], configuration: configuration(tone: 1, chroma: 1), transferFunction: .sRGB),
                       HDRReference.process(signalRGB: signals[1], configuration: configuration(), transferFunction: .sRGB))
        XCTAssertNotEqual(HDRReference.process(signalRGB: signals[0], configuration: configuration(tone: 1, chroma: 1)),
                          HDRReference.process(signalRGB: signals[0], configuration: configuration()))
    }

    /// Below code 0.10 the saturation denominator is fixed, so a one-code
    /// difference in one channel of a dark pixel barely moves either
    /// correction. Every R'G'B' triple with codes up to 25 is tried: on greys
    /// alone the luminance correction moves as little without the floor.
    func testDarkNoiseDoesNotFlipTheCorrection() {
        var largest = SIMD2<Float>.zero
        for r in 0...25 {
            for g in 0...25 {
                for b in 0...25 {
                    let base = SIMD3<Float>(Float(r), Float(g), Float(b)) / 255
                    let reference = HDRColorMath.youtubeTrimCorrection(base)
                    for channel in 0..<3 {
                        var noisy = base
                        noisy[channel] += 1.0 / 255
                        largest = simd_max(largest, simd_abs(HDRColorMath.youtubeTrimCorrection(noisy) - reference))
                    }
                }
            }
        }
        // With the fitted grids: 0.055 and 0.028; without the floor 0.54 and 0.26.
        XCTAssertLessThan(largest.x, 0.10, "luminance correction")
        XCTAssertLessThan(largest.y, 0.10, "chroma correction")
    }

    /// YCbCr to RGB gives channels below 0 and above 1; they count as clamped.
    func testOutOfRangeSignalIsClamped() {
        let linear = SIMD3<Float>(0.5, 0.1, 0.2)
        let wild = HDRColorMath.youtubeTrim(linear, signal: SIMD3(1.2, -0.1, 0.5), tone: 1, chroma: 1)
        XCTAssertEqual(wild, HDRColorMath.youtubeTrim(linear, signal: SIMD3(1, 0, 0.5), tone: 1, chroma: 1))
        XCTAssertEqual(HDRColorMath.youtubeTrimCoordinates(SIMD3(1.2, -0.1, 0.5)), HDRColorMath.youtubeTrimCoordinates(SIMD3(1, 0, 0.5)))
        for channel in 0..<3 {
            XCTAssertTrue(wild[channel].isFinite)
            XCTAssertGreaterThanOrEqual(wild[channel], 0)
        }
        let black = HDRColorMath.youtubeTrim(.zero, signal: .zero, tone: 1, chroma: 1)
        XCTAssertEqual(black, .zero)
    }

    // MARK: - GPU

    func testGPUMatchesTheCPUReference() throws {
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let trimmed = configuration(tone: 1, chroma: 1)
        for bgr: (UInt8, UInt8, UInt8) in [(40, 90, 210), (180, 120, 60), (128, 160, 217), (250, 250, 250),
                                           (20, 22, 25), (30, 30, 200)] {
            // A processor per colour: its temporal state follows the frames it has seen.
            let processor = try HDRProcessor(device: device, configuration: trimmed)
            let signal = SIMD3<Float>(Float(bgr.2), Float(bgr.1), Float(bgr.0)) / 255
            let gpu = try firstPixel(processor, try makeBGRA(size: 2, bgr: bgr), device: device)
            let cpu = HDRReference.process(signalRGB: signal, configuration: trimmed)
            let untrimmed = HDRReference.process(signalRGB: signal, configuration: configuration())
            XCTAssertNotEqual(cpu, untrimmed, "bgr=\(bgr): the trim changes this colour")
            for channel in 0..<3 {
                XCTAssertEqual(gpu[channel], cpu[channel], accuracy: max(abs(cpu[channel]) * 0.01, 2e-3),
                               "bgr=\(bgr) channel \(channel)")
            }
        }
    }

    func testNV12AndP010MatchTheCPUReference() throws {
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let trimmed = configuration(tone: 1, chroma: 1)
        for tenBit in [false, true] {
            for code: (y: UInt8, cb: UInt8, cr: UInt8) in [(120, 128, 128), (90, 110, 160), (180, 140, 110), (40, 128, 128)] {
                let processor = try HDRProcessor(device: device, configuration: trimmed)
                // Video-range BT.709 Y'CbCr to R'G'B'.
                let y = (Float(code.y) - 16) / 219, cb = (Float(code.cb) - 128) / 224, cr = (Float(code.cr) - 128) / 224
                let signal = SIMD3<Float>(y + 1.5748 * cr, y - 0.1873 * cb - 0.4681 * cr, y + 1.8556 * cb)
                let gpu = try firstPixel(processor, try makeYUV(size: 16, tenBit: tenBit, code: code), device: device)
                let cpu = HDRReference.process(signalRGB: signal, configuration: trimmed)
                for channel in 0..<3 {
                    XCTAssertEqual(gpu[channel], cpu[channel], accuracy: max(abs(cpu[channel]) * 0.015, 3e-3),
                                   "tenBit=\(tenBit) code=\(code) channel \(channel)")
                }
            }
        }
    }

    /// At strength 0, and under the v1 YouTube decode at any strength, the
    /// GPU output is exactly v6's.
    func testGPUWithoutAnEffectiveTrimEqualsV6() throws {
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let buffer = try makeBGRA(size: 2, bgr: (128, 160, 217))
        var v6 = HDRConfiguration.calibratedV6YouTube
        v6.sdrTransferInterpretation = youtube
        let reference = try firstPixel(try HDRProcessor(device: device, configuration: v6), buffer, device: device)
        XCTAssertEqual(try firstPixel(try HDRProcessor(device: device, configuration: configuration()), buffer, device: device), reference)
        let v1 = HDRSDRTransferInterpretation.youtubeHLGDerivedInverse
        XCTAssertEqual(
            try firstPixel(try HDRProcessor(device: device, configuration: configuration(tone: 1, chroma: 1, decode: v1)), buffer, device: device),
            try firstPixel(try HDRProcessor(device: device, configuration: configuration(decode: v1)), buffer, device: device))
        XCTAssertNotEqual(
            try firstPixel(try HDRProcessor(device: device, configuration: configuration(tone: 1, chroma: 1)), buffer, device: device),
            reference)
    }

    /// The trim is compiled only into the kernels a trim preset runs. A
    /// processor that never sees an effective trim (v6, every other preset,
    /// a trim under another decode) never builds them, so its kernels carry
    /// no trim code and cost what they did before the trim existed.
    func testTrimKernelsAreBuiltOnlyForAnEffectiveTrim() throws {
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let buffer = try makeBGRA(size: 2, bgr: (128, 160, 217))
        var v6 = HDRConfiguration.calibratedV6YouTube
        v6.sdrTransferInterpretation = youtube
        let plain = try HDRProcessor(device: device, configuration: v6)
        _ = try firstPixel(plain, buffer, device: device)
        XCTAssertFalse(plain.trimKernelsLoaded)

        let otherDecode = try HDRProcessor(
            device: device, configuration: configuration(tone: 1, chroma: 1, decode: .youtubeHLGDerivedInverse))
        _ = try firstPixel(otherDecode, buffer, device: device)
        XCTAssertFalse(otherDecode.trimKernelsLoaded)

        let trimmed = try HDRProcessor(device: device, configuration: configuration(tone: 0.5))
        _ = try firstPixel(trimmed, buffer, device: device)
        XCTAssertTrue(trimmed.trimKernelsLoaded)
    }

    /// Gain guidance takes its ratio from untrimmed luma; on a flat field the
    /// ratio is 1, so the guided kernel gives the unguided pixels.
    func testGuidedKernelMatchesUnguidedOnAFlatField() throws {
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let buffer = try makeBGRA(size: 16, bgr: (60, 110, 170))
        let plain = configuration(tone: 1, chroma: 1)
        var guided = plain
        guided.gainGuidance = .noiseGatedCandidate
        let a = try firstPixel(try HDRProcessor(device: device, configuration: plain), buffer, device: device, x: 8, y: 8)
        let b = try firstPixel(try HDRProcessor(device: device, configuration: guided), buffer, device: device, x: 8, y: 8)
        for channel in 0..<3 {
            XCTAssertEqual(b[channel], a[channel], accuracy: max(abs(a[channel]) * 1e-3, 1e-3), "channel \(channel)")
        }
    }

    private func firstPixel(_ processor: HDRProcessor, _ buffer: CVPixelBuffer, device: MTLDevice,
                            x: Int = 0, y: Int = 0) throws -> SIMD4<Float> {
        let command = try processor.makeCommandBuffer()
        let frame = try processor.process(pixelBuffer: buffer, commandBuffer: command)
        command.commit()
        command.waitUntilCompleted()
        XCTAssertEqual(command.status, .completed)
        let pixels = try readRGBA16FloatPixels(from: frame.texture, device: device).map(Float.init)
        let i = (y * frame.texture.width + x) * 4
        return SIMD4(pixels[i], pixels[i + 1], pixels[i + 2], pixels[i + 3])
    }

    private func tagBT709(_ buffer: CVPixelBuffer, matrix: Bool) {
        CVBufferSetAttachment(buffer, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(buffer, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2, .shouldPropagate)
        if matrix {
            CVBufferSetAttachment(buffer, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
        }
    }

    private func makeBGRA(size: Int, bgr: (UInt8, UInt8, UInt8)) throws -> CVPixelBuffer {
        var result: CVPixelBuffer?
        let attributes = [kCVPixelBufferMetalCompatibilityKey as String: true,
                          kCVPixelBufferIOSurfacePropertiesKey as String: [:]] as CFDictionary
        XCTAssertEqual(CVPixelBufferCreate(kCFAllocatorDefault, size, size, kCVPixelFormatType_32BGRA, attributes, &result),
                       kCVReturnSuccess)
        let buffer = try XCTUnwrap(result)
        XCTAssertEqual(CVPixelBufferLockBaseAddress(buffer, []), kCVReturnSuccess)
        let base = try XCTUnwrap(CVPixelBufferGetBaseAddress(buffer))
        for y in 0..<size {
            let row = base.advanced(by: y * CVPixelBufferGetBytesPerRow(buffer)).assumingMemoryBound(to: UInt8.self)
            for x in 0..<size {
                row[4 * x] = bgr.0; row[4 * x + 1] = bgr.1; row[4 * x + 2] = bgr.2; row[4 * x + 3] = 255
            }
        }
        CVPixelBufferUnlockBaseAddress(buffer, [])
        tagBT709(buffer, matrix: false)
        return buffer
    }

    /// Uniform video-range NV12 (8-bit) or P010 (10-bit) frame of one Y'CbCr code.
    private func makeYUV(size: Int, tenBit: Bool, code: (y: UInt8, cb: UInt8, cr: UInt8)) throws -> CVPixelBuffer {
        let format = tenBit ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        var result: CVPixelBuffer?
        let attributes = [kCVPixelBufferMetalCompatibilityKey as String: true,
                          kCVPixelBufferIOSurfacePropertiesKey as String: [:]] as CFDictionary
        XCTAssertEqual(CVPixelBufferCreate(kCFAllocatorDefault, size, size, format, attributes, &result), kCVReturnSuccess)
        let buffer = try XCTUnwrap(result)
        XCTAssertEqual(CVPixelBufferLockBaseAddress(buffer, []), kCVReturnSuccess)
        for plane in 0..<2 {
            let base = try XCTUnwrap(CVPixelBufferGetBaseAddressOfPlane(buffer, plane))
            let samples = CVPixelBufferGetWidthOfPlane(buffer, plane) * (plane == 0 ? 1 : 2)
            for y in 0..<CVPixelBufferGetHeightOfPlane(buffer, plane) {
                let row = base.advanced(by: y * CVPixelBufferGetBytesPerRowOfPlane(buffer, plane))
                for x in 0..<samples {
                    let value = plane == 0 ? code.y : (x % 2 == 0 ? code.cb : code.cr)
                    if tenBit {
                        row.assumingMemoryBound(to: UInt16.self)[x] = UInt16(value) << 8
                    } else {
                        row.assumingMemoryBound(to: UInt8.self)[x] = value
                    }
                }
            }
        }
        CVPixelBufferUnlockBaseAddress(buffer, [])
        tagBT709(buffer, matrix: true)
        return buffer
    }
}
