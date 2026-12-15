import CoreVideo
import Foundation
import Metal
import XCTest
@testable import HDRCore

/// Highlight recovery (`HDRConfiguration.highlightRecovery`). DRAFT, NOT YET
/// COMPILED OR RUN: written without a Swift compiler; run on the Mac before
/// trusting it. Reference: tools/highlight-recovery (hr_core.py,
/// metal_port.py); notes: docs/HIGHLIGHT_RECOVERY_METAL.md.
final class HighlightRecoveryTests: XCTestCase {
    // MARK: - Settings and geometry

    func testValidationRange() throws {
        var c = HDRConfiguration()
        XCTAssertEqual(c.highlightRecovery, 0)
        c.highlightRecovery = 1; XCTAssertNoThrow(try c.validated())
        c.highlightRecovery = 1.01; XCTAssertThrowsError(try c.validated())
        c.highlightRecovery = -0.01; XCTAssertThrowsError(try c.validated())
        c.highlightRecovery = .nan; XCTAssertThrowsError(try c.validated())
    }

    func testEveryPresetLeavesItOff() {
        for name in HDRPresetResolver.supportedPresetNames {
            XCTAssertEqual(HDRPresetResolver.configuration(for: name)?.highlightRecovery, 0, name)
        }
    }

    /// Numbers from metal_port.py for the same sizes.
    func testGeometry() throws {
        let uhd = try XCTUnwrap(HighlightRecoveryGeometry(frameWidth: 3840, frameHeight: 2160))
        XCTAssertEqual(uhd.mapScale, 4)
        XCTAssertEqual(uhd.mapWidth, 960); XCTAssertEqual(uhd.mapHeight, 540)
        XCTAssertEqual(uhd.levelSizes.count, 11)
        XCTAssertEqual(uhd.radiusLevels, 11)
        XCTAssertEqual(uhd.maxWithinLevel, 6)
        XCTAssertEqual(uhd.jumpSteps.first, 1024); XCTAssertEqual(uhd.jumpSteps.count, 11)
        let hd = try XCTUnwrap(HighlightRecoveryGeometry(frameWidth: 1920, frameHeight: 1080))
        XCTAssertEqual(hd.mapScale, 2)
        let small = try XCTUnwrap(HighlightRecoveryGeometry(frameWidth: 640, frameHeight: 360))
        XCTAssertEqual(small.mapScale, 1)
        // 152 bytes of fields up to levelSizes, then insideMaxPool (4) padded to the 8-byte alignment.
        XCTAssertEqual(MemoryLayout<HighlightRecoveryDispatchParameters>.offset(of: \.insideMaxPool), 152)
        XCTAssertEqual(MemoryLayout<HighlightRecoveryDispatchParameters>.stride, 160,
                       "must match HighlightRecoveryDispatchParameters in SDRToHDR.metal")
    }

    // MARK: - GPU

    private static let width = 256, height = 144

    private func makeBGRA(_ pixel: (Int, Int) -> (UInt8, UInt8, UInt8)) throws -> CVPixelBuffer {
        var result: CVPixelBuffer?
        let attributes = [kCVPixelBufferMetalCompatibilityKey as String: true,
                          kCVPixelBufferIOSurfacePropertiesKey as String: [:]] as CFDictionary
        XCTAssertEqual(CVPixelBufferCreate(kCFAllocatorDefault, Self.width, Self.height, kCVPixelFormatType_32BGRA,
                                           attributes, &result), kCVReturnSuccess)
        let buffer = try XCTUnwrap(result)
        CVBufferSetAttachment(buffer, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(buffer, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(buffer, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
        CVPixelBufferLockBaseAddress(buffer, [])
        let base = try XCTUnwrap(CVPixelBufferGetBaseAddress(buffer))
        for y in 0..<Self.height {
            let row = base.advanced(by: y * CVPixelBufferGetBytesPerRow(buffer)).assumingMemoryBound(to: UInt8.self)
            for x in 0..<Self.width {
                let (r, g, b) = pixel(x, y)
                row[4 * x] = b; row[4 * x + 1] = g; row[4 * x + 2] = r; row[4 * x + 3] = 255
            }
        }
        CVPixelBufferUnlockBaseAddress(buffer, [])
        return buffer
    }

    /// An orange light: a Gaussian of scene light, clipped per channel in
    /// the SDR codes (red clips first), on a dark background.
    private static func orangeLamp(_ x: Int, _ y: Int) -> (UInt8, UInt8, UInt8) {
        let dx = Double(x - width / 2), dy = Double(y - height / 2)
        let g = exp(-(dx * dx + dy * dy) / (2 * 14 * 14))
        func code(_ linear: Double) -> UInt8 { UInt8((pow(min(max(linear, 0), 1), 1 / 2.4) * 255).rounded()) }
        let light = 3.0 * g
        return (code(0.05 + light * 1.9), code(0.05 + light * 0.85), code(0.05 + light * 0.38))
    }

    private func render(_ recovery: Float, _ buffer: CVPixelBuffer, device: MTLDevice) throws -> [Float16] {
        var c = try XCTUnwrap(HDRPresetResolver.configuration(for: "hdr"))
        c.outputMode = .edr
        c.highlightRecovery = recovery
        let processor = try HDRProcessor(device: device, configuration: c)
        let command = try processor.makeCommandBuffer()
        let frame = try processor.process(pixelBuffer: buffer, commandBuffer: command)
        command.commit()
        command.waitUntilCompleted()
        XCTAssertEqual(command.status, .completed)
        return try readRGBA16FloatPixels(from: frame.texture, device: device)
    }

    private func luminance(_ pixels: [Float16], _ index: Int) -> Float {
        // BT.2020 luminance of the EDR output.
        0.2627 * Float(pixels[4 * index]) + 0.6780 * Float(pixels[4 * index + 1]) + 0.0593 * Float(pixels[4 * index + 2])
    }

    /// Off by default and with nothing clipped, the output does not move.
    func testUnclippedFrameIsBitIdentical() throws {
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let buffer = try makeBGRA { x, y in (UInt8(40 + x % 160), UInt8(30 + y), UInt8(90)) }
        XCTAssertEqual(try render(0, buffer, device: device), try render(1, buffer, device: device))
    }

    func testClippedLampGetsBrighterNeverDarker() throws {
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let buffer = try makeBGRA(Self.orangeLamp)
        let off = try render(0, buffer, device: device)
        let on = try render(1, buffer, device: device)
        var brighterCore = false
        for y in 0..<Self.height {
            for x in 0..<Self.width {
                let i = y * Self.width + x
                let (r, g, b) = Self.orangeLamp(x, y)
                if max(r, max(g, b)) < 237 {  // every channel below the clip band (0.93 x 255)
                    XCTAssertEqual(on[4 * i], off[4 * i]); XCTAssertEqual(on[4 * i + 1], off[4 * i + 1])
                    XCTAssertEqual(on[4 * i + 2], off[4 * i + 2])
                    continue
                }
                XCTAssertGreaterThanOrEqual(luminance(on, i), luminance(off, i) * 0.999, "x \(x) y \(y)")
                if r == 255 && g < 237 && luminance(on, i) > luminance(off, i) * 1.05 { brighterCore = true }
            }
        }
        XCTAssertTrue(brighterCore, "partly clipped pixels should get their luminance back")
    }
}
