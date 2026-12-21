import Foundation

/// A synthetic change to our output inside the master's dark band, used to
/// check that `DarkSlope` sees what it should. `none` is the real output.
public enum DarkBandDegradation: String, Codable, CaseIterable, Sendable {
    /// Log distance from our band median halved.
    case flatten
    /// Our output clamped from below at our own band median.
    case clip
    /// Log distance from our band median doubled (the bottom over-darkened).
    case stretch
    case none
}

/// Dark detail against the master (calibrated-v8-youtube's dark gate,
/// docs/superpowers/specs/2026-11-15-calibrated-v8-youtube-design.md).
///
/// Samples whose master luminance lies between the scene's master p1 and p10
/// are split at the master's median into a lower and an upper half. The slope
/// is our median log2 step between the halves over the master's. Medians of
/// halves, not a spread: the band is chosen on the master, so pairing scatter
/// would inflate our spread but not the master's.
public enum DarkSlope {
    static let nitsFloor = 0.01
    static let minimumSamples = 64
    static let minimumMasterStep = 0.25

    /// Signed slope; nil when the band has fewer than 64 samples or the
    /// master's own step is below 0.25 log2 (no measurable dark detail).
    public static func slope(
        reference: [Double], generated: [Double], p1: Double, p10: Double, degradation: DarkBandDegradation = .none
    ) -> Double? {
        var r: [Double] = []
        var g: [Double] = []
        for (ref, gen) in zip(reference, generated) where ref >= p1 && ref <= p10 {
            r.append(log2(max(ref, nitsFloor)))
            g.append(log2(max(gen, nitsFloor)))
        }
        guard r.count >= minimumSamples else { return nil }
        let split = median(r)
        let center = median(g)
        switch degradation {
        case .none: break
        case .flatten: g = g.map { center + ($0 - center) / 2 }
        case .clip: g = g.map { max($0, center) }
        case .stretch: g = g.map { center + 2 * ($0 - center) }
        }
        var lowerR: [Double] = [], upperR: [Double] = [], lowerG: [Double] = [], upperG: [Double] = []
        for index in r.indices {
            if r[index] < split {
                lowerR.append(r[index]); lowerG.append(g[index])
            } else {
                upperR.append(r[index]); upperG.append(g[index])
            }
        }
        guard !lowerR.isEmpty, !upperR.isEmpty else { return nil }
        let masterStep = median(upperR) - median(lowerR)
        guard masterStep >= minimumMasterStep else { return nil }
        return (median(upperG) - median(lowerG)) / masterStep
    }

    /// |1 − slope|: a flattened or crushed dark end and an over-darkened one
    /// both count.
    public static func loss(
        reference: [Double], generated: [Double], p1: Double, p10: Double, degradation: DarkBandDegradation = .none
    ) -> Double? {
        slope(reference: reference, generated: generated, p1: p1, p10: p10, degradation: degradation).map { abs(1 - $0) }
    }

    /// Region-diagnostic keys, each stored as value × scored so that plain
    /// averaging over scenes and windows stays correct.
    static func regionValues(reference: [Double], generated: [Double], p1: Double, p10: Double) -> [String: Double] {
        guard let s = slope(reference: reference, generated: generated, p1: p1, p10: p10) else {
            return ["dark_slope_scored": 0, "dark_slope_loss": 0, "dark_slope": 0, "dark_slope_clip": 0]
        }
        let clip = slope(reference: reference, generated: generated, p1: p1, p10: p10, degradation: .clip) ?? s
        return ["dark_slope_scored": 1, "dark_slope_loss": abs(1 - s), "dark_slope": s, "dark_slope_clip": clip]
    }

    static func median(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        let middle = sorted.count / 2
        return sorted.count % 2 == 1 ? sorted[middle] : (sorted[middle - 1] + sorted[middle]) / 2
    }
}

public extension V2MetricBreakdown {
    /// Share of scenes (pooled: of scene-averages) with a dark slope value.
    var darkSlopeScoredShare: Double { luminanceRegionErrors["dark_slope_scored"] ?? 0 }

    /// Mean |1 − slope| over scored scenes; nil when none was scored.
    var darkSlopeLoss: Double? { scoredMean("dark_slope_loss") }

    /// Mean signed slope over scored scenes, as measured (`.none`) or with the
    /// band clipped (`.clip`). Flatten and stretch are not stored.
    func darkSlope(_ degradation: DarkBandDegradation = .none) -> Double? {
        switch degradation {
        case .none: return scoredMean("dark_slope")
        case .clip: return scoredMean("dark_slope_clip")
        case .flatten, .stretch: return nil
        }
    }

    private func scoredMean(_ key: String) -> Double? {
        let share = darkSlopeScoredShare
        guard share > 0, let value = luminanceRegionErrors[key] else { return nil }
        return value / share
    }
}
