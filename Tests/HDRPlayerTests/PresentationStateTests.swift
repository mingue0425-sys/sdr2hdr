import CoreGraphics
@testable import HDRPlayerKit
import XCTest

/// A display callback skips its redraw only while the picture on screen is
/// exactly what it would draw.
final class PresentationStateTests: XCTestCase {
    private final class Token {}
    private let first = Token(), second = Token()

    private func state() -> PresentationState {
        PresentationState(
            texture: ObjectIdentifier(first), sourceSize: CGSize(width: 1920, height: 1080),
            drawableSize: CGSize(width: 2560, height: 1440), orientation: .identity, fallbackToSDR: false,
            masteringHeadroom: 5.382, displayHeadroom: 2, perceptualImpact: 0.65, shoulder: .standard, upscaleMode: .off)
    }

    func testUnchangedStateIsAlreadyShown() {
        XCTAssertTrue(state().isAlreadyShown(by: state()))
        XCTAssertFalse(state().isAlreadyShown(by: nil))
    }

    func testEveryInputOfThePassRedraws() {
        let changes: [(String, (inout PresentationState) -> Void)] = [
            ("texture", { $0.texture = ObjectIdentifier(self.second) }),
            ("source size", { $0.sourceSize.width = 1280 }),
            ("window size", { $0.drawableSize.width = 2561 }),
            ("orientation", { $0.orientation = .rotate90 }),
            ("SDR fallback", { $0.fallbackToSDR = true }),
            ("mastering headroom", { $0.masteringHeadroom = 5 }),
            ("impact", { $0.perceptualImpact = 0 }),
            ("shoulder", { $0.shoulder = .bt2390 }),
            ("upscale", { $0.upscaleMode = .auto }),
        ]
        for (name, change) in changes {
            var next = state()
            change(&next)
            XCTAssertFalse(next.isAlreadyShown(by: state()), name)
        }
    }

    func testHeadroomRedrawsOnAnyDropAndOnAVisibleRise() {
        var next = state()
        next.displayHeadroom = 1.9999
        XCTAssertFalse(next.isAlreadyShown(by: state()))
        next.displayHeadroom = 2.0005
        XCTAssertTrue(next.isAlreadyShown(by: state()))
        next.displayHeadroom = 2.01
        XCTAssertFalse(next.isAlreadyShown(by: state()))
    }

    /// Rises are measured from the picture on screen, so small steps add up to
    /// redraws and the shown headroom ends within the tolerance of the target.
    func testASmoothedRiseIsFollowedToItsTarget() {
        var smoother = EDRHeadroomSmoother(initial: 1.2)
        smoother.setTarget(2)
        var shown = state()
        shown.displayHeadroom = smoother.value
        var skipped = 0
        for tick in 0..<600 {
            var next = shown
            next.displayHeadroom = smoother.step(timestamp: Double(tick) / 60)
            if next.isAlreadyShown(by: shown) { skipped += 1 } else { shown = next }
        }
        XCTAssertEqual(shown.displayHeadroom, 2, accuracy: 2 * PresentationState.headroomTolerance)
        XCTAssertGreaterThan(skipped, 400)
    }
}
