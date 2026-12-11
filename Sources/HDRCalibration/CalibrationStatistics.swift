import Foundation

/// Statistics helpers shared by several calibration files.
///
/// Each function here replaced copies whose bodies were identical. The
/// expressions, the order of floating-point operations and the value returned
/// for empty input are copied unchanged, so every caller gets bit-identical
/// results. Copies that differ in any of those (empty input gives 0, NaN or
/// nil; non-finite values filtered or not; result clamped or not) were left
/// where they are on purpose; see docs/REFACTORING_PLAN.md before merging one.
enum CalibrationStatistics {
    // MARK: - Percentiles (nearest rank, no interpolation)

    /// The finite values in ascending order, the input of
    /// `percentileNearestRank(sorted:_:)`.
    static func sortedFinite(_ values: [Double]) -> [Double] {
        values.filter(\.isFinite).sorted()
    }

    /// Nearest-rank percentile: the element at index
    /// `floor((count - 1) * fraction)`, clamped to the array. `sorted` must
    /// come from `sortedFinite`. 0 when there are no values.
    static func percentileNearestRank(sorted: [Double], _ fraction: Double) -> Double {
        guard !sorted.isEmpty else { return 0 }
        return sorted[min(max(Int(Double(sorted.count - 1) * fraction), 0), sorted.count - 1)]
    }

    /// `percentileNearestRank(sorted:_:)` of the finite values. 0 when none.
    static func percentileNearestRank(_ values: [Double], _ fraction: Double) -> Double {
        percentileNearestRank(sorted: sortedFinite(values), fraction)
    }

    /// Float version of `percentileNearestRank(_:_:)`. 0 when there are no
    /// finite values.
    static func percentileNearestRank(_ values: [Float], _ fraction: Double) -> Float {
        let sorted = values.filter(\.isFinite).sorted()
        guard !sorted.isEmpty else { return 0 }
        return sorted[min(max(Int(Double(sorted.count - 1) * fraction), 0), sorted.count - 1)]
    }

    /// Minimum, p10, p25, p50, p75, p90 and maximum by nearest rank. Does not
    /// filter non-finite values. Every value is 0 when there are no values.
    static func confidenceQuantiles(_ values: [Double]) -> V6ConfidenceQuantiles {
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

    /// The element at `count / 2` after sorting (the upper middle for an even
    /// count, not the mean of the two middles). 0 when there are no values.
    static func upperMedian(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        return sorted.isEmpty ? 0 : sorted[sorted.count / 2]
    }

    // MARK: - Means

    /// Mean of the finite values, summed left to right. 0 when none.
    static func finiteMean(_ values: [Double]) -> Double {
        let finiteValues = values.filter(\.isFinite)
        return finiteValues.isEmpty ? 0 : finiteValues.reduce(0, +) / Double(finiteValues.count)
    }

    // MARK: - Correlation

    /// Pearson correlation of two Float series, computed in Double and
    /// clamped to [-1, 1]. 0 when the lengths differ, there are fewer than two
    /// values, or either series has (near) zero variance.
    static func clampedCorrelation(_ lhs: [Float], _ rhs: [Float]) -> Double {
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

    // MARK: - Luminance region errors (v6.1 attribution, v6.2 expansion)

    /// Mean of |log((generated + 1) / (reference + 1))| over the common
    /// prefix, finite terms only. 0 when either series is empty.
    static func meanAbsLogError(reference: [Double], generated: [Double]) -> Double {
        let count = min(reference.count, generated.count)
        guard count > 0 else { return 0 }
        return finiteMean((0..<count).map {
            abs(log((generated[$0] + 1) / (reference[$0] + 1)))
        })
    }

    /// `meanAbsLogError` restricted to samples whose reference value lies
    /// between the reference's `lower` and `upper` nearest-rank percentiles.
    /// 0 when no sample is in that band.
    static func percentileRegionError(
        reference: [Double],
        generated: [Double],
        lower: Double,
        upper: Double
    ) -> Double {
        let count = min(reference.count, generated.count)
        guard count > 0 else { return 0 }
        let low = percentileNearestRank(reference, lower)
        let high = percentileNearestRank(reference, upper)
        let indices = (0..<count).filter { reference[$0] >= low && reference[$0] <= high }
        guard !indices.isEmpty else { return 0 }
        return finiteMean(indices.map {
            abs(log((generated[$0] + 1) / (reference[$0] + 1)))
        })
    }
}
