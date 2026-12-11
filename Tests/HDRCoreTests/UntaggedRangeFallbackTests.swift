import CoreVideo
import XCTest
@testable import HDRCore

/// A buffer without colour tags: its YUV pixel format states the range, and
/// that wins over the fallback policy (as it does for tagged buffers).
final class UntaggedRangeFallbackTests: XCTestCase {
    private func makeUntagged(_ format: OSType) throws -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(kCFAllocatorDefault, 4, 4, format,
                                         [kCVPixelBufferIOSurfacePropertiesKey as String: [:]] as CFDictionary, &buffer)
        guard status == kCVReturnSuccess, let buffer else { throw NSError(domain: "UntaggedRange", code: Int(status)) }
        for key in [kCVImageBufferColorPrimariesKey, kCVImageBufferTransferFunctionKey, kCVImageBufferYCbCrMatrixKey] {
            CVBufferRemoveAttachment(buffer, key)
        }
        return buffer
    }

    func testFullRangeYUVIsDecodedFullRangeUnderTheVideoRangePolicy() throws {
        for format in [kCVPixelFormatType_420YpCbCr8BiPlanarFullRange, kCVPixelFormatType_420YpCbCr10BiPlanarFullRange] {
            let resolved = try HDRColorMetadataResolver.resolve(pixelBuffer: try makeUntagged(format), fallbackPolicy: .bt709VideoRange)
            XCTAssertTrue(resolved.metadata.isFullRange)
            XCTAssertEqual(resolved.yOffset, 0)
            XCTAssertEqual(resolved.yScale, 1)
            XCTAssertEqual(resolved.chromaScale, 1)
        }
    }

    func testVideoRangeYUVIsDecodedVideoRangeUnderTheFullRangePolicy() throws {
        let resolved = try HDRColorMetadataResolver.resolve(
            pixelBuffer: try makeUntagged(kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange), fallbackPolicy: .bt709FullRange)
        XCTAssertFalse(resolved.metadata.isFullRange)
        XCTAssertEqual(resolved.yOffset, 16 / 255, accuracy: 1e-6)
        XCTAssertEqual(resolved.yScale, 255 / 219, accuracy: 1e-6)
    }

    func testRequireMetadataStillRejectsUntaggedYUV() throws {
        XCTAssertThrowsError(try HDRColorMetadataResolver.resolve(
            pixelBuffer: try makeUntagged(kCVPixelFormatType_420YpCbCr8BiPlanarFullRange), fallbackPolicy: .requireMetadata))
    }

    func testRGBBuffersStillFollowThePolicy() throws {
        let video = try HDRColorMetadataResolver.resolve(pixelBuffer: try makeUntagged(kCVPixelFormatType_32BGRA), fallbackPolicy: .bt709VideoRange)
        XCTAssertFalse(video.metadata.isFullRange)
        let full = try HDRColorMetadataResolver.resolve(pixelBuffer: try makeUntagged(kCVPixelFormatType_32BGRA), fallbackPolicy: .bt709FullRange)
        XCTAssertTrue(full.metadata.isFullRange)
    }
}
