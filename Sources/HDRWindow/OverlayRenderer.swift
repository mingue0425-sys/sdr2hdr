import AppKit
import CoreVideo
import HDRCore
import HDRPlayerKit
import Metal
import QuartzCore
import ScreenCaptureKit

/// A converted capture waiting to be processed.
struct ConvertedFrame {
    let buffer: CVPixelBuffer
    let displayTime: UInt64
    let pixelSize: CGSize
}

/// Capture-queue side: converts each captured frame into the engine's input
/// (finished before returning, so the HDR count is known) and keeps the
/// newest one for the next display refresh.
final class CaptureConverter: @unchecked Sendable {
    private let conversion: CaptureConversion
    private let queue: MTLCommandQueue
    private let lock = NSLock()
    private var ring: [CVPixelBuffer] = []
    private var ringSize: CGSize = .zero
    private var ringIndex = 0
    private var latest: ConvertedFrame?
    private var timeline = CaptureScaleTimeline()
    private var headroom: Float = 1
    private var paused = false
    /// Self-test: a capture pixel whose luminance is reported with each frame.
    private var probe: (x: Int, y: Int)?

    /// The overlay was shown or hidden (the capture's scale follows).
    func setOverlayVisible(_ visible: Bool, at time: TimeInterval) {
        lock.withLock { timeline.setOverlayVisible(visible, at: time) }
    }
    /// The display's current headroom, for peak-normalised captures.
    func setHeadroom(_ value: Float) { lock.withLock { headroom = value } }
    /// Self-test: while paused, captures are dropped (the overlay is then
    /// capturable and would otherwise reprocess its own output).
    func setPaused(_ value: Bool) { lock.withLock { paused = value } }
    func setProbe(_ point: (x: Int, y: Int)?) { lock.withLock { probe = point } }

    /// Mach absolute time to seconds (the CACurrentMediaTime base).
    static let machSecondsPerTick: Double = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return Double(info.numer) / Double(info.denom) / 1e9
    }()

    init(device: MTLDevice) throws {
        conversion = try CaptureConversion(device: device)
        guard let queue = device.makeCommandQueue() else { throw CaptureConversionError.encoderCreationFailed }
        self.queue = queue
    }

    /// `mode` is nil for an 8-bit frame: used as it is, it says nothing about HDR.
    func convert(_ capture: CVPixelBuffer, displayTime: UInt64)
        -> (frame: ConvertedFrame, brightShare: Double, mode: CaptureScaleMode?, whiteScale: Float, probe: Float?)? {
        let size = CGSize(width: CVPixelBufferGetWidth(capture), height: CVPixelBufferGetHeight(capture))
        if CVPixelBufferGetPixelFormatType(capture) == kCVPixelFormatType_32BGRA {
            // sRGB codes with SDR white at 255 whatever the overlay does.
            guard !lock.withLock({ paused }) else { return nil }
            CaptureConversion.tagBT709(capture)
            let frame = ConvertedFrame(buffer: capture, displayTime: displayTime, pixelSize: size)
            lock.withLock { latest = frame }
            return (frame, 0, nil, 1, nil)
        }
        let seconds = Double(displayTime) * CaptureConverter.machSecondsPerTick
        let (mode, currentHeadroom, isPaused, probePoint) = lock.withLock {
            (timeline.mode(forCaptureAt: seconds), headroom, paused, probe)
        }
        // Frames around a visibility change have an unknown scale: dropped.
        guard !isPaused, let scale = CaptureScaleTimeline.whiteScale(for: mode, currentHeadroom: currentHeadroom) else { return nil }
        // The probe is in full-size pixels; HDR frames are check-size (a quarter each way).
        let probeValue = probePoint.map { Self.luminance(capture, x: $0.x / 4, y: $0.y / 4) }
        do {
            if size != ringSize {
                // Four buffers: one is reused only after three newer frames,
                // long after the engine has read it.
                ring = try (0..<4).map { _ in try conversion.makeOutputBuffer(width: Int(size.width), height: Int(size.height)) }
                ringSize = size
                ringIndex = 0
            }
            let output = ring[ringIndex]
            ringIndex = (ringIndex + 1) % ring.count
            guard let command = queue.makeCommandBuffer() else { return nil }
            let count = try conversion.encode(capture: capture, whiteScale: scale, output: output, commandBuffer: command)
            command.commit()
            command.waitUntilCompleted()
            guard command.status == .completed else { return nil }
            let frame = ConvertedFrame(buffer: output, displayTime: displayTime, pixelSize: size)
            lock.withLock { latest = frame }
            return (frame, count.brightShare, mode, scale, probeValue)
        } catch {
            return nil
        }
    }

    /// BT.709 luminance of one pixel of a half-float RGBA capture.
    static func luminance(_ buffer: CVPixelBuffer, x: Int, y: Int) -> Float {
        guard CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_64RGBAHalf else { return .nan }
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return .nan }
        let cx = min(max(x, 0), CVPixelBufferGetWidth(buffer) - 1), cy = min(max(y, 0), CVPixelBufferGetHeight(buffer) - 1)
        let p = base.advanced(by: cy * CVPixelBufferGetBytesPerRow(buffer) + cx * 8).assumingMemoryBound(to: Float16.self)
        return simd_dot(SIMD3(Float(p[0]), Float(p[1]), Float(p[2])), HDRColorMath.bt709Luminance)
    }

    /// Self-test: the conversion's own buffers, for timing it.
    func makeOutputBuffer(width: Int, height: Int) throws -> CVPixelBuffer {
        try conversion.makeOutputBuffer(width: width, height: height)
    }

    func encode(source: MTLTexture, output: CVPixelBuffer, commandBuffer: MTLCommandBuffer) throws -> CaptureCount {
        try conversion.encode(source: source, whiteScale: 1, output: output, commandBuffer: commandBuffer)
    }

    func takeLatest() -> ConvertedFrame? {
        lock.withLock {
            defer { latest = nil }
            return latest
        }
    }
}

/// Follows the target window on every display refresh, captures its region,
/// and draws the processed picture into the overlay.
@available(macOS 15.0, *)
@MainActor
final class OverlayRenderer: NSObject {
    private let processor: HDRProcessor
    private let presentation: HDRPresentationRenderer
    private let converter: CaptureConverter
    let overlay: OverlayWindow
    private var displayLink: CADisplayLink?

    private(set) var configuration: HDRConfiguration
    private(set) var state: OverlayState = .off(.disabled)
    private(set) var metrics = OverlayMetrics(capacity: 300)
    private(set) var target: TargetWindow?
    private(set) var frameIndex: UInt64 = 0
    /// The capture region in use: display, display-local source rectangle,
    /// pixel size and the overlay's AppKit frame.
    private(set) var region: (display: OverlayDisplay, sourceRect: CGRect, pixelSize: CGSize, appKitFrame: CGRect)?
    private(set) var displayHeadroom: (current: Float, potential: Float) = (1, 1)
    var enabled = true {
        didSet { if enabled != oldValue { resetActivity() } }
    }
    /// 켜는 조건; a change starts the activity over.
    var activationMode: ActivationMode = .video {
        didSet { if activationMode != oldValue { resetActivity() } }
    }
    var onStateChange: ((OverlayState) -> Void)?
    var log: ((String) -> Void)?
    /// Self-test hooks: every converted capture's bright share, and a solid
    /// colour drawn instead of the processed picture.
    var onCaptured: ((_ brightShare: Double, _ mode: CaptureScaleMode?, _ whiteScale: Float, _ probe: Float?) -> Void)?
    var debugSolidColor: MTLClearColor?
    /// Self-test: GPU time of the processing command buffer alone, per presented frame.
    var processGPUTimes: [TimeInterval] = []

    private var tracker = WindowTracker()
    private var sampling = WindowSamplingPolicy()
    private var presence = OverlayRenderer.makePresence()
    /// HDR on screen is read from screenshots (macOS 26+): one shot decides,
    /// so no run of frames is needed. Older systems use the capture stream.
    static var screenshotHDRCheck: Bool {
        if #available(macOS 26.0, *) { return true } else { return false }
    }
    static func makePresence() -> HDRPresence { HDRPresence(onFrames: screenshotHDRCheck ? 1 : 3) }
    static let hdrShotInterval: CFTimeInterval = 0.2
    private var hdrShotInFlight = false
    private var hdrShotAt: CFTimeInterval = -.infinity
    /// Bumped when the overlay hides, the region changes or the target
    /// changes: a shot from before shows the wrong picture.
    private var hdrShotGeneration = 0
    private var captureRetry = RetryGate(interval: 1)
    private var recheckRequested = false
    private var lastTrackerState: WindowTrackerState?
    /// Consecutive unprocessable frames (one second at 60 Hz) before the
    /// overlay reports an error; it retries a second later.
    private var processingFailures = ProcessingFailureGate(limit: 60, cooldown: 1)
    /// The format last asked of the capture (HDR check or 8-bit for showing).
    private var captureHDR = true
    private var smoother = EDRHeadroomSmoother()
    private var capture: RegionCapture?
    private var regionTask: Task<Void, Never>?
    private var lastFrame: ConvertedFrame?
    private var captureError: String?
    private var permission = CGPreflightScreenCaptureAccess()
    // 영상 재생 중에만 (spec 2026-11-14-hdr-window-video-activation-design.md).
    private var activity = VideoActivity(mode: .video)
    private var motion = MotionMeter()
    private var fade = OverlayFade()
    private var playing = false
    private var playbackPolledAt: CFTimeInterval = -.infinity
    private var lastPhase: VideoPhase?
    /// Whether the capture should run; false stops it while nothing plays.
    private var captureWanted = false
    /// A capture is being created by the region task.
    private var captureStarting = false
    private var regionGeneration = 0
    static let playbackPollInterval: CFTimeInterval = 0.5
    private var permissionCheckedAt: CFTimeInterval = 0

    init(device: MTLDevice, configuration: HDRConfiguration) throws {
        self.configuration = configuration
        processor = try HDRProcessor(device: device, configuration: configuration)
        presentation = try HDRPresentationRenderer(device: device)
        converter = try CaptureConverter(device: device)
        overlay = OverlayWindow(device: device)
        super.init()
    }

    var lastSDRMidtoneScale: Float { processor.lastSDRMidtoneScale }

    func setConfiguration(_ configuration: HDRConfiguration) throws {
        try processor.update(configuration: configuration)
        self.configuration = configuration
    }

    func start(target: TargetWindow) {
        stop()
        resetActivity()
        self.target = target
        tracker = WindowTracker()
        sampling = WindowSamplingPolicy()
        presence = Self.makePresence()
        hdrShotGeneration += 1
        captureError = nil
        captureRetry = RetryGate(interval: 1)
        processingFailures.reset()
        displayLink?.isPaused = false
        if displayLink == nil, let screen = NSScreen.main ?? NSScreen.screens.first {
            let link = screen.displayLink(target: self, selector: #selector(tick(_:)))
            link.add(to: .main, forMode: .common)
            displayLink = link
        }
        log?("target \(target.id) \(target.bundleID ?? "?") \(target.title)")
    }

    func stop() {
        target = nil
        regionTask?.cancel()
        regionTask = nil
        let capture = self.capture
        self.capture = nil
        Task { await capture?.stop() }
        region = nil
        lastFrame = nil
        hideOverlay()
        setState(.off(.disabled))
        // Nothing to follow: no refresh callbacks until the next target.
        displayLink?.isPaused = true
    }


    @objc private func tick(_ link: CADisplayLink) {
        frameIndex += 1
        let now = CACurrentMediaTime()
        if now - permissionCheckedAt > 1 {
            permission = CGPreflightScreenCaptureAccess()
            permissionCheckedAt = now
        }
        guard let target else { return }
        if sampling.shouldSample(tick: frameIndex, at: now) {
            sampling.record(WindowListSource.sample(id: target.id), at: now)
        }
        guard let sample = sampling.lastSample else { return }
        let trackerState = tracker.update(sample, at: now)
        if trackerState != lastTrackerState {
            if trackerState == .moving || lastTrackerState == .moving { log?("frame \(frameIndex) tracker \(trackerState) sample \(sample)") }
            lastTrackerState = trackerState
        }
        updateActivity(target: target, at: now)
        if case .tracking(let frame) = trackerState {
            syncRegion(to: frame)
            if !overlay.isVisible, captureWanted { requestHDRShot(at: now) }
        }
        let screen = region.flatMap { WindowListSource.screen(for: $0.display) } ?? NSScreen.main
        let capabilities = DisplayCapabilities.read(from: screen)
        displayHeadroom = (capabilities.currentHeadroom, capabilities.potentialHeadroom)
        converter.setHeadroom(capabilities.currentHeadroom)
        if recheckRequested {
            recheckRequested = false
            hideOverlay()
        }
        // The decision uses the potential headroom: macOS reports current
        // headroom 1 until EDR content is on screen, the overlay included.
        let decided = OverlayStateDecider.decide(
            enabled: enabled, hasPermission: permission, error: captureError ?? processingFailures.error(at: now),
            tracker: trackerState,
            // A fade-out only finishes an overlay already on screen; a hidden
            // one is not brought back just to fade.
            videoActive: activity.wantsEffect || (overlay.isVisible && fade.opacity > 0),
            hdrPresent: presence.isPresent, hdrChecked: presence.isChecked, displayHeadroom: capabilities.potentialHeadroom)
        setState(decided)
        guard decided == .showing else {
            hideOverlay()
            setCaptureHDR(true)
            // Hidden for another reason when the activity ended: fade in next time.
            if activity.phase == .idle { fade.snap(to: 0) }
            return
        }
        // Full-size 8-bit frames for showing; the overlay appears with the first.
        setCaptureHDR(false)
        if overlay.isVisible {
            overlay.alpha = CGFloat(fade.step(target: activity.wantsEffect ? 1 : 0, at: now))
            if fade.opacity <= 0, !activity.wantsEffect {
                hideOverlay()
                return
            }
        }
        var frame = converter.takeLatest()
        if frame == nil, !overlay.isVisible || debugSolidColor != nil { frame = lastFrame }
        guard let frame, let region, OverlayGeometry.frameMatches(pixelSize: frame.pixelSize, expected: region.pixelSize) else { return }
        lastFrame = frame
        present(frame, capabilities: capabilities)
    }

    private func setState(_ next: OverlayState) {
        guard next != state else { return }
        state = next
        log?("frame \(frameIndex) state \(next)")
        onStateChange?(next)
    }

    /// Polls playback, steps `VideoActivity` and starts or stops the capture.
    private func updateActivity(target: TargetWindow, at now: CFTimeInterval) {
        if activationMode == .video, now - playbackPolledAt >= Self.playbackPollInterval {
            playbackPolledAt = now
            playing = PlaybackAssertionSource.isPlaying(pid: target.pid)
        }
        let phase = activity.update(playing: playing, moving: motion.isMoving(at: now), at: now)
        if phase != lastPhase {
            log?("frame \(frameIndex) video \(phase) playing \(playing)")
            lastPhase = phase
        }
        setCaptureWanted(enabled && activity.wantsCapture(playing: playing))
    }

    /// Back to the start of the activity: after a mode change, 효과 켜기/끄기
    /// or a new target.
    private func resetActivity() {
        activity = VideoActivity(mode: activationMode)
        motion.reset()
        fade.snap(to: activationMode == .always ? 1 : 0)
        overlay.alpha = CGFloat(fade.opacity)
        playing = false
        playbackPolledAt = -.infinity
        lastPhase = nil
        log?("frame \(frameIndex) activation \(activationMode.rawValue)")
    }

    /// Stops the capture when it is not wanted; the next settled tick starts
    /// it again (`syncRegion`).
    private func setCaptureWanted(_ wanted: Bool) {
        guard wanted != captureWanted else { return }
        captureWanted = wanted
        log?("frame \(frameIndex) capture \(wanted ? "wanted" : "stopped (nothing playing)")")
        guard !wanted else { return }
        regionTask?.cancel()
        regionTask = nil
        captureStarting = false
        let capture = self.capture
        self.capture = nil
        Task { await capture?.stop() }
        lastFrame = nil
        motion.reset()
        presence.resetCheck()
    }

    /// Moves the capture and the overlay to a settled window frame, and
    /// starts the capture when it is wanted and missing.
    private func syncRegion(to frame: CGRect) {
        let layout = WindowListSource.displays()
        guard let display = OverlayGeometry.display(for: frame, among: layout.displays),
              let next = OverlayGeometry.captureRegion(window: frame, display: display) else { return }
        if let region, region.display == display, region.sourceRect == next.sourceRect, region.pixelSize == next.pixelSize,
           capture != nil || !captureWanted || captureStarting || !captureRetry.mayTry(at: CACurrentMediaTime()) { return }
        let appKitFrame = OverlayGeometry.appKitRect(
            fromGlobal: next.sourceRect.offsetBy(dx: display.frame.minX, dy: display.frame.minY),
            primaryDisplayHeight: layout.primaryHeight)
        let displayChanged = region?.display != display
        region = (display, next.sourceRect, next.pixelSize, appKitFrame)
        hideOverlay()
        overlay.place(appKitFrame: appKitFrame, pixelSize: next.pixelSize)
        lastFrame = nil
        hdrShotGeneration += 1
        log?("frame \(frameIndex) region \(next.sourceRect) pixels \(next.pixelSize) display \(display.id)")
        regionTask?.cancel()
        captureStarting = false
        // Not wanted: the region is recorded and the capture starts later.
        guard captureWanted else { return }
        regionGeneration += 1
        let generation = regionGeneration
        captureStarting = displayChanged || capture == nil
        regionTask = Task { [weak self] in
            guard let self else { return }
            // Only the latest task clears the flag (an older, cancelled one may end later).
            defer { if self.regionGeneration == generation { self.captureStarting = false } }
            do {
                if displayChanged || self.capture == nil {
                    await self.capture?.stop()
                    self.capture = nil
                    let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
                    guard let scDisplay = content.displays.first(where: { $0.displayID == display.id }) else {
                        self.captureError = "디스플레이를 찾을 수 없음"
                        self.captureRetry.failed(at: CACurrentMediaTime())
                        return
                    }
                    let capture = RegionCapture(display: scDisplay, sourceRect: next.sourceRect, pixelSize: next.pixelSize,
                                                hdr: true)
                    self.captureHDR = true
                    let converter = self.converter
                    capture.onFrame = { [weak self] buffer, displayTime in
                        guard let result = converter.convert(buffer, displayTime: displayTime) else { return }
                        DispatchQueue.main.async {
                            self?.captured(brightShare: result.brightShare, mode: result.mode, whiteScale: result.whiteScale,
                                           probe: result.probe)
                        }
                    }
                    // The stream stopped for good: drop this capture so the
                    // next settled tick makes a new one (after the retry wait).
                    capture.onError = { [weak self, weak capture] message in
                        guard let self, let capture, self.capture === capture else { return }
                        self.capture = nil
                        Task { await capture.stop() }
                        self.captureError = message
                        self.captureRetry.failed(at: CACurrentMediaTime())
                        self.log?("frame \(self.frameIndex) capture stopped: \(message)")
                    }
                    try await capture.start()
                    if Task.isCancelled { await capture.stop(); return }
                    self.capture = capture
                } else {
                    try await self.capture?.update(sourceRect: next.sourceRect, pixelSize: next.pixelSize)
                }
                self.captureError = nil
                self.captureRetry.succeeded()
            } catch {
                // A stream stopped on purpose (cancelled task) is not an error.
                guard !Task.isCancelled else { return }
                // An update that failed leaves a capture that may never send
                // frames again; drop it so the retry makes a new one.
                if let stale = self.capture {
                    self.capture = nil
                    Task { await stale.stop() }
                }
                self.captureError = error.localizedDescription
                self.captureRetry.failed(at: CACurrentMediaTime())
            }
        }
    }

    func pauseInput(_ paused: Bool) { converter.setPaused(paused) }
    func setProbe(_ point: (x: Int, y: Int)?) { converter.setProbe(point) }

    /// Hides the overlay so the next captures can be checked for HDR
    /// (menu: HDR 영상 다시 확인).
    func recheckHDR() { recheckRequested = true }

    private func showOverlay() {
        guard !overlay.isVisible else { return }
        // The fade-in starts with this first shown frame.
        fade.snap(to: fade.opacity)
        overlay.alpha = CGFloat(fade.opacity)
        overlay.show()
        converter.setOverlayVisible(true, at: CACurrentMediaTime())
        log?("frame \(frameIndex) overlay shown")
    }

    private func hideOverlay() {
        guard overlay.isVisible else { return }
        overlay.hide()
        hdrShotGeneration += 1
        converter.setOverlayVisible(false, at: CACurrentMediaTime())
        presence.resetCheck()
        log?("frame \(frameIndex) overlay hidden")
    }

    /// HDR capture only while the overlay is hidden (the HDR check); 8-bit
    /// while it shows. The switch lands a few frames later; frames say their
    /// own format.
    private func setCaptureHDR(_ hdr: Bool) {
        guard let capture, hdr != captureHDR else { return }
        captureHDR = hdr
        // Earlier check frames may be stale once the capture was 8-bit.
        if hdr { presence.resetCheck() }
        Task { [weak self] in
            do { try await capture.setHDR(hdr) } catch { self?.log?("capture format switch failed: \(error.localizedDescription)") }
        }
    }

    private func captured(brightShare: Double, mode: CaptureScaleMode?, whiteScale: Float, probe: Float?) {
        motion.record(at: CACurrentMediaTime())
        let wasPresent = presence.isPresent
        // Only captures with the overlay hidden can show HDR (the others are
        // clipped at SDR white).
        let present = mode == .peakAtOne && !Self.screenshotHDRCheck
            ? presence.update(brightShare: brightShare, at: CACurrentMediaTime()) : presence.isPresent
        onCaptured?(brightShare, mode, whiteScale, probe)
        if present != wasPresent || brightShare > presence.minimumShare || probe != nil {
            log?("frame \(frameIndex) capture \(mode.map { "\($0)" } ?? "8-bit") brightShare \(String(format: "%.5f", brightShare)) hdr \(present) whiteScale \(whiteScale) probe \(probe.map { String(format: "%.4f", $0) } ?? "-") headroom \(displayHeadroom.current)")
        }
    }

    /// Takes an HDR screenshot of the region (at most every `hdrShotInterval`,
    /// one at a time) and feeds its bright share to `presence`. Only for
    /// shots taken with the overlay hidden, for the region still in use.
    private func requestHDRShot(at now: CFTimeInterval) {
        guard #available(macOS 26.0, *), !hdrShotInFlight, now - hdrShotAt >= Self.hdrShotInterval, let region else { return }
        hdrShotInFlight = true
        hdrShotAt = now
        let generation = hdrShotGeneration
        let rect = region.sourceRect.offsetBy(dx: region.display.frame.minX, dy: region.display.frame.minY)
        Task { [weak self] in
            let share = await ScreenshotHDRSource.brightShare(globalRect: rect)
            guard let self else { return }
            self.hdrShotInFlight = false
            guard let share, generation == self.hdrShotGeneration, !self.overlay.isVisible else { return }
            let wasPresent = self.presence.isPresent
            let present = self.presence.update(brightShare: share, at: CACurrentMediaTime())
            if present != wasPresent || share > self.presence.minimumShare {
                self.log?("frame \(self.frameIndex) hdr shot brightShare \(String(format: "%.5f", share)) hdr \(present) headroom \(self.displayHeadroom.current)")
            }
        }
    }

    /// Self-test: mean GPU time of one frame's whole work (capture
    /// conversion of a same-sized half-float frame, processing of the last
    /// captured frame, presentation into an offscreen EDR target), run
    /// `iterations` times back to back. Live command-buffer times also count
    /// waiting behind WindowServer and ScreenCaptureKit work on the GPU.
    func measureBackToBackGPU(iterations: Int) -> TimeInterval? {
        guard let frame = lastFrame else { return nil }
        let device = processor.device
        let width = Int(frame.pixelSize.width), height = Int(frame.pixelSize.height)
        let sourceDescriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: width, height: height, mipmapped: false)
        sourceDescriptor.usage = [.shaderRead]
        sourceDescriptor.storageMode = .private
        let targetDescriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: width, height: height, mipmapped: false)
        targetDescriptor.usage = [.renderTarget, .shaderRead]
        targetDescriptor.storageMode = .private
        guard let source = device.makeTexture(descriptor: sourceDescriptor), let target = device.makeTexture(descriptor: targetDescriptor),
              let converted = try? converter.makeOutputBuffer(width: width, height: height) else { return nil }
        // At most two in flight (the engine's output pool is small), so the
        // GPU still never idles between frames.
        var commands: [MTLCommandBuffer] = []
        for index in 0..<iterations {
            if index >= 2 { commands[index - 2].waitUntilCompleted() }
            guard let command = try? processor.makeCommandBuffer(),
                  (try? converter.encode(source: source, output: converted, commandBuffer: command)) != nil,
                  let processed = try? processor.process(pixelBuffer: frame.buffer, commandBuffer: command) else { return nil }
            presentation.encodeOffscreen(texture: processed.texture, to: target, commandBuffer: command,
                                         sourceSize: frame.pixelSize, drawableSize: frame.pixelSize, orientation: .identity,
                                         fallbackToSDR: false, masteringHeadroom: 2, displayHeadroom: 2,
                                         perceptualImpact: configuration.perceptualImpact)
            command.commit()
            commands.append(command)
        }
        commands.last?.waitUntilCompleted()
        guard let first = commands.first, let last = commands.last else { return nil }
        return (last.gpuEndTime - first.gpuStartTime) / Double(iterations)
    }

    private final class TimingBox: @unchecked Sendable {
        var gpuTime: TimeInterval?
    }

    private func present(_ frame: ConvertedFrame, capabilities: DisplayCapabilities) {
        guard let drawable = overlay.metalLayer.nextDrawable() else { return }
        if let color = debugSolidColor {
            guard let command = try? processor.makeCommandBuffer() else { return }
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = drawable.texture
            pass.colorAttachments[0].loadAction = .clear
            pass.colorAttachments[0].storeAction = .store
            pass.colorAttachments[0].clearColor = color
            command.makeRenderCommandEncoder(descriptor: pass)?.endEncoding()
            command.present(drawable)
            command.commit()
            showOverlay()
            return
        }
        do {
            // Two command buffers so the processing time can be read on its own.
            let processing = try processor.makeCommandBuffer()
            let processed = try processor.process(pixelBuffer: frame.buffer, commandBuffer: processing)
            let processTiming = TimingBox()
            processing.addCompletedHandler { buffer in processTiming.gpuTime = buffer.gpuEndTime - buffer.gpuStartTime }
            processing.commit()
            let command = try processor.makeCommandBuffer()
            let decode = HDRTransferFunction.bt709.interpreted(by: configuration.sdrTransferInterpretation)
            // The output's real peak (a LUT preset's lies below its ceiling) times this frame's midtone scale.
            let mastering = max(configuration.effectivePresentationPeak(for: decode) * processor.lastSDRMidtoneScale, 1)
            smoother.setTarget(capabilities.usableHeadroom)
            let headroom = EDRHeadroomSafety.clampPresentationHeadroom(smoother.step(timestamp: CACurrentMediaTime()),
                                                                       to: capabilities.displayState)
            presentation.encode(texture: processed.texture, drawable: drawable, commandBuffer: command,
                                sourceSize: frame.pixelSize, drawableSize: overlay.metalLayer.drawableSize,
                                orientation: .identity, fallbackToSDR: false, testPattern: false,
                                masteringHeadroom: mastering, displayHeadroom: headroom,
                                perceptualImpact: configuration.perceptualImpact)
            let captureSeconds = Double(frame.displayTime) * CaptureConverter.machSecondsPerTick
            let timing = TimingBox()
            command.addCompletedHandler { buffer in
                timing.gpuTime = buffer.gpuEndTime - buffer.gpuStartTime
            }
            drawable.addPresentedHandler { [weak self] presentedDrawable in
                let presented = presentedDrawable.presentedTime
                guard presented > 0 else { return }
                let latency = presented - captureSeconds
                DispatchQueue.main.async {
                    guard let self, let gpu = timing.gpuTime, let processGPU = processTiming.gpuTime else { return }
                    self.metrics.record(latency: latency, gpuTime: gpu + processGPU)
                    if self.processGPUTimes.count < 300 { self.processGPUTimes.append(processGPU) }
                }
            }
            command.commit()
            processingFailures.succeeded()
            showOverlay()
        } catch {
            // A frame that cannot be processed (for example every output
            // texture still in flight) is skipped; only a long run of
            // failures turns the overlay off with the error.
            processingFailures.failed(error.localizedDescription, at: CACurrentMediaTime())
            log?("frame \(frameIndex) processing failed (\(processingFailures.failures)): \(error.localizedDescription)")
        }
    }
}
