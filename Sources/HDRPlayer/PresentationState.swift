import CoreGraphics

/// Everything the presentation pass draws from. While it matches what is
/// already on screen, drawing again gives the same picture, so a display
/// callback without a new video frame (36 of 60 at 24 fps on a 60 Hz display)
/// can leave the current drawable in place.
struct PresentationState: Equatable {
    var texture: ObjectIdentifier
    var sourceSize: CGSize
    var drawableSize: CGSize
    var orientation: VideoOrientation
    var fallbackToSDR: Bool
    var masteringHeadroom: Float
    var displayHeadroom: Float
    var perceptualImpact: Float
    var shoulder: HDRShoulder
    var upscaleMode: HDRUpscaleMode

    /// A smoothed rise in headroom approaches its target without end; a rise
    /// smaller than this is not visible and does not need a redraw.
    static let headroomTolerance: Float = 0.001

    /// Whether `shown`, the state last presented, still stands for this one.
    /// Any drop in headroom redraws: the old picture could exceed the display.
    func isAlreadyShown(by shown: PresentationState?) -> Bool {
        guard var shown else { return false }
        let rise = displayHeadroom - shown.displayHeadroom
        guard rise >= 0, rise < Self.headroomTolerance else { return false }
        shown.displayHeadroom = displayHeadroom
        return self == shown
    }
}
