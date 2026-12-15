import CoreVideo
@testable import HDRCore
import Metal
import XCTest

/// The offline bidirectional temporal deblock (sdrDeblockTemporalFuture, tools/deblock-reference/bidir.py).
/// Value parity with the Python reference is checked on real frames by scripts/deblock_temporal_parity.py
/// (MODE=both) and scripts/deblock_temporal_compare.py; these tests cover the switch and the plumbing.
final class SDRTemporalBidirectionalTests: XCTestCase {
    private var device: MTLDevice!

    override func setUpWithError() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("Metal unavailable") }
        self.device = device
    }

    private func configuration(future: Bool) -> HDRConfiguration {
        var configuration = HDRConfiguration()
        configuration.sdrDeblockStrength = 1
        configuration.sdrDeblockMaxLevel = 64
        configuration.sdrDeblockRangeCodes = 1
        configuration.sdrDeblockClampCodes = 1
        configuration.sdrDeblockTemporal = true
        configuration.sdrDeblockTemporalFuture = future
        return configuration
    }

    /// A still scene: a 32-row staircase (g(y) = 100 + 4 y / 256 quantized per block) with a little
    /// deterministic per-frame noise of -1, 0 or +1 code.
    private func frames(count: Int, width: Int = 512, height: Int = 256) -> (frames: [[UInt8]], truth: [Double]) {
        var truth = [Double](repeating: 0, count: width * height)
        var base = [Int](repeating: 0, count: width * height)
        for y in 0..<height {
            let top = y / 32 * 32
            let mean = (top..<(top + 32)).map { 100 + 4 * Double($0) / Double(height) }.reduce(0, +) / 32
            for x in 0..<width {
                base[y * width + x] = Int(mean.rounded(.toNearestOrEven))
                truth[y * width + x] = 100 + 4 * Double(y) / Double(height)
            }
        }
        var state: UInt32 = 12345
        let frames = (0..<count).map { _ in
            base.map { code -> UInt8 in
                state = state &* 1_664_525 &+ 1_013_904_223
                return UInt8(code + Int(state >> 30) % 3 - 1)
            }
        }
        return (frames, truth)
    }

    private func meanError(_ values: [Float], _ truth: [Double]) -> Double {
        zip(values, truth).map { abs(Double($0) - $1) }.reduce(0, +) / Double(truth.count)
    }

    func testFutureIsOffByDefaultAndNeedsTheTemporalDeblock() throws {
        XCTAssertFalse(HDRConfiguration().sdrDeblockTemporalFuture)
        var configuration = configuration(future: true)
        XCTAssertNoThrow(try configuration.validated())
        configuration.sdrDeblockTemporal = false
        XCTAssertThrowsError(try configuration.validated())
    }

    /// With the setting on but no backward states prepared (playback), the output is the forward deblock's.
    func testTheSettingAloneChangesNothing() throws {
        let (frames, _) = frames(count: 6)
        let forward = try HDRTemporalDeblockProbe(device: device)
        let flagged = try HDRTemporalDeblockProbe(device: device)
        for codes in frames {
            let a = try forward.frame(codes: codes, width: 512, height: 256, configuration: configuration(future: false))
            let b = try flagged.frame(codes: codes, width: 512, height: 256, configuration: configuration(future: true))
            XCTAssertEqual(a.luma, b.luma)
            XCTAssertEqual(a.average, b.average)
        }
    }

    /// A shot's first frame: the forward deblock has seen nothing yet, the bidirectional one has the frames after it.
    func testTheFirstFrameUsesTheFramesAfterIt() throws {
        let (frames, truth) = frames(count: 24)
        let forward = try HDRTemporalDeblockProbe(device: device)
        let first = try forward.frame(codes: frames[0], width: 512, height: 256, configuration: configuration(future: false))
        let bidirectional = try HDRTemporalDeblockProbe(device: device)
        try bidirectional.prepareFuture(frames: frames, width: 512, height: 256, configuration: configuration(future: true))
        let mixed = try bidirectional.frame(codes: frames[0], width: 512, height: 256, configuration: configuration(future: true))
        XCTAssertGreaterThan(zip(first.luma, mixed.luma).map { abs($0 - $1) }.max()!, 0.01)
        XCTAssertLessThanOrEqual(meanError(mixed.luma, truth), meanError(first.luma, truth) + 1e-3)
        // Every later frame takes its own backward state; none is left over.
        for codes in frames.dropFirst() {
            let result = try bidirectional.frame(codes: codes, width: 512, height: 256, configuration: configuration(future: true))
            XCTAssertTrue(result.luma.allSatisfy(\.isFinite))
            XCTAssertTrue(result.average.allSatisfy { $0.isFinite && $0 >= 0 && $0 <= 255.01 })
        }
    }

    // MARK: - Through HDRProcessor

    private func makeNV12(width: Int, height: Int, codes: [UInt8]) throws -> CVPixelBuffer {
        var pixelBuffer: CVPixelBuffer?
        let attributes = [kCVPixelBufferMetalCompatibilityKey as String: true,
                          kCVPixelBufferIOSurfacePropertiesKey as String: [:]] as CFDictionary
        let status = CVPixelBufferCreate(kCFAllocatorDefault, width, height,
                                         kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, attributes, &pixelBuffer)
        guard status == kCVReturnSuccess, let pixelBuffer else { throw NSError(domain: "SDRTemporalBidirectionalTests", code: Int(status)) }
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
        XCTAssertEqual(command.status, .completed)
        var halves = [Float16](repeating: 0, count: readback.width * readback.height * 4)
        readback.getBytes(&halves, bytesPerRow: readback.width * 8,
                          from: MTLRegionMake2D(0, 0, readback.width, readback.height), mipmapLevel: 0)
        return halves
    }

    func testProcessorTakesTheBackwardStatesInOrderAndDropsThemOnAMismatch() throws {
        let (codes, _) = frames(count: 5)
        let buffers = try codes.map { try makeNV12(width: 512, height: 256, codes: $0) }
        let processor = try HDRProcessor(device: device, configuration: configuration(future: true))
        try processor.prepareTemporalDeblockFuture(Array(buffers.prefix(4)), keep: 3)
        XCTAssertEqual(processor.temporalDeblockFutureCount, 3)
        let forward = try HDRProcessor(device: device, configuration: configuration(future: false))
        XCTAssertNotEqual(try render(processor, buffers[0]), try render(forward, buffers[0]))
        XCTAssertEqual(processor.temporalDeblockFutureCount, 2)
        // Not the next prepared frame: every waiting state is dropped.
        _ = try render(processor, buffers[4])
        XCTAssertEqual(processor.temporalDeblockFutureCount, 0)
    }

    func testProcessorPreparesNothingWhenTheSettingIsOff() throws {
        let (codes, _) = frames(count: 3)
        let buffers = try codes.map { try makeNV12(width: 512, height: 256, codes: $0) }
        let processor = try HDRProcessor(device: device, configuration: configuration(future: false))
        try processor.prepareTemporalDeblockFuture(buffers, keep: 3)
        XCTAssertEqual(processor.temporalDeblockFutureCount, 0)
    }
}
