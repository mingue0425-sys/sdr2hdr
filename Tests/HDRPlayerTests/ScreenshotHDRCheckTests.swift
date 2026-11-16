import CoreGraphics
import XCTest
@testable import HDRPlayerKit

final class ScreenshotHDRCheckTests: XCTestCase {
    /// A float, extended-linear-sRGB image whose pixels are all `base`, with
    /// `brightCount` pixels set to `bright`.
    private func image(width: Int = 10, height: Int = 10, base: Float, bright: Float = 0, brightCount: Int = 0) -> CGImage {
        var pixels = [Float](repeating: 0, count: width * height * 4)
        for index in 0..<(width * height) {
            let value = index < brightCount ? bright : base
            pixels[index * 4] = value; pixels[index * 4 + 1] = value; pixels[index * 4 + 2] = value; pixels[index * 4 + 3] = 1
        }
        let data = pixels.withUnsafeBytes { Data($0) } as CFData
        return CGImage(width: width, height: height, bitsPerComponent: 32, bitsPerPixel: 128, bytesPerRow: width * 16,
                       space: CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.floatComponents.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
                       provider: CGDataProvider(data: data)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
    }

    func testNoHDRImageMeansNoHDR() {
        XCTAssertEqual(ScreenshotHDRCheck.brightShare(of: nil), 0)
    }

    func testSDRWhiteIsNotBright() {
        XCTAssertEqual(ScreenshotHDRCheck.brightShare(of: image(base: 1.0)), 0)
        XCTAssertEqual(ScreenshotHDRCheck.brightShare(of: image(base: 1.0, bright: 1.019, brightCount: 50)), 0)
    }

    func testPixelsAboveSDRWhiteCount() {
        XCTAssertEqual(ScreenshotHDRCheck.brightShare(of: image(base: 0.5, bright: 1.25, brightCount: 3)), 0.03, accuracy: 1e-9)
        XCTAssertEqual(ScreenshotHDRCheck.brightShare(of: image(base: 0.2, bright: 2.0, brightCount: 100)), 1.0, accuracy: 1e-9)
    }
}

final class RetryGateTests: XCTestCase {
    func testWaitsAfterFailure() {
        var gate = RetryGate(interval: 1)
        XCTAssertTrue(gate.mayTry(at: 0))
        gate.failed(at: 10)
        XCTAssertFalse(gate.mayTry(at: 10.5))
        XCTAssertTrue(gate.mayTry(at: 11))
        gate.failed(at: 11)
        gate.succeeded()
        XCTAssertTrue(gate.mayTry(at: 11.1))
    }
}
