import CoreMedia
import CoreVideo
import Foundation
import HDRPlayerKit
import ScreenCaptureKit

/// One ScreenCaptureKit stream of a display region. With `hdr` on: linear
/// half-float RGBA in extended linear sRGB with `.hdrLocalDisplay`, for the
/// HDR check while the overlay is hidden (scales in `CaptureScaleTimeline`).
/// The check needs no detail, so it runs at a quarter size each way
/// (`OverlayGeometry.checkPixelSize`). With `hdr` off: 8-bit sRGB BGRA at full size, fed to the engine as it is; used while
/// the overlay shows, when the HDR capture is clipped at SDR white anyway
/// (no conversion pass, half the capture bandwidth). The overlay keeps
/// itself out of the capture with `sharingType = .none`.
@available(macOS 15.0, *)
final class RegionCapture: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    let display: SCDisplay
    private(set) var sourceRect: CGRect
    private(set) var pixelSize: CGSize
    private(set) var hdr: Bool
    /// Called on the capture queue with each complete frame and its display
    /// time (mach absolute time).
    var onFrame: ((CVPixelBuffer, UInt64) -> Void)?
    /// Called on the main queue when the stream stopped for good.
    var onError: ((String) -> Void)?

    private let queue = DispatchQueue(label: "local.sdr2hdr.HDRWindow.capture", qos: .userInteractive)
    private var stream: SCStream?
    private var restarted = false
    /// Set by `stop()`: a stopped capture never restarts and reports nothing.
    private var stopped = false

    enum CaptureError: LocalizedError {
        case notRunning
        var errorDescription: String? { "화면 캡처가 멈췄습니다" }
    }

    init(display: SCDisplay, sourceRect: CGRect, pixelSize: CGSize, hdr: Bool) {
        self.display = display
        self.sourceRect = sourceRect
        self.pixelSize = pixelSize
        self.hdr = hdr
    }

    static func configuration(sourceRect: CGRect, pixelSize: CGSize, hdr: Bool) -> SCStreamConfiguration {
        let configuration = SCStreamConfiguration()
        configuration.sourceRect = sourceRect
        let size = hdr ? OverlayGeometry.checkPixelSize(for: pixelSize) : pixelSize
        configuration.width = Int(size.width)
        configuration.height = Int(size.height)
        configuration.showsCursor = false
        if hdr {
            configuration.captureDynamicRange = .hdrLocalDisplay
            configuration.pixelFormat = kCVPixelFormatType_64RGBAHalf
            configuration.colorSpaceName = CGColorSpace.extendedLinearSRGB
        } else {
            configuration.captureDynamicRange = .SDR
            configuration.pixelFormat = kCVPixelFormatType_32BGRA
            configuration.colorSpaceName = CGColorSpace.sRGB
        }
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: 60)
        // BGRA frames are held by the renderer (newest and last shown) while
        // the GPU reads them; two more for ScreenCaptureKit to write.
        configuration.queueDepth = 4
        return configuration
    }

    func start() async throws {
        let stream = SCStream(filter: SCContentFilter(display: display, excludingWindows: []),
                              configuration: Self.configuration(sourceRect: sourceRect, pixelSize: pixelSize, hdr: hdr), delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        try await stream.startCapture()
        if stopped {
            try? await stream.stopCapture()
            return
        }
        self.stream = stream
    }

    func update(sourceRect: CGRect, pixelSize: CGSize) async throws {
        self.sourceRect = sourceRect
        self.pixelSize = pixelSize
        // A stream that stopped has nothing to update: say so, so the
        // renderer replaces this capture instead of waiting for frames.
        guard let stream else { throw CaptureError.notRunning }
        try await stream.updateConfiguration(Self.configuration(sourceRect: sourceRect, pixelSize: pixelSize, hdr: hdr))
    }

    /// Switches between the HDR (check) and the 8-bit (overlay showing) format.
    func setHDR(_ value: Bool) async throws {
        guard value != hdr else { return }
        hdr = value
        guard let stream else { throw CaptureError.notRunning }
        try await stream.updateConfiguration(Self.configuration(sourceRect: sourceRect, pixelSize: pixelSize, hdr: value))
    }

    func stop() async {
        stopped = true
        let stream = self.stream
        self.stream = nil
        try? await stream?.stopCapture()
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen,
              let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let info = attachments.first,
              let rawStatus = info[.status] as? Int, SCFrameStatus(rawValue: rawStatus) == .complete,
              let pixelBuffer = sampleBuffer.imageBuffer else { return }
        let displayTime = (info[.displayTime] as? UInt64) ?? mach_absolute_time()
        onFrame?(pixelBuffer, displayTime)
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        guard stream === self.stream, !stopped else { return }
        self.stream = nil
        // One quick restart per capture; after that the renderer gets the
        // error, drops this capture and makes a new one (retrying each second).
        if !restarted {
            restarted = true
            Task { [weak self] in
                do { try await self?.start() } catch {
                    let message = error.localizedDescription
                    DispatchQueue.main.async { self?.onError?(message) }
                }
            }
        } else {
            let message = error.localizedDescription
            DispatchQueue.main.async { [weak self] in self?.onError?(message) }
        }
    }
}
