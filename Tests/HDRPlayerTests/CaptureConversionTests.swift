import CoreVideo
import HDRCore
import Metal
import XCTest
@testable import HDRPlayerKit

final class CaptureConversionTests: XCTestCase {
    private func linearTexture(_ values: [Float], device: MTLDevice) throws -> MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: values.count, height: 1, mipmapped: false)
        descriptor.usage = [.shaderRead]
        descriptor.storageMode = .shared
        let texture = try XCTUnwrap(device.makeTexture(descriptor: descriptor))
        var pixels: [Float16] = []
        for v in values { pixels += [Float16(v), Float16(v), Float16(v), 1] }
        texture.replace(region: MTLRegionMake2D(0, 0, values.count, 1), mipmapLevel: 0, withBytes: pixels, bytesPerRow: values.count * 8)
        return texture
    }

    /// Converts `values` (one neutral pixel each) and returns the red codes and the bright count.
    private func convert(_ values: [Float], whiteScale: Float) throws -> (codes: [UInt8], bright: Int, total: Int) {
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let conversion = try CaptureConversion(device: device)
        let output = try conversion.makeOutputBuffer(width: values.count, height: 1)
        let queue = try XCTUnwrap(device.makeCommandQueue())
        let command = try XCTUnwrap(queue.makeCommandBuffer())
        let count = try conversion.encode(source: try linearTexture(values, device: device), whiteScale: whiteScale, output: output, commandBuffer: command)
        command.commit()
        command.waitUntilCompleted()
        XCTAssertEqual(command.status, .completed)
        CVPixelBufferLockBaseAddress(output, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(output, .readOnly) }
        let base = try XCTUnwrap(CVPixelBufferGetBaseAddress(output)).assumingMemoryBound(to: UInt8.self)
        // BGRA in memory; neutral input, so B == G == R.
        let codes = (0..<values.count).map { base[$0 * 4 + 2] }
        for i in 0..<values.count { XCTAssertEqual(base[i * 4], base[i * 4 + 2]); XCTAssertEqual(base[i * 4 + 3], 255) }
        return (codes, count.brightPixels, count.totalPixels)
    }

    func testLinearSourceIsEncodedAndCounted() throws {
        let mid = HDRColorMath.inverseTransfer(128.0 / 255.0, function: .sRGB)
        let result = try convert([0, 0.0031308, mid, 1.0, 1.5, 2.0], whiteScale: 1)
        XCTAssertEqual(result.codes, [0, 10, 128, 255, 255, 255])
        XCTAssertEqual(result.bright, 2)
        XCTAssertEqual(result.total, 6)
    }

    func testWhiteScaleScalesLinearSource() throws {
        // A capture whose SDR white reads 0.5.
        let scaled = try convert([0.5, 0.6, 0.505, HDRColorMath.inverseTransfer(128.0 / 255.0, function: .sRGB) / 2], whiteScale: 2)
        XCTAssertEqual(scaled.codes, [255, 255, 255, 128])
        XCTAssertEqual(scaled.bright, 1, "0.6 x 2 = 1.2 counts, 0.505 x 2 = 1.01 does not")
        XCTAssertEqual(try convert([1.0], whiteScale: 1).codes, [255])
    }

    func testBrightThresholdAllowsHeadroomScaleError() throws {
        // Peak-normalised captures times the reported headroom put SDR white
        // a few percent off 1.0 (0.975 measured); only clearly brighter counts.
        XCTAssertEqual(try convert([1.05, 1.15], whiteScale: 1).bright, 1)
    }

    func testTagBT709MarksAForeignBuffer() throws {
        // ScreenCaptureKit's own BGRA frames are fed to the engine directly.
        var buffer: CVPixelBuffer?
        XCTAssertEqual(CVPixelBufferCreate(kCFAllocatorDefault, 4, 4, kCVPixelFormatType_32BGRA, nil, &buffer), kCVReturnSuccess)
        let frame = try XCTUnwrap(buffer)
        CaptureConversion.tagBT709(frame)
        XCTAssertEqual(CVBufferCopyAttachment(frame, kCVImageBufferTransferFunctionKey, nil) as? String,
                       kCVImageBufferTransferFunction_ITU_R_709_2 as String)
        XCTAssertEqual(CVBufferCopyAttachment(frame, kCVImageBufferColorPrimariesKey, nil) as? String,
                       kCVImageBufferColorPrimaries_ITU_R_709_2 as String)
    }

    func testOutputIsTaggedBT709() throws {
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let output = try CaptureConversion(device: device).makeOutputBuffer(width: 8, height: 8)
        XCTAssertEqual(CVPixelBufferGetPixelFormatType(output), kCVPixelFormatType_32BGRA)
        for (key, value) in [(kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2),
                             (kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2),
                             (kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2)] {
            XCTAssertEqual(CVBufferCopyAttachment(output, key, nil) as? String, value as String, key as String)
        }
    }
}
