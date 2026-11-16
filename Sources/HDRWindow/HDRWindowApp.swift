import AppKit
import HDRCore
import HDRPlayerKit
import Metal

/// Owns HDRWindow's pieces: the shared settings, the overlay renderer and
/// the menu bar item.
@available(macOS 15.0, *)
@MainActor
final class HDRWindowApp: NSObject, NSApplicationDelegate {
    /// HDRWindow's own setting (its defaults domain): broad white surfaces kept at SDR.
    static let broadSurfaceDefaultsKey = "HDRWindowBroadSurfaceSDR"
    /// 켜는 조건 (HDRWindow's own): "video" (default) or "always".
    static let activationDefaultsKey = "HDRWindowActivation"
    /// 자동 (영상 재생 중인 창), HDRWindow's own: on by default.
    static let autoTargetDefaultsKey = "HDRWindowAutoTarget"
    static let autoTargetInterval: TimeInterval = 0.5
    private var autoTimer: Timer?

    /// Follows the frontmost window that plays media instead of a chosen one.
    var autoTarget: Bool {
        get { UserDefaults.standard.object(forKey: Self.autoTargetDefaultsKey) as? Bool ?? true }
        set {
            UserDefaults.standard.set(newValue, forKey: Self.autoTargetDefaultsKey)
            updateAutoTimer()
            menu?.refreshStatus()
        }
    }

    private func updateAutoTimer() {
        autoTimer?.invalidate()
        autoTimer = nil
        // The self-test chooses its own window.
        guard autoTarget, renderer != nil, argumentValue("--self-test") == nil else { return }
        let timer = Timer(timeInterval: Self.autoTargetInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.autoPick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        autoTimer = timer
        autoPick()
    }

    /// 자동: switches to the frontmost playing window (`AutoTargetPicker`).
    private func autoPick() {
        let windows = WindowListSource.onScreenFrontToBack()
        let playing = PlaybackAssertionSource.playingPIDs(among: Set(windows.map(\.pid)))
        let pick = AutoTargetPicker.pick(windows: windows.map { WindowCandidate(id: $0.id, pid: $0.pid) },
                                         playing: playing, current: target?.id)
        guard pick != target?.id else { return }
        if let pick, let window = windows.first(where: { $0.id == pick }) {
            log("auto target \(window.id) \(window.bundleID ?? "?") \(window.title)")
            select(window)
        } else {
            log("auto target none")
            renderer?.stop()
            menu?.refreshStatus()
        }
    }

    let arguments: [String]
    private(set) var settings: SharedPlayerSettings!
    private(set) var renderer: OverlayRenderer?
    private(set) var startupError: String?
    private var menu: MenuBarController?
    private var logHandle: FileHandle?

    init(arguments: [String]) {
        self.arguments = arguments
        super.init()
    }

    func argumentValue(_ name: String) -> String? {
        guard let index = arguments.firstIndex(of: name), index + 1 < arguments.count else { return nil }
        return arguments[index + 1]
    }

    var target: TargetWindow? { renderer?.target }

    var broadSurfaceOn: Bool {
        get { UserDefaults.standard.object(forKey: Self.broadSurfaceDefaultsKey) as? Bool ?? true }
        set {
            UserDefaults.standard.set(newValue, forKey: Self.broadSurfaceDefaultsKey)
            configurationChanged()
        }
    }

    var activationMode: ActivationMode {
        get { UserDefaults.standard.string(forKey: Self.activationDefaultsKey).flatMap(ActivationMode.init(rawValue:)) ?? .video }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: Self.activationDefaultsKey)
            renderer?.activationMode = newValue
            menu?.refreshStatus()
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let path = argumentValue("--log") {
            FileManager.default.createFile(atPath: path, contents: nil)
            logHandle = FileHandle(forWritingAtPath: path)
        }
        settings = SharedPlayerSettings(store: UserDefaultsSettingsStore(suiteName: SharedPlayerSettings.suiteName))
        settings.onOutsideChange = { [weak self] _ in self?.configurationChanged() }
        do {
            guard let device = MTLCreateSystemDefaultDevice() else { throw CaptureConversionError.encoderCreationFailed }
            let renderer = try OverlayRenderer(device: device, configuration: try configuration(for: nil))
            renderer.log = { [weak self] line in self?.log(line) }
            renderer.onStateChange = { [weak self] _ in self?.menu?.refreshStatus() }
            renderer.activationMode = activationMode
            self.renderer = renderer
        } catch {
            startupError = error.localizedDescription
        }
        menu = MenuBarController(app: self)
        updateAutoTimer()
        // Lists the app in System Settings > Screen Recording and asks once.
        if !CGPreflightScreenCaptureAccess() { _ = CGRequestScreenCaptureAccess() }
        if let output = argumentValue("--self-test") {
            Task { @MainActor in
                let code = await SelfTest(app: self).run(outputPath: output)
                NSApp.terminate(nil)
                exit(code)
            }
        }
    }

    func log(_ line: String) {
        guard let logHandle else { return }
        logHandle.write(Data("\(String(format: "%.3f", CACurrentMediaTime())) \(line)\n".utf8))
    }

    func configuration(for bundleID: String?) throws -> HDRConfiguration {
        try OverlaySettingsResolver.configuration(settings.values, bundleID: bundleID, broadSurfaceSDR: broadSurfaceOn ? 1 : 0)
    }

    func select(_ window: TargetWindow) {
        guard let renderer else { return }
        do {
            try renderer.setConfiguration(try configuration(for: window.bundleID))
            renderer.start(target: window)
            // A real startup failure leaves no renderer; this one has recovered.
            startupError = nil
        } catch {
            startupError = error.localizedDescription
        }
        menu?.refreshStatus()
    }

    func deselect() {
        renderer?.stop()
        menu?.refreshStatus()
    }

    var effectEnabled: Bool {
        get { renderer?.enabled ?? false }
        set { renderer?.enabled = newValue; menu?.refreshStatus() }
    }

    /// A shared value changed here (menu) or in HDRPlayer.
    func write(_ values: SharedPlayerSettingsValues) {
        settings.write(values)
        configurationChanged()
    }

    private func configurationChanged() {
        guard let renderer else { return }
        do {
            try renderer.setConfiguration(try configuration(for: renderer.target?.bundleID))
            startupError = nil
        } catch {
            startupError = error.localizedDescription
        }
        menu?.refreshStatus()
    }
}
