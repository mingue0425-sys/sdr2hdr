import Foundation
import simd
import XCTest
import HDRCore
@testable import HDRCalibration

/// Branch `scoring-parallel`: parallel scene scoring and the shared log terms
/// must leave every score bit-identical.
final class ScoringParallelismTests: XCTestCase {
    func testMapKeepsIndexOrderForAnyWorkerCount() {
        for threads in [1, 2, 3, 4, 16] {
            XCTAssertEqual(ScoringParallelism.map(count: 37, threads: threads) { $0 * $0 }, (0..<37).map { $0 * $0 })
        }
        XCTAssertEqual(ScoringParallelism.map(count: 0, threads: 4) { $0 }, [])
        XCTAssertEqual(ScoringParallelism.map(count: 1, threads: 4) { $0 + 7 }, [7])
    }

    func testOverrideOfOneTurnsParallelismOff() {
        let saved = ScoringParallelism.threadCountOverride
        defer { ScoringParallelism.threadCountOverride = saved }
        ScoringParallelism.threadCountOverride = 1
        XCTAssertEqual(ScoringParallelism.threadCount, 1)
        XCTAssertTrue(ScoringParallelism.summary.contains("parallel off"))
        ScoringParallelism.threadCountOverride = 0
        XCTAssertEqual(ScoringParallelism.threadCount, 1)
    }

    /// The scene scores computed in parallel equal the serial ones byte for byte.
    func testParallelSceneScoresAreBitIdenticalToSerial() throws {
        let scenes = (0..<12).map { Self.scene(seed: $0, frames: 3, pixels: 400) }
        func score(threads: Int) throws -> [Data] {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let evaluations = ScoringParallelism.map(count: scenes.count, threads: threads) { index in
                V2MetricsEvaluator.evaluateScene(
                    pairID: "p", scene: SceneRange(id: "s\(index)", startSample: 0, endSample: 0, tags: []),
                    frames: scenes[index], configuration: CalibrationParameters(configuration: .hdr),
                    weights: V2ObjectiveWeights()
                )
            }
            return try evaluations.map { try encoder.encode($0) }
        }
        let serial = try score(threads: 1)
        for threads in [2, 4, 8] {
            XCTAssertEqual(try score(threads: threads), serial, "threads \(threads)")
        }
    }

    /// The luminance and region errors from the shared log terms equal the
    /// former per-region filter + `logError` computation exactly.
    func testSharedLogTermsMatchFormerRegionErrorsExactly() {
        for seed in 0..<6 {
            let frames = Self.scene(seed: seed, frames: 4, pixels: 300)
            let metrics = V2MetricsEvaluator.evaluateScene(
                pairID: "p", scene: SceneRange(id: "s", startSample: 0, endSample: 0, tags: []),
                frames: frames, configuration: CalibrationParameters(configuration: .hdr), weights: V2ObjectiveWeights()
            ).metrics
            let reference = frames.flatMap { $0.reference.lumaNits.map(Double.init) }
            let generated = frames.flatMap { $0.generated.lumaNits.map(Double.init) }

            func formerLogError(_ lhs: [Double], _ rhs: [Double]) -> Double {
                let count = min(lhs.count, rhs.count)
                guard count > 0 else { return 1 }
                return (0..<count).map { abs(log((rhs[$0] + 1) / (lhs[$0] + 1))) }.reduce(0, +) / Double(count)
            }
            let sorted = V2MetricsEvaluator.sortedFinite(reference)
            func formerRegion(_ lower: Double, _ upper: Double) -> Double {
                guard !reference.isEmpty, !generated.isEmpty else { return 1 }
                let low = V2MetricsEvaluator.percentile(sorted: sorted, lower)
                let high = V2MetricsEvaluator.percentile(sorted: sorted, upper)
                let pairs = zip(reference, generated).filter { $0.0 >= low && $0.0 <= high }
                return formerLogError(pairs.map(\.0), pairs.map(\.1))
            }
            func same(_ actual: Double, _ expected: Double, _ name: String) {
                XCTAssertEqual(actual.bitPattern, max(expected, 0).bitPattern, "\(name) seed \(seed)")
            }
            same(metrics.luminanceError, formerLogError(reference, generated), "luminance")
            same(metrics.midtoneError, formerRegion(0.10, 0.90), "midtone")
            same(metrics.diffuseWhiteError, formerRegion(0.75, 0.95), "diffuse white")
            same(metrics.highlightError, formerRegion(0.90, 1.0), "highlight")
            same(metrics.shadowError, formerRegion(0.0, 0.10), "shadow")
            for (key, lower, upper) in [("p0_p1", 0.0, 0.01), ("p1_p10", 0.01, 0.10), ("p10_p50", 0.10, 0.50),
                                        ("p50_p90", 0.50, 0.90), ("p90_p99", 0.90, 0.99), ("p99_p100", 0.99, 1.0)] {
                XCTAssertEqual(metrics.luminanceRegionErrors[key]?.bitPattern, formerRegion(lower, upper).bitPattern, "\(key) seed \(seed)")
            }
        }
    }

    /// Deterministic pseudo-random frames: wide nit range, generated side off
    /// by a pixel-dependent gain and colour shift.
    static func scene(seed: Int, frames: Int, pixels: Int) -> [V2FrameData] {
        var state = UInt64(seed &+ 1) &* 0x9E37_79B9_7F4A_7C15
        func next() -> Float {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Float(state >> 40) / Float(1 << 24)
        }
        return (0..<frames).map { frame in
            let reference = (0..<pixels).map { _ -> SIMD3<Float> in
                let level = 0.05 + 900 * next() * next() * next()
                return SIMD3(level * (0.6 + 0.8 * next()), level * (0.6 + 0.8 * next()), level * (0.6 + 0.8 * next()))
            }
            let generated = reference.map { rgb -> SIMD3<Float> in
                rgb * (0.7 + 0.6 * next()) + SIMD3(next(), next(), next()) * 2
            }
            let referenceFrame = ReferenceFrame(timestampSeconds: Double(frame), width: pixels, height: 1, rgbNits: reference)
            let generatedFrame = GeneratedFrame(timestampSeconds: Double(frame), width: pixels, height: 1, rgbNits: generated)
            return V2FrameData(
                reference: frame.isMultiple(of: 2) ? referenceFrame.withColour() : referenceFrame,
                generated: generatedFrame,
                sourceLuma: reference.map { min(simd_dot($0, HDRColorMath.bt2020Luminance) / 100, 1) },
                confidence: 1
            )
        }
    }
}
