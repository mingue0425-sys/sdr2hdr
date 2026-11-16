import CoreGraphics
import Foundation

/// HDR already on screen, read from a ScreenCaptureKit HDR screenshot
/// (macOS 26+, `SCScreenshotConfiguration.dynamicRange`). Probe 2026-11-14:
/// its HDR image is extended sRGB with SDR white at 1.0 and HDR content up
/// to the display's headroom, whatever headroom `NSScreen` reports, and it
/// is absent (nil) when no EDR content is on screen. The capture stream's
/// `.hdrLocalDisplay` frames instead scale SDR white to 1 / headroom by a
/// headroom that can differ from the reported one for 15 s or more after EDR
/// content leaves the screen, which made SDR white text read as HDR.
public enum ScreenshotHDRCheck {
    /// Share of pixels with a channel above `threshold` × SDR white; 0 for no image.
    public static func brightShare(of image: CGImage?, threshold: Float = CaptureConversion.brightThreshold) -> Double {
        guard let image, image.width > 0, image.height > 0,
              let space = CGColorSpace(name: CGColorSpace.extendedLinearSRGB) else { return 0 }
        let width = image.width, height = image.height
        var pixels = [Float](repeating: 0, count: width * height * 4)
        let drawn: Bool = pixels.withUnsafeMutableBytes { raw in
            guard let context = CGContext(data: raw.baseAddress, width: width, height: height, bitsPerComponent: 32,
                                          bytesPerRow: width * 16, space: space,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                                              | CGBitmapInfo.floatComponents.rawValue
                                              | CGBitmapInfo.byteOrder32Little.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return 0 }
        var bright = 0
        for index in 0..<(width * height) where max(pixels[index * 4], pixels[index * 4 + 1], pixels[index * 4 + 2]) > threshold {
            bright += 1
        }
        return Double(bright) / Double(width * height)
    }
}

/// Waits `interval` after a failed attempt before the next one.
public struct RetryGate {
    public let interval: TimeInterval
    private var failedAt: TimeInterval?

    public init(interval: TimeInterval = 1) { self.interval = interval }

    public func mayTry(at time: TimeInterval) -> Bool {
        guard let failedAt else { return true }
        return time - failedAt >= interval
    }

    public mutating func failed(at time: TimeInterval) { failedAt = time }
    public mutating func succeeded() { failedAt = nil }
}
