import CoreVideo
import Metal
import simd
import XCTest
@testable import HDRCore

/// Output level for the YouTube HLG-derived decodes
/// (`HDRConfiguration.youtubeOutputLevel`): the curve's output is scaled
/// before skin protection, the ceiling scales with it, and every other decode
/// and every preset at level 1 is unchanged.
final class OutputLevelTests: XCTestCase {
    private let youtube = HDRSDRTransferInterpretation.youtubeHLGDerivedInverseLuminanceGain

    func testPresetsKeepLevelOneAndValidationBoundsIt() {
        for preset: HDRConfiguration in [.natural, .hdr, .vivid, .calibratedV1, .calibratedV2, .calibratedV4,
                                         .calibratedV5, HDRConfiguration()] {
            XCTAssertEqual(preset.youtubeOutputLevel, 1)
        }
        var invalid = HDRConfiguration.calibratedV5
        invalid.youtubeOutputLevel = 0.9
        XCTAssertThrowsError(try invalid.validated())
        invalid.youtubeOutputLevel = 17
        XCTAssertThrowsError(try invalid.validated())
        invalid.youtubeOutputLevel = .nan
        XCTAssertThrowsError(try invalid.validated())
    }

    func testItAppliesOnlyToTheYouTubeDecodes() {
        var configuration = HDRConfiguration.calibratedV5
        configuration.youtubeOutputLevel = 4
        for decode: HDRTransferFunction in [.youtubeHLGInverse, .youtubeHLGInverseLuminanceGain] {
            XCTAssertEqual(configuration.effectiveOutputLevel(for: decode), 4)
            XCTAssertEqual(configuration.effectiveOutputCeiling(for: decode), configuration.effectiveOutputHeadroom * 4)
        }
        for decode: HDRTransferFunction in [.bt709, .sRGB, .gamma(2.2), .linear, .bt1886, .bt709ShadowToe] {
            XCTAssertEqual(configuration.effectiveOutputLevel(for: decode), 1, "\(decode)")
            XCTAssertEqual(configuration.effectiveOutputCeiling(for: decode), configuration.effectiveOutputHeadroom)
        }
        // The plain decode and sRGB stills give the same pixels at any level.
        var one = configuration
        one.youtubeOutputLevel = 1
        let colour = SIMD3<Float>(0.7, 0.5, 0.3)
        XCTAssertEqual(HDRReference.process(signalRGB: colour, configuration: configuration),
                       HDRReference.process(signalRGB: colour, configuration: one))
        configuration.sdrTransferInterpretation = youtube
        one.sdrTransferInterpretation = youtube
        XCTAssertEqual(HDRReference.process(signalRGB: colour, configuration: configuration, transferFunction: .sRGB),
                       HDRReference.process(signalRGB: colour, configuration: one, transferFunction: .sRGB))
    }

    /// Without skin protection the level is a pure scale of the curve's
    /// output, saturation compensation included, up to the scaled ceiling.
    func testReferenceScalesTheCurveOutputAndTheCeiling() {
        var configuration = HDRConfiguration.calibratedV5
        configuration.sdrTransferInterpretation = youtube
        configuration.peakNits = configuration.paperWhiteNits * 2
        configuration.masteringHeadroom = 2
        var scaled = configuration
        scaled.youtubeOutputLevel = 4.5
        for signal: SIMD3<Float> in [SIMD3(0.2, 0.2, 0.2), SIMD3(0.6, 0.45, 0.3), SIMD3(0.95, 0.9, 0.85), SIMD3(1, 1, 1)] {
            let base = HDRReference.process(signalRGB: signal, configuration: configuration)
            let out = HDRReference.process(signalRGB: signal, configuration: scaled)
            for channel in 0..<3 {
                XCTAssertEqual(out[channel], base[channel] * 4.5, accuracy: max(abs(base[channel]) * 4.5e-5, 1e-6),
                               "signal=\(signal) channel \(channel)")
            }
            XCTAssertLessThanOrEqual(max(out.x, out.y, out.z), 2 * 4.5 + 1e-4)
        }
        // SDR white reaches above SDR white only through the level here.
        XCTAssertGreaterThan(HDRReference.process(signalRGB: SIMD3(1, 1, 1), configuration: scaled).y, 4)
    }

    /// Skin protection works on the scaled value, so its ceiling still means
    /// "this far above SDR white on screen".
    func testSkinProtectionHoldsSkinNearItsOnScreenCeiling() {
        var configuration = HDRConfiguration.calibratedV5
        configuration.sdrTransferInterpretation = youtube
        configuration.highlightStrength = 0
        configuration.youtubeOutputLevel = 4.9
        configuration.peakNits = configuration.paperWhiteNits * 2
        configuration.masteringHeadroom = 2
        let skin = SIMD3<Float>(0.92, 0.74, 0.64)
        XCTAssertGreaterThan(HDRReference.skinHighlightWeight(skin), 0.9)
        let ceiling = HDRConfiguration.skinHighlightCeiling(for: .youtubeHLGInverseLuminanceGain)
        let unprotected = HDRReference.process(signalRGB: skin, configuration: configuration, skinRegion: SIMD2(1, 1))
        configuration.skinHighlightProtection = 1
        let protected = HDRReference.process(signalRGB: skin, configuration: configuration, skinRegion: SIMD2(1, 1))
        let y709 = HDRColorMath.bt2020Luminance
        let unprotectedLuminance = simd_dot(SIMD3(unprotected.x, unprotected.y, unprotected.z), y709)
        let protectedLuminance = simd_dot(SIMD3(protected.x, protected.y, protected.z), y709)
        XCTAssertGreaterThan(unprotectedLuminance, ceiling * 1.5)
        // The roll-off eases to slope 0.02 above the ceiling, so far-over skin
        // settles a little above it rather than at the scaled level.
        XCTAssertLessThan(protectedLuminance, ceiling * 1.25)
        XCTAssertLessThan(protectedLuminance, unprotectedLuminance * 0.6)
    }

    func testGPUMatchesTheCPUReference() throws {
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        var configuration = HDRConfiguration.calibratedV5
        configuration.sdrTransferInterpretation = youtube
        configuration.highlightStrength = 0.3
        configuration.peakNits = configuration.paperWhiteNits * 2.5
        configuration.masteringHeadroom = 2.5
        configuration.youtubeOutputLevel = 4.9
        for bgr: (UInt8, UInt8, UInt8) in [(40, 90, 210), (180, 120, 60), (128, 160, 217), (250, 250, 250)] {
            let signal = SIMD3<Float>(Float(bgr.2), Float(bgr.1), Float(bgr.0)) / 255
            let processor = try HDRProcessor(device: device, configuration: configuration)
            let command = try processor.makeCommandBuffer()
            let frame = try processor.process(pixelBuffer: try makeBuffer(bgr: bgr), commandBuffer: command)
            command.commit()
            command.waitUntilCompleted()
            XCTAssertEqual(command.status, .completed)
            let gpu = try readFirstRGBA16FloatPixel(from: frame.texture, device: device)
            let cpu = HDRReference.process(signalRGB: signal, configuration: configuration)
            for channel in 0..<3 {
                XCTAssertEqual(gpu[channel], cpu[channel], accuracy: max(abs(cpu[channel]) * 0.01, 2e-3),
                               "bgr=\(bgr) channel \(channel)")
            }
        }
    }

    private func makeBuffer(bgr: (UInt8, UInt8, UInt8)) throws -> CVPixelBuffer {
        var result: CVPixelBuffer?
        let attributes = [kCVPixelBufferMetalCompatibilityKey as String: true,
                          kCVPixelBufferIOSurfacePropertiesKey as String: [:]] as CFDictionary
        XCTAssertEqual(CVPixelBufferCreate(kCFAllocatorDefault, 2, 2, kCVPixelFormatType_32BGRA, attributes, &result),
                       kCVReturnSuccess)
        let buffer = try XCTUnwrap(result)
        XCTAssertEqual(CVPixelBufferLockBaseAddress(buffer, []), kCVReturnSuccess)
        let base = try XCTUnwrap(CVPixelBufferGetBaseAddress(buffer))
        for y in 0..<2 {
            let row = base.advanced(by: y * CVPixelBufferGetBytesPerRow(buffer)).assumingMemoryBound(to: UInt8.self)
            for x in 0..<2 {
                row[4 * x] = bgr.0; row[4 * x + 1] = bgr.1; row[4 * x + 2] = bgr.2; row[4 * x + 3] = 255
            }
        }
        CVPixelBufferUnlockBaseAddress(buffer, [])
        CVBufferSetAttachment(buffer, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(buffer, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2, .shouldPropagate)
        return buffer
    }
}
