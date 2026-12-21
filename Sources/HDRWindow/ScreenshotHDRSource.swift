import CoreGraphics
import HDRPlayerKit
import ScreenCaptureKit

/// One HDR screenshot of a screen rectangle, reduced to the share of pixels
/// brighter than SDR white (`ScreenshotHDRCheck`). Probe 2026-11-14: the
/// HDR image has SDR white at 1.0 whatever headroom `NSScreen` reports, and
/// none comes back while no EDR content is on screen.
@available(macOS 26.0, *)
enum ScreenshotHDRSource {
    /// `globalRect` in global display points (top-left origin); half-size
    /// image. Nil when the screenshot fails.
    static func brightShare(globalRect: CGRect) async -> Double? {
        let configuration = SCScreenshotConfiguration()
        configuration.width = max(Int(globalRect.width / 2), 1)
        configuration.height = max(Int(globalRect.height / 2), 1)
        configuration.showsCursor = false
        configuration.dynamicRange = .bothSDRAndHDR
        configuration.displayIntent = .local
        return await withCheckedContinuation { continuation in
            SCScreenshotManager.captureScreenshot(rect: globalRect, configuration: configuration) { output, error in
                guard error == nil, let output else { continuation.resume(returning: nil); return }
                // Off the main thread: the share is counted on ScreenCaptureKit's queue.
                continuation.resume(returning: ScreenshotHDRCheck.brightShare(of: output.hdrImage))
            }
        }
    }
}
