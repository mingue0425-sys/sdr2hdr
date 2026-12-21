import CoreGraphics

/// A display as HDRWindow sees it: CoreGraphics global frame (top-left
/// origin, points) and backing scale.
public struct OverlayDisplay: Equatable, Sendable {
    public let id: CGDirectDisplayID
    public let frame: CGRect
    public let scale: CGFloat

    public init(id: CGDirectDisplayID, frame: CGRect, scale: CGFloat) {
        self.id = id
        self.frame = frame
        self.scale = scale
    }
}

/// Rectangles between CoreGraphics global space (window frames,
/// ScreenCaptureKit), AppKit screen space (the overlay window) and capture
/// source rectangles.
public enum OverlayGeometry {
    /// AppKit screen rectangle (bottom-left origin) of a CoreGraphics global
    /// rectangle. `primaryDisplayHeight` is the height of the display at the
    /// global origin, AppKit's flip axis.
    public static func appKitRect(fromGlobal rect: CGRect, primaryDisplayHeight: CGFloat) -> CGRect {
        CGRect(x: rect.minX, y: primaryDisplayHeight - rect.maxY, width: rect.width, height: rect.height)
    }

    /// The display holding the largest part of the window; nil when the
    /// window touches none.
    public static func display(for window: CGRect, among displays: [OverlayDisplay]) -> OverlayDisplay? {
        var best: (display: OverlayDisplay, area: CGFloat)?
        for display in displays {
            let overlap = window.intersection(display.frame)
            guard !overlap.isNull, !overlap.isEmpty else { continue }
            let area = overlap.width * overlap.height
            if area > (best?.area ?? 0) { best = (display, area) }
        }
        return best?.display
    }

    /// The visible part of the window on `display`, in display-local points,
    /// and its size in pixels; nil when nothing is visible there.
    public static func captureRegion(window: CGRect, display: OverlayDisplay) -> (sourceRect: CGRect, pixelSize: CGSize)? {
        let overlap = window.intersection(display.frame)
        guard !overlap.isNull, !overlap.isEmpty else { return nil }
        let local = overlap.offsetBy(dx: -display.frame.minX, dy: -display.frame.minY)
        let pixels = CGSize(width: (local.width * display.scale).rounded(), height: (local.height * display.scale).rounded())
        guard pixels.width >= 1, pixels.height >= 1 else { return nil }
        return (local, pixels)
    }

    /// Whether a captured frame has the size the overlay expects (each side
    /// within one pixel).
    public static func frameMatches(pixelSize: CGSize, expected: CGSize) -> Bool {
        abs(pixelSize.width - expected.width) <= 1 && abs(pixelSize.height - expected.height) <= 1
    }

    /// The capture size while the overlay is hidden and only checks for HDR:
    /// a quarter each way (1/16 of the pixels), at least 1.
    public static func checkPixelSize(for pixelSize: CGSize) -> CGSize {
        CGSize(width: max(1, (pixelSize.width / 4).rounded()), height: max(1, (pixelSize.height / 4).rounded()))
    }
}
