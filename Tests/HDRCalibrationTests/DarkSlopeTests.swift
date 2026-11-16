import XCTest
@testable import HDRCalibration

/// The master-referenced dark gate of calibrated-v8-youtube
/// (docs/superpowers/specs/2026-11-15-calibrated-v8-youtube-design.md).
final class DarkSlopeTests: XCTestCase {
    /// 200 values log-spaced from 0.1 to 5 nits.
    private let reference: [Double] = (0..<200).map { 0.1 * pow(50, Double($0) / 199) }

    private func loss(_ generated: [Double], _ d: DarkBandDegradation = .none) -> Double? {
        DarkSlope.loss(reference: reference, generated: generated, p1: reference.first!, p10: reference.last!, degradation: d)
    }

    func testGlobalGainIsZero() throws {
        XCTAssertLessThan(try XCTUnwrap(loss(reference.map { $0 * 3.7 })), 1e-9)
    }

    func testDegradationsAreDetected() throws {
        XCTAssertEqual(try XCTUnwrap(loss(reference)), 0, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(loss(reference, .flatten)), 0.5, accuracy: 0.05)
        XCTAssertGreaterThan(try XCTUnwrap(loss(reference, .clip)), 0.3)
        XCTAssertEqual(try XCTUnwrap(loss(reference, .stretch)), 1.0, accuracy: 0.05)
    }

    func testOverDarkenedIsTwoSided() throws {
        let generated = reference.map { pow($0, 1.5) }
        XCTAssertEqual(try XCTUnwrap(loss(generated)), 0.5, accuracy: 0.01)
        let slope = DarkSlope.slope(reference: reference, generated: generated, p1: reference.first!, p10: reference.last!)
        XCTAssertEqual(try XCTUnwrap(slope), 1.5, accuracy: 0.01)
    }

    func testSkipsFlatOrSparseBand() {
        let sparse = Array(reference.prefix(63))
        XCTAssertNil(DarkSlope.loss(reference: sparse, generated: sparse, p1: 0, p10: 100))
        let flat = [Double](repeating: 0.3, count: 200)
        XCTAssertNil(DarkSlope.loss(reference: flat, generated: reference, p1: 0, p10: 100))
    }

    func testSceneStoresScoredAndLoss() throws {
        var scored = V2MetricsEvaluator.aggregate([])
        scored.luminanceRegionErrors = ["dark_slope_scored": 1, "dark_slope_loss": 0.2, "dark_slope": 0.8, "dark_slope_clip": 0.5]
        var skipped = V2MetricsEvaluator.aggregate([])
        skipped.luminanceRegionErrors = ["dark_slope_scored": 0, "dark_slope_loss": 0, "dark_slope": 0, "dark_slope_clip": 0]
        let pooled = V2MetricsEvaluator.aggregate([scored, skipped])
        XCTAssertEqual(try XCTUnwrap(pooled.darkSlopeLoss), 0.2, accuracy: 1e-12)
        XCTAssertEqual(try XCTUnwrap(pooled.darkSlope()), 0.8, accuracy: 1e-12)
        XCTAssertEqual(try XCTUnwrap(pooled.darkSlope(.clip)), 0.5, accuracy: 1e-12)
        XCTAssertEqual(pooled.darkSlopeScoredShare, 0.5, accuracy: 1e-12)
        XCTAssertNil(V2MetricsEvaluator.aggregate([skipped]).darkSlopeLoss)
    }
}
