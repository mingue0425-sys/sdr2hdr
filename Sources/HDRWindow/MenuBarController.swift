import AppKit
import HDRCore
import HDRPlayerKit

/// The status item and its menu (Korean, as in the spec).
@available(macOS 15.0, *)
@MainActor
final class MenuBarController: NSObject, NSMenuDelegate {
    private unowned let app: HDRWindowApp
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let menu = NSMenu()
    private var windows: [TargetWindow] = []
    private var statusTimer: Timer?
    /// Items whose text changes while the menu is open; updated in place
    /// (rebuilding an open menu makes its items vanish and clicks miss).
    private var statusItem: NSMenuItem?
    private var effectItem: NSMenuItem?
    private var windowItem: NSMenuItem?

    private static let sdrChoices: [(HDRSDRTransferInterpretation, String)] = [
        (.youtubeHLGDerivedInverseLuminanceGain, "YouTube HDR 영상의 SDR 버전"),
        (.bt709InverseOETFSceneLinear, "일반 SDR"),
        (.bt709InverseOETFShadowToe, "영화·드라마 SDR (어두운 부분 깊게)")
    ]

    init(app: HDRWindowApp) {
        self.app = app
        super.init()
        item.button?.image = NSImage(systemSymbolName: "sun.max", accessibilityDescription: "HDRWindow")
        menu.delegate = self
        menu.autoenablesItems = false
        item.menu = menu
        rebuild()
    }

    func refreshStatus() {
        item.button?.image = NSImage(systemSymbolName: app.renderer?.state == .showing ? "sun.max.fill" : "sun.max",
                                     accessibilityDescription: "HDRWindow")
        if statusTimer != nil { updateLiveItems() }
    }

    // MARK: - NSMenuDelegate

    func menuWillOpen(_ menu: NSMenu) {
        rebuild()
        Task { @MainActor in
            windows = (try? await WindowListSource.list()) ?? []
            windowItem?.submenu = makeWindowMenu()
        }
        statusTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateLiveItems() }
        }
        RunLoop.main.add(statusTimer!, forMode: .eventTracking)
    }

    func menuDidClose(_ menu: NSMenu) {
        statusTimer?.invalidate()
        statusTimer = nil
    }

    // MARK: - Menu

    private func updateLiveItems() {
        statusItem?.title = statusLine()
        effectItem?.title = app.effectEnabled ? "효과 끄기" : "효과 켜기"
    }

    private func makeWindowMenu() -> NSMenu {
        let current = app.target
        let windowMenu = NSMenu()
        windowMenu.addItem(action("자동 (영상 재생 중인 창)", #selector(chooseAuto), state: app.autoTarget))
        windowMenu.addItem(.separator())
        if windows.isEmpty {
            let empty = NSMenuItem(title: CGPreflightScreenCaptureAccess() ? "(창 목록을 불러오는 중…)" : "(화면 기록 권한 필요)",
                                   action: nil, keyEquivalent: "")
            empty.isEnabled = false
            windowMenu.addItem(empty)
        }
        for window in windows {
            let entry = action(window.menuTitle, #selector(selectWindow(_:)), state: !app.autoTarget && window.id == current?.id)
            entry.representedObject = NSNumber(value: window.id)
            windowMenu.addItem(entry)
        }
        if current != nil, !app.autoTarget {
            windowMenu.addItem(.separator())
            windowMenu.addItem(action("선택 해제", #selector(deselect)))
        }
        return windowMenu
    }

    private func rebuild() {
        menu.removeAllItems()
        let current = app.target

        let windowItem = NSMenuItem(title: "창 선택", action: nil, keyEquivalent: "")
        windowItem.submenu = makeWindowMenu()
        menu.addItem(windowItem)
        self.windowItem = windowItem
        let effectItem = action(app.effectEnabled ? "효과 끄기" : "효과 켜기", #selector(toggleEffect))
        menu.addItem(effectItem)
        self.effectItem = effectItem
        menu.addItem(submenu("켜는 조건", [("영상 재생 중에만", ActivationMode.video.rawValue as Any, app.activationMode == .video),
                                         ("항상", ActivationMode.always.rawValue as Any, app.activationMode == .always)],
                             #selector(chooseActivation(_:))))
        if current != nil {
            // HDR under a showing overlay cannot be seen; this hides it to look.
            menu.addItem(action("HDR 영상 다시 확인", #selector(recheckHDR)))
        }
        menu.addItem(.separator())

        let values = app.settings.values
        menu.addItem(submenu("프리셋", HDRPresetResolver.supportedPresetNames.map { name in
            (name == PlayerOptions.defaultPreset ? "\(name) (기본)" : name, name as Any, name == values.preset)
        }, #selector(choosePreset(_:))))
        let inBrowser = current.map { OverlaySettingsResolver.browserBundleIDs.contains($0.bundleID ?? "") } ?? true
        let effective = OverlaySettingsResolver.effectiveDecode(values.sdrTransfer, bundleID: current == nil ? "com.apple.Safari" : current?.bundleID)
        let decodeItem = submenu("SDR 디코드", Self.sdrChoices.map { ($0.1, $0.0.cliName as Any, $0.0 == effective) },
                                 #selector(chooseDecode(_:)))
        if !inBrowser {
            // Outside browsers only the YouTube HLG rendition decode is disabled;
            // plain SDR and film shadow-toe remain available.
            for entry in decodeItem.submenu?.items ?? []
                where (entry.representedObject as? String) == HDRSDRTransferInterpretation.youtubeHLGDerivedInverseLuminanceGain.cliName {
                entry.isEnabled = false
            }
        }
        menu.addItem(decodeItem)
        menu.addItem(submenu("HDR 임팩트", HDRImpact.allCases.map { ($0.displayName, $0.rawValue as Any, $0 == values.hdrImpact) },
                             #selector(chooseImpact(_:))))
        menu.addItem(submenu("피부 보호", HDRSkinProtection.allCases.map { ($0.displayName, $0.rawValue as Any, $0 == values.skinProtection) },
                             #selector(chooseSkin(_:))))
        menu.addItem(submenu("넓은 밝은 영역 억제", HDRAreaHighlights.allCases.map { ($0.displayName, $0.rawValue as Any, $0 == values.areaHighlights) },
                             #selector(chooseArea(_:))))
        menu.addItem(action("넓은 흰 면 SDR 유지", #selector(toggleBroadSurface), state: app.broadSurfaceOn))
        menu.addItem(.separator())

        let status = NSMenuItem(title: statusLine(), action: nil, keyEquivalent: "")
        status.isEnabled = false
        menu.addItem(status)
        statusItem = status
        if !CGPreflightScreenCaptureAccess() {
            menu.addItem(action("화면 기록 권한 열기…", #selector(openPermission)))
        }
        menu.addItem(.separator())
        menu.addItem(action("종료", #selector(quit), key: "q"))
    }

    private func statusLine() -> String {
        if let error = app.startupError { return "오류: \(error)" }
        guard let renderer = app.renderer else { return "오류: 렌더러 없음" }
        guard renderer.target != nil else { return app.autoTarget ? "영상 재생 대기 중 (자동)" : "창을 선택하세요" }
        switch renderer.state {
        case .showing:
            var line = "효과 켜짐"
            if let latency = renderer.metrics.medianLatency, let gpu = renderer.metrics.medianGPUTime {
                line += String(format: " · 지연 %.0f ms · GPU %.1f ms", latency * 1000, gpu * 1000)
            }
            return line
        case .off(let reason):
            switch reason {
            case .disabled: return "효과 꺼짐"
            case .noPermission: return "화면 기록 권한이 없습니다"
            case .error(let message): return "오류: \(message)"
            case .closed: return "창이 닫혔습니다"
            case .hidden: return "창이 최소화되었거나 다른 공간에 있습니다"
            case .moving: return "창 이동 중"
            case .waitingForVideo: return "영상 재생 대기 중"
            case .hdrOnScreen: return "HDR 영상이 이미 표시 중 (원본 그대로)"
            case .noHeadroom: return "디스플레이에 EDR 여유가 없습니다 (밝기를 낮추세요)"
            case .checkingHDR: return "HDR 영상 확인 중"
            }
        }
    }

    private func action(_ title: String, _ selector: Selector, state: Bool = false, key: String = "") -> NSMenuItem {
        let entry = NSMenuItem(title: title, action: selector, keyEquivalent: key)
        entry.target = self
        entry.state = state ? .on : .off
        return entry
    }

    private func submenu(_ title: String, _ entries: [(String, Any, Bool)], _ selector: Selector) -> NSMenuItem {
        let parent = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        let sub = NSMenu()
        sub.autoenablesItems = false
        for (label, value, checked) in entries {
            let entry = action(label, selector, state: checked)
            entry.representedObject = value
            sub.addItem(entry)
        }
        parent.submenu = sub
        return parent
    }

    // MARK: - Actions

    @objc private func selectWindow(_ sender: NSMenuItem) {
        guard let id = (sender.representedObject as? NSNumber)?.uint32Value,
              let window = windows.first(where: { $0.id == id }) else { return }
        app.autoTarget = false
        app.select(window)
    }

    @objc private func chooseAuto() { app.autoTarget = true }

    @objc private func deselect() { app.deselect() }

    @objc private func toggleEffect() { app.effectEnabled.toggle() }

    @objc private func recheckHDR() { app.renderer?.recheckHDR() }

    @objc private func toggleBroadSurface() { app.broadSurfaceOn.toggle() }

    @objc private func chooseActivation(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let mode = ActivationMode(rawValue: raw) else { return }
        app.activationMode = mode
    }

    @objc private func choosePreset(_ sender: NSMenuItem) {
        guard let name = sender.representedObject as? String else { return }
        var values = app.settings.values
        values.preset = name
        app.write(values)
    }

    @objc private func chooseDecode(_ sender: NSMenuItem) {
        guard let name = sender.representedObject as? String, let policy = HDRSDRTransferInterpretation(cliName: name) else { return }
        var values = app.settings.values
        values.sdrTransfer = policy
        app.write(values)
    }

    @objc private func chooseSkin(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let level = HDRSkinProtection(rawValue: raw) else { return }
        var values = app.settings.values
        values.skinProtection = level
        app.write(values)
    }

    @objc private func chooseArea(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let level = HDRAreaHighlights(rawValue: raw) else { return }
        var values = app.settings.values
        values.areaHighlights = level
        app.write(values)
    }

    @objc private func chooseImpact(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let level = HDRImpact(rawValue: raw) else { return }
        var values = app.settings.values
        values.hdrImpact = level
        app.write(values)
    }

    @objc private func openPermission() {
        if !CGRequestScreenCaptureAccess(),
           let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func quit() { NSApp.terminate(nil) }
}
