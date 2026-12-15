import Foundation

/// The transfer/output convention expected by the consumer of an HDRFrame.
public enum HDROutputMode: String, CaseIterable, Sendable {
    /// Linear extended RGB. 1.0 is SDR reference white and values above 1.0
    /// use display EDR headroom. The presentation layer supplies the matching
    /// extended color space to its CAMetalLayer/MTKView.
    case edr = "EDR"

    /// ST.2084/PQ RGB normalized to the absolute 0...10,000 nit PQ range.
    case pq = "PQ"
}

/// Policy used only when a CVPixelBuffer has no color attachments at all.
public enum HDRInputFallbackPolicy: String, CaseIterable, Sendable {
    case bt709VideoRange
    case bt709FullRange
    case requireMetadata
}

/// Selects the spatial reconstruction used for 4:2:0 chroma planes. The
/// calibrated V4 preset remains on `.nearest`; the siting-aware mode is an
/// explicit development candidate until its synthetic and real-media error
/// measurements justify promotion.
public enum HDRChromaReconstructionMode: UInt32, CaseIterable, Codable, Sendable {
    case nearest = 0
    case sitingAwareBilinear = 1
}

/// Selects the analytical tone-expansion revision. Historical V1/V2 presets
/// remain on the frozen V2 curve; the rejected V3 candidate explicitly opts
/// into repaired shadow control, while the promoted V4 preset uses
/// scene-relative coordinates.
/// Which fitted table the YouTube decode trim reads
/// (`HDRConfiguration.youtubeTrimTable`).
public enum HDRYouTubeTrimTable: UInt32, CaseIterable, Sendable {
    /// youtube-hlg-trim-v1: 13x3 over code luma and saturation
    /// (`HDRColorMath.youtubeTrimLuminanceGrid`/`ChromaGrid`).
    case grid = 0
    /// youtube-hlg-lut-v1: 17^3 over R'G'B' (`HDRColorMath.youtubeTrimLUT`).
    case lut = 1
    /// youtube-hlg-lut-v2, rival (i): its luminance and v9's chroma step
    /// (`HDRColorMath.youtubeTrimLUTV2Chroma709`).
    case lutV2Chroma709 = 2
    /// youtube-hlg-lut-v2, rival (ii): its luminance, then the colour step
    /// scales (Ct, Cp) after the curve (`youtubeTrimLUTV2Scale`).
    case lutV2ScaleICtCp = 3
    /// youtube-hlg-lut-v2, form (iii): its luminance, then the colour step
    /// adds (2 dT, dP) to (Ct, Cp) after the curve (`youtubeTrimLUTV2Offsets`).
    case lutV2Offsets = 4

    /// The names `PresetStudy` and the study records use.
    public init?(studyName: String) {
        guard let table = Self.allCases.first(where: { $0.studyName == studyName }) else { return nil }
        self = table
    }

    public var studyName: String {
        switch self {
        case .grid: return "grid"
        case .lut: return "lut"
        case .lutV2Chroma709: return "lut-v2-709"
        case .lutV2ScaleICtCp: return "lut-v2-scale"
        case .lutV2Offsets: return "lut-v2-offsets"
        }
    }

    /// Whether the table has a colour step after the curve
    /// (`HDRColorMath.youtubeColourStep`), in place of v9's chroma step.
    public var hasColourStep: Bool { self == .lutV2ScaleICtCp || self == .lutV2Offsets }
}

public enum HDRToneCurveRevision: UInt32, Sendable {
    case legacyV2 = 0
    case shadowProtectedV3 = 1
    /// V4 uses scene-relative percentile coordinates supplied by the causal
    /// runtime estimator.
    case sceneRelativeV4 = 2
    /// Development-only V6 candidate revision. This is never a production
    /// preset; it keeps the V4 parameters while bounding the low-mid term.
    case sceneRelativeV6Candidate = 3
    /// Development-only V6.2 candidate revision. It keeps the V4 tone curve
    /// and applies a bounded, source-statistics-only low-mid budget.
    case sceneAdaptiveV62Candidate = 4
}

/// Offline comparison strategies for the scene-statistics estimator. The
/// runtime V4 path uses `linear64`; the other layouts remain diagnostic-only.
public enum HDRSceneHistogramStrategy: String, CaseIterable, Codable, Sendable {
    case linear16
    case linear64
    case log64
    case shadowDense64

    /// The strategy used by the current V4 runtime after 8395ee4. Keeping it
    /// explicit lets diagnostics compare the old estimator and candidates
    /// without silently changing the production path.
    public static let production: HDRSceneHistogramStrategy = .linear64

    public var metalValue: UInt32 {
        switch self {
        case .linear16: return 0
        case .linear64: return 1
        case .log64: return 2
        case .shadowDense64: return 3
        }
    }

    public var binCount: Int {
        self == .linear16 ? 16 : 64
    }
}

/// Low-cost source-luminance statistics used by the V4 scene-relative shadow
/// controller. Values are linear BT.709 luminance normalized to SDR white.
/// The runtime estimator supplies these one frame late; offline calibration
/// feeds the same state transition after each frame.
public struct HDRSceneStatistics: Equatable, Sendable, Codable {
    public static let productionProxyWidth = 16
    public static let productionProxyHeight = 9
    /// The production estimator retains the existing 16x9 sample count but
    /// uses 64 linear bins so the shadow percentiles do not collapse every
    /// value below 0.0625 into one bucket.
    public static let productionHistogramBinCount = 64
    public var p01: Float
    public var p05: Float
    public var p10: Float
    public var p25: Float
    public var p50: Float
    public var p90: Float
    public var p99: Float

    public init(
        p01: Float,
        p05: Float,
        p10: Float,
        p25: Float,
        p50: Float,
        p90: Float,
        p99: Float
    ) {
        self.p01 = p01
        self.p05 = p05
        self.p10 = p10
        self.p25 = p25
        self.p50 = p50
        self.p90 = p90
        self.p99 = p99
    }

    public static let neutral = HDRSceneStatistics(
        p01: 0.002, p05: 0.01, p10: 0.025, p25: 0.20,
        p50: 0.50, p90: 0.90, p99: 1.0
    )

    public init(samples: [Float]) {
        let finite = samples.filter { $0.isFinite }.map { min(max($0, 0), 1) }.sorted()
        func percentile(_ fraction: Double) -> Float {
            guard !finite.isEmpty else { return 0 }
            let index = min(max(Int(Double(finite.count - 1) * fraction), 0), finite.count - 1)
            return finite[index]
        }
        self.init(
            p01: percentile(0.01), p05: percentile(0.05), p10: percentile(0.10),
            p25: percentile(0.25), p50: percentile(0.50), p90: percentile(0.90),
            p99: percentile(0.99)
        )
    }

    /// Converts the normalized BT.709 luma signal used by the calibration
    /// proxy into the same linear-light samples used by the Metal estimator.
    public init(sdrBT709Signals: [Float]) {
        self.init(samples: sdrBT709Signals.map { HDRColorMath.inverseBT709($0) })
    }

    public static func linearAverage(sdrBT709Signals: [Float]) -> Float {
        let values = sdrBT709Signals.map { HDRColorMath.inverseBT709($0) }.filter(\.isFinite)
        guard !values.isEmpty else { return 0.5 }
        return min(max(values.reduce(0, +) / Float(values.count), 0.001), 1)
    }

    /// Converts the fixed 64-bin GPU histogram into percentile estimates. The
    /// sparse proxy remains intentionally low cost; the extra bins improve
    /// shadow ordering without changing the 16x9 sampling pattern.
    public init(histogram: [UInt32]) {
        self.init(histogram: histogram, strategy: .production)
    }

    /// Decodes the fixed storage layout using the strategy that encoded it.
    /// Linear16 still uses the first 16 slots of the shared 64-slot buffer;
    /// log and shadow-dense strategies use all 64 slots.
    public init(histogram: [UInt32], strategy: HDRSceneHistogramStrategy) {
        let storage = Array(histogram.prefix(Self.productionHistogramBinCount)) +
            Array(repeating: 0, count: max(0, Self.productionHistogramBinCount - histogram.count))
        let bins = Array(storage.prefix(strategy.binCount))
        let total = bins.reduce(0, +)
        func quantile(_ fraction: Double) -> Float {
            guard total > 0 else { return 0 }
            let target = max(UInt64(1), UInt64(Double(total) * fraction))
            var cumulative: UInt64 = 0
            for (index, count) in bins.enumerated() {
                cumulative += UInt64(count)
                if cumulative >= target {
                    switch strategy {
                    case .linear16, .linear64:
                        return (Float(index) + 0.5) / Float(strategy.binCount)
                    case .log64:
                        let logCenter = -16 + (Float(index) + 0.5) * 16 / Float(strategy.binCount)
                        return pow(2, logCenter)
                    case .shadowDense64:
                        if index < 32 {
                            return (Float(index) + 0.5) / 32 * 0.125
                        }
                        return 0.125 + (Float(index - 32) + 0.5) / 32 * 0.875
                    }
                }
            }
            return 1
        }
        self.init(
            p01: quantile(0.01), p05: quantile(0.05), p10: quantile(0.10),
            p25: quantile(0.25), p50: quantile(0.50), p90: quantile(0.90),
            p99: quantile(0.99)
        )
    }

    /// Exact CPU representation of the production estimator's input. The
    /// caller must provide the same 16x9 linear-light samples that the Metal
    /// estimator reads; no exact-percentile fallback is permitted here.
    public init(productionLinearSamples: [Float]) {
        self.init(linearSamples: productionLinearSamples, strategy: .production)
    }

    /// Offline estimator comparison used by correctness diagnostics. It
    /// mirrors bucketed percentile behavior while keeping alternative layouts
    /// out of the production shader.
    public init(linearSamples: [Float], strategy: HDRSceneHistogramStrategy) {
        let binCount: Int
        switch strategy {
        case .linear16:
            binCount = 16
        case .linear64, .log64, .shadowDense64:
            binCount = 64
        }
        var bins = Array(repeating: UInt32(0), count: binCount)
        for value in linearSamples where value.isFinite {
            let bin: Int
            switch strategy {
            case .linear16, .linear64:
                let clamped = min(max(value, 0), 0.999999)
                bin = min(Int(clamped * Float(binCount)), binCount - 1)
            case .log64:
                let clamped = min(max(value, pow(2, -16)), 1)
                let normalized = (log2(clamped) + 16) / 16
                bin = min(max(Int(normalized * Float(binCount)), 0), binCount - 1)
            case .shadowDense64:
                let clamped = min(max(value, 0), 0.999999)
                if clamped < 0.125 {
                    bin = min(Int(clamped / 0.125 * 32), 31)
                } else {
                    bin = min(32 + Int((clamped - 0.125) / 0.875 * 32), 63)
                }
            }
            bins[bin] &+= 1
        }
        let total = bins.reduce(0, +)
        func quantile(_ fraction: Double) -> Float {
            guard total > 0 else { return 0 }
            let target = max(UInt64(1), UInt64(Double(total) * fraction))
            var cumulative: UInt64 = 0
            for (index, count) in bins.enumerated() {
                cumulative += UInt64(count)
                guard cumulative >= target else { continue }
                switch strategy {
                case .linear16, .linear64:
                    return (Float(index) + 0.5) / Float(binCount)
                case .log64:
                    let logCenter = -16 + (Float(index) + 0.5) * 16 / Float(binCount)
                    return pow(2, logCenter)
                case .shadowDense64:
                    if index < 32 {
                        return (Float(index) + 0.5) / 32 * 0.125
                    }
                    return 0.125 + (Float(index - 32) + 0.5) / 32 * 0.875
                }
            }
            return 1
        }
        self.init(
            p01: quantile(0.01), p05: quantile(0.05), p10: quantile(0.10),
            p25: quantile(0.25), p50: quantile(0.50), p90: quantile(0.90),
            p99: quantile(0.99)
        )
    }

    /// Quantizes a linear sample exactly as the production atomic estimator
    /// does before accumulating its shared luminance sum.
    public static func productionLinearAverage(linearSamples: [Float]) -> Float {
        let finite = linearSamples.filter(\.isFinite).map { min(max($0, 0), 1) }
        guard !finite.isEmpty else { return 0.5 }
        let quantized = finite.reduce(UInt64(0)) { partial, value in
            partial + UInt64(value * 65535 + 0.5)
        }
        return min(max(Float(quantized) / Float(finite.count) / 65535, 0.001), 1)
    }

    /// Returns the sparse positions used by the Metal estimator for a source
    /// grid. This is shared by the offline parity harness and tests.
    public static func productionSamplePositions(width: Int, height: Int) -> [(x: Int, y: Int)] {
        guard width > 0, height > 0 else { return [] }
        return (0..<productionProxyHeight).flatMap { gy in
            (0..<productionProxyWidth).map { gx in
                (
                    min((gx * width + width / 2) / productionProxyWidth, width - 1),
                    min((gy * height + height / 2) / productionProxyHeight, height - 1)
                )
            }
        }
    }

    /// Relative coordinates for the shadow band. P05 is deliberately kept
    /// above the black floor and P10/P25 define a scene-dependent shoulder.
    /// The lower bound is clamped to avoid a degenerate interval in flat shots.
    public var shadowFloor: Float {
        min(max(p05, 0.001), 0.20)
    }

    public var shadowTop: Float {
        let candidate = max(p10 + 0.5 * (p25 - p10), shadowFloor + 0.025)
        return min(max(candidate, shadowFloor + 0.025), 0.60)
    }

    public var averageLuminance: Float {
        min(max(p50, 0.001), 1)
    }

    /// Causal percentile smoothing shared by the V4 scene state and the
    /// development-only V6.2 budget. It has no look-ahead and mirrors the
    /// scene-anchor transition's stability factor.
    public static func causalBlend(
        previous: HDRSceneStatistics,
        target: HDRSceneStatistics,
        stability: Float,
        sceneCut: Bool,
        deltaSeconds: Double? = nil
    ) -> HDRSceneStatistics {
        let alpha = sceneCut
            ? 1
            : deltaSeconds.map {
                HDRTemporalControlState.timeBasedAlpha(
                    stability: stability,
                    deltaSeconds: $0
                )
            } ?? (1 - min(max(stability, 0), 1))
        func blend(_ lhs: Float, _ rhs: Float) -> Float {
            lhs + alpha * (rhs - lhs)
        }
        return HDRSceneStatistics(
            p01: blend(previous.p01, target.p01),
            p05: blend(previous.p05, target.p05),
            p10: blend(previous.p10, target.p10),
            p25: blend(previous.p25, target.p25),
            p50: blend(previous.p50, target.p50),
            p90: blend(previous.p90, target.p90),
            p99: blend(previous.p99, target.p99)
        )
    }

    public var isFinite: Bool {
        [p01, p05, p10, p25, p50, p90, p99].allSatisfy(\.isFinite)
    }
}

/// Pure, causal temporal-control state shared by the realtime processor and
/// offline calibration diagnostics.  The GPU estimator supplies a frame's
/// average/statistics after that frame has been rendered; callers therefore
/// apply this state before encoding the next frame.  Keeping the transition
/// here prevents the calibration harness from silently inventing a different
/// temporal model.
public struct HDRTemporalControlState: Equatable, Sendable, Codable {
    public private(set) var adaptation: Float
    public private(set) var shadowFloor: Float
    public private(set) var shadowTop: Float
    public private(set) var shadowStatisticsValid: Bool

    private var smoothedEstimate: Float
    private var previousAutomaticAverage: Float?
    private var lastAutomaticSequence: UInt64
    private var previousShadowAverage: Float?
    private var lastShadowSequence: UInt64
    private var previousAutomaticTimestamp: Double?
    private var previousShadowTimestamp: Double?
    private var lastAutomaticDelta: Double?
    private var lastShadowDelta: Double?

    public init() {
        adaptation = 1
        shadowFloor = HDRSceneStatistics.neutral.shadowFloor
        shadowTop = HDRSceneStatistics.neutral.shadowTop
        shadowStatisticsValid = false
        smoothedEstimate = 0.5
        previousAutomaticAverage = nil
        lastAutomaticSequence = 0
        previousShadowAverage = nil
        lastShadowSequence = 0
        previousAutomaticTimestamp = nil
        previousShadowTimestamp = nil
        lastAutomaticDelta = nil
        lastShadowDelta = nil
    }

    public var automaticSequence: UInt64 { lastAutomaticSequence }
    public var shadowSequence: UInt64 { lastShadowSequence }
    public var lastAutomaticDeltaSeconds: Double? { lastAutomaticDelta }
    public var lastShadowDeltaSeconds: Double? { lastShadowDelta }

    /// The reference frame duration preserves the old 60 Hz response when a
    /// caller has no media timestamp. Timestamped processing uses the same
    /// time constant with a real content delta instead of a frame-count alpha.
    public static let referenceFrameDurationSeconds = 1.0 / 60.0
    public static let maximumContinuousDeltaSeconds = 0.5

    public static func timeConstantSeconds(
        stability: Float,
        referenceFrameDurationSeconds: Double = Self.referenceFrameDurationSeconds
    ) -> Double {
        let oneMinusStability = min(max(1 - stability, 0), 1)
        guard oneMinusStability > 0 else { return 1_000_000 }
        return max(referenceFrameDurationSeconds / -log(Double(max(oneMinusStability, 1e-6))), 1e-6)
    }

    public static func timeBasedAlpha(stability: Float, deltaSeconds: Double) -> Float {
        guard deltaSeconds.isFinite, deltaSeconds > 0 else { return 0 }
        let tau = timeConstantSeconds(stability: stability)
        return Float(1 - exp(-deltaSeconds / tau))
    }

    public mutating func reset() {
        self = HDRTemporalControlState()
    }

    public mutating func updateAverage(averageLuminance: Float, stability: Float, sceneCut: Bool) {
        guard averageLuminance.isFinite else { return }
        let target = Self.clampAverage(averageLuminance)
        applyAverage(
            target: target,
            stability: stability,
            sceneCut: sceneCut,
            deltaSeconds: Self.referenceFrameDurationSeconds
        )
    }

    @discardableResult
    public mutating func updateAutomaticAverage(
        averageLuminance: Float,
        stability: Float,
        sequence: UInt64,
        timestampSeconds: Double? = nil
    ) -> Bool {
        guard averageLuminance.isFinite, sequence > lastAutomaticSequence else { return false }
        lastAutomaticSequence = sequence
        let target = Self.clampAverage(averageLuminance)
        let sceneCut = Self.isSceneCut(previous: previousAutomaticAverage, current: target)
        previousAutomaticAverage = target
        let timing = Self.timing(
            timestampSeconds: timestampSeconds,
            previousTimestamp: &previousAutomaticTimestamp
        )
        lastAutomaticDelta = timing.deltaSeconds
        applyAverage(
            target: target,
            stability: stability,
            sceneCut: sceneCut || timing.discontinuity,
            deltaSeconds: timing.deltaSeconds
        )
        return sceneCut || timing.discontinuity
    }

    public mutating func updateStatistics(
        _ statistics: HDRSceneStatistics,
        stability: Float,
        sceneCut: Bool
    ) {
        guard statistics.isFinite else { return }
        applyStatistics(
            statistics,
            stability: stability,
            sceneCut: sceneCut || !shadowStatisticsValid,
            deltaSeconds: Self.referenceFrameDurationSeconds
        )
    }

    @discardableResult
    public mutating func updateAutomaticStatistics(
        _ statistics: HDRSceneStatistics,
        averageLuminance: Float,
        stability: Float,
        sequence: UInt64,
        timestampSeconds: Double? = nil
    ) -> Bool {
        guard statistics.isFinite, averageLuminance.isFinite, sequence > lastShadowSequence else { return false }
        lastShadowSequence = sequence
        let target = Self.clampAverage(averageLuminance)
        let sceneCut = Self.isSceneCut(previous: previousShadowAverage, current: target)
        previousShadowAverage = target
        let timing = Self.timing(
            timestampSeconds: timestampSeconds,
            previousTimestamp: &previousShadowTimestamp
        )
        lastShadowDelta = timing.deltaSeconds
        applyStatistics(
            statistics,
            stability: stability,
            sceneCut: sceneCut || timing.discontinuity || !shadowStatisticsValid,
            deltaSeconds: timing.deltaSeconds
        )
        return sceneCut || timing.discontinuity
    }

    public static func isSceneCut(previous: Float?, current: Float) -> Bool {
        guard let previous else { return true }
        return abs(log2(max(current, 0.001) / max(previous, 0.001))) > 1.25
    }

    private mutating func applyAverage(
        target: Float,
        stability: Float,
        sceneCut: Bool,
        deltaSeconds: Double
    ) {
        if sceneCut {
            smoothedEstimate = target
        } else {
            let alpha = Self.timeBasedAlpha(stability: stability, deltaSeconds: deltaSeconds)
            smoothedEstimate += alpha * (target - smoothedEstimate)
        }
        adaptation = Self.adaptation(for: smoothedEstimate)
    }

    private mutating func applyStatistics(
        _ statistics: HDRSceneStatistics,
        stability: Float,
        sceneCut: Bool,
        deltaSeconds: Double
    ) {
        let targetFloor = statistics.shadowFloor
        let targetTop = statistics.shadowTop
        let alpha = Self.timeBasedAlpha(stability: stability, deltaSeconds: deltaSeconds)
        if sceneCut {
            shadowFloor = targetFloor
            shadowTop = targetTop
        } else {
            shadowFloor += alpha * (targetFloor - shadowFloor)
            shadowTop += alpha * (targetTop - shadowTop)
        }
        shadowTop = max(shadowTop, shadowFloor + 0.025)
        shadowStatisticsValid = true
    }

    public static func adaptation(for smoothedAverage: Float) -> Float {
        min(max(0.94 + 0.12 * (0.5 - smoothedAverage), 0.90), 1.06)
    }

    private static func clampAverage(_ value: Float) -> Float {
        min(max(value, 0.001), 1)
    }

    private static func timing(
        timestampSeconds: Double?,
        previousTimestamp: inout Double?
    ) -> (deltaSeconds: Double, discontinuity: Bool) {
        guard let timestampSeconds, timestampSeconds.isFinite else {
            return (Self.referenceFrameDurationSeconds, false)
        }
        guard let previous = previousTimestamp else {
            previousTimestamp = timestampSeconds
            return (Self.referenceFrameDurationSeconds, false)
        }
        let delta = timestampSeconds - previous
        previousTimestamp = timestampSeconds
        guard delta > 0, delta.isFinite else {
            // A repeated or reversed media timestamp is a discontinuity. The
            // caller's seek/reset path also clears this state explicitly.
            return (0, true)
        }
        if delta > Self.maximumContinuousDeltaSeconds {
            return (delta, true)
        }
        return (delta, false)
    }
}

public enum HDRConfigurationError: Error, LocalizedError, Equatable, Sendable {
    case nonFinite(String)
    case mustBePositive(String)
    case peakMustExceedPaperWhite
    case valueOutOfRange(String)

    public var errorDescription: String? {
        switch self {
        case .nonFinite(let name):
            return "HDR configuration value is not finite: \(name)"
        case .mustBePositive(let name):
            return "HDR configuration value must be greater than zero: \(name)"
        case .peakMustExceedPaperWhite:
            return "peakNits must be greater than paperWhiteNits"
        case .valueOutOfRange(let name):
            return "HDR configuration value is outside its supported range: \(name)"
        }
    }
}

/// Range-gated local-mean guidance for the tone-expansion gain.
///
/// The expansion curve's log-slope exceeds 1 in highlights, so a per-pixel
/// gain multiplies any small fluctuation (sensor grain, codec blocking,
/// 8-bit quantization steps) by that slope. Guidance evaluates the gain at a
/// bilateral mean of the luma signal within `radius` and applies it to the
/// pixel, which keeps sub-`tolerance` fluctuations at their source contrast.
/// Fluctuations larger than `tolerance` (signal units, 0...1) are treated as
/// edges and keep the per-pixel gain.
public struct HDRGainGuidance: Equatable, Sendable, Codable {
    public static let maximumRadius = 4
    public static let off = HDRGainGuidance(radius: 0, tolerance: 0)
    /// Opt-in setting chosen by the Tune-only robustness study
    /// (robustness-study-v2): it cuts the flat-highlight amplification of
    /// injected grain, banding and codec noise from ~3-4x to ~1.1-1.3x of the
    /// unexpanded baseline for ~6% of V4's highlight-error benefit. It is not
    /// part of any calibrated preset until a V4 run adopts it.
    public static let noiseGatedCandidate = HDRGainGuidance(radius: 2, tolerance: 0.12)

    /// Command-line names: `off` and `noise-gated`.
    public init?(cliName: String) {
        switch cliName {
        case "off": self = .off
        case "noise-gated": self = .noiseGatedCandidate
        default: return nil
        }
    }

    public let radius: Int
    public let tolerance: Float
    /// Texture-adaptive gate (experimental, off when `textureHigh <= textureLow`).
    /// Per pixel, the gate tolerance falls from `tolerance` to
    /// `minimumTolerance` as the window's local luma standard deviation rises
    /// from `textureLow` to `textureHigh` (signal units). Flat regions, where
    /// banding steps and codec blocks live, keep the wide gate; textured
    /// regions get a narrow one and keep most of their per-pixel expansion.
    public let textureLow: Float
    public let textureHigh: Float
    public let minimumTolerance: Float

    public init(radius: Int, tolerance: Float, textureLow: Float = 0, textureHigh: Float = 0, minimumTolerance: Float = 0) {
        self.radius = min(max(radius, 0), Self.maximumRadius)
        self.tolerance = radius > 0 ? max(tolerance, 1e-4) : 0
        let adaptive = radius > 0 && textureHigh > textureLow && textureLow >= 0
        self.textureLow = adaptive ? textureLow : 0
        self.textureHigh = adaptive ? textureHigh : 0
        self.minimumTolerance = adaptive ? min(max(minimumTolerance, 1e-4), self.tolerance) : 0
    }

    public var isEnabled: Bool { radius > 0 }
    public var isTextureAdaptive: Bool { textureHigh > textureLow }

    private enum CodingKeys: String, CodingKey { case radius, tolerance, textureLow, textureHigh, minimumTolerance }

    /// Decoding goes through the clamping initializer, so a stored radius
    /// outside 0...maximumRadius or a non-positive tolerance cannot reach
    /// the shader parameters.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            radius: try container.decode(Int.self, forKey: .radius),
            tolerance: try container.decode(Float.self, forKey: .tolerance),
            textureLow: try container.decodeIfPresent(Float.self, forKey: .textureLow) ?? 0,
            textureHigh: try container.decodeIfPresent(Float.self, forKey: .textureHigh) ?? 0,
            minimumTolerance: try container.decodeIfPresent(Float.self, forKey: .minimumTolerance) ?? 0
        )
    }

    /// Non-adaptive guidance encodes exactly as before (radius, tolerance).
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(radius, forKey: .radius)
        try container.encode(tolerance, forKey: .tolerance)
        if isTextureAdaptive {
            try container.encode(textureLow, forKey: .textureLow)
            try container.encode(textureHigh, forKey: .textureHigh)
            try container.encode(minimumTolerance, forKey: .minimumTolerance)
        }
    }
}

/// Parameters shared by all tone-mapping presets. Changing this value does
/// not recreate Metal libraries or pipeline states.
public struct HDRConfiguration: Sendable, Equatable {
    public var paperWhiteNits: Float
    public var peakNits: Float

    /// 0...1. Controls how much of the configured headroom is used by the
    /// upper part of the SDR signal. It is not a brightness multiplier.
    public var highlightStrength: Float

    /// 0...1. Moves the shoulder transition earlier and makes the highlight
    /// expansion steeper while keeping shadows anchored.
    public var contrastStrength: Float

    /// 0...1. Reduces chroma as luminance gain grows and when a channel would
    /// exceed the configured output range.
    public var saturationCompensation: Float

    /// 0...1. Limits expansion and chroma changes in the shadow region.
    public var shadowProtection: Float

    /// 0...1. Controls the default asynchronous causal luminance estimator.
    /// Explicit estimates remain available for offline parity and controlled
    /// scene-boundary updates.
    public var temporalStability: Float

    public var outputMode: HDROutputMode
    public var toneCurveRevision: HDRToneCurveRevision
    /// Explicit strategy for the causal scene histogram. The calibrated V4
    /// production preset uses `linear64`; other strategies are diagnostic
    /// candidates unless a caller explicitly selects them.
    public var sceneHistogramStrategy: HDRSceneHistogramStrategy

    /// Spatial reconstruction for 4:2:0 chroma planes. This is independent of
    /// luma normalization, tone expansion, temporal adaptation, and the scene
    /// histogram estimator.
    public var chromaReconstructionMode: HDRChromaReconstructionMode

    /// Content/mastering-domain linear headroom. In EDR mode, 1.0 is diffuse
    /// SDR reference white and this value is the largest content signal the
    /// core may emit. Physical display headroom is presentation state and must
    /// not be written into this configuration.
    public var masteringHeadroom: Float

    /// Content ceiling used by the EDR output contract. A preset may describe
    /// a mastering peak above its requested EDR headroom; EDR output is
    /// bounded by the smaller value. PQ output retains the configured peak.
    public var effectiveOutputHeadroom: Float {
        let peakRatio = peakNits / paperWhiteNits
        return outputMode == .edr ? min(peakRatio, masteringHeadroom) : peakRatio
    }

    public var effectivePeakNits: Float {
        paperWhiteNits * effectiveOutputHeadroom
    }

    /// Source-compatible alias retained for clients built against V1/V2.
    /// Despite its legacy name this is content/mastering headroom, never the
    /// current NSScreen EDR value.
    @available(*, deprecated, renamed: "masteringHeadroom")
    public var displayHeadroom: Float {
        get { masteringHeadroom }
        set { masteringHeadroom = newValue }
    }

    public var inputFallbackPolicy: HDRInputFallbackPolicy

    /// Versioned convention for linearizing BT.709-tagged SDR input. All
    /// presets keep the historical inverse-OETF convention; BT.1886 is an
    /// explicit opt-in that changes output and therefore needs its own
    /// calibration before any preset may adopt it.
    public var sdrTransferInterpretation: HDRSDRTransferInterpretation

    /// Noise-gated gain guidance. `.off` (every preset) keeps the per-pixel
    /// gain and bit-identical output; enabling it evaluates the tone gain at
    /// a range-gated local mean so grain, compression blocks and banding are
    /// not stretched by the expansion curve's slope.
    public var gainGuidance: HDRGainGuidance

    /// Skin highlight protection, 0...1. 0 (every preset) leaves output
    /// unchanged. Above 0, skin-like pixels (pale pink to cream yellow) that
    /// belong to a broad bright region, and highlights surrounded by equally
    /// bright skin (toon nose highlights), whose expanded luminance exceeds
    /// `skinHighlightCeiling` × paper white are compressed (slope easing from
    /// 1 to 0.02, order kept, settling just under 1.1× paper white), so large
    /// bright diffuse skin (toon-shaded CG and anime such as MMD renders) stays
    /// at about SDR white instead of being pushed into specular-highlight
    /// brightness. The ceiling sits below paper white because displays with
    /// little EDR headroom (about 2× on a MacBook Air, less at high
    /// brightness) squeeze everything above SDR white into a narrow range and
    /// desaturate it at the top, so skin even 1.3× paper white reads as white.
    /// Small speculars (eye highlights, glints), neutral white, cool and
    /// strongly saturated highlights keep their expansion.
    public var skinHighlightProtection: Float
    public static let skinHighlightCeiling: Float = 0.9
    /// Lower ceiling for the YouTube HLG-derived decodes. They render skin
    /// about 1.5x more saturated (chroma 0.8 against 0.5 on MMD skin), and
    /// saturated bright colour reads brighter than its luminance.
    public static let youtubeSkinHighlightCeiling: Float = 0.65

    /// The skin highlight ceiling for an effective (interpreted) SDR decode.
    public static func skinHighlightCeiling(for decode: HDRTransferFunction) -> Float {
        switch decode {
        case .youtubeHLGInverse, .youtubeHLGInverseLuminanceGain: return youtubeSkinHighlightCeiling
        default: return skinHighlightCeiling
        }
    }

    /// Area-aware highlights, 0...1. 0 (every preset) leaves output unchanged.
    /// Above 0, bright pixels that belong to a broad bright surface (sky, a
    /// white wall, a lit stage floor) keep only part of the expansion the tone
    /// curve adds above the bright knee: at 1, a quarter of it. Small bright areas (lamps, glints,
    /// reflections) keep all of it. "Broad" comes from a low-resolution
    /// bright-area mask of the frame (`HDRReference.highlightAreaMask`); a
    /// region about 5% of the frame height or wider counts. Shadows and
    /// midtones are untouched and no pixel falls below its SDR luminance.
    /// The contrast between lights and the surfaces around them is what reads
    /// as HDR, most of all on displays with little EDR headroom.
    public var highlightAreaAwareness: Float
    /// Midtone scale for HDRWindow, off in every preset. When on, the
    /// output level is multiplied every frame by
    /// g = min(S(128/255) / E128, 1), E128 being the luminance a neutral
    /// code-128 pixel gets with this frame's statistics, so mid grey comes out
    /// at its SDR luminance and only what lies above it expands
    /// (`HDRReference.sdrMidtoneScale`). Off leaves output unchanged.
    public var sdrMidtoneAnchor: Bool
    /// Broad bright surfaces held at SDR, 0...1, for HDRWindow; 0 (every
    /// preset) leaves output unchanged. Above 0, a pixel inside a broad bright
    /// surface of the display-referred mask (`HDRReference.broadSurfaceMask`,
    /// built from the input codes' sRGB luminance S) is pulled from its
    /// on-screen luminance E towards S: E' = E - w * max(E - S, 0), with
    /// w = broadSurfaceSDR * smoothstep(0.30, 0.70, mask). It is applied after
    /// the output level and skin protection. A pixel is never made brighter,
    /// nor darker than S.
    public var broadSurfaceSDR: Float
    /// Perceptual HDR impact, 0...1. 0 (every calibration preset) leaves output
    /// bit-identical. Above 0, enhances perceived HDR contrast and colour for
    /// playback: deepens lifted SDR shadows without black crush, drives
    /// non-skin emissive highlights by max-RGB so saturated reds/blues/neons
    /// enter the highlight shoulder, boosts small-area specular cores while
    /// holding broad surfaces down, and expands highlight colour into Display P3.
    public var perceptualImpact: Float
    /// Highlight recovery, 0...1. DRAFT, NOT YET COMPILED. 0 (every preset)
    /// leaves output bit-identical. Above 0, clipped SDR highlights get the
    /// colour of the light back from nearby unclipped pixels (an orange lamp
    /// stays orange) and fully clipped lights get a peak inside them, added
    /// as stops into the headroom below the output peak; unclipped pixels are
    /// untouched and nothing gets darker. 1 is the reference
    /// (tools/highlight-recovery/hr_core.py, docs/HIGHLIGHT_RECOVERY_DESIGN.md);
    /// between 0 and 1 the change is scaled in stops. GPU only: `HDRReference`
    /// does not mirror it, so CPU/GPU parity checks hold only at 0.
    public var highlightRecovery: Float
    /// Dequantise 8-bit NV12 luma before expansion, 0...1. 0 (every preset)
    /// leaves output bit-identical. Above 0, each luma sample moves toward
    /// the mean of its 5x5 neighbours that lie within 1.5 stored codes, by at
    /// most half a code, so flat 8-bit steps become smooth gradients before
    /// the shoulder magnifies them. Edges and texture are left alone. P010
    /// and BGRA inputs are not affected. GPU only: `HDRReference` does not
    /// mirror it, so CPU/GPU parity checks hold only at 0.
    public var sdrDequantizeStrength: Float
    /// Deblock 8-bit NV12 luma before expansion, 0...1. 0 (every preset)
    /// leaves output bit-identical. Above 0, a pixel inside a flat area
    /// (aligned groups whose codes span at most `sdrDeblockRangeCodes`) moves
    /// toward the bilinear interpolation of the surrounding group means, at
    /// group sizes up to `sdrDeblockMaxLevel`, by at most
    /// `sdrDeblockClampCodes`. VP9 block plateaus become smooth gradients;
    /// edges and texture are left alone. Where it acts, dequantize is skipped.
    /// Groups follow the decoded frame's own grid. NV12 only. GPU only:
    /// `HDRReference` does not mirror it. Reference: tools/deblock-reference.
    public var sdrDeblockStrength: Float
    /// Largest group size the deblock interpolates at: 0 (the cell's
    /// estimated block size, 8/16/32), 64 or 128.
    public var sdrDeblockMaxLevel: Int
    /// Flatness threshold of a group quad, in 8-bit codes (0.5...2). 1 keeps
    /// 2-code edges.
    public var sdrDeblockRangeCodes: Float
    /// Largest move of a pixel, in 8-bit codes (0.25...2).
    public var sdrDeblockClampCodes: Float
    /// Flatness test: false = the design's union range; true = each group
    /// flat and neighbouring means within `sdrDeblockRangeCodes`, so a steady
    /// slope of several codes still counts.
    public var sdrDeblockGradientGate: Bool
    /// The temporal deblock (tools/deblock-reference/motion.py, round 4):
    /// statistics carried across frames with motion, cut resets and a held
    /// smooth value. Needs `sdrDeblockMaxLevel` 64 or 128; the gate is its own.
    public var sdrDeblockTemporal: Bool
    /// Columns of the runtime scene-statistics grid (rows are 9/16 of it).
    /// 16 (every preset) keeps the production 16x9 estimator bit-identical.
    /// 32, 64, 128 or 256 use a denser point grid of the same layout, read in
    /// one pass with per-threadgroup histograms, so p90/p99 and the mean no
    /// longer hinge on one or two pixels. The histogram is normalised by its
    /// sample count, so the CPU decoding is unchanged. Changes scene
    /// statistics and therefore output: recalibrate before relying on it.
    /// The CPU mirror `HDRSceneStatistics(productionLinearSamples:)` still
    /// describes the 16x9 grid, so spatially independent evaluation with
    /// caller-supplied statistics does not see this setting.
    public var sceneStatisticsGridWidth: Int
    /// Film chroma expansion, 1...2. 1 (every preset) leaves colour unchanged.
    /// Above 1, colour moves away from neutral at constant luminance in linear
    /// BT.2020: weak colour by this factor, stronger colour by less, and colour
    /// on the BT.2020 gamut edge not at all (`HDRReference.expandChroma`).
    /// Skin-like signals (`skinHighlightWeight`) are held back. It applies
    /// only with the film decode (`effectiveChromaExpansion(for:)`). Graded film
    /// masters are 1.45-1.95x as colourful as their decoded SDR
    /// (`dataset/analysis/measure_cinema_saturation.py`, Tune only).
    public var chromaExpansion: Float

    /// The chroma expansion in effect for a resolved decode. It belongs to the
    /// film decode (`bt709ShadowToe`), so sRGB, gamma and linear inputs (still
    /// images among them) and every other decode keep colour unchanged even
    /// when the setting is above 1.
    public func effectiveChromaExpansion(for decode: HDRTransferFunction) -> Float {
        decode == .bt709ShadowToe ? chromaExpansion : 1
    }

    /// Output level for the YouTube HLG-derived decodes, 1...16. 1 (every
    /// preset except `calibratedV6YouTube` and `calibratedV7YouTube`) leaves
    /// output unchanged.
    ///
    /// Those decodes return light relative to the HLG peak: SDR white is the
    /// 1000-nit peak and HLG reference white (203 nits) lands near 0.2. Shown
    /// as EDR, where 1.0 is SDR white, the whole picture sits about 5x below
    /// the HDR rendition, and only the tone curve's highlight expansion rises
    /// above SDR white. Above 1 the curve's output is multiplied by this
    /// level, so 1000/203 puts HLG reference white at SDR white as BT.2100
    /// and BT.2408 place it. The tone curve, the area-aware reduction and the
    /// saturation compensation work before the level, in the preset's own
    /// units; skin protection works after it, in on-screen units, so its
    /// ceiling keeps meaning "this far above SDR white". The output ceiling
    /// and the presentation's mastering headroom scale with the level
    /// (`effectiveOutputCeiling(for:)`).
    public var youtubeOutputLevel: Float

    /// The output level in effect for a resolved decode: `youtubeOutputLevel`
    /// for the YouTube HLG-derived decodes, 1 for every other decode.
    public func effectiveOutputLevel(for decode: HDRTransferFunction) -> Float {
        switch decode {
        case .youtubeHLGInverse, .youtubeHLGInverseLuminanceGain: return youtubeOutputLevel
        default: return 1
        }
    }

    /// The largest EDR value the core emits for a resolved decode, and the
    /// mastering headroom the presentation maps onto the display:
    /// `effectiveOutputHeadroom` times the output level.
    public func effectiveOutputCeiling(for decode: HDRTransferFunction) -> Float {
        effectiveOutputHeadroom * effectiveOutputLevel(for: decode)
    }

    /// YouTube decode trim, luminance part, 0...1. 0 (every preset except
    /// `calibratedV7YouTube`) leaves output unchanged.
    ///
    /// The `youtube-hlg-v2` decode uses one curve for neutral and coloured
    /// pixels. Against the HDR rendition of the same upload its neutral
    /// shadows come out 1.2-1.7x too bright and its midtones about 10% too
    /// dark, and strongly saturated stage light errs the other way. The trim
    /// multiplies decoded luminance by exp2(strength x L), where L is read
    /// from a 13x3 grid over the pixel's code luma and saturation
    /// (`HDRColorMath.youtubeTrimLuminanceGrid`, fitted on Tune uploads by
    /// `dataset/analysis/fit_youtube_trim.py`). L is never above 0, so the
    /// trimmed luminance never exceeds the decoded one and no ceiling moves;
    /// the output level absorbs the constant.
    ///
    /// It is applied right after the decode, before the tone curve, and every
    /// kernel that linearizes (temporal estimate, bright-area mask) sees it.
    public var youtubeToneTrim: Float

    /// YouTube decode trim, chroma part, 0...1. 0 (every preset except
    /// `calibratedV7YouTube`) leaves output unchanged. Colour moves toward or
    /// away from neutral at constant luminance by exp2(strength x C), C from
    /// `HDRColorMath.youtubeTrimChromaGrid`; the decode renders weak colour
    /// (skin) about 20% too colourful. No channel goes below 0.
    public var youtubeChromaTrim: Float

    /// The table both trim strengths read. `.grid` (every preset except
    /// `experimentalYouTubeLUT`) is youtube-hlg-trim-v1; `.lut` is
    /// youtube-hlg-lut-v1, a 17^3 table over the pixel's R'G'B' codes fitted
    /// the same way (`dataset/analysis/fit_youtube_lut.py`). Its luminance
    /// part never brightens either. It changes nothing while both strengths
    /// are 0.
    public var youtubeTrimTable: HDRYouTubeTrimTable = .grid

    /// The decode trim's effect on the brightest output, 0 < scale <= 1,
    /// read only by the presentation (`effectivePresentationPeak(for:)`).
    /// The core's ceiling, level x headroom, is unchanged. The grid presets
    /// reach within 2% of that ceiling and keep 1. The LUT darkens bright
    /// colours by different amounts, so a LUT preset's real peak sits well
    /// below it; its scale is the measured peak over the ceiling, rounded up.
    /// `TrimTestSupport.observedPeak` (HDRCoreTests) sweeps the codes for the
    /// measured peak; `YouTubeV9PresetTests` and `YouTubeV10PresetTests`
    /// check each preset's scale against it.
    public var youtubePeakScale: Float = 1

    /// The trim in effect for a resolved decode: the two strengths for
    /// `youtubeHLGInverseLuminanceGain`, the decode the grids were fitted
    /// against, and 0 for every other decode.
    public func effectiveYouTubeTrim(for decode: HDRTransferFunction) -> (tone: Float, chroma: Float) {
        decode == .youtubeHLGInverseLuminanceGain ? (youtubeToneTrim, youtubeChromaTrim) : (0, 0)
    }

    /// `youtubePeakScale` while the tone trim is in effect for a resolved
    /// decode, 1 otherwise (other decodes, the SDR fallback).
    public func effectivePeakScale(for decode: HDRTransferFunction) -> Float {
        effectiveYouTubeTrim(for: decode).tone > 0 ? youtubePeakScale : 1
    }

    /// The brightest value the core really emits for a resolved decode: the
    /// mastering headroom the presentation maps onto the display.
    public func effectivePresentationPeak(for decode: HDRTransferFunction) -> Float {
        effectiveOutputCeiling(for: decode) * effectivePeakScale(for: decode)
    }
    /// Rows of the bright-area mask; one cell is about 1.5% of the frame
    /// height. Twin: kHighlightAreaMaskRows (SDRToHDR.metal, HDRProcessor).
    public static let highlightAreaMaskRows = 68
    /// The mask counts a pixel as bright between these fractions of the way
    /// from the curve's shoulder start to 1; the lower one is also the knee
    /// above which expansion is reduced. Twins: kHighlightAreaBrightLow/High.
    public static let highlightAreaBrightLow: Float = 0.25
    public static let highlightAreaBrightHigh: Float = 0.60
    /// Mask values over which a region goes from small to broad.
    /// Twins: kHighlightAreaBroadLow/High.
    public static let highlightAreaBroadLow: Float = 0.30
    public static let highlightAreaBroadHigh: Float = 0.70
    /// Share of the expansion above the knee removed from a fully broad pixel
    /// at awareness 1. Twin: kHighlightAreaMaximumReduction.
    public static let highlightAreaMaximumReduction: Float = 0.75
    /// The broad-surface mask counts a point as bright between these SDR
    /// luminances (spec step 0.4, table v2: the window that keeps uniform
    /// surfaces in order for v5-v7 with the midtone scale).
    /// Twins: kBroadSurfaceBrightLow/High.
    public static let broadSurfaceBrightLow: Float = 0.15
    public static let broadSurfaceBrightHigh: Float = 0.60

    /// Development-only V6 structural controls. They are ignored by every
    /// revision except `sceneRelativeV6Candidate`, so calibrated V4 retains
    /// its exact production arithmetic and output.
    public var developmentLowMidFadePosition: Float
    public var developmentLowMidStrength: Float

    /// Development-only V6.2 scene-adaptive expansion controls. They are
    /// ignored by every revision except `sceneAdaptiveV62Candidate`; the
    /// production V4 branch never reads them.
    public var developmentExpansionController: HDRV62ExpansionController
    public var developmentExpansionMinimumBudget: Float
    public var developmentExpansionHighlightLow: Float
    public var developmentExpansionHighlightHigh: Float
    public var developmentExpansionRangeLow: Float
    public var developmentExpansionRangeHigh: Float
    public var developmentExpansionMidtoneLow: Float
    public var developmentExpansionMidtoneHigh: Float
    public var developmentExpansionCombinedHighlightWeight: Float
    public var developmentExpansionCombinedRangeWeight: Float
    public var developmentExpansionCombinedMidtoneWeight: Float

    public init(
        paperWhiteNits: Float = 203,
        peakNits: Float = 1_000,
        highlightStrength: Float = 0.55,
        contrastStrength: Float = 0.50,
        saturationCompensation: Float = 0.55,
        shadowProtection: Float = 0.85,
        temporalStability: Float = 0.90,
        outputMode: HDROutputMode = .edr,
        displayHeadroom: Float = 4.0,
        toneCurveRevision: HDRToneCurveRevision = .legacyV2,
        sceneHistogramStrategy: HDRSceneHistogramStrategy = .production,
        chromaReconstructionMode: HDRChromaReconstructionMode = .nearest,
        inputFallbackPolicy: HDRInputFallbackPolicy = .bt709VideoRange,
        sdrTransferInterpretation: HDRSDRTransferInterpretation = .default,
        gainGuidance: HDRGainGuidance = .off,
        skinHighlightProtection: Float = 0,
        highlightAreaAwareness: Float = 0,
        sdrMidtoneAnchor: Bool = false,
        broadSurfaceSDR: Float = 0,
        perceptualImpact: Float = 0,
        highlightRecovery: Float = 0,
        chromaExpansion: Float = 1,
        youtubeOutputLevel: Float = 1,
        youtubeToneTrim: Float = 0,
        youtubeChromaTrim: Float = 0,
        developmentLowMidFadePosition: Float = 0.55,
        developmentLowMidStrength: Float = 0.08,
        developmentExpansionController: HDRV62ExpansionController = .compactCombined,
        developmentExpansionMinimumBudget: Float = 0.35,
        developmentExpansionHighlightLow: Float = 0.05,
        developmentExpansionHighlightHigh: Float = 0.35,
        developmentExpansionRangeLow: Float = 1.0,
        developmentExpansionRangeHigh: Float = 3.5,
        developmentExpansionMidtoneLow: Float = 0.15,
        developmentExpansionMidtoneHigh: Float = 0.55,
        developmentExpansionCombinedHighlightWeight: Float = 0.40,
        developmentExpansionCombinedRangeWeight: Float = 0.35,
        developmentExpansionCombinedMidtoneWeight: Float = 0.25,
        sdrDequantizeStrength: Float = 0,
        sceneStatisticsGridWidth: Int = 16,
        sdrDeblockStrength: Float = 0,
        sdrDeblockMaxLevel: Int = 128,
        sdrDeblockRangeCodes: Float = 1,
        sdrDeblockClampCodes: Float = 1,
        sdrDeblockGradientGate: Bool = true,
        sdrDeblockTemporal: Bool = false
    ) {
        self.paperWhiteNits = paperWhiteNits
        self.peakNits = peakNits
        self.highlightStrength = highlightStrength
        self.contrastStrength = contrastStrength
        self.saturationCompensation = saturationCompensation
        self.shadowProtection = shadowProtection
        self.temporalStability = temporalStability
        self.outputMode = outputMode
        self.masteringHeadroom = displayHeadroom
        self.toneCurveRevision = toneCurveRevision
        self.sceneHistogramStrategy = sceneHistogramStrategy
        self.chromaReconstructionMode = chromaReconstructionMode
        self.inputFallbackPolicy = inputFallbackPolicy
        self.sdrTransferInterpretation = sdrTransferInterpretation
        self.gainGuidance = gainGuidance
        self.skinHighlightProtection = skinHighlightProtection
        self.highlightAreaAwareness = highlightAreaAwareness
        self.sdrMidtoneAnchor = sdrMidtoneAnchor
        self.broadSurfaceSDR = broadSurfaceSDR
        self.perceptualImpact = perceptualImpact
        self.highlightRecovery = highlightRecovery
        self.chromaExpansion = chromaExpansion
        self.youtubeOutputLevel = youtubeOutputLevel
        self.youtubeToneTrim = youtubeToneTrim
        self.youtubeChromaTrim = youtubeChromaTrim
        self.developmentLowMidFadePosition = developmentLowMidFadePosition
        self.developmentLowMidStrength = developmentLowMidStrength
        self.developmentExpansionController = developmentExpansionController
        self.developmentExpansionMinimumBudget = developmentExpansionMinimumBudget
        self.developmentExpansionHighlightLow = developmentExpansionHighlightLow
        self.developmentExpansionHighlightHigh = developmentExpansionHighlightHigh
        self.developmentExpansionRangeLow = developmentExpansionRangeLow
        self.developmentExpansionRangeHigh = developmentExpansionRangeHigh
        self.developmentExpansionMidtoneLow = developmentExpansionMidtoneLow
        self.developmentExpansionMidtoneHigh = developmentExpansionMidtoneHigh
        self.developmentExpansionCombinedHighlightWeight = developmentExpansionCombinedHighlightWeight
        self.developmentExpansionCombinedRangeWeight = developmentExpansionCombinedRangeWeight
        self.developmentExpansionCombinedMidtoneWeight = developmentExpansionCombinedMidtoneWeight
        self.sdrDequantizeStrength = sdrDequantizeStrength
        self.sceneStatisticsGridWidth = sceneStatisticsGridWidth
        self.sdrDeblockStrength = sdrDeblockStrength
        self.sdrDeblockMaxLevel = sdrDeblockMaxLevel
        self.sdrDeblockRangeCodes = sdrDeblockRangeCodes
        self.sdrDeblockClampCodes = sdrDeblockClampCodes
        self.sdrDeblockGradientGate = sdrDeblockGradientGate
        self.sdrDeblockTemporal = sdrDeblockTemporal
    }

    public static let natural = HDRConfiguration(
        paperWhiteNits: 203,
        peakNits: 600,
        highlightStrength: 0.34,
        contrastStrength: 0.38,
        saturationCompensation: 0.62,
        shadowProtection: 0.90,
        temporalStability: 0.92,
        outputMode: .edr,
        displayHeadroom: 3.0
    )

    public static let hdr = HDRConfiguration(
        paperWhiteNits: 203,
        peakNits: 1_000,
        highlightStrength: 0.55,
        contrastStrength: 0.50,
        saturationCompensation: 0.55,
        shadowProtection: 0.85,
        temporalStability: 0.90,
        outputMode: .edr,
        displayHeadroom: 4.0
    )

    public static let vivid = HDRConfiguration(
        paperWhiteNits: 203,
        peakNits: 1_500,
        highlightStrength: 0.70,
        contrastStrength: 0.64,
        saturationCompensation: 0.42,
        shadowProtection: 0.78,
        temporalStability: 0.88,
        outputMode: .edr,
        displayHeadroom: 7.0
    )

    /// Offline-calibrated V1 preset retained for historical A/B comparison.
    /// Its headroom is mastering intent, not display capability.
    public static let calibratedV1 = HDRConfiguration(
        paperWhiteNits: 203,
        peakNits: 1_000,
        highlightStrength: 0.7680667,
        contrastStrength: 0.72261286,
        saturationCompensation: 0.26359826,
        shadowProtection: 0.94007397,
        temporalStability: 0.8719273,
        outputMode: .edr,
        displayHeadroom: 4.9261084
    )

    /// Historical video-level calibrated V2 preset retained for A/B comparison
    /// and reproduction. Runtime display mapping is a separate presentation
    /// operation and never mutates this signal curve.
    public static let calibratedV2 = HDRConfiguration(
        paperWhiteNits: 222.02173,
        peakNits: 1_080.554,
        highlightStrength: 0.5913241,
        contrastStrength: 0.81415236,
        saturationCompensation: 0.22561,
        shadowProtection: 0.86211497,
        temporalStability: 0.85478514,
        outputMode: .edr,
        displayHeadroom: 4.8668838
    )

    /// Rejected V3 experiment candidate retained for reproducible A/B and
    /// runtime measurements. It is intentionally not named `calibratedV3` and
    /// must not replace the promoted calibratedV4 preset.
    public static let calibratedV3Candidate = HDRConfiguration(
        paperWhiteNits: 235,
        peakNits: 1_203.3646,
        highlightStrength: 0.55232275,
        contrastStrength: 0.8612941,
        saturationCompensation: 0.27276167,
        shadowProtection: 0.46563143,
        temporalStability: 0.65599275,
        outputMode: .edr,
        displayHeadroom: 5.1207004,
        toneCurveRevision: .shadowProtectedV3
    )

    /// Production HDR preset promoted from the successfully validated V4
    /// candidate. Its headroom is mastering intent, not display capability.
    public static let calibratedV4 = HDRConfiguration(
        paperWhiteNits: 190,
        peakNits: 1008.6863,
        highlightStrength: 0.6208221,
        contrastStrength: 0.90542316,
        saturationCompensation: 0.43140942,
        shadowProtection: 0.4755874,
        temporalStability: 0.7308984,
        outputMode: .edr,
        displayHeadroom: 5.308875,
        toneCurveRevision: .sceneRelativeV4,
        sceneHistogramStrategy: .production
    )

    /// Production preset promoted from the open-content v2 calibration
    /// (`local_020`, `results/open-content-v2/frozen-v2/`, verdict
    /// PROMOTE_CALIBRATED_V4). It improved the objective over V2 by 33.7% on
    /// Tune, 27.3% on Validation and 23.1% on the one-shot Virgin Frozen
    /// holdout (gate 5%). The declared YouTube-HLG reconstruction used for
    /// broadcast pairs during that calibration is a separate input policy and
    /// is not part of this preset.
    public static let calibratedV5 = HDRConfiguration(
        paperWhiteNits: 203.30556,
        peakNits: 1_408.8245,
        highlightStrength: 0.86,
        contrastStrength: 0.8019736,
        saturationCompensation: 0.4161492,
        shadowProtection: 0.7381159,
        temporalStability: 0.48427606,
        outputMode: .edr,
        displayHeadroom: 6.9295917,
        toneCurveRevision: .sceneRelativeV4,
        sceneHistogramStrategy: .production
    )

    /// Preset for SDR that YouTube derived from an HLG upload, played with the
    /// YouTube decode (`youtube-hlg-v2`). Selected by `HDRCalibrate
    /// preset-study` on 4K K-Choreo uploads (`docs/KCHOREO_4K_PRESET_REPORT.md`,
    /// `results/kchoreo-4k/`), split by upload, against v5 under the same
    /// decode, at EDR 1.0 = 203.3 nits:
    /// - output level 4.26 puts HLG reference white near SDR white (0.87);
    ///   v5 leaves it near 0.2 and lifts only highlights;
    /// - the curve adds almost nothing: its largest value before the level is
    ///   1.178 (luminance 1 at the temporal factor's 1.06 bound), so mastering
    ///   headroom is that value and the on-screen peak is about 5x SDR white,
    ///   as the HLG renditions' 1000-nit peak;
    /// - paper white is v5's; in EDR playback it acts only through
    ///   peak / paper white.
    /// It belongs to the YouTube decodes. With any other decode the level does
    /// not apply and this curve is nearly flat, so the player uses
    /// `calibratedV5` there (`HDRPresetResolver.configuration(for:decode:)`).
    public static let calibratedV6YouTube = HDRConfiguration(
        paperWhiteNits: 203.30556,
        peakNits: 1_121.3187,
        highlightStrength: 0.03439131,
        contrastStrength: 0.29470345,
        saturationCompensation: 0.16810873,
        shadowProtection: 0.5066481,
        temporalStability: 0.81007504,
        outputMode: .edr,
        displayHeadroom: 1.177778,
        toneCurveRevision: .sceneRelativeV4,
        sceneHistogramStrategy: .production,
        youtubeOutputLevel: 4.263531
    )

    /// Successor of `calibratedV6YouTube` for the `youtube-hlg-v2` decode:
    /// the same kind of preset with the decode trim (`youtubeToneTrim`,
    /// `youtubeChromaTrim`; `HDRColorMath.youtubeTrim`) searched with the
    /// seven values, anchored on v6 (`docs/YOUTUBE_4K_V7_PRESET_REPORT.md`,
    /// `results/youtube-4k-v2/`). On 13 held-out uploads (38 windows, read
    /// once) it scores 0.112 against v6's 0.118 on the absolute yardstick and
    /// 0.116 against 0.122 on shape; 87% and 95% of the windows improve.
    /// - Almost all of the gain is the chroma trim (0.93): YouTube's SDR is
    ///   over-saturated in bright near-neutrals and under-saturated in dark
    ///   ones against the HLG rendition. The tone trim is nearly off (0.04).
    /// - Level 4.34 and a curve maximum of 1.167 put the on-screen peak at
    ///   about 5.07x SDR white, as v6 (5.02x).
    /// The trim was fitted to `youtube-hlg-v2`. Under the first YouTube decode
    /// the player uses `calibratedV6YouTube`, under any other decode
    /// `calibratedV5` (`HDRPresetResolver.configuration(for:decode:)`). The
    /// player's default stays v6.
    public static let calibratedV7YouTube = HDRConfiguration(
        paperWhiteNits: 203.30556,
        peakNits: 479.31161,
        highlightStrength: 0.10753498,
        contrastStrength: 0.71291035,
        saturationCompensation: 0.73246497,
        shadowProtection: 0.84294474,
        temporalStability: 0.6597434,
        outputMode: .edr,
        displayHeadroom: 1.1671278,
        toneCurveRevision: .sceneRelativeV4,
        sceneHistogramStrategy: .production,
        youtubeOutputLevel: 4.3437433,
        youtubeToneTrim: 0.043879293,
        youtubeChromaTrim: 0.9281699
    )

    /// Successor of `calibratedV7YouTube` for the `youtube-hlg-v2` decode:
    /// `calibratedV6YouTube` with the decode trim at tone 0.9 and chroma 1 and
    /// the level at 4.90, `grid_t090_l1150` of the tone x level search under
    /// the dark gate (`docs/YOUTUBE_4K_V8_PRESET_REPORT.md`,
    /// `results/youtube-4k-v3/`).
    /// - On 18 held-out uploads (52 windows, read once) it scores 0.082
    ///   against v6's 0.104 and v7's 0.096 on the absolute yardstick and
    ///   0.084 against 0.111 and 0.103 on shape; 94% of the windows improve
    ///   on v6.
    /// - The tone trim darkens the dark end (the luminance grid at tone 0.9).
    ///   The dark gate (`results/youtube-4k-v3/dark-gate.json`) has a limit
    ///   that no grid point reached; the master-referenced shadow gate and the
    ///   per-window regression gate did the filtering.
    /// - Level 4.90 and v6's curve maximum of 1.178 put the on-screen peak at
    ///   about 5.77x SDR white.
    /// Like v7 it belongs to `youtube-hlg-v2`
    /// (`HDRPresetResolver.configuration(for:decode:)`). The player's default
    /// stays v6.
    public static let calibratedV8YouTube: HDRConfiguration = {
        var configuration = HDRConfiguration.calibratedV6YouTube
        configuration.youtubeOutputLevel = 4.903061
        configuration.youtubeToneTrim = 0.9
        configuration.youtubeChromaTrim = 1
        return configuration
    }()

    /// Experimental, not a calibrated preset: `calibratedV6YouTube` with the
    /// decode trim at tone 0.75 and chroma 1 and the level raised by 10%
    /// (`seed_21` of the v7 search, `results/youtube-4k-v2/search.json`).
    /// - On Validation (79 windows) it scores 0.085 against v6's 0.101 on
    ///   the absolute yardstick and 0.085 against 0.105 on shape. It was not
    ///   selected by v7's search (it failed the Tune black-crush gate,
    ///   0.031% of samples against v6's 0.023%) and was never scored on Test.
    ///   In v8's search, under the new dark gate, it is `grid_t075_l1100` and
    ///   passes every gate (`docs/YOUTUBE_4K_V8_PRESET_REPORT.md`).
    /// - It darkens the dark end by up to 0.56 log2 (the luminance grid's
    ///   -0.75 at tone 0.75): shadow error falls, near-black contrast loss
    ///   and structure error rise. Judge it by eye before relying on it.
    /// - Level 4.69 and v6's curve maximum of 1.178 put the on-screen peak at
    ///   about 5.52x SDR white.
    /// Like v7 it belongs to `youtube-hlg-v2`
    /// (`HDRPresetResolver.configuration(for:decode:)`). See "A stronger
    /// candidate the gate rejected" in `docs/YOUTUBE_4K_V7_PRESET_REPORT.md`.
    public static let experimentalYouTubeToneTrim: HDRConfiguration = {
        var configuration = HDRConfiguration.calibratedV6YouTube
        configuration.youtubeOutputLevel = 4.6898847
        configuration.youtubeToneTrim = 0.75
        configuration.youtubeChromaTrim = 1
        return configuration
    }()

    /// `experimental-youtube-lut`: `calibratedV6YouTube` with the decode trim
    /// reading youtube-hlg-lut-v1 (`youtubeTrimTable = .lut`) at full
    /// strength and v6's level; its real peak is about 3.52x SDR white,
    /// 0.703 of level x headroom. Not calibrated: the searched strength and
    /// level are `calibratedV9YouTube`. Like v7 it belongs to `youtube-hlg-v2`.
    public static let experimentalYouTubeLUT: HDRConfiguration = {
        var configuration = HDRConfiguration.calibratedV6YouTube
        configuration.youtubeToneTrim = 1
        configuration.youtubeChromaTrim = 1
        configuration.youtubeTrimTable = .lut
        configuration.youtubePeakScale = 0.703
        return configuration
    }()

    /// `calibrated-v9-youtube`: `lut_t095_l1150` of the v9 static-LUT search
    /// (`results/youtube-lut-v1/selected.json`), v6's seven curve values with
    /// the decode trim reading youtube-hlg-lut-v1 at tone 0.95 and chroma 1,
    /// and level 6.8148537. The level carries exp2(0.5 x 0.95) back for the
    /// table's -0.5 log2 shift, so mid-grey sits near v8's.
    /// - Validation (32 windows of youtube-4k-v3): 0.0727 absolute, 0.0735
    ///   shape, against v8's 0.0826 / 0.0838.
    /// - v9 one-shot Test (54 windows of 18 new uploads,
    ///   `results/youtube-lut-v1/test.json`): 0.0794 / 0.0789, against v6's
    ///   0.1059 / 0.1103 and v8's 0.0847 / 0.0853.
    /// - Level x headroom is 8.03x SDR white, but the LUT darkens bright
    ///   colours, so the real peak is about 5.74x (`youtubePeakScale`).
    /// Like v7 and v8 it belongs to `youtube-hlg-v2`. See
    /// `docs/YOUTUBE_LUT_V9_PRESET_REPORT.md`.
    public static let calibratedV9YouTube: HDRConfiguration = {
        var configuration = HDRConfiguration.calibratedV6YouTube
        configuration.youtubeOutputLevel = 6.8148537
        configuration.youtubeToneTrim = 0.95
        configuration.youtubeChromaTrim = 1
        configuration.youtubeTrimTable = .lut
        configuration.youtubePeakScale = 0.715
        return configuration
    }()

    /// `calibrated-v10-youtube`: `lut-v2-offsets_t100_l1150`, the row the v10
    /// search selected (`results/youtube-lut-v2/selected.json`), chosen by the
    /// owner by eye over the rival `lut-v2-709_t100_l1150` (gate (d),
    /// 2026-11-18). v6's seven curve values with the decode trim reading
    /// youtube-hlg-lut-v2 at tone 1 and chroma 1 (`.lutV2Offsets`: the new
    /// luminance table plus two ICtCp colour offsets per knot, limited to
    /// Display P3), and level 6.933975 (v6's level x 1.15 x exp2(0.5)).
    /// - v10 one-shot Test (50 windows of 17 uploads,
    ///   `results/youtube-lut-v2/test.json`, `CANDIDATE_BEATS_V9`): 0.0669
    ///   absolute and 0.0669 shape, against v6's 0.0950 / 0.0971 and v9's
    ///   0.0694 / 0.0697.
    /// - Level x headroom is 8.17x SDR white, but the table darkens bright
    ///   colours: the real 65^3 peak is 5.377x, a yellow-white near
    ///   (1, 1, 0.75), and white itself reaches 5.17x (`youtubePeakScale`).
    /// Opt-in; the player default stays `calibrated-v6-youtube`. Like v9 it
    /// belongs to `youtube-hlg-v2`. See `docs/YOUTUBE_LUT_V10_PRESET_REPORT.md`.
    public static let calibratedV10YouTube: HDRConfiguration = {
        var configuration = HDRConfiguration.calibratedV6YouTube
        configuration.youtubeOutputLevel = 6.933975
        configuration.youtubeToneTrim = 1
        configuration.youtubeChromaTrim = 1
        configuration.youtubeTrimTable = .lutV2Offsets
        configuration.youtubePeakScale = 0.659
        return configuration
    }()

    public func validated() throws -> HDRConfiguration {
        let finiteValues: [(String, Float)] = [
            ("paperWhiteNits", paperWhiteNits),
            ("peakNits", peakNits),
            ("highlightStrength", highlightStrength),
            ("contrastStrength", contrastStrength),
            ("saturationCompensation", saturationCompensation),
            ("shadowProtection", shadowProtection),
            ("temporalStability", temporalStability),
            ("masteringHeadroom", masteringHeadroom),
            ("skinHighlightProtection", skinHighlightProtection),
            ("highlightAreaAwareness", highlightAreaAwareness),
            ("broadSurfaceSDR", broadSurfaceSDR),
            ("perceptualImpact", perceptualImpact),
            ("highlightRecovery", highlightRecovery),
            ("sdrDequantizeStrength", sdrDequantizeStrength),
            ("sdrDeblockStrength", sdrDeblockStrength),
            ("sdrDeblockMaxLevel", Float(sdrDeblockMaxLevel)),
            ("sdrDeblockRangeCodes", sdrDeblockRangeCodes),
            ("sdrDeblockClampCodes", sdrDeblockClampCodes),
            ("sdrDeblockGradientGate", sdrDeblockGradientGate ? 1 : 0),
            ("sdrDeblockTemporal", sdrDeblockTemporal ? 1 : 0),
            ("chromaExpansion", chromaExpansion),
            ("youtubeOutputLevel", youtubeOutputLevel),
            ("youtubeToneTrim", youtubeToneTrim),
            ("youtubeChromaTrim", youtubeChromaTrim),
            ("developmentLowMidFadePosition", developmentLowMidFadePosition),
            ("developmentLowMidStrength", developmentLowMidStrength),
            ("developmentExpansionMinimumBudget", developmentExpansionMinimumBudget),
            ("developmentExpansionHighlightLow", developmentExpansionHighlightLow),
            ("developmentExpansionHighlightHigh", developmentExpansionHighlightHigh),
            ("developmentExpansionRangeLow", developmentExpansionRangeLow),
            ("developmentExpansionRangeHigh", developmentExpansionRangeHigh),
            ("developmentExpansionMidtoneLow", developmentExpansionMidtoneLow),
            ("developmentExpansionMidtoneHigh", developmentExpansionMidtoneHigh),
            ("developmentExpansionCombinedHighlightWeight", developmentExpansionCombinedHighlightWeight),
            ("developmentExpansionCombinedRangeWeight", developmentExpansionCombinedRangeWeight),
            ("developmentExpansionCombinedMidtoneWeight", developmentExpansionCombinedMidtoneWeight)
        ]
        for (name, value) in finiteValues where !value.isFinite {
            throw HDRConfigurationError.nonFinite(name)
        }
        guard paperWhiteNits > 0 else {
            throw HDRConfigurationError.mustBePositive("paperWhiteNits")
        }
        guard peakNits > paperWhiteNits else {
            throw HDRConfigurationError.peakMustExceedPaperWhite
        }
        guard peakNits <= 10_000 else {
            throw HDRConfigurationError.valueOutOfRange("peakNits (maximum 10,000)")
        }
        guard paperWhiteNits <= 2_000 else {
            throw HDRConfigurationError.valueOutOfRange("paperWhiteNits (maximum 2,000)")
        }
        guard (0...1).contains(highlightStrength) else {
            throw HDRConfigurationError.valueOutOfRange("highlightStrength (0...1)")
        }
        guard (0...1).contains(contrastStrength) else {
            throw HDRConfigurationError.valueOutOfRange("contrastStrength (0...1)")
        }
        guard (0...1).contains(saturationCompensation) else {
            throw HDRConfigurationError.valueOutOfRange("saturationCompensation (0...1)")
        }
        guard (0...1).contains(shadowProtection) else {
            throw HDRConfigurationError.valueOutOfRange("shadowProtection (0...1)")
        }
        guard (0...1).contains(temporalStability) else {
            throw HDRConfigurationError.valueOutOfRange("temporalStability (0...1)")
        }
        guard (0...1).contains(skinHighlightProtection) else {
            throw HDRConfigurationError.valueOutOfRange("skinHighlightProtection (0...1)")
        }
        guard (0...1).contains(highlightAreaAwareness) else {
            throw HDRConfigurationError.valueOutOfRange("highlightAreaAwareness (0...1)")
        }
        guard (0...1).contains(broadSurfaceSDR) else {
            throw HDRConfigurationError.valueOutOfRange("broadSurfaceSDR (0...1)")
        }
        guard (0...1).contains(perceptualImpact) else {
            throw HDRConfigurationError.valueOutOfRange("perceptualImpact (0...1)")
        }
        guard (0...1).contains(highlightRecovery) else {
            throw HDRConfigurationError.valueOutOfRange("highlightRecovery (0...1)")
        }
        guard (0...1).contains(sdrDequantizeStrength) else {
            throw HDRConfigurationError.valueOutOfRange("sdrDequantizeStrength (0...1)")
        }
        guard (0...1).contains(sdrDeblockStrength) else {
            throw HDRConfigurationError.valueOutOfRange("sdrDeblockStrength (0...1)")
        }
        guard [0, 64, 128].contains(sdrDeblockMaxLevel) else {
            throw HDRConfigurationError.valueOutOfRange("sdrDeblockMaxLevel (0, 64 or 128)")
        }
        guard !sdrDeblockTemporal || sdrDeblockMaxLevel != 0 else {
            throw HDRConfigurationError.valueOutOfRange("sdrDeblockMaxLevel (64 or 128 with sdrDeblockTemporal)")
        }
        guard (0.5...2).contains(sdrDeblockRangeCodes) else {
            throw HDRConfigurationError.valueOutOfRange("sdrDeblockRangeCodes (0.5...2)")
        }
        guard (0.25...2).contains(sdrDeblockClampCodes) else {
            throw HDRConfigurationError.valueOutOfRange("sdrDeblockClampCodes (0.25...2)")
        }
        guard [16, 32, 64, 128, 256].contains(sceneStatisticsGridWidth) else {
            throw HDRConfigurationError.valueOutOfRange("sceneStatisticsGridWidth (16, 32, 64, 128 or 256)")
        }
        guard (1...2).contains(chromaExpansion) else {
            throw HDRConfigurationError.valueOutOfRange("chromaExpansion (1...2)")
        }
        guard (1...16).contains(youtubeOutputLevel) else {
            throw HDRConfigurationError.valueOutOfRange("youtubeOutputLevel (1...16)")
        }
        guard (0...1).contains(youtubeToneTrim) else {
            throw HDRConfigurationError.valueOutOfRange("youtubeToneTrim (0...1)")
        }
        guard (0...1).contains(youtubeChromaTrim) else {
            throw HDRConfigurationError.valueOutOfRange("youtubeChromaTrim (0...1)")
        }
        guard youtubePeakScale > 0, youtubePeakScale <= 1 else {
            throw HDRConfigurationError.valueOutOfRange("youtubePeakScale (0 exclusive...1)")
        }
        guard masteringHeadroom >= 1, masteringHeadroom <= 64 else {
            throw HDRConfigurationError.valueOutOfRange("masteringHeadroom (1...64)")
        }
        guard (0...1).contains(developmentLowMidFadePosition) else {
            throw HDRConfigurationError.valueOutOfRange("developmentLowMidFadePosition (0...1)")
        }
        guard (0...1).contains(developmentLowMidStrength) else {
            throw HDRConfigurationError.valueOutOfRange("developmentLowMidStrength (0...1)")
        }
        guard (0...1).contains(developmentExpansionMinimumBudget) else {
            throw HDRConfigurationError.valueOutOfRange("developmentExpansionMinimumBudget (0...1)")
        }
        guard (0...1).contains(developmentExpansionHighlightLow),
              (0...1).contains(developmentExpansionHighlightHigh),
              developmentExpansionHighlightHigh >= developmentExpansionHighlightLow else {
            throw HDRConfigurationError.valueOutOfRange("developmentExpansion highlight range")
        }
        guard developmentExpansionRangeLow.isFinite,
              developmentExpansionRangeHigh.isFinite,
              developmentExpansionRangeLow >= 0,
              developmentExpansionRangeHigh >= developmentExpansionRangeLow else {
            throw HDRConfigurationError.valueOutOfRange("developmentExpansion dynamic-range range")
        }
        guard (0...1).contains(developmentExpansionMidtoneLow),
              (0...1).contains(developmentExpansionMidtoneHigh),
              developmentExpansionMidtoneHigh >= developmentExpansionMidtoneLow else {
            throw HDRConfigurationError.valueOutOfRange("developmentExpansion midtone range")
        }
        guard developmentExpansionCombinedHighlightWeight >= 0,
              developmentExpansionCombinedRangeWeight >= 0,
              developmentExpansionCombinedMidtoneWeight >= 0,
              developmentExpansionCombinedHighlightWeight +
                developmentExpansionCombinedRangeWeight +
                developmentExpansionCombinedMidtoneWeight > 0 else {
            throw HDRConfigurationError.valueOutOfRange("developmentExpansion combined weights")
        }
        return self
    }
}
