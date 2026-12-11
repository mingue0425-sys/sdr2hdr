import Foundation
import XCTest
@testable import HDRCalibration

/// Branch `refactor-stats`: the shared statistics helpers must return the
/// same bits as the private copies they replaced. The `original*` functions
/// below are those copies, unchanged apart from their names.
final class CalibrationStatisticsTests: XCTestCase {
    func testPercentileNearestRankMatchesV2AndV61Copies() {
        for (seed, values) in Self.doubleSamples() {
            for fraction in Self.fractions {
                let shared = CalibrationStatistics.percentileNearestRank(values, fraction)
                XCTAssertEqual(shared.bitPattern, Self.originalV2Percentile(values, fraction).bitPattern, "seed \(seed) p\(fraction)")
                XCTAssertEqual(shared.bitPattern, Self.originalV61Percentile(values, fraction).bitPattern, "seed \(seed) p\(fraction)")
                XCTAssertEqual(V2MetricsEvaluator.percentile(values, fraction).bitPattern, shared.bitPattern)
                XCTAssertEqual(V61ErrorAttributionMath.percentile(values, fraction).bitPattern, shared.bitPattern)
                let sorted = V2MetricsEvaluator.sortedFinite(values)
                XCTAssertEqual(V2MetricsEvaluator.percentile(sorted: sorted, fraction).bitPattern, shared.bitPattern)
            }
        }
    }

    func testFloatPercentileMatchesEvaluationCopy() {
        for (seed, values) in Self.doubleSamples() {
            let floats = values.map { Float($0) }
            for fraction in Self.fractions {
                XCTAssertEqual(
                    CalibrationStatistics.percentileNearestRank(floats, fraction).bitPattern,
                    Self.originalEvaluationFloatPercentile(floats, fraction).bitPattern,
                    "seed \(seed) p\(fraction)"
                )
            }
        }
    }

    func testFiniteMeanMatchesV2AndV61Copies() {
        for (seed, values) in Self.doubleSamples() {
            let shared = CalibrationStatistics.finiteMean(values)
            XCTAssertEqual(shared.bitPattern, Self.originalV2Average(values).bitPattern, "seed \(seed)")
            XCTAssertEqual(shared.bitPattern, Self.originalV61Average(values).bitPattern, "seed \(seed)")
            XCTAssertEqual(V61ErrorAttributionMath.average(values).bitPattern, shared.bitPattern)
        }
    }

    func testClampedCorrelationMatchesMatcherCopy() {
        for (seed, values) in Self.doubleSamples() where values.allSatisfy(\.isFinite) {
            let lhs = values.map { Float($0) }
            let rhs = lhs.enumerated().map { $0.element * 0.5 + Float($0.offset % 7) }
            let shared = CalibrationStatistics.clampedCorrelation(lhs, rhs)
            XCTAssertEqual(shared.bitPattern, Self.originalCorrelation(lhs, rhs).bitPattern, "seed \(seed)")
            XCTAssertEqual(CalibrationStatistics.clampedCorrelation(lhs, lhs).bitPattern, Self.originalCorrelation(lhs, lhs).bitPattern)
        }
        XCTAssertEqual(CalibrationStatistics.clampedCorrelation([1, 2], [1]), 0)
    }

    func testConfidenceQuantilesMatchMatcherAndAlignmentCopy() {
        for (seed, values) in Self.doubleSamples() where values.allSatisfy(\.isFinite) {
            XCTAssertEqual(CalibrationStatistics.confidenceQuantiles(values), Self.originalQuantiles(values), "seed \(seed)")
        }
        XCTAssertEqual(CalibrationStatistics.confidenceQuantiles([]), Self.originalQuantiles([]))
    }

    func testUpperMedianMatchesLocalCopies() {
        for (seed, values) in Self.doubleSamples() where values.allSatisfy(\.isFinite) {
            let shared = CalibrationStatistics.upperMedian(values)
            XCTAssertEqual(shared.bitPattern, Self.originalRobustnessMedian(values).bitPattern, "seed \(seed)")
            if !values.isEmpty {
                XCTAssertEqual(shared.bitPattern, Self.originalMatcherMedian(values).bitPattern, "seed \(seed)")
            }
        }
    }

    /// v6.1 sorted `reference` before taking percentiles and v6.2 did not; both
    /// must give the shared helper's bits, including with -0.0 and non-finite
    /// reference values.
    func testRegionErrorsMatchV61AndV62Copies() {
        for (seed, values) in Self.doubleSamples() {
            let reference = values.map { $0 * 100 }
            let generated = reference.enumerated().map { $0.element * (0.8 + Double($0.offset % 5) * 0.1) }
            let shared = CalibrationStatistics.meanAbsLogError(reference: reference, generated: generated)
            XCTAssertEqual(shared.bitPattern, Self.originalV61AverageAbsLog(reference, generated).bitPattern, "seed \(seed)")
            XCTAssertEqual(shared.bitPattern, Self.originalV62MeanAbsLog(reference, generated).bitPattern, "seed \(seed)")
            for (lower, upper) in [(0.10, 0.90), (0.75, 0.95), (0.90, 1.00), (0.00, 0.10)] {
                let region = CalibrationStatistics.percentileRegionError(
                    reference: reference, generated: generated, lower: lower, upper: upper
                )
                XCTAssertEqual(region.bitPattern, Self.originalV61Region(reference, generated, lower: lower, upper: upper).bitPattern, "seed \(seed)")
                XCTAssertEqual(region.bitPattern, Self.originalV62Region(reference, generated, lower: lower, upper: upper).bitPattern, "seed \(seed)")
            }
        }
    }

    // MARK: - Samples

    private static let fractions: [Double] = [0, 0.001, 0.01, 0.05, 0.10, 0.25, 0.5, 0.75, 0.9, 0.95, 0.99, 0.999, 1]

    /// Deterministic samples: empty, single value, ties, -0.0 next to 0.0,
    /// NaN and infinities, and wide magnitudes.
    private static func doubleSamples() -> [(Int, [Double])] {
        var result: [(Int, [Double])] = [(-1, []), (-2, [3.5]), (-3, [0.0, -0.0, 0.0, -0.0, 1]), (-4, [.nan, 2, .infinity, -1, -.infinity, 2])]
        var state: UInt64 = 0x9E37_79B9_7F4A_7C15
        func next() -> UInt64 {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return state >> 11
        }
        for seed in 0..<64 {
            let count = Int(next() % 257)
            var values: [Double] = []
            for _ in 0..<count {
                let draw = next()
                switch draw % 23 {
                case 0: values.append(.nan)
                case 1: values.append(.infinity)
                case 2: values.append(-0.0)
                case 3: values.append(values.last ?? 1)
                default:
                    let unit = Double(draw % 1_000_003) / 1_000_003
                    values.append((unit - 0.25) * pow(10, Double(Int(draw % 9) - 4)))
                }
            }
            result.append((seed, values))
        }
        return result
    }

    // MARK: - Original copies (bodies unchanged)

    private static func originalV2Percentile(_ values: [Double], _ fraction: Double) -> Double {
        let sorted = values.filter(\.isFinite).sorted()
        guard !sorted.isEmpty else { return 0 }
        return sorted[min(max(Int(Double(sorted.count - 1) * fraction), 0), sorted.count - 1)]
    }

    private static func originalV61Percentile(_ values: [Double], _ fraction: Double) -> Double {
        let sorted = values.filter { $0.isFinite }.sorted()
        guard !sorted.isEmpty else { return 0 }
        let position = min(max(Int(Double(sorted.count - 1) * fraction), 0), sorted.count - 1)
        return sorted[position]
    }

    private static func originalEvaluationFloatPercentile(_ values: [Float], _ fraction: Double) -> Float {
        let sorted = values.filter(\.isFinite).sorted()
        guard !sorted.isEmpty else { return 0 }
        return sorted[min(max(Int(Double(sorted.count - 1) * fraction), 0), sorted.count - 1)]
    }

    private static func originalV2Average(_ values: [Double]) -> Double {
        let finiteValues = values.filter(\.isFinite)
        return finiteValues.isEmpty ? 0 : finiteValues.reduce(0, +) / Double(finiteValues.count)
    }

    private static func originalV61Average(_ values: [Double]) -> Double {
        let finite = values.filter { $0.isFinite }
        return finite.isEmpty ? 0 : finite.reduce(0, +) / Double(finite.count)
    }

    private static func originalCorrelation(_ lhs: [Float], _ rhs: [Float]) -> Double {
        guard lhs.count == rhs.count, lhs.count > 1 else { return 0 }
        let leftMean = Double(lhs.reduce(0, +)) / Double(lhs.count)
        let rightMean = Double(rhs.reduce(0, +)) / Double(rhs.count)
        var numerator = 0.0
        var leftVariance = 0.0
        var rightVariance = 0.0
        for index in lhs.indices {
            let left = Double(lhs[index]) - leftMean
            let right = Double(rhs[index]) - rightMean
            numerator += left * right
            leftVariance += left * left
            rightVariance += right * right
        }
        let denominator = sqrt(leftVariance * rightVariance)
        return denominator > 1e-12 ? max(-1, min(1, numerator / denominator)) : 0
    }

    private static func originalQuantiles(_ values: [Double]) -> V6ConfidenceQuantiles {
        let sorted = values.sorted()
        func value(_ fraction: Double) -> Double {
            guard !sorted.isEmpty else { return 0 }
            return sorted[min(sorted.count - 1, Int(Double(sorted.count - 1) * fraction))]
        }
        return V6ConfidenceQuantiles(
            minimum: value(0), p10: value(0.10), p25: value(0.25), p50: value(0.50),
            p75: value(0.75), p90: value(0.90), maximum: value(1)
        )
    }

    private static func originalMatcherMedian(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        return sorted[sorted.count / 2]
    }

    private static func originalRobustnessMedian(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        return sorted.isEmpty ? 0 : sorted[sorted.count / 2]
    }

    private static func originalV61AverageAbsLog(_ lhs: [Double], _ rhs: [Double]) -> Double {
        let count = min(lhs.count, rhs.count)
        guard count > 0 else { return 0 }
        return originalV61Average((0..<count).map {
            abs(log((rhs[$0] + 1) / (lhs[$0] + 1)))
        })
    }

    private static func originalV62MeanAbsLog(_ reference: [Double], _ generated: [Double]) -> Double {
        let count = min(reference.count, generated.count)
        guard count > 0 else { return 0 }
        return originalV61Average((0..<count).map {
            abs(log((generated[$0] + 1) / (reference[$0] + 1)))
        })
    }

    private static func originalV61Region(
        _ reference: [Double],
        _ generated: [Double],
        lower: Double,
        upper: Double
    ) -> Double {
        let count = min(reference.count, generated.count)
        guard count > 0 else { return 0 }
        let sorted = reference.sorted()
        let low = originalV61Percentile(sorted, lower)
        let high = originalV61Percentile(sorted, upper)
        let indices = (0..<count).filter { reference[$0] >= low && reference[$0] <= high }
        guard !indices.isEmpty else { return 0 }
        return originalV61Average(indices.map {
            abs(log((generated[$0] + 1) / (reference[$0] + 1)))
        })
    }

    private static func originalV62Region(
        _ reference: [Double],
        _ generated: [Double],
        lower: Double,
        upper: Double
    ) -> Double {
        let count = min(reference.count, generated.count)
        guard count > 0 else { return 0 }
        let low = originalV61Percentile(reference, lower)
        let high = originalV61Percentile(reference, upper)
        let indices = (0..<count).filter { reference[$0] >= low && reference[$0] <= high }
        guard !indices.isEmpty else { return 0 }
        return originalV61Average(indices.map {
            abs(log((generated[$0] + 1) / (reference[$0] + 1)))
        })
    }
}
