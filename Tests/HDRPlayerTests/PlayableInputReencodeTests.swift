@testable import HDRPlayerKit
import XCTest

final class PlayableInputReencodeTests: XCTestCase {
    func testOnlyHEVCConversionsCountAsReencoded() {
        let hevc = URL(fileURLWithPath: "/cache/clip-0a1b2c3d4e5f-hevc.mov")
        let vp9 = URL(fileURLWithPath: "/cache/clip-0a1b2c3d4e5f-vp9.mp4")
        XCTAssertTrue(PlayableInputConverter.isReencodedCopy(hevc))
        XCTAssertFalse(PlayableInputConverter.isReencodedCopy(vp9))
        XCTAssertFalse(PlayableInputConverter.isReencodedCopy(URL(fileURLWithPath: "/media/clip.mp4")))
        XCTAssertTrue(PlayableInputConverter.Outcome.converted(hevc).isReencoded)
        XCTAssertTrue(PlayableInputConverter.Outcome.reused(hevc).isReencoded)
        XCTAssertFalse(PlayableInputConverter.Outcome.reused(vp9).isReencoded)
        XCTAssertFalse(PlayableInputConverter.Outcome.decodable.isReencoded)
    }
}
