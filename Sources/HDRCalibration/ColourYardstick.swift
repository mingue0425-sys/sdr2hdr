import Foundation
import HDRCore

/// calibrated-v10-youtube's colour yardstick: the colour part of ΔE ITP
/// (BT.2124, T = Ct/2) against the master. `PresetStudy` reports its mean per
/// row and per window, on the same samples as the absolute yardstick
/// (`V2MetricsEvaluator.colorMetrics`, region key "colour_de_itp"). It is
/// never weighted into the objective.
public enum ColourYardstick {
    /// 720 · hypot(ΔCt/2, ΔCp) between two BT.2020 nit triples (BT.2124 colour part).
    public static func deltaEITPColour(reference: SIMD3<Float>, generated: SIMD3<Float>) -> Double {
        deltaEITPColour(
            reference: PerceptualColorV2.ictcp(rgbNits: reference), generated: PerceptualColorV2.ictcp(rgbNits: generated)
        )
    }

    /// The same from ICtCp values already computed (`PerceptualColorV2.ictcp`).
    static func deltaEITPColour(reference: SIMD3<Double>, generated: SIMD3<Double>) -> Double {
        720 * hypot((generated.y - reference.y) / 2, generated.z - reference.z)
    }
}

public extension V2MetricBreakdown {
    /// Mean colour part of ΔE ITP (`ColourYardstick`); nil in metrics written
    /// before it.
    var colourDeltaEITP: Double? { luminanceRegionErrors[V2MetricsEvaluator.colourDeltaEITPKey] }
}
