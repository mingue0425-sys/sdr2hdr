import CoreVideo
@testable import HDRCore
import Metal
import XCTest

final class SDRDeblockTests: XCTestCase {
    private var device: MTLDevice!

    override func setUpWithError() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("Metal unavailable") }
        self.device = device
    }

    private func configuration(level: Int = 128, gradient: Bool = true, guardOn: Bool = false,
                               strength: Float = 1) -> HDRConfiguration {
        var configuration = HDRConfiguration()
        configuration.sdrDeblockStrength = strength
        configuration.sdrDeblockMaxLevel = level
        configuration.sdrDeblockGradientGate = gradient
        configuration.sdrDeblockGrainGuard = guardOn
        return configuration
    }

    /// Plan Task 3 fixture (tools/deblock-reference/synthetic.py staircase): g(y) = 100 + 4 y / 256,
    /// each 32-row block set to the rounded mean of g.
    private func staircase(width: Int = 512, height: Int = 256) -> (codes: [UInt8], truth: [Double]) {
        var codes = [UInt8](repeating: 0, count: width * height)
        var truth = [Double](repeating: 0, count: width * height)
        for y in 0..<height {
            let top = y / 32 * 32
            let mean = (top..<(top + 32)).map { 100 + 4 * Double($0) / Double(height) }.reduce(0, +) / 32
            for x in 0..<width {
                codes[y * width + x] = UInt8(mean.rounded(.toNearestOrEven))
                truth[y * width + x] = 100 + 4 * Double(y) / Double(height)
            }
        }
        return (codes, truth)
    }

    private func meanError(_ values: [Float], _ truth: [Double]) -> Double {
        zip(values, truth).map { abs(Double($0) - $1) }.reduce(0, +) / Double(truth.count)
    }

    func testDeblockPipelinesAreBuilt() throws {
        let kernels = try MetalContext(device: device).kernels(youtubeTrim: false)
        XCTAssertNotNil(kernels.deblockCellStatsPipeline)
        XCTAssertNotNil(kernels.deblockReducePipeline)
        XCTAssertNotNil(kernels.deblockCornersPipeline)
        XCTAssertNotNil(kernels.deblockProbePipeline)
    }

    func testStrengthZeroReturnsTheInput() throws {
        let (codes, _) = staircase()
        let out = try HDRDeblockProbe(device: device).luma(codes: codes, width: 512, height: 256,
                                                         configuration: configuration(strength: 0))
        // The probe still runs the kernel (x / 255 * 255); the render path skips it at 0 (bit-identical, checked
        // by testProcessorDeblocksOnlyWhenOnAndAllowed and the source-study dumps).
        XCTAssertEqual(zip(out, codes).map { abs($0 - Float($1)) }.max()!, 0, accuracy: 1e-4)
    }

    func testGradientGateHalvesTheStaircaseError() throws {
        let (codes, truth) = staircase()
        let probe = try HDRDeblockProbe(device: device)
        let input = meanError(codes.map(Float.init), truth)
        let gradient = meanError(try probe.luma(codes: codes, width: 512, height: 256, configuration: configuration()), truth)
        let union = meanError(try probe.luma(codes: codes, width: 512, height: 256,
                                             configuration: configuration(gradient: false)), truth)
        XCTAssertLessThan(gradient, 0.5 * input)        // reference: 0.41x
        XCTAssertLessThan(union, input)                 // reference: 0.59x
        XCTAssertGreaterThan(union, 0.5 * input)
    }

    func testTwoCodeEdgesAreLeftAlone() throws {
        let probe = try HDRDeblockProbe(device: device)
        for edge in [29, 30, 32] {
            let width = 128, height = 64
            let codes = (0..<(width * height)).map { UInt8($0 % width < edge ? 100 : 102) }
            for gradient in [false, true] {
                let out = try probe.luma(codes: codes, width: width, height: height,
                                         configuration: configuration(gradient: gradient))
                XCTAssertEqual(zip(out, codes).map { abs($0 - Float($1)) }.max()!, 0, accuracy: 1e-4,
                               "edge at x = \(edge), gradient gate \(gradient)")
            }
        }
    }

    func testGrainGuardKeepsIsolatedDots() throws {
        let width = 128, height = 128
        var codes = [UInt8](repeating: 100, count: width * height)
        codes[60 * width + 60] = 101
        let probe = try HDRDeblockProbe(device: device)
        let without = try probe.luma(codes: codes, width: width, height: height, configuration: configuration())
        let with = try probe.luma(codes: codes, width: width, height: height, configuration: configuration(guardOn: true))
        XCTAssertLessThan(without[60 * width + 60], 100.5)
        XCTAssertEqual(with[60 * width + 60] - without[60 * width + 60], 1, accuracy: 1e-4)
    }

    func testValidationRejectsOutOfRangeKnobs() {
        var configuration = configuration()
        configuration.sdrDeblockMaxLevel = 32
        XCTAssertThrowsError(try configuration.validated())
        configuration = self.configuration(strength: 1.5)
        XCTAssertThrowsError(try configuration.validated())
        configuration = self.configuration()
        configuration.sdrDeblockRangeCodes = 3
        XCTAssertThrowsError(try configuration.validated())
        XCTAssertNoThrow(try self.configuration(level: 0).validated())
    }

    // MARK: - Through HDRProcessor

    private func makeNV12(width: Int, height: Int, codes: [UInt8]) throws -> CVPixelBuffer {
        var pixelBuffer: CVPixelBuffer?
        let attributes = [kCVPixelBufferMetalCompatibilityKey as String: true,
                          kCVPixelBufferIOSurfacePropertiesKey as String: [:]] as CFDictionary
        let status = CVPixelBufferCreate(kCFAllocatorDefault, width, height,
                                         kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, attributes, &pixelBuffer)
        guard status == kCVReturnSuccess, let pixelBuffer else { throw NSError(domain: "SDRDeblockTests", code: Int(status)) }
        CVBufferSetAttachment(pixelBuffer, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(pixelBuffer, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(pixelBuffer, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }
        let y = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 0)!.assumingMemoryBound(to: UInt8.self)
        let yRow = CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 0)
        for row in 0..<height { for column in 0..<width { y[row * yRow + column] = codes[row * width + column] } }
        let uv = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 1)!.assumingMemoryBound(to: UInt8.self)
        let uvRow = CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 1)
        for row in 0..<(height / 2) { for column in 0..<width { uv[row * uvRow + column] = 128 } }
        return pixelBuffer
    }

    private func render(_ processor: HDRProcessor, _ pixelBuffer: CVPixelBuffer) throws -> [Float16] {
        let queue = try XCTUnwrap(device.makeCommandQueue())
        let command = try XCTUnwrap(queue.makeCommandBuffer())
        let frame = try processor.process(pixelBuffer: pixelBuffer, commandBuffer: command)
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: frame.texture.pixelFormat, width: frame.texture.width, height: frame.texture.height, mipmapped: false)
        descriptor.storageMode = .shared
        let readback = try XCTUnwrap(device.makeTexture(descriptor: descriptor))
        let blit = try XCTUnwrap(command.makeBlitCommandEncoder())
        blit.copy(from: frame.texture, to: readback)
        blit.endEncoding()
        command.commit()
        command.waitUntilCompleted()
        var halves = [Float16](repeating: 0, count: readback.width * readback.height * 4)
        readback.getBytes(&halves, bytesPerRow: readback.width * 8,
                          from: MTLRegionMake2D(0, 0, readback.width, readback.height), mipmapLevel: 0)
        return halves
    }

    func testProcessorDeblocksOnlyWhenOnAndAllowed() throws {
        let (codes, _) = staircase()
        let frame = try makeNV12(width: 512, height: 256, codes: codes)
        let off = try render(HDRProcessor(device: device, configuration: HDRConfiguration()), frame)
        let on = try render(HDRProcessor(device: device, configuration: configuration()), frame)
        let blocked = try HDRProcessor(device: device, configuration: configuration())
        blocked.sdrDeblockAllowed = false
        XCTAssertNotEqual(on, off)
        XCTAssertEqual(try render(blocked, frame), off)
    }

    func testAtlasFollowsAFrameSizeChange() throws {
        let processor = try HDRProcessor(device: device, configuration: configuration())
        let small = staircase(width: 256, height: 128)
        _ = try render(processor, try makeNV12(width: 256, height: 128, codes: small.codes))
        let large = staircase()
        let largeFrame = try makeNV12(width: 512, height: 256, codes: large.codes)
        let fresh = try render(HDRProcessor(device: device, configuration: configuration()), largeFrame)
        XCTAssertEqual(try render(processor, largeFrame), fresh)
    }
}
