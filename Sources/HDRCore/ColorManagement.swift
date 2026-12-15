import CoreVideo
import Foundation
import simd

public enum HDRTransferFunction: Equatable, Sendable {
    /// Inverse BT.709 camera OETF (scene-linear convention).
    case bt709
    case sRGB
    case gamma(Float)
    case linear
    /// BT.1886 display EOTF with a zero black level (pure 2.4 power law).
    /// CoreVideo has no distinct tag for it; the metadata resolver never
    /// produces this value. It is selected only by
    /// `HDRSDRTransferInterpretation.bt1886DisplayReferred` for BT.709-tagged
    /// input.
    case bt1886
    /// Inverse BT.709 OETF below code 0.10, BT.1886 (Lb = 0) above 0.70, and
    /// a smoothstep mix in between. Shadows decode exactly as the historical
    /// convention; midtones move toward what a BT.1886 reference display shows.
    /// Selected only by `HDRSDRTransferInterpretation.bt709ToeBT1886MidBlend`.
    case bt709ToeBT1886Blend
    /// Inverse BT.709 OETF times a shadow toe: 0.5 up to code 0.10, rising by
    /// smoothstep to 1 at code 0.55 and exactly the inverse OETF above.
    /// Selected only by `HDRSDRTransferInterpretation.bt709InverseOETFShadowToe`.
    case bt709ShadowToe
    /// Inverse of YouTube's automatic SDR rendition of an HLG upload: the SDR
    /// code is mapped through a fitted 17-knot SDR→HLG code curve, then
    /// decoded with the BT.2100 HLG inverse OETF and a per-channel 1.2 system
    /// gamma, normalized so SDR code 1.0 is 1.0. Selected only by
    /// `HDRSDRTransferInterpretation.youtubeHLGDerivedInverse`.
    case youtubeHLGInverse
    /// `youtubeHLGInverse` per channel, then rescaled so its luminance equals
    /// the BT.2100 luminance OOTF (Ys^1.2) while its chromaticity stays the
    /// per-channel one. Selected only by
    /// `HDRSDRTransferInterpretation.youtubeHLGDerivedInverseLuminanceGain`.
    case youtubeHLGInverseLuminanceGain

    /// Applies an SDR interpretation policy to a resolved transfer tag. Only
    /// the BT.709/BT.2020 SDR tag is ambiguous between scene-linear and
    /// display-referred decoding; sRGB, explicit gamma and linear tags are
    /// unambiguous and are never rewritten.
    public func interpreted(by policy: HDRSDRTransferInterpretation) -> HDRTransferFunction {
        switch (self, policy) {
        case (.bt709, .bt1886DisplayReferred):
            return .bt1886
        case (.bt709, .bt709ToeBT1886MidBlend):
            return .bt709ToeBT1886Blend
        case (.bt709, .bt709InverseOETFShadowToe):
            return .bt709ShadowToe
        case (.bt709, .youtubeHLGDerivedInverse):
            return .youtubeHLGInverse
        case (.bt709, .youtubeHLGDerivedInverseLuminanceGain):
            return .youtubeHLGInverseLuminanceGain
        default:
            return self
        }
    }
}

/// Versioned policy for linearizing BT.709-tagged SDR input.
///
/// The raw values are stable identifiers intended for reports, manifests and
/// calibration records. A new convention must add a new case with a new
/// identifier; an existing identifier must never change meaning.
public enum HDRSDRTransferInterpretation: String, CaseIterable, Codable, Sendable {
    /// Historical behavior: inverse BT.709 camera OETF. Every shipped and
    /// calibrated preset was produced under this convention.
    case bt709InverseOETFSceneLinear = "bt709-inverse-oetf-scene-linear-v1"

    /// Display-referred decoding through the BT.1886 reference EOTF with
    /// Lb = 0 (L = V^2.4, normalized to reference white). This reproduces the
    /// SDR picture as seen on a reference display. No calibrated preset uses
    /// it yet; selecting it requires a separate calibration rebase.
    case bt1886DisplayReferred = "bt1886-display-eotf-gamma2.4-lb0-v1"

    /// Historical inverse OETF in shadows (code < 0.10, so no new black
    /// crush), blending to the BT.1886 display EOTF by code 0.70. The blend
    /// range keeps the minimum slope at 73% of the inverse OETF's.
    case bt709ToeBT1886MidBlend = "bt709-toe-bt1886-mid-blend-0.10-0.70-v1"

    /// Source-declared policy for SDR that YouTube derived automatically from
    /// an HLG upload. The SDR→HLG code curve was fitted on the open-content-v2
    /// Tune broadcast pairs only (`dataset/analysis/youtube-hlg-curve-v1.json`).
    /// It is meant to be selected by a user who knows the source, not inferred.
    case youtubeHLGDerivedInverse = "youtube-hlg-sdr-inverse-17knot-v1"

    /// v1's curve and per-channel decode, with luminance set by the BT.2100
    /// luminance OOTF instead of the per-channel 1.2 gamma. Chosen on the
    /// Tune broadcast pairs: per-channel keeps chromaticity closer to the
    /// reference, the luminance OOTF keeps luminance closer, and this takes
    /// each from the better one.
    case youtubeHLGDerivedInverseLuminanceGain = "youtube-hlg-sdr-inverse-17knot-lumgain-v2"

    /// Inverse BT.709 OETF with a shadow toe for SDR graded on a BT.1886
    /// display (film and series masters). Measured on the open-content-v2
    /// Tune cinema pairs only (`dataset/analysis/measure_cinema_toe.py`): with
    /// levels matched at the midtones, the HDR master's shadows are about
    /// 0.45-0.58 of the inverse OETF from code 0.03 to 0.15 and reach it by
    /// about code 0.5. The toe is 0.5 below code 0.10 and smoothsteps to 1
    /// at 0.55; above that the decode is the historical one. Unlike a full
    /// BT.1886 decode it never falls below half the inverse OETF, so the
    /// deepest blacks are not crushed.
    case bt709InverseOETFShadowToe = "bt709-inverse-oetf-shadow-toe-0.50-0.10-0.55-v1"

    /// The default intentionally preserves historical output.
    public static let `default`: HDRSDRTransferInterpretation = .bt709InverseOETFSceneLinear

    /// Short command-line spelling.
    public var cliName: String {
        switch self {
        case .bt709InverseOETFSceneLinear: return "bt709-oetf"
        case .bt1886DisplayReferred: return "bt1886"
        case .bt709ToeBT1886MidBlend: return "bt709-1886-blend"
        case .bt709InverseOETFShadowToe: return "bt709-toe"
        case .youtubeHLGDerivedInverse: return "youtube-hlg"
        case .youtubeHLGDerivedInverseLuminanceGain: return "youtube-hlg-v2"
        }
    }

    public init?(cliName: String) {
        guard let match = Self.allCases.first(where: {
            $0.cliName == cliName.lowercased() || $0.rawValue == cliName
        }) else { return nil }
        self = match
    }
}

/// RGB primaries of an SDR input. Everything downstream works in BT.709
/// linear light, so non-BT.709 primaries are converted right after the
/// transfer decode. BT.601 sources (phone and screen recordings are commonly
/// tagged `smpte170m`) use SMPTE C (525-line) or EBU 3213 (625-line).
public enum HDRInputPrimaries: UInt32, Sendable {
    case bt709 = 0
    case smpteC = 1
    case ebu3213 = 2
}

public enum HDRYCbCrMatrix: String, Sendable {
    case bt709
    case bt601
    case bt2020
}

public enum HDRColorMetadataError: Error, LocalizedError, Equatable, Sendable {
    case missingMetadata
    case incompleteMetadata
    case unsupportedPrimaries
    case unsupportedTransferFunction
    case unsupportedMatrix
    case invalidGamma

    public var errorDescription: String? {
        switch self {
        case .missingMetadata:
            return "Input CVPixelBuffer has no color metadata and the fallback policy requires it"
        case .incompleteMetadata:
            return "Input CVPixelBuffer has incomplete color metadata; refusing to guess"
        case .unsupportedPrimaries:
            return "Only BT.709 or BT.601 (SMPTE C, EBU 3213) SDR RGB primaries are supported by this core"
        case .unsupportedTransferFunction:
            return "Input transfer function is not a supported SDR transfer function"
        case .unsupportedMatrix:
            return "Input YCbCr matrix is not supported"
        case .invalidGamma:
            return "Input gamma metadata is invalid"
        }
    }
}

public struct HDRInputMetadata: Equatable, Sendable {
    public let primaries: HDRInputPrimaries
    public var primariesAreBT709: Bool { primaries == .bt709 }
    public let transferFunction: HDRTransferFunction
    public let yCbCrMatrix: HDRYCbCrMatrix
    public let isFullRange: Bool
    public let metadataWasExplicit: Bool

    /// The metadata contract shared by realtime processing and offline source
    /// diagnostics. Resolves attachments without reading any pixel data.
    public static func resolve(
        pixelBuffer: CVPixelBuffer,
        fallbackPolicy: HDRInputFallbackPolicy = .bt709VideoRange
    ) throws -> HDRInputMetadata {
        try HDRColorMetadataResolver.resolve(pixelBuffer: pixelBuffer, fallbackPolicy: fallbackPolicy).metadata
    }

    public init(
        primaries: HDRInputPrimaries = .bt709,
        transferFunction: HDRTransferFunction = .bt709,
        yCbCrMatrix: HDRYCbCrMatrix = .bt709,
        isFullRange: Bool = false,
        metadataWasExplicit: Bool = false
    ) {
        self.primaries = primaries
        self.transferFunction = transferFunction
        self.yCbCrMatrix = yCbCrMatrix
        self.isFullRange = isFullRange
        self.metadataWasExplicit = metadataWasExplicit
    }
}

public enum HDRColorMath {
    /// Linear RGB in `primaries` to linear BT.709 RGB (both D65). Derived
    /// from the primaries' chromaticities; must equal the shader's
    /// kSMPTECToBT709 / kEBU3213ToBT709.
    public static func toBT709(_ primaries: HDRInputPrimaries) -> simd_float3x3? {
        switch primaries {
        case .bt709:
            return nil
        case .smpteC:
            return simd_float3x3(rows: [
                SIMD3<Float>(0.9395421, 0.0501814, 0.0102766),
                SIMD3<Float>(0.0177722, 0.9657929, 0.0164349),
                SIMD3<Float>(-0.0016216, -0.0043697, 1.0059913),
            ])
        case .ebu3213:
            return simd_float3x3(rows: [
                SIMD3<Float>(1.0440432, -0.0440432, 0),
                SIMD3<Float>(0, 1, 0),
                SIMD3<Float>(0, 0.0117934, 0.9882066),
            ])
        }
    }

    public static let bt709ToBT2020 = simd_float3x3(columns: (
        SIMD3<Float>(0.6274040, 0.0690970, 0.0163916),
        SIMD3<Float>(0.3292820, 0.9195400, 0.0880132),
        SIMD3<Float>(0.0433136, 0.0113623, 0.8955950)
    ))

    public static let bt709Luminance = SIMD3<Float>(0.2126, 0.7152, 0.0722)
    public static let bt2020Luminance = SIMD3<Float>(0.2627, 0.6780, 0.0593)

    public static func inverseBT709(_ signal: Float) -> Float {
        let value = max(signal, 0)
        return value < 0.081 ? value / 4.5 : pow((value + 0.099) / 1.099, 1 / 0.45)
    }

    public static func bt709(_ linear: Float) -> Float {
        let value = max(linear, 0)
        return value < 0.018 ? value * 4.5 : 1.099 * pow(value, 0.45) - 0.099
    }

    /// BT.1886 reference EOTF with Lb = 0, normalized so 1.0 is white.
    public static func inverseBT1886(_ signal: Float) -> Float {
        pow(max(signal, 0), 2.4)
    }

    public static let toeBlendRange: ClosedRange<Float> = 0.10...0.70

    public static func inverseBT709ToeBT1886Blend(_ signal: Float) -> Float {
        let range = toeBlendRange
        let t = min(max((signal - range.lowerBound) / (range.upperBound - range.lowerBound), 0), 1)
        let weight = t * t * (3 - 2 * t)
        return inverseBT709(signal) * (1 - weight) + inverseBT1886(signal) * weight
    }

    /// Shadow-toe ratio of `bt709ShadowToe`: depth below the lower code,
    /// smoothstep to 1 at the upper code. Must equal the Metal decode case 8.
    public static let shadowToeDepth: Float = 0.5
    public static let shadowToeRange: ClosedRange<Float> = 0.10...0.55

    public static func inverseBT709ShadowToe(_ signal: Float) -> Float {
        let range = shadowToeRange
        let t = min(max((signal - range.lowerBound) / (range.upperBound - range.lowerBound), 0), 1)
        let toe = shadowToeDepth + (1 - shadowToeDepth) * (t * t * (3 - 2 * t))
        return inverseBT709(signal) * toe
    }

    /// SDR→HLG code knots at SDR code k/16, k = 0...16 (normalized
    /// narrow-range luma codes), from `dataset/analysis/youtube-hlg-curve-v1.json`.
    public static let youtubeHLGCurveKnots: [Float] = [
        0.00000, 0.12609, 0.20355, 0.28179, 0.35523, 0.42496, 0.49100, 0.55358, 0.61006, 0.66057, 0.70648, 0.74818, 0.78920, 0.83003, 0.87738, 0.93165, 1.00000
    ]

    public static func youtubeSDRToHLGCode(_ signal: Float) -> Float {
        let knots = youtubeHLGCurveKnots
        let position = min(max(signal, 0), 1) * Float(knots.count - 1)
        let index = min(Int(position), knots.count - 2)
        let t = position - Float(index)
        return knots[index] + (knots[index + 1] - knots[index]) * t
    }

    /// BT.2100 HLG inverse OETF: signal → normalized scene light.
    public static func inverseHLGOETF(_ signal: Float) -> Float {
        let a: Float = 0.17883277
        let b: Float = 0.28466892
        let c: Float = 0.55991073
        let value = min(max(signal, 0), 1)
        return value <= 0.5 ? value * value / 3 : (exp((value - c) / a) + b) / 12
    }

    public static func inverseYouTubeHLGDerived(_ signal: Float) -> Float {
        pow(inverseHLGOETF(youtubeSDRToHLGCode(signal)), 1.2)
    }

    /// The three-channel step of `youtubeHLGInverseLuminanceGain`. `perChannel`
    /// is the per-channel decode E^1.2 (BT.709 linear). The result keeps its
    /// chromaticity and takes the luminance Y(E)^1.2 of the BT.2100 luminance
    /// OOTF. Neutral input is unchanged.
    public static func youtubeHLGLuminanceGain(_ perChannel: SIMD3<Float>) -> SIMD3<Float> {
        let current = simd_dot(perChannel, bt709Luminance)
        guard current > 0 else { return perChannel }
        let scene = SIMD3<Float>(
            pow(max(perChannel.x, 0), 1 / 1.2),
            pow(max(perChannel.y, 0), 1 / 1.2),
            pow(max(perChannel.z, 0), 1 / 1.2)
        )
        let target = pow(max(simd_dot(scene, bt709Luminance), 0), 1.2)
        return perChannel * (target / current)
    }

    // MARK: - YouTube decode trim (youtube-hlg-trim-v1, youtube-hlg-lut-v1)

    /// Grid size of the YouTube decode trim: 13 knots over code luma (k/12),
    /// 3 over saturation (0, 0.5, 1). Twins: kYouTubeTrim* (SDRToHDR.metal).
    public static let youtubeTrimLumaKnots = 13
    public static let youtubeTrimSaturationKnots = 3
    /// Below this code value the saturation denominator is fixed, so noise in
    /// dark pixels reads as near neutral, not as strong colour.
    public static let youtubeTrimSaturationFloor: Float = 0.10

    /// log2 luminance correction of the `youtube-hlg-v2` decode, never above
    /// 0. Index = lumaKnot * 3 + saturationKnot. Fitted on Tune uploads only
    /// (`dataset/analysis/youtube-hlg-trim-v1.json`, `fit_youtube_trim.py`).
    public static let youtubeTrimLuminanceGrid: [Float] = [
        -0.7500, -0.7457, -0.2140,
        -0.7500, -0.7457, -0.2140,
        -0.5366, -0.3388, -0.0001,
        -0.4042, -0.1884, -0.1774,
        -0.2512, -0.1360, -0.1958,
        -0.1417, -0.1089, -0.2335,
        -0.1272, -0.1404, -0.3594,
        -0.1124, -0.2256, -0.3690,
        -0.1514, -0.2911, -0.3848,
        -0.2126, -0.2995, -0.4991,
        -0.1881, -0.1857, -0.3213,
        -0.0967, 0.0000, -0.1267,
        0.0000, 0.0000, 0.0000
    ]

    /// log2 chroma scale of the `youtube-hlg-v2` decode, same layout and source.
    public static let youtubeTrimChromaGrid: [Float] = [
        0.5000, 0.2406, 0.2575,
        0.5000, 0.2406, 0.2575,
        0.2612, 0.1054, 0.1713,
        0.2771, 0.0895, 0.0930,
        0.3261, -0.0058, 0.1082,
        0.1081, -0.0943, 0.1085,
        -0.0057, -0.1734, 0.2270,
        -0.0351, -0.2513, 0.3868,
        -0.1694, -0.2862, 0.3377,
        -0.4944, -0.2968, 0.0774,
        -0.9807, -0.2160, 0.0437,
        -1.0000, -0.0377, 0.0303,
        -0.9516, 0.0690, 0.0135
    ]

    /// (code luma, saturation), both 0...1, of a clamped R'G'B' signal:
    /// BT.709 luma of the codes, and (max - min) / max(max, floor).
    public static func youtubeTrimCoordinates(_ signal: SIMD3<Float>) -> SIMD2<Float> {
        let s = simd_clamp(signal, .zero, SIMD3(repeating: 1))
        let high = s.max()
        return SIMD2(min(max(simd_dot(s, bt709Luminance), 0), 1), (high - s.min()) / max(high, youtubeTrimSaturationFloor))
    }

    /// (L, C) in log2 at a signal from the given table. The v2 tables are
    /// read trilinearly; their colour-step forms return C = 0 (their colour
    /// moves after the curve, `youtubeColourStep`), with L from the table they
    /// carry it in (the emitter writes the same luminance into both).
    public static func youtubeTrimCorrection(_ signal: SIMD3<Float>, table: HDRYouTubeTrimTable) -> SIMD2<Float> {
        switch table {
        case .grid:
            return youtubeTrimCorrection(signal)
        case .lut:
            return youtubeTrimLUTCorrection(signal)
        case .lutV2Chroma709:
            return youtubeTrimLUTTrilinear(youtubeTrimLUTV2Chroma709, signal)
        case .lutV2ScaleICtCp:
            return SIMD2(youtubeTrimLUTTrilinear(youtubeTrimLUTV2Scale, signal).x, 0)
        case .lutV2Offsets:
            return SIMD2(youtubeTrimLUTTrilinear(youtubeTrimLUTV2Chroma709, signal).x, 0)
        }
    }

    /// (L, C) in log2 at a signal: trilinear over youtube-hlg-lut-v1
    /// (`youtubeTrimLUT`) at the clamped R'G'B' codes. Mirrors the Metal
    /// `youtubeTrimLUTSample`.
    public static func youtubeTrimLUTCorrection(_ signal: SIMD3<Float>) -> SIMD2<Float> {
        youtubeTrimLUTTrilinear(youtubeTrimLUT, signal)
    }

    /// Trilinear lookup of a cubic table of (x, y) knots over the clamped
    /// R'G'B' codes (knot k at code k / (n - 1); index (r * n + g) * n + b).
    public static func youtubeTrimLUTTrilinear(_ table: [SIMD2<Float>], _ signal: SIMD3<Float>) -> SIMD2<Float> {
        let n = youtubeTrimLUTKnots(table)
        let p = simd_clamp(signal, .zero, SIMD3(repeating: 1)) * Float(n - 1)
        let i = SIMD3<Int>(min(Int(p.x), n - 2), min(Int(p.y), n - 2), min(Int(p.z), n - 2))
        let t = p - SIMD3<Float>(Float(i.x), Float(i.y), Float(i.z))
        func at(_ r: Int, _ g: Int, _ b: Int) -> SIMD2<Float> { table[(r * n + g) * n + b] }
        func alongB(_ r: Int, _ g: Int) -> SIMD2<Float> {
            let low = at(r, g, i.z)
            return low + (at(r, g, i.z + 1) - low) * t.z
        }
        func alongG(_ r: Int) -> SIMD2<Float> {
            let low = alongB(r, i.y)
            return low + (alongB(r, i.y + 1) - low) * t.y
        }
        let low = alongG(i.x)
        return low + (alongG(i.x + 1) - low) * t.x
    }

    /// The knot count n of a table of n^3 knots.
    private static func youtubeTrimLUTKnots(_ table: [SIMD2<Float>]) -> Int {
        let n = Int(cbrt(Double(table.count)).rounded())
        precondition(n >= 2 && n * n * n == table.count, "a youtube trim table has n^3 knots")
        return n
    }

    // MARK: - youtube-hlg-lut-v2: the colour step after the curve

    /// SDR white of the colour step, in nits: the study's convention
    /// (`PresetStudy.scoringPaperWhiteNits`), fixed, independent of the
    /// player's paper white. The record's `ictcp.sdrWhiteNits`.
    public static let youtubeColourStepWhiteNits: Float = 203.30556

    /// log2 shift the table's luminance was moved down by (it never brightens);
    /// an output level times exp2(shift x tone) restores the fitted level.
    public static func youtubeTrimLuminanceShift(for table: HDRYouTubeTrimTable) -> Float {
        switch table {
        case .grid: return 0
        case .lut: return youtubeTrimLUTLuminanceShift
        case .lutV2Chroma709, .lutV2ScaleICtCp, .lutV2Offsets: return youtubeTrimLUTV2LuminanceShift
        }
    }

    /// (dT, dP) of form (iii) at a signal: the tetrahedral blend (diagonal
    /// knots hold 0, so grey gets no colour), or, for a record fitted with
    /// the fallback, trilinear times smoothstep(0, 0.05, code saturation).
    /// Mirrors `fit_youtube_lut_v2.offsets_at`.
    public static func youtubeTrimLUTV2Offset(_ signal: SIMD3<Float>) -> SIMD2<Float> {
        if youtubeTrimLUTV2OffsetsTetrahedral {
            return youtubeTrimLUTTetrahedral(youtubeTrimLUTV2Offsets, signal)
        }
        let t = min(max(youtubeTrimCoordinates(signal).y / 0.05, 0), 1)
        return youtubeTrimLUTTrilinear(youtubeTrimLUTV2Offsets, signal) * (t * t * (3 - 2 * t))
    }

    /// Tetrahedral (Freudenthal) lookup: in each cell the corners are the
    /// base, + the axis with the largest fraction, + the two largest, and
    /// (1, 1, 1); equal fractions keep the order r, g, b. On R' = G' = B'
    /// only diagonal knots get weight.
    public static func youtubeTrimLUTTetrahedral(_ table: [SIMD2<Float>], _ signal: SIMD3<Float>) -> SIMD2<Float> {
        let n = youtubeTrimLUTKnots(table)
        let p = simd_clamp(signal, .zero, SIMD3(repeating: 1)) * Float(n - 1)
        let i = SIMD3<Int>(min(Int(p.x), n - 2), min(Int(p.y), n - 2), min(Int(p.z), n - 2))
        let f = p - SIMD3<Float>(Float(i.x), Float(i.y), Float(i.z))
        var a = 0, b = 1, c = 2
        if f[b] > f[a] { swap(&a, &b) }
        if f[c] > f[b] {
            swap(&b, &c)
            if f[b] > f[a] { swap(&a, &b) }
        }
        let stride = [n * n, n, 1]
        let base = (i.x * n + i.y) * n + i.z
        let first = base + stride[a], second = first + stride[b], top = base + n * n + n + 1
        // Split so older Swift toolchains (6.3.x on CI) type-check in time;
        // same terms, same left-to-right summation order.
        let w0: SIMD2<Float> = table[base] * (1 - f[a])
        let w1: SIMD2<Float> = table[first] * (f[a] - f[b])
        let w2: SIMD2<Float> = table[second] * (f[b] - f[c])
        let w3: SIMD2<Float> = table[top] * f[c]
        return w0 + w1 + w2 + w3
    }

    /// Linear BT.2020 -> Display P3 and back (D65 both), and Display P3
    /// luminance weights consistent with `bt2020Luminance`
    /// (`v10_joint_table.M2020_P3`, `MP3_2020`, `LP3`).
    public static let bt2020ToDisplayP3 = simd_float3x3(rows: [
        SIMD3<Float>(1.34357825, -0.282179671, -0.0613985821),
        SIMD3<Float>(-0.0652974528, 1.07578792, -0.0104904631),
        SIMD3<Float>(0.00282178726, -0.0195984945, 1.01677671)
    ])
    public static let displayP3ToBT2020 = simd_float3x3(rows: [
        SIMD3<Float>(0.753833034, 0.198597369, 0.0475695966),
        SIMD3<Float>(0.045743849, 0.94177722, 0.0124789312),
        SIMD3<Float>(-0.00121034035, 0.0176017173, 0.983608623)
    ])
    public static let displayP3Luminance = SIMD3<Float>(0.228974495, 0.691740266, 0.0792852397)

    static let bt2020ToDisplayP3Double = simd_double3x3(rows: [
        SIMD3<Double>(1.3435782525843323, -0.28217967052613591, -0.061398582058196226),
        SIMD3<Double>(-0.06529745278911947, 1.0757879158485741, -0.010490463059454964),
        SIMD3<Double>(0.0028217872617010515, -0.019598494524494178, 1.0167767072627931)
    ])
    static let displayP3ToBT2020Double = simd_double3x3(rows: [
        SIMD3<Double>(0.75383303436172178, 0.19859736905261652, 0.04756959658566183),
        SIMD3<Double>(0.045743848965358297, 0.94177721981169393, 0.012478931222948129),
        SIMD3<Double>(-0.0012103403545183937, 0.017601717301089993, 0.98360862305342844)
    ])
    static let displayP3LuminanceDouble = SIMD3<Double>(0.22897449454231431, 0.69174026571840552, 0.079285239739280505)

    /// Moves a linear BT.2020 colour toward neutral at constant luminance
    /// until no Display P3 channel is negative (`v10_joint_table.limit(…,
    /// 'P3')`). Colours inside Display P3 come back unchanged.
    public static func limitToDisplayP3(_ bt2020: SIMD3<Float>) -> SIMD3<Float> {
        limitToDisplayP3(SIMD3<Double>(bt2020)).map { SIMD3<Float>($0) } ?? bt2020
    }

    /// The limited colour, or nil when it is inside Display P3 (nothing to do).
    static func limitToDisplayP3(_ bt2020: SIMD3<Double>) -> SIMD3<Double>? {
        let p3 = bt2020ToDisplayP3Double * bt2020
        let low = p3.min()
        guard low < 0 else { return nil }
        let y = simd_dot(p3, displayP3LuminanceDouble)
        let scale = y > 0 ? min(max(y / max(y - low, 1e-12), 0), 1) : 1
        let neutral = SIMD3<Double>(repeating: y)
        return displayP3ToBT2020Double * simd_max(neutral + (p3 - neutral) * scale, .zero)
    }

    /// BT.2100 ICtCp (PQ) of linear BT.2020 in nits, and back
    /// (`v10_colour.ictcp`, `ictcp_inverse`). In Double: in Float32 the PQ
    /// round trip alone moves a channel by up to a few parts in 1e4.
    static let ictcpLMSFromBT2020 = simd_double3x3(rows: [
        SIMD3<Double>(1688, 2146, 262) / 4096, SIMD3<Double>(683, 2951, 462) / 4096, SIMD3<Double>(99, 309, 3688) / 4096
    ])
    static let ictcpFromLMS = simd_double3x3(rows: [
        SIMD3<Double>(2048, 2048, 0) / 4096, SIMD3<Double>(6610, -13613, 7003) / 4096,
        SIMD3<Double>(17933, -17390, -543) / 4096
    ])
    static let ictcpLMSFromICtCp = simd_double3x3(rows: [
        SIMD3<Double>(0.99999999999999978, 0.008609037037932761, 0.11102962500302598),
        SIMD3<Double>(0.99999999999999978, -0.0086090370379327524, -0.11102962500302593),
        SIMD3<Double>(0.99999999999999978, 0.56003133571067909, -0.3206271749873188)
    ])
    static let ictcpBT2020FromLMS = simd_double3x3(rows: [
        SIMD3<Double>(3.4366066943330789, -2.5064521186562705, 0.069845424323191518),
        SIMD3<Double>(-0.79132955559892892, 1.9836004517922912, -0.19227089619336202),
        SIMD3<Double>(-0.025949899690592672, -0.098913714711726455, 1.1248636144023192)
    ])

    private static let pqM1 = 2610.0 / 16384.0, pqM2 = 2523.0 / 32.0
    private static let pqC1 = 3424.0 / 4096.0, pqC2 = 2413.0 / 128.0, pqC3 = 2392.0 / 128.0

    /// `v10_colour.pq`: nits -> PQ signal (nits / 10000 clamped to 0...1).
    static func pqSignal(nits: Double) -> Double {
        let y = pow(min(max(nits / 10_000, 0), 1), pqM1)
        return pow((pqC1 + pqC2 * y) / (1 + pqC3 * y), pqM2)
    }

    /// `v10_colour.pq_inverse`: PQ signal (clamped to 0...1) -> nits.
    static func pqNits(signal: Double) -> Double {
        let p = pow(min(max(signal, 0), 1), 1 / pqM2)
        return 10_000 * pow(max(p - pqC1, 0) / (pqC2 - pqC3 * p), 1 / pqM1)
    }

    public static func ictcp(bt2020Nits rgb: SIMD3<Double>) -> SIMD3<Double> {
        let lms = ictcpLMSFromBT2020 * simd_max(rgb, .zero)
        return ictcpFromLMS * SIMD3(pqSignal(nits: lms.x), pqSignal(nits: lms.y), pqSignal(nits: lms.z))
    }

    public static func bt2020Nits(ictcp: SIMD3<Double>) -> SIMD3<Double> {
        let pq = ictcpLMSFromICtCp * ictcp
        return ictcpBT2020FromLMS * SIMD3(pqNits(signal: pq.x), pqNits(signal: pq.y), pqNits(signal: pq.z))
    }

    private static let bt2020LuminanceDouble = SIMD3<Double>(0.2627, 0.6780, 0.0593)

    /// The colour step of youtube-hlg-lut-v2's forms (ii) and (iii), after the
    /// curve and level, on relative linear BT.2020 (SDR white 1):
    /// 1. (dT, dP), or the log2 scale, at the SDR code `signal`, times
    ///    `strength` (`youtubeChromaTrim`);
    /// 2. nits at SDR white `youtubeColourStepWhiteNits`;
    /// 3. ICtCp: (Ct, Cp) += (2 dT, dP), or *= exp2(scale);
    /// 4. back, rescaled to the BT.2020 luminance it had;
    /// 5. the Display P3 limit. Returns relative linear BT.2020.
    /// At strength 0 only the limit applies. Tables without a colour step
    /// return the input. Mirrors `fit_youtube_lut_v2.colour_step`, in Double
    /// so it matches the fit to 1e-5.
    public static func youtubeColourStep(
        _ bt2020: SIMD3<Float>, signal: SIMD3<Float>, table: HDRYouTubeTrimTable, strength: Float
    ) -> SIMD3<Float> {
        guard table.hasColourStep else { return bt2020 }
        let out = youtubeColourStepBeforeLimit(bt2020, signal: signal, table: table, strength: strength)
        return SIMD3<Float>(limitToDisplayP3(out) ?? out)
    }

    /// Steps 1-4 of `youtubeColourStep` (a table with a colour step): the
    /// colour before the Display P3 limit; the input itself at strength 0 or
    /// when the step has no luminance to rescale to.
    static func youtubeColourStepBeforeLimit(
        _ bt2020: SIMD3<Float>, signal: SIMD3<Float>, table: HDRYouTubeTrimTable, strength: Float
    ) -> SIMD3<Double> {
        guard strength > 0 else { return SIMD3<Double>(bt2020) }
        let white = Double(youtubeColourStepWhiteNits)
        let nits = SIMD3<Double>(bt2020) * white
        var itp = ictcp(bt2020Nits: nits)
        if table == .lutV2Offsets {
            let offset = SIMD2<Double>(youtubeTrimLUTV2Offset(signal)) * Double(strength)
            itp.y += 2 * offset.x
            itp.z += offset.y
        } else {
            let scale = exp2(Double(strength) * Double(youtubeTrimLUTTrilinear(youtubeTrimLUTV2Scale, signal).y))
            itp.y *= scale
            itp.z *= scale
        }
        let moved = bt2020Nits(ictcp: itp)
        let before = simd_dot(nits, bt2020LuminanceDouble), after = simd_dot(moved, bt2020LuminanceDouble)
        guard after > 1e-9, before > 0 else { return SIMD3<Double>(bt2020) }
        return moved * (before / after) / white
    }

    /// (L, C) in log2 at a signal: bilinear over the two grids.
    public static func youtubeTrimCorrection(_ signal: SIMD3<Float>) -> SIMD2<Float> {
        let coordinates = youtubeTrimCoordinates(signal)
        let x = coordinates.x * Float(youtubeTrimLumaKnots - 1)
        let i = min(Int(x), youtubeTrimLumaKnots - 2)
        let tx = x - Float(i)
        let s = coordinates.y * Float(youtubeTrimSaturationKnots - 1)
        let j = min(Int(s), youtubeTrimSaturationKnots - 2)
        let ts = s - Float(j)
        func sample(_ grid: [Float]) -> Float {
            let base = i * youtubeTrimSaturationKnots + j
            let low = grid[base] + (grid[base + 1] - grid[base]) * ts
            let next = base + youtubeTrimSaturationKnots
            let high = grid[next] + (grid[next + 1] - grid[next]) * ts
            return low + (high - low) * tx
        }
        return SIMD2(sample(youtubeTrimLuminanceGrid), sample(youtubeTrimChromaGrid))
    }

    /// The YouTube decode trim of one pixel. `linear` is the decoded BT.709
    /// light, `signal` the R'G'B' it was decoded from. Luminance is scaled by
    /// exp2(tone x L); then colour moves toward or away from neutral at that
    /// luminance by exp2(chroma x C), capped so no channel goes below 0.
    /// Mirrors the Metal `youtubeTrim`.
    public static func youtubeTrim(
        _ linear: SIMD3<Float>, signal: SIMD3<Float>, tone: Float, chroma: Float, table: HDRYouTubeTrimTable = .grid
    ) -> SIMD3<Float> {
        guard tone > 0 || chroma > 0 else { return linear }
        let correction = youtubeTrimCorrection(signal, table: table)
        let toned = linear * exp2(tone * correction.x)
        // The colour-step forms move colour after the curve instead.
        guard chroma > 0, !table.hasColourStep else { return toned }
        let luminance = simd_dot(toned, bt709Luminance)
        guard luminance > 0 else { return toned }
        let reach = luminance - toned.min()
        let scale = min(exp2(chroma * correction.y), luminance / max(reach, luminance * 1e-6))
        let neutral = SIMD3<Float>(repeating: luminance)
        return simd_max(neutral + (toned - neutral) * scale, .zero)
    }

    public static func inverseSRGB(_ signal: Float) -> Float {
        let value = max(signal, 0)
        return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
    }

    public static func srgb(_ linear: Float) -> Float {
        let value = max(linear, 0)
        return value <= 0.0031308 ? value * 12.92 : 1.055 * pow(value, 1 / 2.4) - 0.055
    }

    public static func inverseTransfer(_ signal: Float, function: HDRTransferFunction) -> Float {
        switch function {
        case .bt709:
            return inverseBT709(signal)
        case .sRGB:
            return inverseSRGB(signal)
        case .gamma(let gamma):
            guard gamma.isFinite, gamma > 0 else { return 0 }
            return pow(max(signal, 0), gamma)
        case .linear:
            return max(signal, 0)
        case .bt1886:
            return inverseBT1886(signal)
        case .bt709ToeBT1886Blend:
            return inverseBT709ToeBT1886Blend(signal)
        case .bt709ShadowToe:
            return inverseBT709ShadowToe(signal)
        case .youtubeHLGInverse, .youtubeHLGInverseLuminanceGain:
            return inverseYouTubeHLGDerived(signal)
        }
    }

    public static func pqEncode(normalizedAbsoluteLuminance: Float) -> Float {
        // ST.2084 uses L normalized to 10,000 cd/m². The output is the
        // normalized PQ signal, not a display-relative EDR component value.
        let m1: Float = 2610.0 / 16384.0
        let m2: Float = 2523.0 / 32.0
        let c1: Float = 3424.0 / 4096.0
        let c2: Float = 2413.0 / 128.0
        let c3: Float = 2392.0 / 128.0
        let luminance = min(max(normalizedAbsoluteLuminance, 0), 1)
        let powered = pow(luminance, m1)
        return pow((c1 + c2 * powered) / (1 + c3 * powered), m2)
    }

    public static func pqDecode(normalizedSignal: Float) -> Float {
        // Returns normalized absolute luminance, where 1.0 is 10,000 nits.
        let m1: Float = 2610.0 / 16384.0
        let m2: Float = 2523.0 / 32.0
        let c1: Float = 3424.0 / 4096.0
        let c2: Float = 2413.0 / 128.0
        let c3: Float = 2392.0 / 128.0
        let signal = min(max(normalizedSignal, 0), 1)
        let powered = pow(signal, 1 / m2)
        let numerator = max(powered - c1, 0)
        let denominator = max(c2 - c3 * powered, Float.leastNonzeroMagnitude)
        return pow(numerator / denominator, 1 / m1)
    }

    public static func pqEncode(nits: Float) -> Float {
        pqEncode(normalizedAbsoluteLuminance: max(nits, 0) / 10_000)
    }

    public static func pqDecodeNits(signal: Float) -> Float {
        pqDecode(normalizedSignal: signal) * 10_000
    }
}

internal struct ResolvedColorDescription: Equatable {
    let metadata: HDRInputMetadata
    let pixelFormat: HDRInputPixelFormat
    let chromaGeometry: HDRChromaSamplingGeometry
    let yOffset: Float
    let yScale: Float
    let chromaOffset: Float
    let chromaScale: Float
}

internal enum HDRColorMetadataResolver {
    static func resolve(
        pixelBuffer: CVPixelBuffer,
        fallbackPolicy: HDRInputFallbackPolicy
    ) throws -> ResolvedColorDescription {
        let pixelFormat = CVPixelBufferGetPixelFormatType(pixelBuffer)
        let inputFormat = HDRInputPixelFormat(coreVideoFormat: pixelFormat)
        let chromaGeometry = HDRChromaSamplingGeometryResolver.resolve(pixelBuffer: pixelBuffer)
        let isYUV = inputFormat?.isYUV == true
        let isFullRange = inputFormat?.isFullRange == true
        let bitDepth = inputFormat?.bitDepth ?? 8
        let denominator = Float((1 << bitDepth) - 1)
        let yVideoOffset = bitDepth == 10 ? 64 / denominator : 16 / denominator
        let yVideoScale = bitDepth == 10 ? denominator / 876 : denominator / 219
        let chromaVideoOffset = bitDepth == 10 ? 512 / denominator : 128 / denominator
        let chromaVideoScale = bitDepth == 10 ? denominator / 896 : denominator / 224

        let primaries = attachment(kCVImageBufferColorPrimariesKey, from: pixelBuffer)
        let transfer = attachment(kCVImageBufferTransferFunctionKey, from: pixelBuffer)
        let matrix = attachment(kCVImageBufferYCbCrMatrixKey, from: pixelBuffer)
        let allMissing = primaries == nil && transfer == nil && (!isYUV || matrix == nil)

        if allMissing {
            // A YUV buffer's pixel format states its range (420v/420f,
            // x420/xf20): that wins over the policy, as it does for tagged
            // buffers below. The policy still decides for RGB buffers.
            var policy = fallbackPolicy
            if isYUV, policy != .requireMetadata {
                policy = isFullRange ? .bt709FullRange : .bt709VideoRange
            }
            switch policy {
            case .requireMetadata:
                throw HDRColorMetadataError.missingMetadata
            case .bt709VideoRange:
                return ResolvedColorDescription(
                    metadata: HDRInputMetadata(isFullRange: false),
                    pixelFormat: inputFormat ?? .nv12VideoRange,
                    chromaGeometry: chromaGeometry,
                    yOffset: yVideoOffset,
                    yScale: yVideoScale,
                    chromaOffset: chromaVideoOffset,
                    chromaScale: chromaVideoScale
                )
            case .bt709FullRange:
                return ResolvedColorDescription(
                    metadata: HDRInputMetadata(isFullRange: true),
                    pixelFormat: inputFormat ?? .nv12FullRange,
                    chromaGeometry: chromaGeometry,
                    yOffset: 0,
                    yScale: 1,
                    chromaOffset: chromaVideoOffset,
                    chromaScale: 1
                )
            }
        }

        if primaries == nil || transfer == nil || (isYUV && matrix == nil) {
            throw HDRColorMetadataError.incompleteMetadata
        }

        let inputPrimaries: HDRInputPrimaries
        if equals(primaries, kCVImageBufferColorPrimaries_ITU_R_709_2) {
            inputPrimaries = .bt709
        } else if equals(primaries, kCVImageBufferColorPrimaries_SMPTE_C) {
            inputPrimaries = .smpteC
        } else if equals(primaries, kCVImageBufferColorPrimaries_EBU_3213) {
            inputPrimaries = .ebu3213
        } else {
            throw HDRColorMetadataError.unsupportedPrimaries
        }

        let transferFunction: HDRTransferFunction
        if equals(transfer, kCVImageBufferTransferFunction_ITU_R_709_2) ||
            equals(transfer, kCVImageBufferTransferFunction_ITU_R_2020) {
            transferFunction = .bt709
        } else if equals(transfer, kCVImageBufferTransferFunction_sRGB) {
            transferFunction = .sRGB
        } else if equals(transfer, kCVImageBufferTransferFunction_Linear) {
            transferFunction = .linear
        } else if equals(transfer, kCVImageBufferTransferFunction_UseGamma) {
            guard let gammaValue = attachment(kCVImageBufferGammaLevelKey, from: pixelBuffer),
                  let gamma = gammaValue as? NSNumber,
                  gamma.doubleValue.isFinite,
                  gamma.doubleValue > 0 else {
                throw HDRColorMetadataError.invalidGamma
            }
            let shaderGamma = Float(gamma.doubleValue)
            guard shaderGamma.isFinite, shaderGamma > 0 else {
                throw HDRColorMetadataError.invalidGamma
            }
            transferFunction = .gamma(shaderGamma)
        } else {
            throw HDRColorMetadataError.unsupportedTransferFunction
        }

        let yCbCrMatrix: HDRYCbCrMatrix
        if equals(matrix, kCVImageBufferYCbCrMatrix_ITU_R_709_2) {
            yCbCrMatrix = .bt709
        } else if equals(matrix, kCVImageBufferYCbCrMatrix_ITU_R_601_4) {
            yCbCrMatrix = .bt601
        } else if equals(matrix, kCVImageBufferYCbCrMatrix_ITU_R_2020) {
            yCbCrMatrix = .bt2020
        } else if isYUV {
            throw HDRColorMetadataError.unsupportedMatrix
        } else {
            // BGRA has already been converted to RGB; its YCbCr matrix is
            // irrelevant, but a complete attachment set still remains valid.
            yCbCrMatrix = .bt709
        }

        let rangeIsFull = isYUV ? isFullRange : true
        return ResolvedColorDescription(
            metadata: HDRInputMetadata(
                primaries: inputPrimaries,
                transferFunction: transferFunction,
                yCbCrMatrix: yCbCrMatrix,
                isFullRange: rangeIsFull,
                metadataWasExplicit: true
            ),
            pixelFormat: inputFormat ?? .bgra8,
            chromaGeometry: chromaGeometry,
            yOffset: rangeIsFull ? 0 : (bitDepth == 10 ? 64 / 1023 : 16 / 255),
            yScale: rangeIsFull ? 1 : (bitDepth == 10 ? 1023 / 876 : 255 / 219),
            chromaOffset: bitDepth == 10 ? 512 / 1023 : 128 / 255,
            chromaScale: rangeIsFull ? 1 : (bitDepth == 10 ? 1023 / 896 : 255 / 224)
        )
    }

    private static func attachment(_ key: CFString, from pixelBuffer: CVPixelBuffer) -> CFTypeRef? {
        CVBufferCopyAttachment(pixelBuffer, key, nil)
    }

    private static func equals(_ value: CFTypeRef?, _ constant: CFString) -> Bool {
        guard let value else { return false }
        return CFEqual(value, constant)
    }
}
