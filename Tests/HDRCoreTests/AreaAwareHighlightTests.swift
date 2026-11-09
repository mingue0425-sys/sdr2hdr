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

    // MARK: - GPU

    private func gpuConfig(_ awareness: Float) -> HDRConfiguration {
        var configuration = HDRConfiguration.natural
        configuration.highlightStrength = 1
        configuration.peakNits = 1_400
        configuration.masteringHeadroom = 6.9
        configuration.shadowProtection = 0
        configuration.highlightAreaAwareness = awareness
        return configuration
    }

    private func attach709(_ buffer: CVPixelBuffer) {
        CVBufferSetAttachment(buffer, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(buffer, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(buffer, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
    }

    private func makePixelBuffer(_ width: Int, _ height: Int, _ format: OSType) throws -> CVPixelBuffer {
        var result: CVPixelBuffer?
        let attributes = [kCVPixelBufferMetalCompatibilityKey as String: true,
                          kCVPixelBufferIOSurfacePropertiesKey as String: [:]] as CFDictionary
        XCTAssertEqual(CVPixelBufferCreate(kCFAllocatorDefault, width, height, format, attributes, &result), kCVReturnSuccess)
        let buffer = try XCTUnwrap(result)
        attach709(buffer)
        return buffer
    }

    /// Grey BGRA frame from a per-pixel 8-bit code.
    private func makeGreyBGRA(width: Int, height: Int, code: (Int, Int) -> UInt8) throws -> CVPixelBuffer {
        let buffer = try makePixelBuffer(width, height, kCVPixelFormatType_32BGRA)
        CVPixelBufferLockBaseAddress(buffer, [])
        let base = try XCTUnwrap(CVPixelBufferGetBaseAddress(buffer))
        for y in 0..<height {
            let row = base.advanced(by: y * CVPixelBufferGetBytesPerRow(buffer)).assumingMemoryBound(to: UInt8.self)
            for x in 0..<width {
                let v = code(x, y)
                row[4 * x] = v; row[4 * x + 1] = v; row[4 * x + 2] = v; row[4 * x + 3] = 255
            }
        }
        CVPixelBufferUnlockBaseAddress(buffer, [])
        return buffer
    }

    /// Uniform video-range NV12 (8-bit) or P010 (10-bit) frame; `white` picks
    /// reference white, otherwise mid grey.
    private func makeUniformYUV(size: Int, tenBit: Bool, white: Bool) throws -> CVPixelBuffer {
        let format = tenBit ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        let buffer = try makePixelBuffer(size, size, format)
        CVPixelBufferLockBaseAddress(buffer, [])
        for plane in 0..<2 {
            let base = try XCTUnwrap(CVPixelBufferGetBaseAddressOfPlane(buffer, plane))
            let rows = CVPixelBufferGetHeightOfPlane(buffer, plane)
            let samplesPerRow = CVPixelBufferGetWidthOfPlane(buffer, plane) * (plane == 0 ? 1 : 2)
            let code8: UInt8 = plane == 1 ? 128 : (white ? 235 : 110)
            for y in 0..<rows {
                let row = base.advanced(by: y * CVPixelBufferGetBytesPerRowOfPlane(buffer, plane))
                if tenBit {
                    let pointer = row.assumingMemoryBound(to: UInt16.self)
                    for x in 0..<samplesPerRow { pointer[x] = UInt16(code8) << 8 }
                } else {
                    let pointer = row.assumingMemoryBound(to: UInt8.self)
                    for x in 0..<samplesPerRow { pointer[x] = code8 }
                }
            }
        }
        CVPixelBufferUnlockBaseAddress(buffer, [])
        return buffer
    }

    private func render(_ processor: HDRProcessor, _ buffer: CVPixelBuffer, device: MTLDevice) throws -> [Float] {
        let command = try processor.makeCommandBuffer()
        let frame = try processor.process(pixelBuffer: buffer, commandBuffer: command)
        command.commit()
        command.waitUntilCompleted()
        XCTAssertEqual(command.status, .completed)
        return try readRGBA16FloatPixels(from: frame.texture, device: device).map(Float.init)
    }

    private func luminance(_ pixels: [Float], _ width: Int, _ x: Int, _ y: Int) -> Float {
        let i = (y * width + x) * 4
        return luminance(SIMD4(pixels[i], pixels[i + 1], pixels[i + 2], 1))
    }

    /// What a broad white surface should come out as, and plain white.
    private func expectedWhite(_ configuration: HDRConfiguration) -> (off: Float, broad: Float) {
        var plain = configuration
        plain.highlightAreaAwareness = 0
        let white = SIMD3<Float>(repeating: 1)
        return (luminance(HDRReference.process(signalRGB: white, configuration: plain)),
                luminance(HDRReference.process(signalRGB: white, configuration: configuration, highlightArea: 1)))
    }

    private static let frameWidth = 480, frameHeight = 270
    /// Grey with a 135-px white square, a 3-px white dot far from it, and two
    /// medium squares (12 and 24 px) that land in the mask's transition range.
    private static func frameCode(_ x: Int, _ y: Int) -> UInt8 {
        if (200..<335).contains(x) && (67..<202).contains(y) { return 255 }
        if (40..<43).contains(x) && (40..<43).contains(y) { return 255 }
        if (60..<72).contains(x) && (150..<162).contains(y) { return 255 }
        if (400..<424).contains(x) && (30..<54).contains(y) { return 255 }
        return 118
    }

    func testGPUHoldsBroadSurfaceAndKeepsSmallSpot() throws {
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let width = Self.frameWidth, height = Self.frameHeight
        let buffer = try makeGreyBGRA(width: width, height: height, code: Self.frameCode)
        let off = try render(try HDRProcessor(device: device, configuration: gpuConfig(0)), buffer, device: device)
        let on = try render(try HDRProcessor(device: device, configuration: gpuConfig(1)), buffer, device: device)
        let expected = expectedWhite(gpuConfig(1))
        XCTAssertLessThan(expected.broad, expected.off * 0.6, "the fixture must exercise the feature")
        // The dot keeps its full expansion.
        XCTAssertEqual(luminance(on, width, 41, 41), luminance(off, width, 41, 41), accuracy: expected.off * 0.01)
        XCTAssertEqual(luminance(off, width, 41, 41), expected.off, accuracy: expected.off * 0.01)
        // The broad square is held, and its border pixels match its centre.
        let centre = luminance(on, width, 267, 134)
        XCTAssertEqual(centre, expected.broad, accuracy: expected.broad * 0.02)
        for (x, y) in [(200, 134), (334, 134), (267, 67), (267, 201), (200, 67)] {
            XCTAssertEqual(luminance(on, width, x, y), centre, accuracy: centre * 0.02, "no rim at (\(x), \(y))")
        }
        // Grey next to the square is untouched.
        for (x, y) in [(199, 134), (190, 134), (267, 66), (10, 260)] {
            let i = (y * width + x) * 4
            XCTAssertEqual(Array(on[i..<(i + 3)]), Array(off[i..<(i + 3)]), "grey at (\(x), \(y))")
        }
    }

    func testGPUMatchesCPUReferenceAcrossTheFrame() throws {
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let width = Self.frameWidth, height = Self.frameHeight
        let configuration = gpuConfig(1)
        let buffer = try makeGreyBGRA(width: width, height: height, code: Self.frameCode)
        let gpu = try render(try HDRProcessor(device: device, configuration: configuration), buffer, device: device)
        var plane = [Float](repeating: 0, count: width * height)
        for y in 0..<height { for x in 0..<width {
            plane[y * width + x] = HDRColorMath.inverseTransfer(Float(Self.frameCode(x, y)) / 255, function: .bt709)
        } }
        let mask = HDRReference.highlightAreaMask(luminance: plane, width: width, height: height, configuration: configuration)
        let size = HDRReference.highlightAreaMaskSize(width: width, height: height)
        var transitional = 0
        // Every bright pixel plus a stride of the rest.
        for y in 0..<height { for x in 0..<width where Self.frameCode(x, y) == 255 || (x + y * width) % 97 == 0 {
            let m = HDRReference.sampleHighlightAreaMask(mask, maskWidth: size.width, maskHeight: size.height,
                                                         x: x, y: y, width: width, height: height)
            if Self.frameCode(x, y) == 255, m > 0.35, m < 0.65 { transitional += 1 }
            let cpu = HDRReference.process(signalRGB: SIMD3(repeating: Float(Self.frameCode(x, y)) / 255),
                                           configuration: configuration, highlightArea: m)
            let i = (y * width + x) * 4
            for channel in 0..<3 {
                XCTAssertEqual(gpu[i + channel], cpu[channel], accuracy: max(abs(cpu[channel]) * 0.03, 4e-3),
                               "(\(x), \(y)) channel \(channel) mask \(m)")
            }
        } }
        XCTAssertGreaterThan(transitional, 20, "the fixture must cover the mask's transition range")
    }

    func testGPUZeroAwarenessMatchesReferenceWithoutMask() throws {
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let width = Self.frameWidth, height = Self.frameHeight
        let buffer = try makeGreyBGRA(width: width, height: height, code: Self.frameCode)
        let gpu = try render(try HDRProcessor(device: device, configuration: gpuConfig(0)), buffer, device: device)
        for (x, y) in [(267, 134), (200, 134), (41, 41), (10, 10), (410, 40)] {
            let cpu = HDRReference.process(signalRGB: SIMD3(repeating: Float(Self.frameCode(x, y)) / 255), configuration: gpuConfig(0))
            let i = (y * width + x) * 4
            for channel in 0..<3 {
                XCTAssertEqual(gpu[i + channel], cpu[channel], accuracy: max(abs(cpu[channel]) * 0.01, 2e-3), "(\(x), \(y))")
            }
        }
    }

    func testNV12AndP010UseTheSameMask() throws {
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let expected = expectedWhite(gpuConfig(1))
        for tenBit in [false, true] {
            let white = try render(try HDRProcessor(device: device, configuration: gpuConfig(1)),
                                   try makeUniformYUV(size: 64, tenBit: tenBit, white: true), device: device)
            XCTAssertEqual(luminance(white, 64, 32, 32), expected.broad, accuracy: expected.broad * 0.02, "tenBit \(tenBit)")
            XCTAssertEqual(luminance(white, 64, 0, 0), expected.broad, accuracy: expected.broad * 0.02, "tenBit \(tenBit) corner")
            let greyBuffer = try makeUniformYUV(size: 64, tenBit: tenBit, white: false)
            let greyOn = try render(try HDRProcessor(device: device, configuration: gpuConfig(1)), greyBuffer, device: device)
            let greyOff = try render(try HDRProcessor(device: device, configuration: gpuConfig(0)), greyBuffer, device: device)
            XCTAssertEqual(greyOn, greyOff, "tenBit \(tenBit) grey")
        }
    }

    /// One processor through several sizes, smaller than the mask included.
    /// Temporal adaptation moves the level from frame to frame, so each
    /// frame is compared with a feature-off processor fed the same sequence.
    func testTinyFramesAndResolutionChanges() throws {
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let processor = try HDRProcessor(device: device, configuration: gpuConfig(1))
        let plain = try HDRProcessor(device: device, configuration: gpuConfig(0))
        for (width, height) in [(8, 4), (16, 16), (480, 270), (16, 16), (2, 2)] {
            let buffer = try makeGreyBGRA(width: width, height: height) { _, _ in 255 }
            let on = try render(processor, buffer, device: device)
            let off = try render(plain, buffer, device: device)
            let centre = luminance(on, width, width / 2, height / 2)
            XCTAssertLessThan(centre, luminance(off, width, width / 2, height / 2) * 0.6, "\(width)x\(height)")
            XCTAssertGreaterThan(centre, 1, "\(width)x\(height)")
            for (x, y) in [(0, 0), (width - 1, height - 1)] {
                XCTAssertEqual(luminance(on, width, x, y), centre, accuracy: centre * 0.02, "\(width)x\(height) at (\(x), \(y))")
            }
        }
    }

    func testFramesInFlightKeepTheirOwnMasks() throws {
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let width = Self.frameWidth, height = Self.frameHeight
        let processor = try HDRProcessor(device: device, configuration: gpuConfig(1))
        let expected = expectedWhite(gpuConfig(1))
        let whiteBuffer = try makeGreyBGRA(width: width, height: height) { _, _ in 255 }
        let dotBuffer = try makeGreyBGRA(width: width, height: height) { x, y in
            (40..<43).contains(x) && (40..<43).contains(y) ? 255 : 118
        }
        let first = try processor.makeCommandBuffer(), second = try processor.makeCommandBuffer()
        let whiteFrame = try processor.process(pixelBuffer: whiteBuffer, commandBuffer: first)
        let dotFrame = try processor.process(pixelBuffer: dotBuffer, commandBuffer: second)
        first.commit(); second.commit()
        first.waitUntilCompleted(); second.waitUntilCompleted()
        XCTAssertEqual(first.status, .completed)
        XCTAssertEqual(second.status, .completed)
        let white = try readRGBA16FloatPixels(from: whiteFrame.texture, device: device).map(Float.init)
        let dot = try readRGBA16FloatPixels(from: dotFrame.texture, device: device).map(Float.init)
        XCTAssertEqual(luminance(white, width, 41, 41), expected.broad, accuracy: expected.broad * 0.02)
        XCTAssertEqual(luminance(dot, width, 41, 41), expected.off, accuracy: expected.off * 0.02)
    }
}
