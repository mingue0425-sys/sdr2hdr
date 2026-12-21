import AppKit
import CoreImage
import CoreMedia
import HDRCore
import HDRPlayerKit
import Metal
import QuartzCore
import ScreenCaptureKit

/// Criterion-4 window layout (twin of Tests/HDRCoreTests/BroadSurfaceHoldTests.swift
/// `testCriterion4Code` and Sources/HDRSample/HoldScenes.swift; keep in step).
func selfTestCriterion4Code(x: Int, y: Int, width: Int, height: Int) -> UInt8 {
    let u = Double(height) / 1664
    func inRange(_ v: Int, _ lower: Double, _ upper: Double) -> Bool {
        Double(v) >= lower * u && Double(v) < upper * u
    }
    if x < width / 2 {
        if inRange(x, 600, 610) && inRange(y, 800, 810) { return 30 }
        return 255
    }
    if Double(y) < 700 * u { return 242 }
    if inRange(y, 1000, 1033) { return 255 }
    if inRange(x, 2000, 2040) && inRange(y, 1300, 1340) { return 255 }
    return 30
}

/// One-frame capture through a short SCStream.
@available(macOS 15.0, *)
private final class OneFrame: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private let lock = NSLock()
    /// The last grabbed frame's sample and pixel-buffer attachments.
    nonisolated(unsafe) static var lastAttachments = ""
    private var continuation: CheckedContinuation<CVPixelBuffer, Error>?

    static func grab(filter: SCContentFilter, configuration: SCStreamConfiguration) async throws -> CVPixelBuffer {
        let grabber = OneFrame()
        let stream = SCStream(filter: filter, configuration: configuration, delegate: grabber)
        try stream.addStreamOutput(grabber, type: .screen, sampleHandlerQueue: DispatchQueue(label: "selftest.grab"))
        defer { Task { try? await stream.stopCapture() } }
        return try await withCheckedThrowingContinuation { continuation in
            grabber.lock.withLock { grabber.continuation = continuation }
            Task {
                do { try await stream.startCapture() } catch { grabber.finish(.failure(error)) }
            }
            Task {
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                grabber.finish(.failure(NSError(domain: "HDRWindowSelfTest", code: 1, userInfo: [NSLocalizedDescriptionKey: "capture timeout"])))
            }
        }
    }

    private func finish(_ result: Result<CVPixelBuffer, Error>) {
        let continuation = lock.withLock { () -> CheckedContinuation<CVPixelBuffer, Error>? in
            defer { self.continuation = nil }
            return self.continuation
        }
        continuation?.resume(with: result)
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen,
              let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let raw = attachments.first?[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete,
              let buffer = sampleBuffer.imageBuffer else { return }
        let pixel = (CVBufferCopyAttachments(buffer, .shouldPropagate) as? [String: Any]) ?? [:]
        Self.lastAttachments = "sample: \(attachments.first ?? [:])\npixel: \(pixel)"
        finish(.success(buffer))
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) { finish(.failure(error)) }
}

/// Reads pixels of a BGRA or half-float RGBA capture.
private struct Pixels {
    let buffer: CVPixelBuffer
    var width: Int { CVPixelBufferGetWidth(buffer) }
    var height: Int { CVPixelBufferGetHeight(buffer) }

    func rgb(_ x: Int, _ y: Int) -> SIMD3<Float> {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return .zero }
        let row = CVPixelBufferGetBytesPerRow(buffer)
        let cx = min(max(x, 0), width - 1), cy = min(max(y, 0), height - 1)
        if CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_64RGBAHalf {
            let p = base.advanced(by: cy * row + cx * 8).assumingMemoryBound(to: Float16.self)
            return SIMD3(Float(p[0]), Float(p[1]), Float(p[2]))
        }
        let p = base.advanced(by: cy * row + cx * 4).assumingMemoryBound(to: UInt8.self)
        return SIMD3(Float(p[2]), Float(p[1]), Float(p[0])) / 255
    }

    func luminance(_ x: Int, _ y: Int) -> Float { simd_dot(rgb(x, y), HDRColorMath.bt709Luminance) }

    func mean(_ cx: Int, _ cy: Int, radius: Int) -> Float {
        var sum: Float = 0, n: Float = 0
        for y in (cy - radius)...(cy + radius) { for x in (cx - radius)...(cx + radius) { sum += luminance(x, y); n += 1 } }
        return sum / n
    }

    func maximum(in rect: CGRect) -> Float {
        var best: Float = 0
        for y in Int(rect.minY)..<Int(rect.maxY) { for x in Int(rect.minX)..<Int(rect.maxX) { best = max(best, luminance(x, y)) } }
        return best
    }

    /// The darkest pixel within `radius` of (x, y).
    func darkest(near x: Int, _ y: Int, radius: Int) -> (x: Int, y: Int) {
        var best = (x: x, y: y, value: Float.infinity)
        for yy in (y - radius)...(y + radius) { for xx in (x - radius)...(x + radius) {
            let v = luminance(xx, yy)
            if v < best.value { best = (xx, yy, v) }
        } }
        return (best.x, best.y)
    }

    func redShare() -> Double {
        var red = 0, n = 0
        for y in stride(from: 4, to: height, by: 16) { for x in stride(from: 4, to: width, by: 16) {
            let c = rgb(x, y); n += 1
            if c.x > 0.5 && c.y < 0.3 && c.z < 0.3 { red += 1 }
        } }
        return Double(red) / Double(max(n, 1))
    }
}

/// HDRWindow's self-test (plan Task 12): its own pattern window as the
/// target, measuring success criteria 1-5 into a JSON file.
@available(macOS 15.0, *)
@MainActor
final class SelfTest {
    let app: HDRWindowApp
    private var window: NSWindow?
    private var movingLine = CALayer()
    private var edrPatch: CAMetalLayer?
    private var lineTimer: Timer?
    private var device: MTLDevice?

    init(app: HDRWindowApp) { self.app = app }

    private func sleep(_ seconds: Double) async { try? await Task.sleep(nanoseconds: UInt64(seconds * 1e9)) }

    /// `--dump-dir`: each capture the test reads is written there as a PNG
    /// (HDR captures at half scale, so 2.0 reads as SDR white).
    private func dump(_ buffer: CVPixelBuffer, _ name: String) {
        guard let directory = app.argumentValue("--dump-dir") else { return }
        let hdr = CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_64RGBAHalf
        let linear = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!
        var image = hdr ? CIImage(cvPixelBuffer: buffer, options: [.colorSpace: linear]) : CIImage(cvPixelBuffer: buffer)
        if hdr {
            image = image.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: 0.5, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 0, y: 0.5, z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: 0.5, w: 0)])
        }
        let context = CIContext(options: [.workingColorSpace: linear])
        try? context.writePNGRepresentation(of: image, to: URL(fileURLWithPath: directory).appendingPathComponent("\(name).png"),
                                            format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
    }

    func run(outputPath: String) async -> Int32 {
        var result: [String: Any] = ["macOS": ProcessInfo.processInfo.operatingSystemVersionString]
        func finish(_ code: Int32) -> Int32 {
            lineTimer?.invalidate()
            app.deselect()
            self.window?.close()
            if let data = try? JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys]) {
                try? data.write(to: URL(fileURLWithPath: outputPath))
            }
            return code
        }
        guard CGPreflightScreenCaptureAccess() else {
            result["error"] = "no Screen Recording permission"
            return finish(3)
        }
        guard let renderer = app.renderer, let device = MTLCreateSystemDefaultDevice() else {
            result["error"] = app.startupError ?? "renderer unavailable"
            return finish(3)
        }
        self.device = device
        let patternWindow = makePatternWindow()
        self.window = patternWindow
        await sleep(0.6)
        let target = TargetWindow(id: CGWindowID(patternWindow.windowNumber), bundleID: Bundle.main.bundleIdentifier,
                                  pid: ProcessInfo.processInfo.processIdentifier, appName: "HDRWindow", title: "self-test")
        // The pattern window plays nothing: measure in 항상, as before 켜는 조건 existed.
        renderer.activationMode = .always
        // Cost of one playback poll (IOPMCopyAssertionsByProcess), median of 100.
        var pollTimes: [Double] = []
        for _ in 0..<100 {
            let start = CACurrentMediaTime()
            _ = PlaybackAssertionSource.isPlaying(pid: ProcessInfo.processInfo.processIdentifier)
            pollTimes.append(CACurrentMediaTime() - start)
        }
        result["playbackPollMedianMs"] = pollTimes.sorted()[50] * 1000
        // The white page's capture value, frame by frame, from the first capture.
        let pixelScale = patternWindow.backingScaleFactor
        renderer.setProbe((x: Int(320 * pixelScale), y: Int(200 * pixelScale)))
        var series: [[Double]] = []
        let selectedAt = CACurrentMediaTime()
        renderer.onCaptured = { share, _, scale, probe in
            guard series.count < 120 else { return }
            series.append([CACurrentMediaTime() - selectedAt, Double(probe ?? .nan), Double(renderer.displayHeadroom.current),
                           Double(scale), share])
        }
        result["whiteSeriesColumns"] = ["seconds", "captureWhite", "headroomCurrent", "whiteScale", "brightShare"]
        app.select(target)
        result["preset"] = app.settings.values.preset
        result["decode"] = renderer.configuration.sdrTransferInterpretation.cliName

        // Wait for the overlay.
        var waited = 0.0
        while !(renderer.state == .showing && renderer.overlay.isVisible) && waited < 6 { await sleep(0.05); waited += 0.05 }
        guard renderer.state == .showing, let region = renderer.region else {
            result["error"] = "overlay did not show: \(renderer.state)"
            return finish(1)
        }
        result["displayHeadroom"] = ["current": renderer.displayHeadroom.current, "potential": renderer.displayHeadroom.potential]
        result["midtoneScale"] = renderer.lastSDRMidtoneScale
        var passes: [String: Bool] = [:]

        // 3. Latency and GPU over 300 presented frames.
        waited = 0
        while renderer.metrics.count < 300 && waited < 12 { await sleep(0.1); waited += 0.1 }
        let latency = renderer.metrics.medianLatency ?? .nan, gpu = renderer.metrics.medianGPUTime ?? .nan
        result["latencyMedianMs"] = latency * 1000
        result["gpuMedianMs"] = gpu * 1000
        result["metricFrames"] = renderer.metrics.count
        passes["latency"] = latency <= 0.033
        renderer.onCaptured = nil
        result["whiteSeries"] = series.map { $0.map { $0.isNaN ? -1 : (($0 * 10000).rounded() / 10000) } }
        let processTimes = renderer.processGPUTimes.sorted()
        result["gpuProcessOnlyMedianMs"] = processTimes.isEmpty ? -1 : processTimes[processTimes.count / 2] * 1000
        // Reported, not gated: in the app the GPU is shared with ScreenCaptureKit
        // and WindowServer. Criterion 3 is judged by
        // `HDRBenchmark --overlay-pipeline` (results/hdr-window/overlay-pipeline-cost.txt).
        renderer.pauseInput(true)
        await sleep(0.1)
        let backToBack = renderer.measureBackToBackGPU(iterations: 30)
        renderer.pauseInput(false)
        result["gpuBackToBackMeanMs"] = backToBack.map { $0 * 1000 } ?? -1
        result["gpuCriterion"] = "HDRBenchmark --overlay-pipeline"

        let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        guard let scDisplay = content?.displays.first(where: { $0.displayID == region.display.id }),
              let scWindow = content?.windows.first(where: { $0.windowID == target.id }) else {
            result["error"] = "display or window not listed"
            return finish(1)
        }
        func regionConfiguration(hdr: Bool) -> SCStreamConfiguration {
            let c = SCStreamConfiguration()
            c.sourceRect = region.sourceRect
            c.width = Int(region.pixelSize.width)
            c.height = Int(region.pixelSize.height)
            c.showsCursor = false
            if hdr {
                c.captureDynamicRange = .hdrLocalDisplay
                c.pixelFormat = kCVPixelFormatType_64RGBAHalf
                c.colorSpaceName = CGColorSpace.extendedLinearSRGB
            } else {
                c.pixelFormat = kCVPixelFormatType_32BGRA
            }
            return c
        }
        let displayFilter = SCContentFilter(display: scDisplay, excludingWindows: [])

        // 2. Own capture: a red overlay must not appear in a capture.
        renderer.debugSolidColor = MTLClearColor(red: 1, green: 0, blue: 0, alpha: 1)
        await sleep(0.3)
        if let excluded = try? await OneFrame.grab(filter: displayFilter, configuration: regionConfiguration(hdr: false)) {
            dump(excluded, "own-excluded")
            let share = Pixels(buffer: excluded).redShare()
            result["ownCaptureRedShare"] = share
            passes["ownCapture"] = share < 0.01
        }
        renderer.overlay.window.sharingType = .readOnly
        await sleep(0.2)
        if let control = try? await OneFrame.grab(filter: displayFilter, configuration: regionConfiguration(hdr: false)) {
            dump(control, "own-control")
            result["ownCaptureControlRedShare"] = Pixels(buffer: control).redShare()
        }
        renderer.overlay.window.sharingType = .none
        renderer.debugSolidColor = nil
        await sleep(0.5)

        // 1. Alignment: corner markers in the window alone against the overlay.
        let px = Int(region.pixelSize.width), py = Int(region.pixelSize.height)
        let markers = [(16, 16), (px / 2 - 17, 16), (16, py - 17), (px / 2 - 17, py - 17)]
        let windowConfiguration = regionConfiguration(hdr: false)
        // A single-window filter's source rectangle is in window coordinates.
        windowConfiguration.sourceRect = CGRect(origin: .zero, size: region.sourceRect.size)
        if let alone = try? await OneFrame.grab(filter: SCContentFilter(desktopIndependentWindow: scWindow),
                                                configuration: windowConfiguration) {
            renderer.pauseInput(true)
            renderer.overlay.window.sharingType = .readOnly
            await sleep(0.1)
            let withOverlay = try? await OneFrame.grab(filter: displayFilter, configuration: regionConfiguration(hdr: false))
            renderer.overlay.window.sharingType = .none
            await sleep(0.15)
            renderer.pauseInput(false)
            if let withOverlay {
                dump(alone, "align-window"); dump(withOverlay, "align-overlay")
                let a = Pixels(buffer: alone), b = Pixels(buffer: withOverlay)
                var worst = 0
                for (x, y) in markers {
                    let pa = a.darkest(near: x, y, radius: 10), pb = b.darkest(near: x, y, radius: 10)
                    worst = max(worst, abs(pa.x - pb.x), abs(pa.y - pb.y))
                }
                result["alignmentMaxOffsetPx"] = worst
                passes["alignment"] = worst <= 1
            }
        }
        await sleep(0.3)

        // 4. White page on screen. With the overlay capturable no excluded
        // window is on screen, so the capture is normalised to the current
        // peak; a reference with the overlay hidden is too, and the ratio
        // (corrected by the reported headrooms) is the overlay's output over
        // its input.
        renderer.pauseInput(true)
        renderer.overlay.window.sharingType = .readOnly
        await sleep(0.1)
        let headroom = renderer.displayHeadroom.current
        let hdrCapture = try? await OneFrame.grab(filter: displayFilter, configuration: regionConfiguration(hdr: true))
        renderer.overlay.window.sharingType = .none
        renderer.enabled = false
        waited = 0
        while renderer.overlay.isVisible && waited < 1 { await sleep(0.01); waited += 0.01 }
        await sleep(CaptureScaleTimeline.settleAfterHide + 0.1)
        let referenceHeadroom = renderer.displayHeadroom.current
        let reference = try? await OneFrame.grab(filter: displayFilter, configuration: regionConfiguration(hdr: true))
        renderer.enabled = true
        await sleep(0.15)
        renderer.pauseInput(false)
        if let reference, let hdrCapture {
            dump(hdrCapture, "white-page-hdr-half")
            dump(reference, "white-page-reference-half")
            let p = Pixels(buffer: hdrCapture), r = Pixels(buffer: reference)
            let u = Double(py) / 1664
            func ratio(_ x: Double, _ y: Double, _ radius: Int) -> Float {
                (p.mean(Int(x * u), Int(y * u), radius: radius) * headroom)
                    / max(r.mean(Int(x * u), Int(y * u), radius: radius) * referenceHeadroom, 1e-6)
            }
            let white = ratio(640, 400, 4), grey = ratio(1920, 350, 4), spot = ratio(2020, 1320, 2), bar = ratio(1920, 1016, 2)
            result["whitePage"] = ["white": white, "grey": grey, "spot": spot, "thinBar": bar,
                                   "headroomOverlay": headroom, "headroomReference": referenceHeadroom,
                                   "rawOverlayWhite": p.mean(Int(640 * u), Int(400 * u), radius: 4),
                                   "rawReferenceWhite": r.mean(Int(640 * u), Int(400 * u), radius: 4)]
            passes["whitePage"] = white <= 1.02 && abs(grey - 1) <= 0.02
            // The spot can only reach the display's current headroom (the
            // brightness slider sets it): gated at 1.5 when the headroom allows,
            // otherwise at 95% of the headroom.
            let spotTarget = min(1.5, 0.95 * headroom)
            result["spotTarget"] = spotTarget
            passes["spot"] = headroom > 1.05 ? spot >= spotTarget : true
        }
        waited = 0
        while renderer.state != .showing && waited < 3 { await sleep(0.05); waited += 0.05 }
        await sleep(0.3)

        // Raw capture values with the overlay excluded (showing) and hidden.
        let u = Double(py) / 1664
        let patchCentre = (x: Int(1125 * pixelScale), y: Int((832 - 72 - 25) * pixelScale))
        func measure(_ label: String) async {
            guard let frame = try? await OneFrame.grab(filter: displayFilter, configuration: regionConfiguration(hdr: true)) else {
                result["raw-\(label)"] = "capture failed"; return
            }
            dump(frame, "raw-\(label)-half")
            result["attachments-\(label)"] = OneFrame.lastAttachments
            let p = Pixels(buffer: frame)
            result["raw-\(label)"] = [

                "white": p.mean(Int(640 * u), Int(400 * u), radius: 4), "grey": p.mean(Int(1920 * u), Int(350 * u), radius: 4),
                "dark": p.mean(Int(1920 * u), Int(800 * u), radius: 4),
                "patch": p.mean(patchCentre.x, patchCentre.y, radius: 4),
                "headroomCurrent": renderer.displayHeadroom.current, "state": "\(renderer.state)"]
        }
        await measure("showing")

        // 5. HDR on screen, checked while the overlay is hidden (HDR under a
        // showing overlay is clipped in every capture). First a recheck with
        // no HDR: the overlay comes back.
        var recheckStart = CACurrentMediaTime()
        renderer.recheckHDR()
        waited = 0
        while renderer.state == .showing && waited < 1 { await sleep(1.0 / 240); waited += 1.0 / 240 }
        waited = 0
        while renderer.state != .showing && waited < 3 { await sleep(1.0 / 240); waited += 1.0 / 240 }
        result["recheckSDRBackSeconds"] = renderer.state == .showing ? CACurrentMediaTime() - recheckStart : -1
        passes["recheckSDR"] = renderer.state == .showing
        await sleep(0.3)

        // Then an EDR patch: unseen while the overlay shows, found by a recheck.
        showEDRPatch(true)
        await sleep(0.5)
        result["patchSeenUnderOverlay"] = renderer.state != .showing
        // No other capture runs from here on: extra streams seemed to change
        // what the renderer's stream saw (run 5).
        var firstBrightFrame: UInt64?
        var checking = false
        var detectionShares: [Double] = []
        renderer.onCaptured = { share, mode, _, _ in
            guard checking, mode == .peakAtOne else { return }
            if detectionShares.count < 10 { detectionShares.append(share) }
            if firstBrightFrame == nil, share > 0.001 { firstBrightFrame = renderer.frameIndex }
        }
        checking = true
        recheckStart = CACurrentMediaTime()
        renderer.recheckHDR()
        waited = 0
        while renderer.state != .off(.hdrOnScreen) && waited < 3 { await sleep(1.0 / 240); waited += 1.0 / 240 }
        let offAt = renderer.frameIndex
        if renderer.state == .off(.hdrOnScreen) {
            result["hdrFoundSeconds"] = CACurrentMediaTime() - recheckStart
            if let firstBrightFrame { result["hdrOffFramesFromFirstBrightCapture"] = Int(offAt) - Int(firstBrightFrame) }
            if OverlayRenderer.screenshotHDRCheck {
                // Decided by HDR screenshots (one shot, at most every 0.2 s,
                // about 0.1 s each), not by stream frames: gated on the time
                // from the recheck instead of 3 stream frames.
                passes["hdrOnScreen"] = CACurrentMediaTime() - recheckStart <= 0.5
            } else {
                passes["hdrOnScreen"] = firstBrightFrame.map { offAt - $0 <= 3 } ?? false
            }
        } else {
            result["hdrOnScreenError"] = "state \(renderer.state)"
            passes["hdrOnScreen"] = false
        }
        result["detectionShares"] = detectionShares
        // A real verdict holds while the patch stays (a false one, from a
        // mis-scaled frame, lets the overlay back after 1 s).
        await sleep(1.5)
        passes["hdrHeld"] = renderer.state == .off(.hdrOnScreen)
        renderer.onCaptured = nil
        showEDRPatch(false)
        let hiddenAt = CACurrentMediaTime()
        waited = 0
        while renderer.state != .showing && waited < 4 { await sleep(0.02); waited += 0.02 }
        result["overlayBackAfterPatchSeconds"] = renderer.state == .showing ? CACurrentMediaTime() - hiddenAt : -1
        passes["overlayBack"] = renderer.state == .showing

        result["pass"] = passes
        let failed = passes.filter { !$0.value }.map(\.key).sorted()
        result["failed"] = failed
        return finish(failed.isEmpty ? 0 : 1)
    }

    // MARK: - Pattern window

    private func makePatternWindow() -> NSWindow {
        let screen = NSScreen.main ?? NSScreen.screens[0]
        let scale = screen.backingScaleFactor
        let size = NSSize(width: 1280, height: 832)
        let origin = NSPoint(x: screen.visibleFrame.minX + 20, y: screen.visibleFrame.maxY - size.height - 20)
        let window = NSWindow(contentRect: NSRect(origin: origin, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.level = .normal
        // Shown on whatever Space is active, full-screen ones included.
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.title = "HDRWindow self-test"
        let view = NSView(frame: NSRect(origin: .zero, size: size))
        view.wantsLayer = true
        let layer = CALayer()
        layer.contentsScale = scale
        layer.contents = patternImage(width: Int(size.width * scale), height: Int(size.height * scale), scale: scale)
        layer.contentsGravity = .resize
        view.layer = layer
        // A one-pixel line moving one pixel per frame keeps the capture busy.
        movingLine.backgroundColor = CGColor(srgbRed: 80.0 / 255, green: 80.0 / 255, blue: 80.0 / 255, alpha: 1)
        movingLine.frame = CGRect(x: 650, y: 832 - 600, width: 1 / scale, height: 50)
        layer.addSublayer(movingLine)
        if let device {
            let patch = CAMetalLayer()
            patch.device = device
            patch.pixelFormat = .rgba16Float
            patch.wantsExtendedDynamicRangeContent = true
            patch.colorspace = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)
            patch.contentsScale = scale
            patch.frame = CGRect(x: 1100, y: 832 - 760, width: 100 / scale, height: 100 / scale)
            patch.drawableSize = CGSize(width: 100, height: 100)
            patch.isHidden = true
            layer.addSublayer(patch)
            edrPatch = patch
        }
        window.contentView = view
        window.orderFrontRegardless()
        var step = 0
        lineTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                step = (step + 1) % 600
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                self.movingLine.frame.origin.x = 650 + CGFloat(step) / scale
                CATransaction.commit()
            }
        }
        RunLoop.main.add(lineTimer!, forMode: .common)
        return window
    }

    private func showEDRPatch(_ show: Bool) {
        guard let patch = edrPatch, let device, let queue = device.makeCommandQueue() else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        patch.isHidden = !show
        CATransaction.commit()
        guard show, let drawable = patch.nextDrawable(), let command = queue.makeCommandBuffer() else { return }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = drawable.texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 2, green: 2, blue: 2, alpha: 1)
        command.makeRenderCommandEncoder(descriptor: pass)?.endEncoding()
        command.present(drawable)
        command.commit()
    }

    /// The criterion-4 layout in sRGB codes, with black corner markers on
    /// the white page and white text on the dark background.
    private func patternImage(width: Int, height: Int, scale: CGFloat) -> CGImage? {
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let code = selfTestCriterion4Code(x: x, y: y, width: width, height: height)
                let i = (y * width + x) * 4
                bytes[i] = code; bytes[i + 1] = code; bytes[i + 2] = code; bytes[i + 3] = 255
            }
        }
        for (x, y) in [(16, 16), (width / 2 - 17, 16), (16, height - 17), (width / 2 - 17, height - 17)] {
            let i = (y * width + x) * 4
            bytes[i] = 0; bytes[i + 1] = 0; bytes[i + 2] = 0
        }
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: &bytes, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        // Text, in a flipped (top-left) frame matching the codes above.
        context.saveGState()
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: 1, y: -1)
        let graphics = NSGraphicsContext(cgContext: context, flipped: true)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = graphics
        let u = CGFloat(height) / 1664
        ("HDRWindow 자가 시험" as NSString).draw(at: CGPoint(x: 1400 * u, y: 1460 * u), withAttributes: [
            .font: NSFont.systemFont(ofSize: 14 * scale), .foregroundColor: NSColor.white
        ])
        NSGraphicsContext.restoreGraphicsState()
        context.restoreGState()
        return context.makeImage()
    }
}
