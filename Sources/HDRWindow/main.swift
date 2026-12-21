import AppKit

// HDRWindow: a menu bar app that shows one other app's window through the
// SDR-to-HDR engine, in a click-through overlay.
// Spec: docs/superpowers/specs/2026-11-14-hdr-window-overlay-design.md.
//
//   HDRWindow                       menu bar app
//   HDRWindow --log <path>          also logs state changes and capture shares
//   HDRWindow --self-test <out>     measures criteria 1-5 on its own test window

@MainActor
func launch() {
    guard #available(macOS 15.0, *) else {
        fputs("HDRWindow needs macOS 15 or later\n", stderr)
        exit(1)
    }
    let application = NSApplication.shared
    application.setActivationPolicy(.accessory)
    let delegate = HDRWindowApp(arguments: CommandLine.arguments)
    application.delegate = delegate
    withExtendedLifetime(delegate) { application.run() }
}

MainActor.assumeIsolated { launch() }
