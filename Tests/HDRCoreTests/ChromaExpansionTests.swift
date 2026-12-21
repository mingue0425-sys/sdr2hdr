import CoreVideo
import Metal
import simd
import XCTest
@testable import HDRCore

/// Film chroma expansion: colour moves away from neutral at constant
/// luminance, by `factor` for weak colour and by less toward the BT.2020
/// gamut edge, which it never crosses.
final class ChromaExpansionTests: XCTestCase {
    private let y2020 = HDRColorMath.bt2020Luminance

    func testIdentityNeutralsAndPresets() {
        let colour = SIMD3<Float>(0.6, 0.3, 0.2)
        XCTAssertEqual(HDRReference.expandChroma(colour, factor: 1), colour)
        let grey = SIMD3<Float>(repeating: 0.4)
        let expandedGrey = HDRReference.expandChroma(grey, factor: 1.5)
        for channel in 0..<3 { XCTAssertEqual(expandedGrey[channel], 0.4, accuracy: 1e-6) }
        XCTAssertEqual(HDRReference.expandChroma(.zero, factor: 1.5), .zero)
        for preset: HDRConfiguration in [.natural, .hdr, .vivid, .calibratedV4, .calibratedV5, HDRConfiguration()] {
            XCTAssertEqual(preset.chromaExpansion, 1)
        }
        var invalid = HDRConfiguration.natural
        invalid.chromaExpansion = 0.9
        XCTAssertThrowsError(try invalid.validated())
        invalid.chromaExpansion = 2.5
        XCTAssertThrowsError(try invalid.validated())
    }

    func testWeakColourScalesByTheFactorAtConstantLuminance() {
        let neutral: Float = 0.5
        let weak = SIMD3<Float>(neutral + 0.01, neutral - 0.004, neutral - 0.002)
        let expanded = HDRReference.expandChroma(weak, factor: 1.5)
        XCTAssertEqual(simd_dot(expanded, y2020), simd_dot(weak, y2020), accuracy: 1e-6)
        let before = weak - SIMD3(repeating: simd_dot(weak, y2020))
        let after = expanded - SIMD3(repeating: simd_dot(expanded, y2020))
        // Same direction from neutral (same hue line), about 1.5x as far.
        let scale = simd_length(after) / simd_length(before)
        XCTAssertEqual(scale, 1.5, accuracy: 0.02)
        XCTAssertEqual(simd_dot(simd_normalize(after), simd_normalize(before)), 1, accuracy: 1e-5)
    }

    func testGamutEdgeIsFixedAndNeverCrossed() {
        // A BT.2020 colour with one channel at zero sits on the gamut edge.
        let edge = SIMD3<Float>(0.8, 0.2, 0)
        let expandedEdge = HDRReference.expandChroma(edge, factor: 1.5)
        for channel in 0..<3 { XCTAssertEqual(expandedEdge[channel], edge[channel], accuracy: 1e-6) }
        // Stronger colours are expanded less, and stay in order.
        var previousScale: Float = .infinity
        var previousDistance: Float = 0
        for blue: Float in stride(from: 0.49, through: 0.01, by: -0.04) {
            let colour = SIMD3<Float>(0.6, 0.5, blue)
            let expanded = HDRReference.expandChroma(colour, factor: 1.5)
            XCTAssertGreaterThanOrEqual(expanded.min(), -1e-6, "blue=\(blue)")
            let y = simd_dot(colour, y2020)
            let distance = simd_length(expanded - SIMD3(repeating: y))
            let scale = distance / simd_length(colour - SIMD3(repeating: y))
            XCTAssertLessThanOrEqual(scale, previousScale + 1e-5)
            XCTAssertGreaterThan(distance, previousDistance)
            previousScale = scale
            previousDistance = distance
        }
    }

    func testReferenceAppliesItOnlyAboveOneAndHoldsSkinBack() {
        var configuration = HDRConfiguration.natural
        configuration.sdrTransferInterpretation = .bt709InverseOETFShadowToe
        configuration.highlightStrength = 0
        configuration.shadowProtection = 0
        configuration.saturationCompensation = 0
        let blue = SIMD3<Float>(0.25, 0.45, 0.70)
        let skin = SIMD3<Float>(0.85, 0.62, 0.50)
        func colourfulness(_ signal: SIMD3<Float>, _ factor: Float) -> Float {
            var c = configuration
            c.chromaExpansion = factor
            let out = HDRReference.process(signalRGB: signal, configuration: c)
            let rgb = SIMD3(out.x, out.y, out.z)
            return simd_length(rgb - SIMD3(repeating: simd_dot(rgb, y2020))) / simd_dot(rgb, y2020)
        }
        XCTAssertGreaterThan(colourfulness(blue, 1.5) / colourfulness(blue, 1), 1.2)
        XCTAssertGreaterThan(HDRReference.skinHighlightWeight(skin), 0.9)
        XCTAssertEqual(colourfulness(skin, 1.5) / colourfulness(skin, 1), 1, accuracy: 0.02)
    }

    /// Only the film decode carries it: sRGB-tagged input (still images) and
    /// every other BT.709 decode keep colour unchanged.
    func testItAppliesOnlyWithTheFilmDecode() {
        var configuration = HDRConfiguration.natural
        configuration.highlightStrength = 0
        configuration.chromaExpansion = 1.5
        configuration.sdrTransferInterpretation = .bt709InverseOETFShadowToe
        XCTAssertEqual(configuration.effectiveChromaExpansion(for: .bt709ShadowToe), 1.5)
        for decode: HDRTransferFunction in [.sRGB, .gamma(2.2), .linear, .bt709, .bt1886, .youtubeHLGInverseLuminanceGain] {
            XCTAssertEqual(configuration.effectiveChromaExpansion(for: decode), 1, "\(decode)")
        }
        let blue = SIMD3<Float>(0.25, 0.45, 0.70)
        var off = configuration
        off.chromaExpansion = 1
        XCTAssertEqual(HDRReference.process(signalRGB: blue, configuration: configuration, transferFunction: .sRGB),
                       HDRReference.process(signalRGB: blue, configuration: off, transferFunction: .sRGB))
        configuration.sdrTransferInterpretation = .bt709InverseOETFSceneLinear
        off.sdrTransferInterpretation = .bt709InverseOETFSceneLinear
        XCTAssertEqual(HDRReference.process(signalRGB: blue, configuration: configuration),
                       HDRReference.process(signalRGB: blue, configuration: off))
    }

    func testGPUMatchesTheCPUReference() throws {
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        var configuration = HDRConfiguration.natural
        configuration.highlightStrength = 0
        configuration.shadowProtection = 0
        configuration.sdrTransferInterpretation = .bt709InverseOETFShadowToe
        configuration.chromaExpansion = 1.5
        for bgr: (UInt8, UInt8, UInt8) in [(40, 90, 210), (180, 120, 60), (128, 160, 217)] {
            let signal = SIMD3<Float>(Float(bgr.2), Float(bgr.1), Float(bgr.0)) / 255
            let processor = try HDRProcessor(device: device, configuration: configuration)
            let command = try processor.makeCommandBuffer()
            let frame = try processor.process(pixelBuffer: try makeBuffer(bgr: bgr), commandBuffer: command)
            command.commit()
            command.waitUntilCompleted()
            XCTAssertEqual(command.status, .completed)
            let gpu = try readFirstRGBA16FloatPixel(from: frame.texture, device: device)
            let cpu = HDRReference.process(signalRGB: signal, configuration: configuration)
            var off = configuration
            off.chromaExpansion = 1
            let cpuOff = HDRReference.process(signalRGB: signal, configuration: off)
            for channel in 0..<3 {
                XCTAssertEqual(gpu[channel], cpu[channel], accuracy: max(abs(cpu[channel]) * 0.01, 2e-3),
                               "bgr=\(bgr) channel \(channel)")
            }
            if bgr.0 > bgr.2 {
                XCTAssertGreaterThan(abs(cpu.x - cpuOff.x) + abs(cpu.z - cpuOff.z), 1e-3, "bgr=\(bgr)")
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
