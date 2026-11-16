import AppKit
import HDRPlayerKit
import Metal
import QuartzCore

/// The borderless, transparent, click-through window the processed picture
/// is drawn in, on top of the target. Its EDR layer repeats HDRMetalView's
/// setup. `sharingType = .none` keeps it out of every capture, its own
/// included (probe 2026-11-14).
@MainActor
final class OverlayWindow {
    let window: NSWindow
    let metalLayer = CAMetalLayer()

    init(device: MTLDevice) {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 100, height: 100), styleMask: [.borderless],
                          backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.level = .floating
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        window.sharingType = .none
        metalLayer.device = device
        metalLayer.pixelFormat = .rgba16Float
        metalLayer.framebufferOnly = true
        metalLayer.maximumDrawableCount = 3
        metalLayer.displaySyncEnabled = true
        metalLayer.wantsExtendedDynamicRangeContent = true
        metalLayer.colorspace = DisplayCapabilities.colorSpace(forEDR: true)
        metalLayer.isOpaque = true
        let view = NSView(frame: window.contentLayoutRect)
        view.wantsLayer = true
        view.layer = metalLayer
        window.contentView = view
    }

    var isVisible: Bool { window.isVisible }

    /// The window's opacity (the 영상 재생 중에만 fade).
    var alpha: CGFloat {
        get { window.alphaValue }
        set { if window.alphaValue != newValue { window.alphaValue = newValue } }
    }

    /// Places the overlay over `appKitFrame`, drawing at `pixelSize`.
    func place(appKitFrame: CGRect, pixelSize: CGSize) {
        window.setFrame(appKitFrame, display: false)
        metalLayer.contentsScale = window.backingScaleFactor
        metalLayer.drawableSize = pixelSize
    }

    func show() {
        if !window.isVisible { window.orderFrontRegardless() }
    }

    func hide() {
        if window.isVisible { window.orderOut(nil) }
    }
}
