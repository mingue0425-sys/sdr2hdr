import CoreGraphics
import XCTest
@testable import HDRPlayerKit

final class OverlayGeometryTests: XCTestCase {
    private let retina = OverlayDisplay(id: 1, frame: CGRect(x: 0, y: 0, width: 1280, height: 832), scale: 2)

    func testGlobalToAppKitOnPrimary() {
        XCTAssertEqual(OverlayGeometry.appKitRect(fromGlobal: CGRect(x: 100, y: 50, width: 300, height: 200), primaryDisplayHeight: 900),
                       CGRect(x: 100, y: 650, width: 300, height: 200))
    }

    func testGlobalToAppKitOnSecondDisplayAbove() {
        // Second display at global (0, -1080, 1920, 1080), above a 900-point primary.
        let rect = OverlayGeometry.appKitRect(fromGlobal: CGRect(x: 10, y: -1000, width: 100, height: 100), primaryDisplayHeight: 900)
        XCTAssertEqual(rect, CGRect(x: 10, y: 1800, width: 100, height: 100))
    }

    func testCaptureRegionOnRetina() throws {
        let region = try XCTUnwrap(OverlayGeometry.captureRegion(window: CGRect(x: 100, y: 100, width: 640, height: 400), display: retina))
        XCTAssertEqual(region.sourceRect, CGRect(x: 100, y: 100, width: 640, height: 400))
        XCTAssertEqual(region.pixelSize, CGSize(width: 1280, height: 800))
    }

    func testCaptureRegionOnOneXDisplay() throws {
        let display = OverlayDisplay(id: 2, frame: CGRect(x: 0, y: 0, width: 1280, height: 832), scale: 1)
        let region = try XCTUnwrap(OverlayGeometry.captureRegion(window: CGRect(x: 100, y: 100, width: 640, height: 400), display: display))
        XCTAssertEqual(region.pixelSize, CGSize(width: 640, height: 400))
    }

    func testCaptureRegionIsDisplayLocal() throws {
        let second = OverlayDisplay(id: 3, frame: CGRect(x: 1280, y: 0, width: 1920, height: 1080), scale: 1)
        let region = try XCTUnwrap(OverlayGeometry.captureRegion(window: CGRect(x: 1380, y: 50, width: 200, height: 100), display: second))
        XCTAssertEqual(region.sourceRect, CGRect(x: 100, y: 50, width: 200, height: 100))
    }

    func testWindowPartlyOffDisplayIsClipped() throws {
        let region = try XCTUnwrap(OverlayGeometry.captureRegion(window: CGRect(x: 1000, y: 700, width: 600, height: 400), display: retina))
        XCTAssertEqual(region.sourceRect, CGRect(x: 1000, y: 700, width: 280, height: 132))
        XCTAssertEqual(region.pixelSize, CGSize(width: 560, height: 264))
    }

    func testWindowOffAllDisplaysGivesNil() {
        let window = CGRect(x: 5000, y: 5000, width: 100, height: 100)
        XCTAssertNil(OverlayGeometry.display(for: window, among: [retina]))
        XCTAssertNil(OverlayGeometry.captureRegion(window: window, display: retina))
    }

    func testStraddlingWindowPicksLargerShare() {
        let left = OverlayDisplay(id: 1, frame: CGRect(x: 0, y: 0, width: 1280, height: 800), scale: 2)
        let right = OverlayDisplay(id: 2, frame: CGRect(x: 1280, y: 0, width: 1280, height: 800), scale: 1)
        XCTAssertEqual(OverlayGeometry.display(for: CGRect(x: 1100, y: 100, width: 600, height: 300), among: [left, right]), right)
        XCTAssertEqual(OverlayGeometry.display(for: CGRect(x: 800, y: 100, width: 600, height: 300), among: [left, right]), left)
    }

    func testFrameOfOtherSizeIsRejected() {
        XCTAssertTrue(OverlayGeometry.frameMatches(pixelSize: CGSize(width: 1280, height: 800), expected: CGSize(width: 1281, height: 800)))
        XCTAssertFalse(OverlayGeometry.frameMatches(pixelSize: CGSize(width: 1278, height: 800), expected: CGSize(width: 1280, height: 800)))
        XCTAssertFalse(OverlayGeometry.frameMatches(pixelSize: CGSize(width: 1280, height: 600), expected: CGSize(width: 1280, height: 800)))
    }

    func testCheckCaptureIsAQuarterEachWay() {
        XCTAssertEqual(OverlayGeometry.checkPixelSize(for: CGSize(width: 2940, height: 1846)), CGSize(width: 735, height: 462))
        XCTAssertEqual(OverlayGeometry.checkPixelSize(for: CGSize(width: 6, height: 2)), CGSize(width: 2, height: 1))
        // A check frame is never taken for a frame to show.
        XCTAssertFalse(OverlayGeometry.frameMatches(pixelSize: CGSize(width: 735, height: 462), expected: CGSize(width: 2940, height: 1846)))
    }
}
