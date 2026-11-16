import CoreVideo
import Metal
import XCTest
@testable import HDRCore

/// Uniform frames and first-pixel readback for the decode-trim GPU tests.
enum TrimTestSupport {
    static func firstPixel(_ processor: HDRProcessor, _ buffer: CVPixelBuffer, device: MTLDevice,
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

    static func tagBT709(_ buffer: CVPixelBuffer, matrix: Bool) {
        CVBufferSetAttachment(buffer, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(buffer, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2, .shouldPropagate)
        if matrix {
            CVBufferSetAttachment(buffer, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
        }
    }

    static func makeBGRA(size: Int, bgr: (UInt8, UInt8, UInt8)) throws -> CVPixelBuffer {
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
    static func makeYUV(size: Int, tenBit: Bool, code: (y: UInt8, cb: UInt8, cr: UInt8)) throws -> CVPixelBuffer {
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
