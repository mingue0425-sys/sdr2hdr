@preconcurrency import AppKit
import Foundation
import HDRCore
import Metal

@MainActor
public final class HDRPlayerApplication: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    private(set) var options: PlayerOptions
    /// Launched without a file (double-click, Finder "Open With"): files
    /// arrive as open events, errors are shown in alerts, and the YouTube
    /// decode choice is remembered.
    private let documentMode: Bool
    private var window: HDRPlayerWindow?
    private var controller: PlaybackController?
    private var metricsTimer: Timer?
    private var playForTimer: Timer?
    private var hasReportedError = false
    private var openedAnyFile = false
    private var conversionPanel: ConversionPanel?
    private var controlsTimer: Timer?
    private var settingsPanel: PlayerSettingsPanel?
    /// The blind comparison (`--blind-ab`). While it runs the preset is
    /// shown only as "A"/"B": in the title, the diagnostics, the console and
    /// the settings panel. The assignment is written on quit.
    private var blindSession: BlindABSession?
    /// Ctrl-C and SIGTERM quit through `applicationWillTerminate`, so a blind
    /// session still writes its assignment.
    private var quitSignalSources: [DispatchSourceSignal] = []
    static let sdrTransferDefaultsKey = "HDRPlayerSDRTransfer"
    static let presetDefaultsKey = "HDRPlayerPreset"
    static let upscaleDefaultsKey = "HDRPlayerUpscale"
    static let skinDefaultsKey = "HDRPlayerSkinProtection"
    static let areaDefaultsKey = "HDRPlayerAreaHighlights"

    /// Where document mode keeps the player's settings: HDRPlayer's own
    /// defaults domain, shared with HDRWindow. Nil outside document mode.
    private let settingsStore: SharedSettingsStore?
    /// Follows changes HDRWindow makes to the shared settings.
    private var sharedSettings: SharedPlayerSettings?

    public init(options: PlayerOptions, documentMode: Bool = false, settingsStore: SharedSettingsStore? = nil) {
        var options = options
        let store: SharedSettingsStore? = documentMode
            ? settingsStore ?? UserDefaultsSettingsStore(suiteName: SharedPlayerSettings.suiteName)
            : nil
        self.settingsStore = store
        if let defaults = store,
           let stored = defaults.string(forKey: Self.sdrTransferDefaultsKey),
           let policy = HDRSDRTransferInterpretation(cliName: stored) {
            options.sdrTransferInterpretation = policy
        }
        if let defaults = store {
            if let preset = defaults.string(forKey: Self.presetDefaultsKey),
               HDRPresetResolver.configuration(for: preset) != nil {
                options.preset = preset
            }
            if let stored = defaults.string(forKey: Self.upscaleDefaultsKey), let mode = HDRUpscaleMode(rawValue: stored) {
                options.upscale = mode
            }
            if let stored = defaults.string(forKey: Self.skinDefaultsKey), let level = HDRSkinProtection(rawValue: stored) {
                options.skinProtection = level
            }
            if let stored = defaults.string(forKey: Self.areaDefaultsKey), let level = HDRAreaHighlights(rawValue: stored) {
                options.areaHighlights = level
            }
        }
        if let pair = options.blindAB {
            var random = SystemRandomNumberGenerator()
            let session = BlindABSession(
                presets: pair,
                seed: options.blindABSeed ?? random.next(),
                logDirectory: URL(fileURLWithPath: options.blindABLog, isDirectory: true),
                now: { Date() }
            )
            blindSession = session
            // The first picture is already the blind one; `startPlayback`
            // then labels it through `applyPreset`.
            options.preset = session.activePreset
        }
        self.options = options
        if options.sdrTransferInterpretation != .youtubeHLGDerivedInverseLuminanceGain {
            lastNonYouTubeDecode = options.sdrTransferInterpretation
        }
        self.documentMode = documentMode
        super.init()
    }

    public func applicationWillFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = makeMainMenu()
    }

    public func applicationDidFinishLaunching(_ notification: Notification) {
        if let blindSession {
            installQuitSignalHandlers()
            print("blind A/B: X switches A/B, 1 = A better, 2 = B better, 0 = same; quit (Command-Q) to reveal")
            if !FileManager.default.fileExists(atPath: blindSession.sealURL.path) {
                fputs("blind A/B: the sealed assignment could not be written to \(blindSession.sealURL.path); a crash would lose it\n", stderr)
            }
            if options.sdrTransferInterpretation != .youtubeHLGDerivedInverseLuminanceGain {
                fputs("blind A/B: the decode is \(options.sdrTransferInterpretation.cliName), fixed for the session; YouTube presets may resolve to the same preset under it\n", stderr)
            }
        }
        if let settingsStore {
            let shared = SharedPlayerSettings(store: settingsStore)
            shared.onOutsideChange = { [weak self] values in self?.applySharedSettings(values) }
            sharedSettings = shared
        }
        guard documentMode else {
            Task { @MainActor [weak self] in
                await self?.startPlayback(url: self?.options.inputURL)
            }
            return
        }
        if let url = options.inputURL {
            open(url)
            return
        }
        // Finder delivers the file as an open event around launch. Without
        // one (the app itself was double-clicked), ask for a file.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            guard let self, !self.openedAnyFile else { return }
            self.openDocument(nil)
        }
    }

    public func application(_ application: NSApplication, open urls: [URL]) {
        guard let url = urls.first else { return }
        // hdrplayer://open?url=<link> comes from the Safari button.
        open(YouTubeLink.handoffTarget(url) ?? url)
    }

    @objc public func openDocument(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.movie, .audiovisualContent, .image]
        panel.allowsMultipleSelection = false
        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK, let url = panel.url {
            open(url)
        } else if controller == nil {
            NSApp.terminate(nil)
        }
    }

    private func closeCurrent() {
        openedAnyFile = true
        hasReportedError = false
        if let window {
            window.onClose = {}
            window.close()
        }
        metricsTimer?.invalidate()
        playForTimer?.invalidate()
        controlsTimer?.invalidate()
        controller?.stop()
        controller = nil
        window = nil
    }

    /// Replaces whatever is playing with `url` (a file or a YouTube link).
    private func open(_ url: URL) {
        if let id = YouTubeLink.videoID(from: url) {
            openYouTube(id: id)
            return
        }
        guard url.isFileURL else {
            closeCurrent()
            handleError(YouTubeDownloadError.invalidLink(url.absoluteString))
            return
        }
        closeCurrent()
        NSDocumentController.shared.noteNewRecentDocumentURL(url)
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let playable = try await self.playableURL(for: url)
                await self.startPlayback(url: playable, displayName: url.lastPathComponent)
            } catch {
                self.handleError(error)
            }
        }
    }

    // MARK: - YouTube

    private func openYouTube(id: String) {
        closeCurrent()
        guard let downloader = YouTubeDownloader(cacheDirectory: YouTubeDownloader.defaultCacheDirectory()) else {
            handleError(YouTubeDownloadError.failed("yt-dlp 또는 ffmpeg를 찾을 수 없습니다 (/opt/homebrew/bin, /usr/local/bin)"))
            return
        }
        let panel = ConversionPanel(fileName: "유튜브 영상", verb: "받는 중")
        conversionPanel = panel
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let download = try await downloader.download(id: id) { fraction in
                    Task { @MainActor in panel.update(fraction) }
                }
                panel.close()
                self.conversionPanel = nil
                let playable = try await self.playableURL(for: download.url)
                await self.startPlayback(url: playable, displayName: download.title)
            } catch {
                panel.close()
                self.conversionPanel = nil
                self.handleError(error)
            }
        }
    }

    @objc public func openYouTubeLink(_ sender: Any?) {
        let alert = NSAlert()
        alert.messageText = "유튜브 링크 열기"
        alert.informativeText = "영상 주소를 붙여넣으세요. H.264(최대 1080p)로 한 번 받아 두고 HDR로 재생합니다."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 380, height: 24))
        field.placeholderString = "https://www.youtube.com/watch?v=…"
        if let clipboard = NSPasteboard.general.string(forType: .string), YouTubeLink.videoID(from: clipboard) != nil {
            field.stringValue = clipboard.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        alert.accessoryView = field
        alert.addButton(withTitle: "열기")
        alert.addButton(withTitle: "취소")
        alert.window.initialFirstResponder = field
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        guard let id = YouTubeLink.videoID(from: field.stringValue) else {
            closeCurrent()
            handleError(YouTubeDownloadError.invalidLink(field.stringValue))
            return
        }
        openYouTube(id: id)
    }

    /// Opens the YouTube video in Safari's front tab (asks for Automation
    /// permission the first time).
    @objc public func openSafariTab(_ sender: Any?) {
        var error: NSDictionary?
        let script = NSAppleScript(source: "tell application \"Safari\" to return URL of current tab of front window")
        let result = script?.executeAndReturnError(&error).stringValue
        guard let address = result, let id = YouTubeLink.videoID(from: address) else {
            let alert = NSAlert()
            alert.messageText = "Safari의 현재 탭에서 유튜브 영상을 찾지 못했습니다"
            alert.informativeText = error == nil
                ? "Safari 맨 앞 창에서 유튜브 영상 페이지를 열어 두고 다시 시도하세요."
                : "시스템 설정 → 개인정보 보호 및 보안 → 자동화에서 HDRPlayer가 Safari를 제어하도록 허용해 주세요."
            alert.runModal()
            return
        }
        openYouTube(id: id)
    }

    /// Writes a page with the Safari bookmarklet and opens it in Safari.
    @objc public func installSafariButton(_ sender: Any?) {
        let directory = YouTubeDownloader.defaultCacheDirectory()
        let page = directory.appendingPathComponent("safari-button.html")
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try SafariButtonPage.html.write(to: page, atomically: true, encoding: .utf8)
            let safari = URL(fileURLWithPath: "/Applications/Safari.app")
            NSWorkspace.shared.open([page], withApplicationAt: safari, configuration: NSWorkspace.OpenConfiguration())
        } catch {
            NSSound.beep()
        }
    }

    /// Converts inputs AVFoundation cannot decode, showing progress.
    private func playableURL(for url: URL) async throws -> URL {
        guard options.convertUndecodable,
              !StillImageSource.isImage(url),
              let converter = PlayableInputConverter(
                  cacheDirectory: options.convertDirectory ?? PlayableInputConverter.defaultCacheDirectory()
              ) else { return url }
        let panel = ConversionPanel(fileName: url.lastPathComponent)
        conversionPanel = panel
        defer {
            panel.close()
            conversionPanel = nil
        }
        let outcome = try await converter.prepare(url) { fraction in
            Task { @MainActor in panel.update(fraction) }
        }
        return outcome.url ?? url
    }

    private func startPlayback(url: URL?, displayName: String? = nil) async {
        do {
            guard let device = MTLCreateSystemDefaultDevice() else {
                throw HDRPlayerError.metalUnavailable
            }
            let configuration = try options.baseConfiguration()
            let controller = try await PlaybackController.make(
                url: url,
                configuration: configuration,
                device: device,
                controlledAB: options.controlledAB,
                diagnosticsEnabled: options.debug,
                controlledV6: options.controlledV6,
                v6Candidate: options.v6Candidate,
                v62Candidate: options.v62Candidate,
                decodePrecision: options.decodePrecision
            )
            if options.diagnosticJSON {
                controller.diagnosticJSONDirectory = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
                    .appendingPathComponent("results/visual-debug", isDirectory: true)
            }
            if let diagnosticROI = options.diagnosticROI {
                controller.setDiagnosticROI(diagnosticROI)
            }
            let view = try HDRMetalView(device: device)
            view.playbackController = controller
            view.renderer.upscaleMode = options.upscale
            view.renderer.onNonBlackPresented = { [weak controller] in
                Task { @MainActor [weak controller] in
                    controller?.metrics.markFirstNonBlackPresentedFrame()
                }
            }
            controller.onPlaybackActivityChanged = { [weak view] active in
                if active { view?.startDisplayLink() }
                else { view?.pauseDisplayLink() }
            }
            controller.onNeedsDisplay = { [weak view] in
                view?.requestDisplayRefresh()
            }
            controller.onError = { [weak self] error in
                self?.handleError(error)
            }
            controller.onEnded = { [weak self] in
                self?.handleEnded()
            }
            let window = HDRPlayerWindow(metalView: view)
            window.displayName = displayName ?? url?.lastPathComponent ?? "HDRPlayer"
            if documentMode {
                window.onClose = { NSApp.terminate(nil) }
            }
            self.window = window
            self.controller = controller
            if let blindSession {
                applyPreset(blindSession.activePreset, persist: false, blindLabel: blindSession.visibleLabel)
                view.onBlindABKey = { [weak self] action in self?.handleBlindABKey(action) }
            }
            updateTitle()
            let bar = window.content.bar
            bar.onTogglePlay = { [weak controller] in controller?.togglePlayPause() }
            bar.onSeek = { [weak controller] fraction, finished in
                guard let controller, let duration = controller.videoInfo?.durationSeconds else { return }
                controller.seek(toSeconds: fraction * duration, exact: finished)
            }
            bar.onSettings = { [weak self] in self?.showSettings(nil) }
            controlsTimer?.invalidate()
            controlsTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let controller = self?.controller, let bar = self?.window?.content.bar else { return }
                    bar.update(currentSeconds: controller.currentSeconds,
                               durationSeconds: controller.videoInfo?.durationSeconds,
                               isPlaying: controller.isPlaying)
                }
            }
            // Rebind the ready closure now that the window exists.
            controller.onReady = { [weak self, weak window] info in
                self?.handleReady(info, window: window)
            }
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            if options.startFullscreen { window.toggleFullScreen(nil) }
            controller.prepare()
        } catch {
            handleError(error)
        }
    }

    public func applicationWillTerminate(_ notification: Notification) {
        finishBlindSession()
        metricsTimer?.invalidate()
        playForTimer?.invalidate()
        controller?.stop()
        window?.metalView.pauseDisplayLink()
    }

    private func handleReady(_ info: PlaybackVideoInfo, window: HDRPlayerWindow?) {
        guard let controller, let window else { return }
        window.resizeToVideo(size: info.displaySize)
        window.content.bar.isStillImage = controller.isStillImage
        window.content.showBar()
        controller.play()
        // Start consuming display-link frames only after playCalled has been
        // recorded. This keeps startup latency timestamps causal and avoids
        // classifying a pre-play frame as the first playback frame.
        window.metalView.updateScreenCapabilities()
        window.metalView.startDisplayLink()
        if blindSession != nil, let warning = BlindABSession.edrWarning(for: window.metalView.displayCapabilities) {
            fputs("\(warning)\n", stderr)
        }
        if options.debug {
            print("source resolution: \(Int(info.encodedSize.width))x\(Int(info.encodedSize.height)), display size: \(Int(info.displaySize.width))x\(Int(info.displaySize.height)), nominal fps: \(info.nominalFrameRate > 0 ? String(format: "%.3f", info.nominalFrameRate) : "VFR"), audio: \(info.hasAudioTrack ? "yes" : "no")")
            print(window.metalView.displayCapabilities.logDescription)
            print(window.metalView.presentationDescription)
            print(controller.edrMappingDescription)
            print("upscale mode: \(options.upscale.rawValue)")
            print("decode precision: \(controller.decodePrecisionDiagnosticDescription)")
            print("A/B mode: \(options.controlledAB ? "controlled dual-processor" : "quick single-processor")")
            metricsTimer = Timer.scheduledTimer(
                timeInterval: 1,
                target: self,
                selector: #selector(debugTimerFired(_:)),
                userInfo: nil,
                repeats: true
            )
        }
        if let playFor = options.playFor {
            playForTimer = Timer.scheduledTimer(
                timeInterval: playFor,
                target: self,
                selector: #selector(playForTimerFired(_:)),
                userInfo: nil,
                repeats: false
            )
        }
    }

    private func handleEnded() {
        // Last frame remains on screen. For --play-for validation, the timer
        // owns termination; natural EOF otherwise leaves a quiet final frame.
        if options.playFor == nil {
            window?.metalView.pauseDisplayLink()
        }
    }

    private func handleError(_ error: Error) {
        guard !hasReportedError else { return }
        hasReportedError = true
        fputs("HDRPlayer error: \(error.localizedDescription)\n", stderr)
        guard documentMode else {
            NSApp.terminate(nil)
            return
        }
        let alert = NSAlert()
        alert.messageText = "이 파일을 열 수 없습니다"
        alert.informativeText = error.localizedDescription
        alert.alertStyle = .warning
        alert.addButton(withTitle: "다른 파일 열기…")
        alert.addButton(withTitle: "종료")
        NSApp.activate(ignoringOtherApps: true)
        if let window { window.onClose = {}; window.close() }
        controller?.stop()
        controller = nil
        window = nil
        if alert.runModal() == .alertFirstButtonReturn {
            openDocument(nil)
        } else {
            NSApp.terminate(nil)
        }
    }

    // MARK: - Blind A/B

    private func handleBlindABKey(_ action: BlindABKeyAction) {
        guard var session = blindSession else { return }
        switch action {
        case .disabled:
            NSSound.beep()
        case .switchPreset:
            session.toggle()
            blindSession = session
            applyPreset(session.activePreset, persist: false, blindLabel: session.visibleLabel)
            print("blind A/B: showing \(session.visibleLabel)")
        case .verdict(let verdict):
            // A verdict compares A with B, not with the SDR original (O).
            guard !options.showsSDROriginal else { NSSound.beep(); return }
            let seconds = controller?.currentSeconds ?? 0
            // Without EDR the SDR fallback drops the level and the trims, so
            // A and B are the same picture; `record` refuses the verdict.
            let display = controller?.displayCapabilities ?? .fallback
            do {
                try session.record(verdict, video: window?.displayName ?? "unknown", seconds: seconds, display: display)
                blindSession = session
                print("blind A/B: verdict \(verdict.rawValue) at \(String(format: "%.1f", seconds)) s (\(session.verdictCount) so far)")
                updateTitle()
            } catch BlindABSession.RecordError.edrInactive {
                fputs("blind A/B: verdict refused: EDR is not active, so A and B render identically\n", stderr)
                NSSound.beep()
            } catch {
                fputs("blind A/B: the verdict was not written: \(error.localizedDescription)\n", stderr)
                NSSound.beep()
            }
        }
    }

    /// Writes the assignment and the summary; the only place they appear.
    private func finishBlindSession() {
        guard let session = blindSession else { return }
        blindSession = nil
        do {
            let url = try session.finish()
            print("blind A/B result: \(session.revealDescription)")
            print("blind A/B assignment: \(url.path)")
            print("blind A/B verdict log: \(session.logURL.path)")
        } catch {
            fputs("blind A/B: the assignment was not written: \(error.localizedDescription)\n", stderr)
            fputs("blind A/B result: \(session.revealDescription)\n", stderr)
        }
    }

    private func installQuitSignalHandlers() {
        for number in [SIGINT, SIGTERM] {
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
            source.setEventHandler {
                MainActor.assumeIsolated { NSApp.terminate(nil) }
            }
            source.resume()
            quitSignalSources.append(source)
        }
    }

    // MARK: - YouTube HDR decode

    private var youTubeDecodeIsOn: Bool {
        // While the SDR original is shown the controller runs the plain
        // decode; the user's choice is the one in the options.
        let current = options.showsSDROriginal
            ? options.sdrTransferInterpretation
            : controller?.sdrTransferInterpretation ?? options.sdrTransferInterpretation
        return current == .youtubeHLGDerivedInverseLuminanceGain
    }

    // MARK: - SDR original

    /// O: switches between the converted picture and the source shown as
    /// plain SDR (standard decode, no expansion), for comparison.
    @objc public func toggleSDROriginal(_ sender: Any?) {
        var next = options
        next.showsSDROriginal.toggle()
        // A controlled comparison shows its own fixed presets; the original cannot be shown there.
        guard controller?.controlledComparisonEnabled != true,
              let configuration = try? next.baseConfiguration() else { NSSound.beep(); return }
        options = next
        controller?.setBaseConfiguration(configuration)
        updateTitle()
        if options.debug { print("sdr original: \(options.showsSDROriginal)") }
    }

    /// Returns to the converted picture before another view or setting
    /// change is applied.
    @objc public func leaveSDROriginal(_ sender: Any?) {
        if options.showsSDROriginal { toggleSDROriginal(sender) }
    }

    /// Y: switches between the YouTube HDR rendition decode and the last
    /// other decode chosen (plain SDR unless the film decode was picked).
    @objc public func toggleYouTubeDecode(_ sender: Any?) {
        applySDRTransfer(youTubeDecodeIsOn ? lastNonYouTubeDecode : .youtubeHLGDerivedInverseLuminanceGain)
    }

    private var lastNonYouTubeDecode: HDRSDRTransferInterpretation = .bt709InverseOETFSceneLinear

    /// Selects an SDR decode (settings panel, Y).
    func applySDRTransfer(_ next: HDRSDRTransferInterpretation, persist: Bool = true) {
        guard controller?.isStillImage != true else { NSSound.beep(); return }
        // The decode is fixed for a blind comparison: under the non-YouTube
        // decodes both YouTube presets resolve to calibrated-v5, so A and B
        // would be the same picture. The session's decode comes from the
        // options at launch, never through here.
        guard blindSession == nil else { NSSound.beep(); return }
        leaveSDROriginal(nil)
        if next != .youtubeHLGDerivedInverseLuminanceGain { lastNonYouTubeDecode = next }
        options.sdrTransferInterpretation = next
        if options.decodeSwitchChangesPreset, let configuration = try? options.baseConfiguration() {
            // A YouTube-decode preset resolves to calibrated-v5 under the
            // other decodes, so the whole configuration changes, not just the decode.
            controller?.setBaseConfiguration(configuration)
        } else {
            controller?.setSDRTransferInterpretation(next)
        }
        if persist { settingsStore?.set(next.cliName, forKey: Self.sdrTransferDefaultsKey) }
        updateTitle()
        if options.debug { print("sdr transfer interpretation: \(next.rawValue)") }
        refreshSettingsPanel()
    }

    // MARK: - Settings

    @objc public func showSettings(_ sender: Any?) {
        let panel = settingsPanel ?? makeSettingsPanel()
        settingsPanel = panel
        panel.show(preset: options.preset, sdrTransfer: options.sdrTransferInterpretation, upscale: options.upscale,
                   skinProtection: options.skinProtection, areaHighlights: options.areaHighlights,
                   isStillImage: controller?.isStillImage == true, blind: blindSession != nil)
    }

    private func refreshSettingsPanel() {
        guard let settingsPanel else { return }
        settingsPanel.show(preset: options.preset, sdrTransfer: options.sdrTransferInterpretation, upscale: options.upscale,
                           skinProtection: options.skinProtection, areaHighlights: options.areaHighlights,
                           isStillImage: controller?.isStillImage == true, blind: blindSession != nil)
    }

    private func makeSettingsPanel() -> PlayerSettingsPanel {
        let supported = MTLCreateSystemDefaultDevice().map(PresentationUpscaler.isSupported(on:)) ?? false
        let panel = PlayerSettingsPanel(upscaleSupported: supported)
        panel.onPreset = { [weak self] name in self?.applyPreset(name) }
        panel.onSDRTransfer = { [weak self] policy in
            guard let self, policy != self.options.sdrTransferInterpretation else { return }
            self.applySDRTransfer(policy)
        }
        panel.onUpscale = { [weak self] mode in self?.applyUpscale(mode) }
        panel.onSkinProtection = { [weak self] level in self?.applySkinProtection(level) }
        panel.onAreaHighlights = { [weak self] level in self?.applyAreaHighlights(level) }
        return panel
    }

    /// Selects a preset, keeping every other player setting. `blindLabel`
    /// ("A"/"B") shows a blind comparison's preset under that label only:
    /// nothing is stored or printed. During a blind comparison no other
    /// preset can be selected.
    private func applyPreset(_ name: String, persist: Bool = true, blindLabel: String? = nil) {
        guard blindSession == nil || blindLabel != nil else { NSSound.beep(); return }
        let next = options.applying { $0.preset = name }
        do {
            let configuration = try next.baseConfiguration()
            options = next
            if let blindLabel {
                controller?.showBlindPreset(configuration, label: blindLabel)
            } else {
                controller?.setBaseConfiguration(configuration)
            }
            updateTitle()
            guard blindLabel == nil else { return }
            if persist { settingsStore?.set(name, forKey: Self.presetDefaultsKey) }
            if options.debug { print("preset: \(name)") }
        } catch {
            NSSound.beep()
        }
    }

    private func applySkinProtection(_ level: HDRSkinProtection, persist: Bool = true) {
        let next = options.applying { $0.skinProtection = level }
        guard let configuration = try? next.baseConfiguration() else { NSSound.beep(); return }
        options = next
        controller?.setBaseConfiguration(configuration)
        updateTitle()
        if persist { settingsStore?.set(level.rawValue, forKey: Self.skinDefaultsKey) }
        if options.debug { print("skin protection: \(level.rawValue)") }
    }

    func applyAreaHighlights(_ level: HDRAreaHighlights, persist: Bool = true) {
        let next = options.applying { $0.areaHighlights = level }
        guard let configuration = try? next.baseConfiguration() else { NSSound.beep(); return }
        options = next
        controller?.setBaseConfiguration(configuration)
        updateTitle()
        if persist { settingsStore?.set(level.rawValue, forKey: Self.areaDefaultsKey) }
        if options.debug { print("area highlights: \(level.rawValue)") }
    }

    /// Applies settings another process (HDRWindow) stored: only the values
    /// that differ, through the same paths as the settings panel, without
    /// writing them back.
    func applySharedSettings(_ values: SharedPlayerSettingsValues) {
        // A blind comparison keeps its own two presets.
        if blindSession == nil, values.preset != options.preset { applyPreset(values.preset, persist: false) }
        if blindSession == nil, values.sdrTransfer != options.sdrTransferInterpretation {
            applySDRTransfer(values.sdrTransfer, persist: false)
        }
        if values.skinProtection != options.skinProtection { applySkinProtection(values.skinProtection, persist: false) }
        if values.areaHighlights != options.areaHighlights { applyAreaHighlights(values.areaHighlights, persist: false) }
        refreshSettingsPanel()
    }

    private func applyUpscale(_ mode: HDRUpscaleMode) {
        options.upscale = mode
        window?.metalView.renderer.upscaleMode = mode
        window?.metalView.requestDisplayRefresh()
        settingsStore?.set(mode.rawValue, forKey: Self.upscaleDefaultsKey)
        if options.debug { print("upscale: \(mode.rawValue)") }
    }

    public func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(toggleYouTubeDecode(_:)) {
            menuItem.state = youTubeDecodeIsOn ? .on : .off
            return controller?.isStillImage != true && blindSession == nil
        }
        if menuItem.action == #selector(toggleSDROriginal(_:)) {
            menuItem.state = options.showsSDROriginal ? .on : .off
        }
        return true
    }

    private func updateTitle() {
        guard let window else { return }
        // Images are sRGB-tagged, so the YouTube decode (a BT.709-tag
        // reinterpretation) does not apply to them.
        let current = controller?.sdrTransferInterpretation ?? options.sdrTransferInterpretation
        let plain = current == .bt709InverseOETFShadowToe ? "영화·드라마 SDR (Y)" : "일반 SDR (Y)"
        let mode = controller?.isStillImage == true ? "이미지" : (youTubeDecodeIsOn ? "YouTube HDR 해석 (Y)" : plain)
        // A blind comparison names only its label.
        let blind = blindSession.map {
            " — 블라인드 \($0.visibleLabel) (X 전환 · 1 A 우세 · 2 B 우세 · 0 같음 · 판정 \($0.verdictCount))"
        } ?? ""
        window.title = options.showsSDROriginal
            ? "\(window.displayName) — SDR 원본 (O)\(blind)"
            : "\(window.displayName) — \(mode)\(blind)"
    }

    private func makeMainMenu() -> NSMenu {
        let main = NSMenu()
        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "HDRPlayer에 관하여", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "설정…", action: #selector(showSettings(_:)), keyEquivalent: ",")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "HDRPlayer 가리기", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(withTitle: "HDRPlayer 종료", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        main.addItem(appItem)

        let fileItem = NSMenuItem()
        let fileMenu = NSMenu(title: "파일")
        fileMenu.addItem(withTitle: "열기…", action: #selector(openDocument(_:)), keyEquivalent: "o")
        fileMenu.addItem(withTitle: "유튜브 링크 열기…", action: #selector(openYouTubeLink(_:)), keyEquivalent: "l")
        let safariTab = NSMenuItem(title: "Safari 현재 탭의 유튜브 열기", action: #selector(openSafariTab(_:)), keyEquivalent: "l")
        safariTab.keyEquivalentModifierMask = [.command, .shift]
        fileMenu.addItem(safariTab)
        fileMenu.addItem(withTitle: "Safari에 HDR 버튼 추가하는 법…", action: #selector(installSafariButton(_:)), keyEquivalent: "")
        fileMenu.addItem(.separator())
        fileMenu.addItem(withTitle: "닫기", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        fileItem.submenu = fileMenu
        main.addItem(fileItem)

        let viewItem = NSMenuItem()
        let viewMenu = NSMenu(title: "보기")
        let youtube = NSMenuItem(title: "YouTube HDR 영상의 SDR 버전으로 해석", action: #selector(toggleYouTubeDecode(_:)), keyEquivalent: "y")
        youtube.keyEquivalentModifierMask = []
        viewMenu.addItem(youtube)
        let original = NSMenuItem(title: "SDR 원본 보기", action: #selector(toggleSDROriginal(_:)), keyEquivalent: "o")
        original.keyEquivalentModifierMask = []
        viewMenu.addItem(original)
        let fullScreen = NSMenuItem(title: "전체 화면", action: #selector(NSWindow.toggleFullScreen(_:)), keyEquivalent: "f")
        fullScreen.keyEquivalentModifierMask = [.control, .command]
        viewMenu.addItem(fullScreen)
        viewItem.submenu = viewMenu
        main.addItem(viewItem)
        return main
    }

    private func finishAndTerminate() {
        controller?.stop()
        if (options.debug || options.playFor != nil), let controller {
            let snapshot = controller.metrics.snapshot()
            let mediaDuration = controller.videoInfo?.durationSeconds.map { String(format: "%.4f", $0) } ?? "NOT_MEASURED"
            let mediaTime = controller.player.currentTime().isNumeric
                ? String(format: "%.4f", controller.player.currentTime().seconds)
                : "NOT_MEASURED"
            let wallDuration = snapshot.wallPlaybackSeconds.map { String(format: "%.4f", $0) } ?? "NOT_MEASURED"
            let gpuP50 = snapshot.gpuRenderP50.map { String(format: "%.3f", $0) } ?? "NOT_MEASURED"
            let gpuP95 = snapshot.gpuRenderP95.map { String(format: "%.3f", $0) } ?? "NOT_MEASURED"
            let cpuP50 = snapshot.cpuSubmissionP50.map { String(format: "%.3f", $0) } ?? "NOT_MEASURED"
            let cpuP95 = snapshot.cpuSubmissionP95.map { String(format: "%.3f", $0) } ?? "NOT_MEASURED"
            print("media duration: \(mediaDuration) s")
            print("media time at stop: \(mediaTime) s")
            print("wall playback duration: \(wallDuration) s")
            print("processed HDR: \(snapshot.processedHDRFrames), presented: \(snapshot.presentedFrames), reused: \(snapshot.reusedFrames), late dropped: \(snapshot.lateDroppedFrames), drawable misses: \(snapshot.drawableMisses)")
            print("display callbacks: \(snapshot.displayCallbacks), source unavailable/duplicate: \(snapshot.sourceUnavailableFrames), pool busy: \(snapshot.inFlightSaturation), display-link restarts: \(snapshot.displayLinkRestarts)")
            print("GPU render p50/p95: \(gpuP50) / \(gpuP95) ms")
            print("CPU submission p50/p95: \(cpuP50) / \(cpuP95) ms")
            let startup = snapshot.startup
            func milliseconds(_ value: Double?) -> String {
                value.map { String(format: "%.3f", $0 * 1_000) } ?? "NOT_MEASURED"
            }
            func latencyMilliseconds(from start: Double?, to end: Double?) -> String {
                guard let start, let end else { return "NOT_MEASURED" }
                return String(format: "%.3f", max(0, end - start) * 1_000)
            }
            print("startup play→firstPixelBuffer=\(milliseconds(startup.playToFirstPixelBuffer)) ms, play→firstProcessed=\(milliseconds(startup.playToFirstProcessedFrame)) ms, play→firstPresented=\(milliseconds(startup.playToFirstPresentedFrame)) ms")
            print("startup ready→firstPixelBuffer=\(milliseconds(startup.readyToFirstPixelBuffer)) ms, ready→firstPresented=\(milliseconds(startup.readyToFirstPresentedFrame)) ms")
            let firstNonBlack = latencyMilliseconds(from: startup.playCalled, to: startup.firstNonBlackPresentedFrame)
            print("startup play→firstNonBlackPresented=\(firstNonBlack) ms, ordered=\(startup.timestampsAreOrdered)")
            let source = snapshot.sourceUnavailableBreakdown
            print("sourceUnavailable breakdown NO_NEW_PIXEL_BUFFER=\(source.noNewPixelBuffer), COPY_PIXEL_BUFFER_FAILED=\(source.copyPixelBufferFailed), NO_LAST_FRAME=\(source.noLastFrame), NO_TEXTURE=\(source.noTexture), NOT_READY=\(source.notReady), OTHER=\(source.other)")
            for performance in snapshot.performanceByMode {
                let gpu = performance.gpuP50.map { String(format: "%.3f", $0) } ?? "NOT_MEASURED"
                let gpu95 = performance.gpuP95.map { String(format: "%.3f", $0) } ?? "NOT_MEASURED"
                let cpu = performance.cpuP50.map { String(format: "%.3f", $0) } ?? "NOT_MEASURED"
                let cpu95 = performance.cpuP95.map { String(format: "%.3f", $0) } ?? "NOT_MEASURED"
                print("mode \(performance.mode.rawValue) GPU p50/p95 \(gpu)/\(gpu95) ms, CPU p50/p95 \(cpu)/\(cpu95) ms")
            }
            let startupRSS = snapshot.startupResidentBytes.map(String.init) ?? "NOT_MEASURED"
            let endRSS = snapshot.endResidentBytes.map(String.init) ?? "NOT_MEASURED"
            print("RSS startup/end: \(startupRSS) / \(endRSS) bytes")
        }
        NSApp.terminate(nil)
    }

    @objc private func debugTimerFired(_ timer: Timer) {
        guard let controller else { return }
        print(controller.metrics.snapshot().debugLine)
        if let renderer = window?.metalView.renderer { print(renderer.upscaleDescription) }
        if let renderer = window?.metalView.renderer,
           let diagnostic = controller.diagnosticSnapshot(renderer: renderer) {
            print(diagnostic.formattedText())
        }
        for (preset, diagnostic) in controller.controlledFrameDiagnostics.sorted(by: { $0.key < $1.key }) {
            print("controlled \(preset): input avg=\(String(format: "%.6f", diagnostic.input.average)), tone avg=\(String(format: "%.6f", diagnostic.toneExpanded.average)), core avg=\(String(format: "%.6f", diagnostic.coreEDR.average)), input P50=\(String(format: "%.6f", diagnostic.input.p50)), tone P50=\(String(format: "%.6f", diagnostic.toneExpanded.p50)), core P50=\(String(format: "%.6f", diagnostic.coreEDR.p50)), lowMid=\(String(format: "%.6f", diagnostic.toneCurve.lowMidExpansionContribution)), shoulder=\(String(format: "%.6f", diagnostic.toneCurve.shoulderExpansionContribution)), temporal=\(String(format: "%.6f", diagnostic.temporalAdaptation)), scene=\(String(format: "%.6f/%.6f/%@", diagnostic.sceneShadowFloor, diagnostic.sceneShadowTop, diagnostic.sceneStatisticsValid ? "valid" : "invalid"))")
        }
    }

    @objc private func playForTimerFired(_ timer: Timer) {
        finishAndTerminate()
    }
}

/// A small window that shows conversion progress for undecodable inputs.
@MainActor
final class ConversionPanel {
    private let panel: NSPanel
    private let label: NSTextField
    private let bar: NSProgressIndicator
    private let fileName: String
    private let verb: String

    init(fileName: String, verb: String = "재생용으로 변환 중") {
        self.fileName = fileName
        self.verb = verb
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 420, height: 96),
                        styleMask: [.titled], backing: .buffered, defer: false)
        panel.title = "HDRPlayer"
        label = NSTextField(labelWithString: "")
        bar = NSProgressIndicator()
        bar.isIndeterminate = false
        bar.minValue = 0
        bar.maxValue = 1
        let stack = NSStackView(views: [label, bar])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.edgeInsets = NSEdgeInsets(top: 16, left: 20, bottom: 16, right: 20)
        stack.translatesAutoresizingMaskIntoConstraints = false
        panel.contentView = stack
        bar.widthAnchor.constraint(equalToConstant: 380).isActive = true
        update(0)
        // Only conversions take long enough to need a window.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            guard let self, self.bar.doubleValue < 1 else { return }
            self.panel.center()
            self.panel.makeKeyAndOrderFront(nil)
        }
    }

    func update(_ fraction: Double) {
        bar.doubleValue = fraction
        label.stringValue = "\(fileName) \(verb)… \(Int(fraction * 100))%"
    }

    func close() {
        bar.doubleValue = 1
        panel.close()
    }
}
