import XCTest
import HDRCore
@testable import HDRCalibration

/// The colour yardstick of calibrated-v10-youtube's study: the mean colour
/// part of ΔE ITP against the master, reported per row and per window and
/// never weighted into the objective.
final class ColourYardstickTests: XCTestCase {
    /// Three frames of 48 saturated and neutral pixels; the generated side
    /// moves each channel by a fixed, pixel-dependent factor.
    static func fixtureScene() -> V2SceneEvaluation {
        let frames = (0..<3).map { frame -> V2FrameData in
            let reference = (0..<48).map { index -> SIMD3<Float> in
                let t = Float(index) / 47
                let base = 0.5 + 400 * t * t
                return SIMD3(base * (1 + 0.6 * sin(Float(index) * 0.7 + Float(frame))),
                             base * (1 + 0.4 * cos(Float(index) * 1.3)),
                             base * (1 + 0.5 * sin(Float(index) * 2.1 + 1)))
            }
            let generated = reference.enumerated().map { index, rgb -> SIMD3<Float> in
                rgb * SIMD3(1.05 + 0.002 * Float(index % 7), 0.97 + 0.003 * Float(frame), 1.1 - 0.004 * Float(index % 5))
            }
            let referenceFrame = ReferenceFrame(timestampSeconds: Double(frame), width: 48, height: 1, rgbNits: reference)
            let generatedFrame = GeneratedFrame(timestampSeconds: Double(frame), width: 48, height: 1, rgbNits: generated)
            return V2FrameData(reference: referenceFrame, generated: generatedFrame, sourceLuma: referenceFrame.lumaNits, confidence: 1)
        }
        return V2MetricsEvaluator.evaluateScene(
            pairID: "fixture", scene: SceneRange(id: "fixture", startSample: 0, endSample: 0, tags: []), frames: frames,
            configuration: CalibrationParameters(configuration: .hdr), weights: V4CalibrationConfiguration().weights
        )
    }

    /// The objective of `fixtureScene()`, captured on the tree before the
    /// yardstick existed (Task 13, sources unmodified).
    static let pinnedObjective: Double? = 0.020393599262999607

    func testColourYardstickLeavesTheObjectivePinned() throws {
        let metrics = Self.fixtureScene().metrics
        print("PINNED_OBJECTIVE \(metrics.objective)")
        let pinned = try XCTUnwrap(Self.pinnedObjective, "capture: paste the printed objective")
        // The objective sums a Dictionary's values, whose order follows the
        // per-process hash seed, so runs differ in the last few ulps
        // (3.5e-18 here); a weighted colour term would move it by > 1e-3.
        XCTAssertEqual(metrics.objective, pinned, accuracy: 1e-15)
        XCTAssertNil(metrics.weightedContributions["colour_de_itp"])
        // Reported: a region key, present and positive on a coloured fixture.
        let colour = try XCTUnwrap(metrics.colourDeltaEITP)
        XCTAssertEqual(colour, metrics.luminanceRegionErrors["colour_de_itp"])
        XCTAssertGreaterThan(colour, 0)
    }

    /// A 100-nit grey and the same grey moved by (ΔCt, ΔCp) = (0.004, −0.002)
    /// in ICtCp: 720 · hypot(0.004 / 2, 0.002).
    func testColourYardstickOnASyntheticPair() {
        let reference = SIMD3<Float>(repeating: 100)
        var itp = PerceptualColorV2.ictcp(rgbNits: reference)
        XCTAssertEqual(itp.y, 0)
        XCTAssertEqual(itp.z, 0)
        itp.y += 0.004
        itp.z -= 0.002
        // The formula, on the ICtCp values: exact to 1e-6.
        XCTAssertEqual(ColourYardstick.deltaEITPColour(reference: PerceptualColorV2.ictcp(rgbNits: reference), generated: itp),
                       720 * hypot(0.002, 0.002), accuracy: 1e-6)
        // Through the nits: `PerceptualColorV2.ictcp` encodes PQ in Float, and
        // pow(x, 78.84) turns one ulp of x into ~5e-6 of the signal, so 720 ×
        // that is the floor here (measured 3.7e-3; a Double PQ would still
        // miss 1e-6 by the Float rounding of the nits, 1.6e-6).
        let generated = SIMD3<Float>(HDRColorMath.bt2020Nits(ictcp: itp))
        let value = ColourYardstick.deltaEITPColour(reference: reference, generated: generated)
        XCTAssertEqual(value, 720 * hypot(0.002, 0.002), accuracy: 5e-3)
        XCTAssertEqual(ColourYardstick.deltaEITPColour(reference: reference, generated: reference), 0)
        // Intensity alone is not colour.
        XCTAssertEqual(ColourYardstick.deltaEITPColour(reference: reference, generated: reference * 2), 0, accuracy: 1e-6)
    }

    /// Rows written before the yardstick decode, without it.
    func testOldRowsDecode() throws {
        let url = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("results/youtube-lut-v1/check.json")
        let rows = try JSONDecoder().decode([PresetStudy.Row].self, from: Data(contentsOf: url))
        XCTAssertFalse(rows.isEmpty)
        XCTAssertTrue(rows.allSatisfy { $0.pairColourDeltaEITP == nil })
        XCTAssertTrue(rows.allSatisfy { $0.metrics.colourDeltaEITP == nil })
    }
}
