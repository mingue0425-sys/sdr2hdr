import Foundation
import simd

/// Runtime-only display state. It is deliberately separate from
/// HDRConfiguration, whose headroom describes mastering intent.
public struct HDRDisplayState: Equatable, Sendable {
    public var currentEDRHeadroom: Float
    public var potentialEDRHeadroom: Float

    public init(currentEDRHeadroom: Float, potentialEDRHeadroom: Float) {
        let safePotential = Self.sanitize(potentialEDRHeadroom)
        self.potentialEDRHeadroom = safePotential
        self.currentEDRHeadroom = min(Self.sanitize(currentEDRHeadroom), safePotential)
    }

    public static let sdr = HDRDisplayState(currentEDRHeadroom: 1, potentialEDRHeadroom: 1)

    public var usableHeadroom: Float {
        min(max(currentEDRHeadroom, 1), max(potentialEDRHeadroom, 1))
    }

    private static func sanitize(_ value: Float) -> Float {
        value.isFinite ? min(max(value, 1), 64) : 1
    }
}

/// Final call-site safety clamp for presentation uniforms. The smoother is
/// intentionally asymmetric, but this second clamp makes the renderer input
/// safe even if a caller observes a capability update between smoother steps.
public enum EDRHeadroomSafety {
    public static func clampPresentationHeadroom(
        _ proposed: Float,
        to displayState: HDRDisplayState
    ) -> Float {
        let safeProposed = proposed.isFinite ? min(max(proposed, 1), 64) : 1
        return min(safeProposed, displayState.usableHeadroom)
    }
}

/// Scalar form of the presentation shader's direct-EDR shoulder. Values up to
/// reference white are unchanged. For M>D>1, x above reference white follows
/// x/(1+a*x), where a=1/(D-1)-1/(M-1). This has unit slope at the knee, maps M
/// exactly to D, and remains continuous and strictly monotonic before M.
public enum EDRDisplayMapper {
    public static func mapLuminance(
        _ luminance: Float,
        masteringHeadroom: Float,
        displayHeadroom: Float,
        perceptualImpact: Float = 0,
        shoulder: HDRShoulder = .standard
    ) -> Float {
        guard luminance.isFinite else { return 0 }
        let y = max(luminance, 0)
        let mastering = max(masteringHeadroom.isFinite ? masteringHeadroom : 1, 1)
        let display = min(max(displayHeadroom.isFinite ? displayHeadroom : 1, 1), mastering)
        let standard = standardLuminance(y, mastering: mastering, display: display, perceptualImpact: perceptualImpact)
        guard shoulder == .bt2390, y > 1, display > 1, display < mastering - 0.000_001 else { return standard }
        // BT.2390 alone dims SDR white below about 1.8x headroom (0.97 at 1.5x
        // against a 5.4x peak), so the brighter curve wins: the SDR range stays
        // unchanged and no highlight gets darker than the standard shoulder.
        return max(standard, bt2390Luminance(y, mastering: mastering, display: display))
    }

    private static func standardLuminance(
        _ y: Float, mastering: Float, display: Float, perceptualImpact: Float
    ) -> Float {
        guard y > 1 else { return y }
        guard display > 1 else { return 1 }
        let bounded = min(y, mastering)
        guard display < mastering - 0.000_001 else { return bounded }
        let sourceRange = mastering - 1
        let destinationRange = display - 1
        let x = bounded - 1
        let curvature = 1 / destinationRange - 1 / sourceRange
        let rational = 1 + x / max(1 + curvature * x, 0.000_001)
        let impact = perceptualImpact.isFinite ? min(max(perceptualImpact, 0), 1) : 0
        guard impact > 0 else {
            return min(rational, display)
        }
        // Padé-bounded log knee: k <= 2*(S-R)/(R*S) guarantees slope < 1 at
        // reference white so mapped luminance never exceeds input luminance,
        // while preserving much wider separation across upper highlights on
        // constrained 1.5x-2.0x EDR displays.
        let k = min(Float(0.85), 2 * (sourceRange - destinationRange) / max(destinationRange * sourceRange, 0.000_001))
        let normalizedLog: Float
        if k * sourceRange < 0.000_1 {
            normalizedLog = x / sourceRange
        } else {
            normalizedLog = log2(1 + k * x) / max(log2(1 + k * sourceRange), 0.000_001)
        }
        let logMapped = 1 + destinationRange * normalizedLog
        let blended = rational + (logMapped - rational) * impact
        return min(blended, display)
    }

    /// SDR white in nits for the BT.2390 shoulder (PresetStudy.scoringPaperWhiteNits).
    public static let bt2390WhiteNits: Float = 203.30556

    /// The BT.2390 EETF on luminance, as `dataset/analysis/v10_onscreen.py`
    /// `eetf()` (the curve behind `diagnosticBT2390BothSides` in
    /// `v10-onscreen-v1.json`): source 0...mastering, target 0...display, both
    /// relative to SDR white, black 0, in the PQ domain. The knee
    /// KS = 1.5 maxLum - 0.5 is not clamped, so on a low headroom (about 1.5x
    /// against a 5-7x peak) it falls below SDR white and dims the top of the
    /// SDR range too. Must equal `bt2390Luminance` in Presentation.metal.
    public static func bt2390Luminance(_ y: Float, mastering: Float, display: Float) -> Float {
        let bounded = min(y, mastering)
        let sourceMax = pq(mastering * bt2390WhiteNits)
        let e1 = pq(bounded * bt2390WhiteNits) / sourceMax
        let maxLum = pq(display * bt2390WhiteNits) / sourceMax
        let ks = 1.5 * maxLum - 0.5
        guard e1 >= ks else { return bounded }
        let t = (e1 - ks) / max(1 - ks, 0.000_001)
        let t2 = t * t
        let t3 = t2 * t
        let e2 = (2 * t3 - 3 * t2 + 1) * ks + (t3 - 2 * t2 + t) * (1 - ks) + (-2 * t3 + 3 * t2) * maxLum
        return min(pqInverse(e2 * sourceMax) / bt2390WhiteNits, display)
    }

    /// The BT.2390 knee in SDR-white units: the shoulder leaves luminance below it unchanged.
    public static func bt2390Knee(mastering: Float, display: Float) -> Float {
        let sourceMax = pq(mastering * bt2390WhiteNits)
        let ks = 1.5 * pq(display * bt2390WhiteNits) / sourceMax - 0.5
        return pqInverse(ks * sourceMax) / bt2390WhiteNits
    }

    static func pq(_ nits: Float) -> Float {
        let y = powf(min(max(nits / 10_000, 0), 1), 0.159_301_757_812_5)
        return powf((0.835_937_5 + 18.851_562_5 * y) / (1 + 18.687_5 * y), 78.843_75)
    }

    static func pqInverse(_ e: Float) -> Float {
        let p = powf(min(max(e, 0), 1), 1 / 78.843_75)
        return 10_000 * powf(max(p - 0.835_937_5, 0) / (18.851_562_5 - 18.687_5 * p), 1 / 0.159_301_757_812_5)
    }
}

/// The presentation shoulder above SDR white (`--shoulder`). Presentation
/// only: the converted picture and every calibration score are unchanged.
public enum HDRShoulder: String, CaseIterable, Sendable {
    /// The rational shoulder, blended toward a log knee by the HDR impact level.
    case standard
    /// The BT.2390 EETF on luminance (`EDRDisplayMapper.bt2390Luminance`), or
    /// the standard shoulder where that is brighter (low headroom), so the SDR
    /// range is never dimmed.
    case bt2390

    var shaderMode: UInt32 { self == .bt2390 ? 1 : 0 }
}

/// Time-based smoothing for changes in NSScreen current EDR. Content temporal
/// adaptation remains inside HDRProcessor and is intentionally independent.
public struct EDRHeadroomSmoother: Sendable {
    public private(set) var value: Float
    public private(set) var target: Float
    public var timeConstantSeconds: Double
    private var lastTimestamp: Double?

    public init(initial: Float = 1, timeConstantSeconds: Double = 0.18) {
        let safe = initial.isFinite ? min(max(initial, 1), 64) : 1
        self.value = safe
        self.target = safe
        self.timeConstantSeconds = max(timeConstantSeconds, 0.001)
    }

    public mutating func setTarget(_ newTarget: Float) {
        let sanitized = newTarget.isFinite ? min(max(newTarget, 1), 64) : 1
        target = sanitized
        // A display can lose current EDR headroom immediately during a
        // brightness change or screen migration.  Retaining the old value
        // would let the presentation mapper emit above the current display
        // capability for several frames.  Only upward motion is smoothed.
        if sanitized < value {
            value = sanitized
        }
    }

    public mutating func step(timestamp: Double) -> Float {
        guard timestamp.isFinite else { return value }
        guard let previous = lastTimestamp else {
            lastTimestamp = timestamp
            if target < value {
                value = target
            }
            return value
        }
        let delta = min(max(timestamp - previous, 0), 1)
        lastTimestamp = timestamp
        if target < value {
            value = target
            return value
        }
        let alpha = Float(1 - exp(-delta / timeConstantSeconds))
        value += alpha * (target - value)
        return value
    }
}
