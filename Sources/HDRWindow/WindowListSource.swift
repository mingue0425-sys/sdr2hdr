import AppKit
import CoreGraphics
import HDRPlayerKit
import ScreenCaptureKit

/// A window the overlay can follow.
struct TargetWindow: Equatable {
    let id: CGWindowID
    let bundleID: String?
    /// The owning process, whose power assertions say whether it plays media.
    let pid: pid_t
    let appName: String
    let title: String

    var menuTitle: String { title.isEmpty ? appName : "\(appName) — \(title)" }
}

@available(macOS 15.0, *)
enum WindowListSource {
    /// On-screen, normal-layer windows of other apps.
    static func list() async throws -> [TargetWindow] {
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        let own = Bundle.main.bundleIdentifier
        return content.windows.compactMap { window in
            guard window.windowLayer == 0, window.isOnScreen, window.frame.width >= 100, window.frame.height >= 100,
                  let app = window.owningApplication, app.bundleIdentifier != own else { return nil }
            return TargetWindow(id: window.windowID, bundleID: app.bundleIdentifier, pid: app.processID, appName: app.applicationName,
                                title: window.title ?? "")
        }.sorted { $0.menuTitle.localizedStandardCompare($1.menuTitle) == .orderedAscending }
    }

    /// On-screen, normal-layer windows of other apps, front to back, for
    /// 자동 (영상 재생 중인 창). One window-server call.
    static func onScreenFrontToBack() -> [TargetWindow] {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return [] }
        let own = ProcessInfo.processInfo.processIdentifier
        return list.compactMap { info in
            guard (info[kCGWindowLayer as String] as? Int) == 0,
                  let number = info[kCGWindowNumber as String] as? NSNumber,
                  let pid = (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value, pid != own,
                  (info[kCGWindowAlpha as String] as? Double ?? 1) > 0,
                  let boundsDictionary = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDictionary),
                  bounds.width >= 100, bounds.height >= 100 else { return nil }
            return TargetWindow(id: number.uint32Value, bundleID: NSRunningApplication(processIdentifier: pid)?.bundleIdentifier,
                                pid: pid, appName: info[kCGWindowOwnerName as String] as? String ?? "",
                                title: info[kCGWindowName as String] as? String ?? "")
        }
    }

    /// The window's current frame (CoreGraphics global points) and whether it
    /// is on screen; `frame == nil` once it is closed. One window-server
    /// call (about 0.1 ms, probe 2026-11-14).
    static func sample(id: CGWindowID) -> WindowSample {
        let ids = UnsafeMutablePointer<UnsafeRawPointer?>.allocate(capacity: 1)
        defer { ids.deallocate() }
        ids[0] = UnsafeRawPointer(bitPattern: UInt(id))
        guard let array = CFArrayCreate(nil, ids, 1, nil),
              let descriptions = CGWindowListCreateDescriptionFromArray(array) as? [[String: Any]],
              let description = descriptions.first,
              let boundsDictionary = description[kCGWindowBounds as String] as? NSDictionary,
              let bounds = CGRect(dictionaryRepresentation: boundsDictionary) else {
            return WindowSample(frame: nil, isOnScreen: false)
        }
        let onScreen = (description[kCGWindowIsOnscreen as String] as? Bool) ?? false
        return WindowSample(frame: bounds, isOnScreen: onScreen)
    }

    /// The displays as `OverlayGeometry` sees them, and AppKit's flip axis.
    @MainActor
    static func displays() -> (displays: [OverlayDisplay], primaryHeight: CGFloat) {
        let screens = NSScreen.screens
        let primaryHeight = screens.first?.frame.height ?? 0
        let displays = screens.compactMap { screen -> OverlayDisplay? in
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return nil }
            let global = CGRect(x: screen.frame.minX, y: primaryHeight - screen.frame.maxY,
                                width: screen.frame.width, height: screen.frame.height)
            return OverlayDisplay(id: number.uint32Value, frame: global, scale: screen.backingScaleFactor)
        }
        return (displays, primaryHeight)
    }

    @MainActor
    static func screen(for display: OverlayDisplay) -> NSScreen? {
        NSScreen.screens.first {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == display.id
        }
    }
}
