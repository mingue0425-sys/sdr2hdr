import Foundation
import HDRCore

/// calibrated-v10-youtube's colour yardstick: the colour part of ΔE ITP
/// (BT.2124, T = Ct/2) against the master. `PresetStudy` reports its mean per
/// row and per window, on the same samples as the absolute yardstick
/// (`V2MetricsEvaluator.colorMetrics`, region key "colour_de_itp"). It is
/// never weighted into the objective.
///
/// ICtCp is computed in Double (`HDRColorMath.ictcp(bt2020Nits:)`), not with
/// `PerceptualColorV2.ictcp`: that one encodes PQ in Float, where
/// pow(x, 78.84) turns one ulp of x into ~5e-6 of the signal, ~4e-3 of ΔE.
/// The yardstick feeds the selection rule (colour ≥ 8% lower), so it is kept
/// exact; the other colour metrics keep their Float PQ.
public enum ColourYardstick {
    /// 720 · hypot(ΔCt/2, ΔCp) between two BT.2020 nit triples (BT.2124 colour part).
    public static func deltaEITPColour(reference: SIMD3<Float>, generated: SIMD3<Float>) -> Double {
        deltaEITPColour(reference: SIMD3<Double>(reference), generated: SIMD3<Double>(generated))
    }

    /// The same for BT.2020 nit triples in Double.
    static func deltaEITPColour(reference: SIMD3<Double>, generated: SIMD3<Double>) -> Double {
        deltaEITPColour(referenceICtCp: HDRColorMath.ictcp(bt2020Nits: reference), generated: generated)
    }

    /// The same with the reference already in ICtCp (`ReferenceColour.exact`).
    static func deltaEITPColour(referenceICtCp ref: SIMD3<Double>, generated: SIMD3<Double>) -> Double {
        let gen = HDRColorMath.ictcp(bt2020Nits: generated)
        return 720 * hypot((gen.y - ref.y) / 2, gen.z - ref.z)
    }
}

public extension V2MetricBreakdown {
    /// Mean colour part of ΔE ITP (`ColourYardstick`); nil in metrics written
    /// before it.
    var colourDeltaEITP: Double? { luminanceRegionErrors[V2MetricsEvaluator.colourDeltaEITPKey] }
}
