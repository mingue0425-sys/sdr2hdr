import XCTest
@testable import HDRPlayerKit

final class AutoTargetTests: XCTestCase {
    private let a = WindowCandidate(id: 1, pid: 100)
    private let b = WindowCandidate(id: 2, pid: 200)
    private let c = WindowCandidate(id: 3, pid: 200)

    func testFrontmostPlayingWindowIsChosen() {
        XCTAssertEqual(AutoTargetPicker.pick(windows: [a, b, c], playing: [200], current: nil), 2)
    }

    func testCurrentKeptWhileItPlays() {
        XCTAssertEqual(AutoTargetPicker.pick(windows: [a, b], playing: [100, 200], current: 2), 2)
    }

    func testSwitchesWhenCurrentStopsAndAnotherPlays() {
        XCTAssertEqual(AutoTargetPicker.pick(windows: [a, b], playing: [100], current: 2), 1)
    }

    func testCurrentKeptWhenNothingPlays() {
        XCTAssertEqual(AutoTargetPicker.pick(windows: [a, b], playing: [], current: 2), 2)
    }

    func testCurrentGoneAndNothingPlaysIsNone() {
        XCTAssertNil(AutoTargetPicker.pick(windows: [a], playing: [], current: 2))
        XCTAssertNil(AutoTargetPicker.pick(windows: [a, b], playing: [], current: nil))
    }

    func testCurrentGoneSwitchesToPlaying() {
        XCTAssertEqual(AutoTargetPicker.pick(windows: [a, c], playing: [200], current: 2), 3)
    }
}
