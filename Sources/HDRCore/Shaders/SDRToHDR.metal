#include <metal_stdlib>
using namespace metal;

struct SDRToHDRParameters {
    float yOffset;
    float yScale;
    float chromaOffset;
    float chromaScale;
    uint matrixKind;
    uint transferFunction;
    float gamma;
    uint outputMode;
    uint toneCurveRevision;
    float paperWhiteNits;
    float peakNits;
    float peakRatio;
    float highlightStrength;
    float contrastStrength;
    float saturationCompensation;
    float shadowProtection;
    float temporalAdaptation;
    float masteringHeadroom;
    float sceneShadowFloor;
    float sceneShadowTop;
    uint sceneStatisticsValid;
    uint sceneStatisticsReserved;
    uint histogramStrategy;
    float sceneP01;
    float sceneP05;
    float sceneP50;
    float sceneP90;
    float sceneP99;
    float diagnosticROIX;
    float diagnosticROIY;
    float diagnosticROIWidth;
    float diagnosticROIHeight;
    uint diagnosticROIEnabled;
    float developmentLowMidFadePosition;
    float developmentLowMidStrength;
    uint developmentExpansionController;
    float developmentExpansionMinimumBudget;
    float developmentExpansionHighlightLow;
    float developmentExpansionHighlightHigh;
    float developmentExpansionRangeLow;
    float developmentExpansionRangeHigh;
    float developmentExpansionMidtoneLow;
    float developmentExpansionMidtoneHigh;
    float developmentExpansionCombinedHighlightWeight;
    float developmentExpansionCombinedRangeWeight;
    float developmentExpansionCombinedMidtoneWeight;
    uint chromaReconstructionMode;
    float chromaSampleCenterX;
    float chromaSampleCenterY;
    // Noise-gated gain guidance. Radius 0 disables it and leaves every
    // revision's arithmetic bit-identical to the unguided path.
    uint gainGuidanceRadius;
    float gainGuidanceTolerance;
    // 1 forces the per-texel reference window (tests); 0 uses gather.
    uint gainGuidanceReferencePath;
    // HDRInputPrimaries: 0 BT.709 (no conversion), 1 SMPTE C, 2 EBU 3213.
    uint inputPrimaries;
    // Texture-adaptive gate: the bilateral tolerance falls from
    // gainGuidanceTolerance to gainGuidanceMinimumTolerance as the window's
    // local luma standard deviation rises from TextureLow to TextureHigh.
    // TextureHigh <= TextureLow disables it (bit-identical to the fixed gate).
    float gainGuidanceTextureLow;
    float gainGuidanceTextureHigh;
    float gainGuidanceMinimumTolerance;
    // Skin highlight protection (HDRConfiguration.skinHighlightProtection);
    // 0 skips it.
    float skinHighlightProtection;
    float skinHighlightCeiling;
    // Area-aware highlights (HDRConfiguration.highlightAreaAwareness); 0
    // skips the mask sample and leaves every kernel's arithmetic unchanged.
    float highlightAreaAwareness;
    // Film chroma expansion (HDRConfiguration.chromaExpansion); 1 skips it.
    float chromaExpansion;
    // HDRConfiguration.effectiveOutputLevel; 1 leaves every value bit-identical.
    float outputLevel;
    // HDRConfiguration.effectiveYouTubeTrim (decode 7 only); both 0 skip the
    // trim and leave every value bit-identical.
    float youtubeToneTrim;
    float youtubeChromaTrim;
    // HDRConfiguration.broadSurfaceSDR (HDRWindow); 0 skips the broad-surface
    // mask sample and the hold, leaving every value bit-identical.
    float broadSurfaceSDR;
    // HDRConfiguration.perceptualImpact; 0 leaves every value bit-identical.
    float perceptualImpact;
    // HDRConfiguration.sdrDequantizeStrength (NV12 only); 0 leaves every
    // value bit-identical.
    float sdrDequantizeStrength;
    // HDRConfiguration.sdrDeblockStrength (NV12 only); 0 leaves every value bit-identical.
    float sdrDeblockStrength;
    // 0 = block estimate, else 64 or 128.
    int sdrDeblockMaxLevel;
    float sdrDeblockRangeCodes;
    float sdrDeblockClampCodes;
    // 0 = union gate (design), 1 = gradient gate (each group flat, neighbouring means within the range).
    // Must stay last, matching HDRShaderParameters.
    int sdrDeblockGate;
};

struct HDRDebugStats {
    atomic_uint inputLuminanceSum;
    atomic_uint inputLuminanceMax;
    atomic_uint outputLuminanceSum;
    atomic_uint outputLuminanceMax;
    atomic_uint highlightPixelCount;
    atomic_uint clippedPixelCount;
    atomic_uint pixelCount;
    atomic_uint toneExpandedLuminanceSum;
    atomic_uint toneExpandedLuminanceMax;
    atomic_uint coreLuminanceSum;
    atomic_uint coreLuminanceMax;
    atomic_uint lowMidContributionSum;
    atomic_uint shoulderContributionSum;
    atomic_uint shadowProtectionSum;
};

struct TemporalLumaStats {
    atomic_uint linearLuminanceSum;
    atomic_uint sampleCount;
    atomic_uint histogram[64];
};

constant float3 kBT709Luma = float3(0.2126, 0.7152, 0.0722);
constant float3 kBT2020Luma = float3(0.2627, 0.6780, 0.0593);
constant float3x3 kBT709ToBT2020 = float3x3(
    float3(0.6274040, 0.0690970, 0.0163916),
    float3(0.3292820, 0.9195400, 0.0880132),
    float3(0.0433136, 0.0113623, 0.8955950)
);

inline float smoothStepSafe(float edge0, float edge1, float value) {
    float denominator = max(edge1 - edge0, 1e-6f);
    float t = clamp((value - edge0) / denominator, 0.0f, 1.0f);
    return t * t * (3.0f - 2.0f * t);
}

inline float inverseBT709(float value) {
    value = max(value, 0.0f);
    return value < 0.081f ? value / 4.5f : pow((value + 0.099f) / 1.099f, 1.0f / 0.45f);
}

inline float inverseSRGB(float value) {
    value = max(value, 0.0f);
    return value <= 0.04045f ? value / 12.92f : pow((value + 0.055f) / 1.055f, 2.4f);
}

// SDR→HLG code knots at SDR code k/16; must equal
// HDRColorMath.youtubeHLGCurveKnots (dataset/analysis/youtube-hlg-curve-v1.json).
constant float kYouTubeHLGKnots[17] = {
    0.00000f, 0.12609f, 0.20355f, 0.28179f, 0.35523f, 0.42496f, 0.49100f, 0.55358f, 0.61006f, 0.66057f, 0.70648f, 0.74818f, 0.78920f, 0.83003f, 0.87738f, 0.93165f, 1.00000f
};

inline float inverseHLGOETF(float value) {
    value = clamp(value, 0.0f, 1.0f);
    return value <= 0.5f ? value * value / 3.0f
        : (exp((value - 0.55991073f) / 0.17883277f) + 0.28466892f) / 12.0f;
}

inline float inverseYouTubeHLGDerived(float value) {
    float position = clamp(value, 0.0f, 1.0f) * 16.0f;
    int index = min(int(position), 15);
    float t = position - float(index);
    float hlg = kYouTubeHLGKnots[index] + (kYouTubeHLGKnots[index + 1] - kYouTubeHLGKnots[index]) * t;
    return pow(inverseHLGOETF(hlg), 1.2f);
}

inline float inverseTransfer(float value, constant SDRToHDRParameters& p) {
    switch (p.transferFunction) {
        case 0: return inverseBT709(value);
        case 1: return inverseSRGB(value);
        case 2: return pow(max(value, 0.0f), p.gamma);
        case 4: return pow(max(value, 0.0f), 2.4f); // BT.1886 EOTF, Lb = 0
        case 5: { // inverse BT.709 OETF toe, BT.1886 above code 0.70
            float t = clamp((value - 0.10f) / 0.60f, 0.0f, 1.0f);
            float w = t * t * (3.0f - 2.0f * t);
            return mix(inverseBT709(value), pow(max(value, 0.0f), 2.4f), w);
        }
        case 6: return inverseYouTubeHLGDerived(value);
        case 7: return inverseYouTubeHLGDerived(value);
        case 8: { // inverse BT.709 OETF x shadow toe; must equal HDRColorMath.inverseBT709ShadowToe
            float t = clamp((value - 0.10f) / 0.45f, 0.0f, 1.0f);
            return inverseBT709(value) * (0.5f + 0.5f * (t * t * (3.0f - 2.0f * t)));
        }
        default: return max(value, 0.0f);
    }
}

inline float3 ycbcrToRGB(float y, float2 chroma, constant SDRToHDRParameters& p) {
    float cb = (chroma.x - p.chromaOffset) * p.chromaScale;
    float cr = (chroma.y - p.chromaOffset) * p.chromaScale;
    if (p.matrixKind == 1) {
        return float3(
            y + 1.402000f * cr,
            y - 0.344136f * cb - 0.714136f * cr,
            y + 1.772000f * cb
        );
    }
    if (p.matrixKind == 2) {
        return float3(
            y + 1.474600f * cr,
            y - 0.164553f * cb - 0.571353f * cr,
            y + 1.881400f * cb
        );
    }
    return float3(
        y + 1.574800f * cr,
        y - 0.187324f * cb - 0.468124f * cr,
        y + 1.855600f * cb
    );
}

struct HDRToneExpansionBreakdown {
    float expandedLuminance;
    float lowMidContribution;
    float shoulderContribution;
    float shadowProtectionFactor;
    float effectiveStrength;
};

inline HDRToneExpansionBreakdown makeToneExpansionBreakdown(
    float expandedLuminance,
    float lowMidContribution,
    float shoulderContribution,
    float shadowProtectionFactor,
    float effectiveStrength
) {
    HDRToneExpansionBreakdown value;
    value.expandedLuminance = expandedLuminance;
    value.lowMidContribution = lowMidContribution;
    value.shoulderContribution = shoulderContribution;
    value.shadowProtectionFactor = shadowProtectionFactor;
    value.effectiveStrength = effectiveStrength;
    return value;
}

inline float toneExpand(float luminance, constant SDRToHDRParameters& p) {
    float y = clamp(luminance, 0.0f, 1.0f);
    float shoulderStart = 0.68f - 0.20f * clamp(p.contrastStrength, 0.0f, 1.0f);
    float t = smoothStepSafe(shoulderStart, 1.0f, y);
    float shoulder = t * t * (3.0f - 2.0f * t);
    float strength = clamp(p.highlightStrength * p.temporalAdaptation, 0.0f, 1.0f);

    if (p.toneCurveRevision == 0) {
        float legacyShadowGate = smoothStepSafe(0.035f, 0.48f, y);
        float legacyProtection = 1.0f - clamp(p.shadowProtection, 0.0f, 1.0f) *
            (1.0f - legacyShadowGate);
        float legacyExpansion = (p.peakRatio - 1.0f) * strength * shoulder * y * legacyProtection;
        return clamp(y + max(legacyExpansion, 0.0f), y, p.peakRatio);
    }

    if (p.toneCurveRevision == 2) {
        // V4: shadow coordinates are derived from the source scene's causal
        // percentile estimator. If the first frame has no history yet, use a
        // conservative neutral band; the estimator updates the next frame.
        float shadowFloor = p.sceneStatisticsValid != 0 ? clamp(p.sceneShadowFloor, 0.001f, 0.20f) : 0.01f;
        float shadowTop = p.sceneStatisticsValid != 0
            ? max(p.sceneShadowTop, shadowFloor + 0.025f)
            : 0.1125f;
        shadowTop = min(shadowTop, 0.60f);
        float shadowWeight = 1.0f - smoothStepSafe(shadowFloor, shadowTop, y);
        float lowMidTransition = smoothStepSafe(shadowFloor, shadowTop, y);
        float lowMidExpansion = (p.peakRatio - 1.0f) * strength * 0.08f * lowMidTransition * y;
        float shoulderExpansion = (p.peakRatio - 1.0f) * strength * shoulder * y;
        float protection = 1.0f - 0.90f * clamp(p.shadowProtection, 0.0f, 1.0f) * shadowWeight;
        float expanded = y + (lowMidExpansion + shoulderExpansion) * protection;
        return clamp(expanded, y, p.peakRatio);
    }

    if (p.toneCurveRevision == 3) {
        // V6 development candidate: retain the V4 shoulder and shadow
        // protection, but bound low-mid support so it fades to zero before
        // the shoulder. If a scene anchor crosses the shoulder, clip only
        // the low-mid support endpoint; the shadow protection transition
        // remains on the original scene-relative anchor.
        float shadowFloor = p.sceneStatisticsValid != 0 ? clamp(p.sceneShadowFloor, 0.001f, 0.20f) : 0.01f;
        float shadowTop = p.sceneStatisticsValid != 0
            ? max(p.sceneShadowTop, shadowFloor + 0.025f)
            : 0.1125f;
        shadowTop = min(shadowTop, 0.60f);
        float shadowTransition = smoothStepSafe(shadowFloor, shadowTop, y);
        float supportTop = min(shadowTop, shoulderStart - 0.0001f);
        float lowMidRise = smoothStepSafe(shadowFloor, supportTop, y);
        float fadePosition = clamp(p.developmentLowMidFadePosition, 0.0f, 1.0f);
        float lowMidFadeStart = mix(supportTop, shoulderStart, fadePosition);
        float lowMidFall = 1.0f - smoothStepSafe(lowMidFadeStart, shoulderStart, y);
        float lowMidBand = lowMidRise * lowMidFall;
        float lowMidExpansion = (p.peakRatio - 1.0f) * strength *
            clamp(p.developmentLowMidStrength, 0.0f, 1.0f) * lowMidBand * y;
        float shoulderExpansion = (p.peakRatio - 1.0f) * strength * shoulder * y;
        float protection = 1.0f - 0.90f * clamp(p.shadowProtection, 0.0f, 1.0f) *
            (1.0f - shadowTransition);
        float expanded = y + (lowMidExpansion + shoulderExpansion) * protection;
        return clamp(expanded, y, p.peakRatio);
    }

    if (p.toneCurveRevision == 4) {
        // V6.2 keeps the exact V4 shoulder/protection arithmetic and applies
        // a bounded budget only to the broad low-mid term.  All controller
        // inputs are causal SDR statistics; no HDR-reference label exists in
        // this path.
        float shadowFloor = p.sceneStatisticsValid != 0 ? clamp(p.sceneShadowFloor, 0.001f, 0.20f) : 0.01f;
        float shadowTop = p.sceneStatisticsValid != 0
            ? max(p.sceneShadowTop, shadowFloor + 0.025f)
            : 0.1125f;
        shadowTop = min(shadowTop, 0.60f);
        float shadowTransition = smoothStepSafe(shadowFloor, shadowTop, y);
        float shadowWeight = 1.0f - shadowTransition;
        float highlightOccupancy = clamp(
            (p.sceneP99 - p.sceneP90) / max(1.0f - p.sceneP90, 0.05f), 0.0f, 1.0f
        );
        float dynamicRangeStops = log2(
            (max(p.sceneP99, 0.0f) + 0.005f) /
            (max(p.sceneP50, 0.0f) + 0.005f)
        );
        float midtoneSpan = max(p.sceneP99 - p.sceneP01, 0.0001f);
        float midtoneOccupancy = clamp(
            (min(p.sceneP90, 0.75f) - max(p.sceneP50, 0.10f)) / midtoneSpan,
            0.0f, 1.0f
        );
        float highlightDemand = smoothStepSafe(
            p.developmentExpansionHighlightLow,
            p.developmentExpansionHighlightHigh,
            highlightOccupancy
        );
        float dynamicDemand = smoothStepSafe(
            p.developmentExpansionRangeLow,
            p.developmentExpansionRangeHigh,
            dynamicRangeStops
        );
        float midtoneDemand = 1.0f - smoothStepSafe(
            p.developmentExpansionMidtoneLow,
            p.developmentExpansionMidtoneHigh,
            midtoneOccupancy
        );
        float budgetSignal;
        if (p.developmentExpansionController == 0) {
            budgetSignal = highlightDemand;
        } else if (p.developmentExpansionController == 1) {
            budgetSignal = dynamicDemand;
        } else {
            float weightSum = max(
                p.developmentExpansionCombinedHighlightWeight +
                p.developmentExpansionCombinedRangeWeight +
                p.developmentExpansionCombinedMidtoneWeight,
                0.000001f
            );
            budgetSignal = (
                p.developmentExpansionCombinedHighlightWeight * highlightDemand +
                p.developmentExpansionCombinedRangeWeight * dynamicDemand +
                p.developmentExpansionCombinedMidtoneWeight * midtoneDemand
            ) / weightSum;
        }
        float minimumBudget = clamp(p.developmentExpansionMinimumBudget, 0.0f, 1.0f);
        float expansionBudget = clamp(minimumBudget + (1.0f - minimumBudget) * budgetSignal, 0.0f, 1.0f);
        float lowMidTransition = smoothStepSafe(shadowFloor, shadowTop, y);
        float lowMidExpansion = (p.peakRatio - 1.0f) * strength * 0.08f *
            lowMidTransition * y * expansionBudget;
        float shoulderExpansion = (p.peakRatio - 1.0f) * strength * shoulder * y;
        float protection = 1.0f - 0.90f * clamp(p.shadowProtection, 0.0f, 1.0f) * shadowWeight;
        float expanded = y + (lowMidExpansion + shoulderExpansion) * protection;
        return clamp(expanded, y, p.peakRatio);
    }

    // V1/V2 multiplied highlight expansion by a shadow gate. The shoulder was
    // exactly zero below ~0.5 while that gate was already one above 0.48, so
    // shadowProtection was mathematically dead. V3 gives it an independent,
    // smooth shadow-band influence. Exact black and the deepest code values
    // retain unit gain; influence peaks in visible shadows and fades before
    // the highlight shoulder begins.
    float shadowPresence = smoothStepSafe(0.002f, 0.025f, y) *
        (1.0f - smoothStepSafe(0.12f, 0.48f, y));
    float shadowAttenuation = 0.18f * clamp(p.shadowProtection, 0.0f, 1.0f) * shadowPresence;
    float protectedBase = y * (1.0f - shadowAttenuation);
    float expansion = (p.peakRatio - 1.0f) * strength * shoulder * y;
    return clamp(protectedBase + max(expansion, 0.0f), 0.0f, p.peakRatio);
}

// Observation-only decomposition. The production toneExpand() above remains
// the sole function used to produce output pixels.
inline HDRToneExpansionBreakdown toneExpandBreakdown(float luminance, constant SDRToHDRParameters& p) {
    float y = clamp(luminance, 0.0f, 1.0f);
    float shoulderStart = 0.68f - 0.20f * clamp(p.contrastStrength, 0.0f, 1.0f);
    float t = smoothStepSafe(shoulderStart, 1.0f, y);
    float shoulder = t * t * (3.0f - 2.0f * t);
    float strength = clamp(p.highlightStrength * p.temporalAdaptation, 0.0f, 1.0f);

    if (p.toneCurveRevision == 0) {
        float legacyShadowGate = smoothStepSafe(0.035f, 0.48f, y);
        float legacyProtection = 1.0f - clamp(p.shadowProtection, 0.0f, 1.0f) *
            (1.0f - legacyShadowGate);
        float legacyExpansion = (p.peakRatio - 1.0f) * strength * shoulder * y * legacyProtection;
        return makeToneExpansionBreakdown(
            toneExpand(luminance, p),
            0.0f,
            max(legacyExpansion, 0.0f),
            legacyProtection,
            strength
        );
    }

    if (p.toneCurveRevision == 2) {
        float shadowFloor = p.sceneStatisticsValid != 0 ? clamp(p.sceneShadowFloor, 0.001f, 0.20f) : 0.01f;
        float shadowTop = p.sceneStatisticsValid != 0
            ? max(p.sceneShadowTop, shadowFloor + 0.025f)
            : 0.1125f;
        shadowTop = min(shadowTop, 0.60f);
        float shadowWeight = 1.0f - smoothStepSafe(shadowFloor, shadowTop, y);
        float lowMidTransition = smoothStepSafe(shadowFloor, shadowTop, y);
        float lowMidExpansion = (p.peakRatio - 1.0f) * strength * 0.08f * lowMidTransition * y;
        float shoulderExpansion = (p.peakRatio - 1.0f) * strength * shoulder * y;
        float protection = 1.0f - 0.90f * clamp(p.shadowProtection, 0.0f, 1.0f) * shadowWeight;
        return makeToneExpansionBreakdown(
            toneExpand(luminance, p),
            max(lowMidExpansion * protection, 0.0f),
            max(shoulderExpansion * protection, 0.0f),
            protection,
            strength
        );
    }

    if (p.toneCurveRevision == 3) {
        float shadowFloor = p.sceneStatisticsValid != 0 ? clamp(p.sceneShadowFloor, 0.001f, 0.20f) : 0.01f;
        float shadowTop = p.sceneStatisticsValid != 0
            ? max(p.sceneShadowTop, shadowFloor + 0.025f)
            : 0.1125f;
        shadowTop = min(shadowTop, 0.60f);
        float shadowTransition = smoothStepSafe(shadowFloor, shadowTop, y);
        float supportTop = min(shadowTop, shoulderStart - 0.0001f);
        float lowMidRise = smoothStepSafe(shadowFloor, supportTop, y);
        float fadePosition = clamp(p.developmentLowMidFadePosition, 0.0f, 1.0f);
        float lowMidFadeStart = mix(supportTop, shoulderStart, fadePosition);
        float lowMidFall = 1.0f - smoothStepSafe(lowMidFadeStart, shoulderStart, y);
        float lowMidBand = lowMidRise * lowMidFall;
        float lowMidExpansion = (p.peakRatio - 1.0f) * strength *
            clamp(p.developmentLowMidStrength, 0.0f, 1.0f) * lowMidBand * y;
        float shoulderExpansion = (p.peakRatio - 1.0f) * strength * shoulder * y;
        float protection = 1.0f - 0.90f * clamp(p.shadowProtection, 0.0f, 1.0f) *
            (1.0f - shadowTransition);
        return makeToneExpansionBreakdown(
            toneExpand(luminance, p),
            max(lowMidExpansion * protection, 0.0f),
            max(shoulderExpansion * protection, 0.0f),
            protection,
            strength
        );
    }

    if (p.toneCurveRevision == 4) {
        float shadowFloor = p.sceneStatisticsValid != 0 ? clamp(p.sceneShadowFloor, 0.001f, 0.20f) : 0.01f;
        float shadowTop = p.sceneStatisticsValid != 0
            ? max(p.sceneShadowTop, shadowFloor + 0.025f)
            : 0.1125f;
        shadowTop = min(shadowTop, 0.60f);
        float shadowTransition = smoothStepSafe(shadowFloor, shadowTop, y);
        float shadowWeight = 1.0f - shadowTransition;
        float highlightOccupancy = clamp(
            (p.sceneP99 - p.sceneP90) / max(1.0f - p.sceneP90, 0.05f), 0.0f, 1.0f
        );
        float dynamicRangeStops = log2(
            (max(p.sceneP99, 0.0f) + 0.005f) /
            (max(p.sceneP50, 0.0f) + 0.005f)
        );
        float midtoneSpan = max(p.sceneP99 - p.sceneP01, 0.0001f);
        float midtoneOccupancy = clamp(
            (min(p.sceneP90, 0.75f) - max(p.sceneP50, 0.10f)) / midtoneSpan,
            0.0f, 1.0f
        );
        float highlightDemand = smoothStepSafe(
            p.developmentExpansionHighlightLow,
            p.developmentExpansionHighlightHigh,
            highlightOccupancy
        );
        float dynamicDemand = smoothStepSafe(
            p.developmentExpansionRangeLow,
            p.developmentExpansionRangeHigh,
            dynamicRangeStops
        );
        float midtoneDemand = 1.0f - smoothStepSafe(
            p.developmentExpansionMidtoneLow,
            p.developmentExpansionMidtoneHigh,
            midtoneOccupancy
        );
        float budgetSignal;
        if (p.developmentExpansionController == 0) {
            budgetSignal = highlightDemand;
        } else if (p.developmentExpansionController == 1) {
            budgetSignal = dynamicDemand;
        } else {
            float weightSum = max(
                p.developmentExpansionCombinedHighlightWeight +
                p.developmentExpansionCombinedRangeWeight +
                p.developmentExpansionCombinedMidtoneWeight,
                0.000001f
            );
            budgetSignal = (
                p.developmentExpansionCombinedHighlightWeight * highlightDemand +
                p.developmentExpansionCombinedRangeWeight * dynamicDemand +
                p.developmentExpansionCombinedMidtoneWeight * midtoneDemand
            ) / weightSum;
        }
        float minimumBudget = clamp(p.developmentExpansionMinimumBudget, 0.0f, 1.0f);
        float expansionBudget = clamp(minimumBudget + (1.0f - minimumBudget) * budgetSignal, 0.0f, 1.0f);
        float lowMidTransition = smoothStepSafe(shadowFloor, shadowTop, y);
        float lowMidExpansion = (p.peakRatio - 1.0f) * strength * 0.08f *
            lowMidTransition * y * expansionBudget;
        float shoulderExpansion = (p.peakRatio - 1.0f) * strength * shoulder * y;
        float protection = 1.0f - 0.90f * clamp(p.shadowProtection, 0.0f, 1.0f) * shadowWeight;
        return makeToneExpansionBreakdown(
            toneExpand(luminance, p),
            max(lowMidExpansion * protection, 0.0f),
            max(shoulderExpansion * protection, 0.0f),
            protection,
            strength
        );
    }

    float shadowPresence = smoothStepSafe(0.002f, 0.025f, y) *
        (1.0f - smoothStepSafe(0.12f, 0.48f, y));
    float shadowAttenuation = 0.18f * clamp(p.shadowProtection, 0.0f, 1.0f) * shadowPresence;
    float expansion = (p.peakRatio - 1.0f) * strength * shoulder * y;
    return makeToneExpansionBreakdown(
        toneExpand(luminance, p),
        0.0f,
        max(expansion, 0.0f),
        1.0f - shadowAttenuation,
        strength
    );
}

inline float3 gamutCompress(float3 rgb, float luminance, float peakRatio) {
    float safeLuminance = max(luminance, 0.0f);
    float minimum = min(rgb.x, min(rgb.y, rgb.z));
    float maximum = max(rgb.x, max(rgb.y, rgb.z));
    float chromaScale = 1.0f;
    if (minimum < 0.0f && safeLuminance > 0.0f) {
        chromaScale = min(chromaScale, safeLuminance / max(safeLuminance - minimum, 1e-6f));
    }
    if (maximum > peakRatio && maximum > safeLuminance) {
        chromaScale = min(chromaScale, max(peakRatio - safeLuminance, 0.0f) / max(maximum - safeLuminance, 1e-6f));
    }
    float3 neutral = float3(safeLuminance);
    return neutral + (rgb - neutral) * clamp(chromaScale, 0.0f, 1.0f);
}

// Mirrors HDRReference.expandChroma: c = share of the way from neutral to
// the BT.2020 gamut edge becomes k*c / (1 + (k-1)*c) at constant luminance.
inline float3 expandChroma(float3 rgb, float factor) {
    float luminance = dot(rgb, kBT2020Luma);
    float minimum = min(rgb.x, min(rgb.y, rgb.z));
    if (!(factor > 1.0f) || !(luminance > 0.0f) || minimum < 0.0f || minimum >= luminance) return rgb;
    float c = (luminance - minimum) / luminance;
    float scale = factor / (1.0f + (factor - 1.0f) * c);
    return float3(luminance) + (rgb - float3(luminance)) * scale;
}

inline float pqEncode(float normalizedLuminance) {
    constexpr float m1 = 2610.0f / 16384.0f;
    constexpr float m2 = 2523.0f / 32.0f;
    constexpr float c1 = 3424.0f / 4096.0f;
    constexpr float c2 = 2413.0f / 128.0f;
    constexpr float c3 = 2392.0f / 128.0f;
    float luminance = clamp(normalizedLuminance, 0.0f, 1.0f);
    float powered = pow(luminance, m1);
    return pow((c1 + c2 * powered) / (1.0f + c3 * powered), m2);
}

inline float pqDecode(float signal) {
    constexpr float m1 = 2610.0f / 16384.0f;
    constexpr float m2 = 2523.0f / 32.0f;
    constexpr float c1 = 3424.0f / 4096.0f;
    constexpr float c2 = 2413.0f / 128.0f;
    constexpr float c3 = 2392.0f / 128.0f;
    float powered = pow(clamp(signal, 0.0f, 1.0f), 1.0f / m2);
    return pow(max(powered - c1, 0.0f) / max(c2 - c3 * powered, 1e-6f), 1.0f / m1);
}

// Linear RGB to linear BT.709 (columns); must equal HDRColorMath.toBT709.
constant float3x3 kSMPTECToBT709 = float3x3(
    float3(0.9395421f, 0.0177722f, -0.0016216f),
    float3(0.0501814f, 0.9657929f, -0.0043697f),
    float3(0.0102766f, 0.0164349f, 1.0059913f)
);
constant float3x3 kEBU3213ToBT709 = float3x3(
    float3(1.0440432f, 0.0f, 0.0f),
    float3(-0.0440432f, 1.0f, 0.0117934f),
    float3(0.0f, 0.0f, 0.9882066f)
);

// YouTube decode trim (youtube-hlg-trim-v1): log2 luminance correction and
// log2 chroma scale of the youtube-hlg-v2 decode over code luma (13 knots,
// k/12) and saturation (3 knots: 0, 0.5, 1); index = lumaKnot * 3 +
// saturationKnot. Twin of HDRColorMath.youtubeTrimLuminanceGrid/ChromaGrid
// (dataset/analysis/youtube-hlg-trim-v1.json).
// x = log2 luminance correction, y = log2 chroma scale.
constant float2 kYouTubeTrimGrid[39] = {
    float2(-0.7500f, 0.5000f), float2(-0.7457f, 0.2406f), float2(-0.2140f, 0.2575f),
    float2(-0.7500f, 0.5000f), float2(-0.7457f, 0.2406f), float2(-0.2140f, 0.2575f),
    float2(-0.5366f, 0.2612f), float2(-0.3388f, 0.1054f), float2(-0.0001f, 0.1713f),
    float2(-0.4042f, 0.2771f), float2(-0.1884f, 0.0895f), float2(-0.1774f, 0.0930f),
    float2(-0.2512f, 0.3261f), float2(-0.1360f, -0.0058f), float2(-0.1958f, 0.1082f),
    float2(-0.1417f, 0.1081f), float2(-0.1089f, -0.0943f), float2(-0.2335f, 0.1085f),
    float2(-0.1272f, -0.0057f), float2(-0.1404f, -0.1734f), float2(-0.3594f, 0.2270f),
    float2(-0.1124f, -0.0351f), float2(-0.2256f, -0.2513f), float2(-0.3690f, 0.3868f),
    float2(-0.1514f, -0.1694f), float2(-0.2911f, -0.2862f), float2(-0.3848f, 0.3377f),
    float2(-0.2126f, -0.4944f), float2(-0.2995f, -0.2968f), float2(-0.4991f, 0.0774f),
    float2(-0.1881f, -0.9807f), float2(-0.1857f, -0.2160f), float2(-0.3213f, 0.0437f),
    float2(-0.0967f, -1.0000f), float2(0.0000f, -0.0377f), float2(-0.1267f, 0.0303f),
    float2(0.0000f, -0.9516f), float2(0.0000f, 0.0690f), float2(0.0000f, 0.0135f)
};
constant float kYouTubeTrimSaturationFloor = 0.10f;

// Set per pipeline (MetalContext.Kernels): true compiles the trim into
// linearizeSignal for frames whose trim is effective; false, the build every
// other frame runs, carries none of its code.
constant bool kYouTubeTrimConstant [[function_constant(0)]];
constant bool kYouTubeTrimCompiled = is_function_constant_defined(kYouTubeTrimConstant) ? kYouTubeTrimConstant : false;
// The table the trim reads (HDRYouTubeTrimTable.rawValue, MetalContext.Kernels;
// 0 when the trim is off): 0 the 13x3 grid, 1 youtube-hlg-lut-v1
// (kYouTubeTrimLUT), 2-4 youtube-hlg-lut-v2's three forms (kYouTubeTrimLUTV2*);
// 3 and 4 also compile the colour step after the curve (youtubeColourStep).
constant uint kYouTubeTrimTableConstant [[function_constant(1)]];
constant uint kYouTubeTrimTable = is_function_constant_defined(kYouTubeTrimTableConstant) ? kYouTubeTrimTableConstant : 0u;
constant bool kYouTubeTrimLUTCompiled = kYouTubeTrimTable == 1u;

#include "SDRToHDRTables.metalinc" // youtube-hlg-lut-v1 and v2 tables, generated by dataset/analysis/emit_youtube_lut.py

// Mirrors HDRColorMath.youtubeTrimLUTCorrection: trilinear over the clamped
// R'G'B' codes; index = (r * n + g) * n + b.
inline float2 youtubeTrimLUTSample(float3 s) {
    const int n = kYouTubeTrimLUTKnots;
    float3 p = clamp(s, 0.0f, 1.0f) * float(n - 1);
    int3 i = min(int3(p), int3(n - 2));
    float3 t = p - float3(i);
    int base = (i.x * n + i.y) * n + i.z;
    const int dg = n, dr = n * n;
    float2 c00 = mix(kYouTubeTrimLUT[base], kYouTubeTrimLUT[base + 1], t.z);
    float2 c01 = mix(kYouTubeTrimLUT[base + dg], kYouTubeTrimLUT[base + dg + 1], t.z);
    float2 c10 = mix(kYouTubeTrimLUT[base + dr], kYouTubeTrimLUT[base + dr + 1], t.z);
    float2 c11 = mix(kYouTubeTrimLUT[base + dr + dg], kYouTubeTrimLUT[base + dr + dg + 1], t.z);
    return mix(mix(c00, c01, t.y), mix(c10, c11, t.y), t.x);
}

inline float2 youtubeTrimSample(int base, float tx, float ts) {
    float2 low = mix(kYouTubeTrimGrid[base], kYouTubeTrimGrid[base + 1], ts);
    float2 high = mix(kYouTubeTrimGrid[base + 3], kYouTubeTrimGrid[base + 4], ts);
    return mix(low, high, tx);
}

// youtube-hlg-lut-v2. Mirrors HDRColorMath.youtubeTrimLUTTrilinear: trilinear
// over a 17^3 table at the clamped R'G'B' codes (b, then g, then r).
inline float2 youtubeTrimLUTV2Trilinear(constant float2* table, float3 s) {
    const int n = kYouTubeTrimLUTV2Knots;
    float3 q = clamp(s, 0.0f, 1.0f) * float(n - 1);
    int3 i = min(int3(q), int3(n - 2));
    float3 t = q - float3(i);
    int base = (i.x * n + i.y) * n + i.z;
    const int dg = n, dr = n * n;
    float2 c00 = mix(table[base], table[base + 1], t.z);
    float2 c01 = mix(table[base + dg], table[base + dg + 1], t.z);
    float2 c10 = mix(table[base + dr], table[base + dr + 1], t.z);
    float2 c11 = mix(table[base + dr + dg], table[base + dr + dg + 1], t.z);
    return mix(mix(c00, c01, t.y), mix(c10, c11, t.y), t.x);
}

// (L, c) of the v2 form this build reads (HDRColorMath.youtubeTrimCorrection(_:table:)
// and the colour step's scale): kYouTubeTrimLUTV2Chroma709 for tables 2 and 4
// (c is ignored for 4), kYouTubeTrimLUTV2Scale for table 3.
inline float2 youtubeTrimLUTV2Sample(float3 s) {
    return youtubeTrimLUTV2Trilinear(kYouTubeTrimTable == 3u ? kYouTubeTrimLUTV2Scale : kYouTubeTrimLUTV2Chroma709, s);
}

// Whether kYouTubeTrimLUTV2Offsets is read tetrahedrally (else trilinear x
// the saturation ramp). Twin of HDRColorMath.youtubeTrimLUTV2OffsetsTetrahedral
// (the record's offsetBlend), checked by YouTubeTrimLUTV2GPUTests.
constant bool kYouTubeTrimLUTV2OffsetsTetrahedral = true;

// Mirrors HDRColorMath.youtubeTrimLUTTetrahedral (Freudenthal): the base, +
// the axis with the largest fraction, + the two largest, and (1, 1, 1); equal
// fractions keep the order r, g, b.
inline float2 youtubeTrimLUTV2Tetrahedral(constant float2* table, float3 s) {
    const int n = kYouTubeTrimLUTV2Knots;
    float3 q = clamp(s, 0.0f, 1.0f) * float(n - 1);
    int3 i = min(int3(q), int3(n - 2));
    float3 t = q - float3(i);
    // The sort carries each fraction with its stride (no indexed private
    // arrays); the same comparisons and swaps as indices a, b, c would make.
    float fa = t.x, fb = t.y, fc = t.z;
    int sa = n * n, sb = n, sc = 1;
    if (fb > fa) { float f = fa; fa = fb; fb = f; int s = sa; sa = sb; sb = s; }
    if (fc > fb) {
        float f = fb; fb = fc; fc = f; int s = sb; sb = sc; sc = s;
        if (fb > fa) { f = fa; fa = fb; fb = f; s = sa; sa = sb; sb = s; }
    }
    int base = (i.x * n + i.y) * n + i.z;
    int first = base + sa, second = first + sb, top = base + n * n + n + 1;
    return table[base] * (1.0f - fa) + table[first] * (fa - fb) + table[second] * (fb - fc) + table[top] * fc;
}

// Mirrors HDRColorMath.youtubeTrimLUTV2Offset: (dT, dP) of form (iii).
inline float2 youtubeTrimLUTV2Offset(float3 s) {
    if (kYouTubeTrimLUTV2OffsetsTetrahedral) {
        return youtubeTrimLUTV2Tetrahedral(kYouTubeTrimLUTV2Offsets, s);
    }
    float3 c = clamp(s, 0.0f, 1.0f);
    float high = max(c.r, max(c.g, c.b));
    float low = min(c.r, min(c.g, c.b));
    float t =clamp((high - low) / max(high, kYouTubeTrimSaturationFloor) / 0.05f, 0.0f, 1.0f);
    return youtubeTrimLUTV2Trilinear(kYouTubeTrimLUTV2Offsets, s) * (t * t * (3.0f - 2.0f * t));
}

// Mirrors HDRColorMath.youtubeTrim. `linear` is the decoded BT.709 light of
// `signal`: luminance is scaled by exp2(tone x L); then colour moves toward
// or away from neutral at that luminance by exp2(chroma x C), capped so no
// channel goes below 0. `v2Sample` receives youtube-hlg-lut-v2's (L, c) as
// read (tables >= 2), which form (ii)'s colour step reuses.
inline float3 youtubeTrim(float3 linear, float3 signal, constant SDRToHDRParameters& p, thread float2& v2Sample) {
    constexpr float3 kBT709Y = float3(0.2126f, 0.7152f, 0.0722f);
    float3 s = clamp(signal, 0.0f, 1.0f);
    float high = max(s.r, max(s.g, s.b));
    float low = min(s.r, min(s.g, s.b));
    float x = clamp(dot(s, kBT709Y), 0.0f, 1.0f) * 12.0f;
    int i = min(int(x), 11);
    float sat = (high - low) / max(high, kYouTubeTrimSaturationFloor) * 2.0f;
    int j = min(int(sat), 1);
    int base = i * 3 + j;
    float tx = x - float(i);
    float ts = sat - float(j);
    float2 correction;
    if (kYouTubeTrimTable >= 2u) {
        // youtube-hlg-lut-v2: (L, C) for rival (i); (L, 0) for the colour-step
        // forms, whose colour moves after the curve (youtubeColourStep).
        correction = youtubeTrimLUTV2Sample(s);
        v2Sample = correction;
        if (kYouTubeTrimTable >= 3u) correction.y = 0.0f;
    } else {
        correction = kYouTubeTrimLUTCompiled ? youtubeTrimLUTSample(s) : youtubeTrimSample(base, tx, ts);
    }
    float2 gain = exp2(float2(p.youtubeToneTrim, p.youtubeChromaTrim) * correction);
    float3 toned = linear * gain.x;
    if (!(p.youtubeChromaTrim > 0.0f) || kYouTubeTrimTable >= 3u) return toned;
    float luminance = dot(toned, kBT709Y);
    if (!(luminance > 0.0f)) return toned;
    float reach = luminance - min(toned.r, min(toned.g, toned.b));
    float scale = min(gain.y, luminance / max(reach, luminance * 1e-6f));
    return max(float3(luminance) + (toned - float3(luminance)) * scale, 0.0f);
}

// `v2Sample` and `haveV2Sample`: youtubeTrim's youtube-hlg-lut-v2 sample at
// this signal, when the trim ran and read one (transformSignalRGB hands it to
// the colour step, which then does not read the same table again).
inline float3 linearizeSignal(float3 signal, constant SDRToHDRParameters& p, thread float2& v2Sample,
                              thread bool& haveV2Sample) {
    signal = clamp(signal, 0.0f, 1.0f);
    float3 linear = max(float3(
        inverseTransfer(signal.x, p),
        inverseTransfer(signal.y, p),
        inverseTransfer(signal.z, p)
    ), 0.0f);
    if (p.transferFunction == 7) {
        // youtubeHLGInverseLuminanceGain: per-channel chromaticity, BT.2100
        // luminance OOTF luminance (HDRColorMath.youtubeHLGLuminanceGain).
        constexpr float3 kBT709Y = float3(0.2126f, 0.7152f, 0.0722f);
        float current = dot(linear, kBT709Y);
        if (current > 0.0f) {
            float3 scene = pow(linear, float3(1.0f / 1.2f));
            linear *= pow(max(dot(scene, kBT709Y), 0.0f), 1.2f) / current;
        }
        if (kYouTubeTrimCompiled) {
            linear = youtubeTrim(linear, signal, p, v2Sample);
            haveV2Sample = kYouTubeTrimTable >= 2u;
        }
    }
    if (p.inputPrimaries == 1) {
        linear = max(kSMPTECToBT709 * linear, 0.0f);
    } else if (p.inputPrimaries == 2) {
        linear = max(kEBU3213ToBT709 * linear, 0.0f);
    }
    return linear;
}

inline float3 linearizeSignal(float3 signal, constant SDRToHDRParameters& p) {
    float2 v2Sample = float2(0.0f);
    bool haveV2Sample = false;
    return linearizeSignal(signal, p, v2Sample, haveV2Sample);
}

constant uint kDiagnosticBinCount = 64;
constant float kDiagnosticLuminanceRange = 8.0f;
constant float kDiagnosticSumScale = 16.0f;
constant float kDiagnosticContributionSumScale = 64.0f;
constant float kDiagnosticRGBSumScale = 32.0f;
constant float kDiagnosticChromaSumScale = 256.0f;
constant float kNearBlackSumScale = 32.0f;

inline uint diagnosticBin(float value, float range) {
    return min(uint(clamp(value, 0.0f, range - 1e-6f) / range * float(kDiagnosticBinCount)), kDiagnosticBinCount - 1);
}

inline void addDiagnosticHistogram(
    device atomic_uint* histograms,
    uint group,
    float value,
    float range
) {
    atomic_fetch_add_explicit(
        &histograms[group * kDiagnosticBinCount + diagnosticBin(value, range)],
        1u,
        memory_order_relaxed
    );
}

inline float3 coreRelativeRGB(float3 encodedOutput, constant SDRToHDRParameters& p) {
    if (p.outputMode == 0) return encodedOutput;
    return float3(
        pqDecode(encodedOutput.x),
        pqDecode(encodedOutput.y),
        pqDecode(encodedOutput.z)
    ) * (10000.0f / max(p.paperWhiteNits, 1e-6f));
}

inline bool diagnosticROIContains(
    uint2 gid,
    uint width,
    uint height,
    constant SDRToHDRParameters& p
) {
    if (p.diagnosticROIEnabled == 0) return false;
    float2 uv = (float2(gid) + 0.5f) / float2(max(width, 1u), max(height, 1u));
    return uv.x >= p.diagnosticROIX && uv.y >= p.diagnosticROIY &&
        uv.x < p.diagnosticROIX + p.diagnosticROIWidth &&
        uv.y < p.diagnosticROIY + p.diagnosticROIHeight;
}

inline void accumulateNearBlack(
    uint band,
    float inputLuminance,
    float toneLuminance,
    float coreLuminance,
    device atomic_uint* details
) {
    uint start = 16u + band * 9u;
    float coreGain = clamp(coreLuminance / max(inputLuminance, 1e-6f), 0.0f, 4.0f);
    float toneGain = clamp(toneLuminance / max(inputLuminance, 1e-6f), 0.0f, 4.0f);
    atomic_fetch_add_explicit(&details[start + 0u], 1u, memory_order_relaxed);
    atomic_fetch_add_explicit(&details[start + 1u], uint(coreGain * kNearBlackSumScale + 0.5f), memory_order_relaxed);
    atomic_fetch_add_explicit(&details[start + 2u], uint(toneGain * kNearBlackSumScale + 0.5f), memory_order_relaxed);
    atomic_fetch_add_explicit(&details[start + 3u], toneLuminance > inputLuminance + 1e-4f ? 1u : 0u, memory_order_relaxed);
    atomic_fetch_add_explicit(&details[start + 4u], coreLuminance < inputLuminance - 1e-4f ? 1u : 0u, memory_order_relaxed);
    uint inputQuantized = uint(clamp(inputLuminance, 0.0f, 8.0f) * 256.0f + 0.5f);
    uint coreQuantized = uint(clamp(coreLuminance, 0.0f, 8.0f) * 256.0f + 0.5f);
    atomic_fetch_min_explicit(&details[start + 5u], inputQuantized, memory_order_relaxed);
    atomic_fetch_max_explicit(&details[start + 6u], inputQuantized, memory_order_relaxed);
    atomic_fetch_min_explicit(&details[start + 7u], coreQuantized, memory_order_relaxed);
    atomic_fetch_max_explicit(&details[start + 8u], coreQuantized, memory_order_relaxed);
}

inline void accumulateDebug(
    float3 inputSignal,
    float3 encodedOutput,
    constant SDRToHDRParameters& p,
    device HDRDebugStats* stats,
    device atomic_uint* histograms,
    device atomic_uint* details,
    uint2 gid,
    uint width,
    uint height
) {
    float3 inputLinear = linearizeSignal(inputSignal, p);
    float inputLuminance = clamp(dot(inputLinear, kBT709Luma), 0.0f, 1.0f);
    HDRToneExpansionBreakdown tone = toneExpandBreakdown(inputLuminance, p);
    float3 coreRGB = max(coreRelativeRGB(encodedOutput, p), 0.0f);
    float coreLuminance = max(dot(coreRGB, kBT2020Luma), 0.0f);
    float outputPeakRatio = (p.outputMode == 0 ? min(p.peakRatio, p.masteringHeadroom) : p.peakRatio) * p.outputLevel;
    float outputLuminance = clamp(coreLuminance / max(outputPeakRatio, 1e-6f), 0.0f, 1.0f);
    // The 256 scale keeps the uint32 sums bounded through 4K frames while
    // retaining useful DEBUG-build trend information.
    uint inputQuantized = uint(inputLuminance * 256.0f + 0.5f);
    uint outputQuantized = uint(outputLuminance * 256.0f + 0.5f);
    atomic_fetch_add_explicit(&stats->inputLuminanceSum, inputQuantized, memory_order_relaxed);
    atomic_fetch_max_explicit(&stats->inputLuminanceMax, inputQuantized, memory_order_relaxed);
    atomic_fetch_add_explicit(&stats->outputLuminanceSum, outputQuantized, memory_order_relaxed);
    atomic_fetch_max_explicit(&stats->outputLuminanceMax, outputQuantized, memory_order_relaxed);
    atomic_fetch_add_explicit(&stats->toneExpandedLuminanceSum, uint(tone.expandedLuminance * kDiagnosticSumScale + 0.5f), memory_order_relaxed);
    atomic_fetch_max_explicit(&stats->toneExpandedLuminanceMax, uint(tone.expandedLuminance * 256.0f + 0.5f), memory_order_relaxed);
    atomic_fetch_add_explicit(&stats->coreLuminanceSum, uint(coreLuminance * kDiagnosticSumScale + 0.5f), memory_order_relaxed);
    atomic_fetch_max_explicit(&stats->coreLuminanceMax, uint(coreLuminance * 256.0f + 0.5f), memory_order_relaxed);
    atomic_fetch_add_explicit(&stats->lowMidContributionSum, uint(tone.lowMidContribution * kDiagnosticContributionSumScale + 0.5f), memory_order_relaxed);
    atomic_fetch_add_explicit(&stats->shoulderContributionSum, uint(tone.shoulderContribution * kDiagnosticContributionSumScale + 0.5f), memory_order_relaxed);
    atomic_fetch_add_explicit(&stats->shadowProtectionSum, uint(clamp(tone.shadowProtectionFactor, 0.0f, 1.0f) * kDiagnosticContributionSumScale + 0.5f), memory_order_relaxed);
    atomic_fetch_add_explicit(&stats->highlightPixelCount, inputLuminance >= 0.75f ? 1u : 0u, memory_order_relaxed);
    float peakSignal = p.outputMode == 0 ? outputPeakRatio : pqEncode(p.peakNits / 10000.0f);
    atomic_fetch_add_explicit(&stats->clippedPixelCount, max(encodedOutput.x, max(encodedOutput.y, encodedOutput.z)) >= peakSignal - 0.0005f ? 1u : 0u, memory_order_relaxed);
    atomic_fetch_add_explicit(&stats->pixelCount, 1u, memory_order_relaxed);

    addDiagnosticHistogram(histograms, 0u, inputLuminance, kDiagnosticLuminanceRange);
    addDiagnosticHistogram(histograms, 1u, tone.expandedLuminance, kDiagnosticLuminanceRange);
    addDiagnosticHistogram(histograms, 2u, coreLuminance, kDiagnosticLuminanceRange);
    addDiagnosticHistogram(histograms, 3u, tone.lowMidContribution, 1.0f);
    addDiagnosticHistogram(histograms, 4u, tone.shoulderContribution, 1.0f);
    addDiagnosticHistogram(histograms, 5u, tone.shadowProtectionFactor, 1.0f);

    if (inputLuminance < 0.01f) accumulateNearBlack(0u, inputLuminance, tone.expandedLuminance, coreLuminance, details);
    if (inputLuminance < 0.02f) accumulateNearBlack(1u, inputLuminance, tone.expandedLuminance, coreLuminance, details);
    if (inputLuminance < 0.05f) accumulateNearBlack(2u, inputLuminance, tone.expandedLuminance, coreLuminance, details);

    if (diagnosticROIContains(gid, width, height, p)) {
        addDiagnosticHistogram(histograms, 6u, inputLuminance, kDiagnosticLuminanceRange);
        addDiagnosticHistogram(histograms, 7u, tone.expandedLuminance, kDiagnosticLuminanceRange);
        addDiagnosticHistogram(histograms, 8u, coreLuminance, kDiagnosticLuminanceRange);
        addDiagnosticHistogram(histograms, 9u, tone.lowMidContribution, 1.0f);
        addDiagnosticHistogram(histograms, 10u, tone.shoulderContribution, 1.0f);
        addDiagnosticHistogram(histograms, 11u, tone.shadowProtectionFactor, 1.0f);
        float inputMinimum = min(inputLinear.x, min(inputLinear.y, inputLinear.z));
        float inputMaximum = max(inputLinear.x, max(inputLinear.y, inputLinear.z));
        float coreMinimum = min(coreRGB.x, min(coreRGB.y, coreRGB.z));
        float coreMaximum = max(coreRGB.x, max(coreRGB.y, coreRGB.z));
        float inputSaturation = clamp((inputMaximum - inputMinimum) / max(inputLuminance, 1e-6f), 0.0f, 1.0f);
        float coreSaturation = clamp((coreMaximum - coreMinimum) / max(coreLuminance, 1e-6f), 0.0f, 1.0f);
        float saturationDelta = clamp(coreSaturation - inputSaturation, -0.5f, 0.5f);
        atomic_fetch_add_explicit(&details[0], 1u, memory_order_relaxed);
        atomic_fetch_add_explicit(&details[1], uint(clamp(coreRGB.x, 0.0f, 8.0f) * kDiagnosticRGBSumScale + 0.5f), memory_order_relaxed);
        atomic_fetch_add_explicit(&details[2], uint(clamp(coreRGB.y, 0.0f, 8.0f) * kDiagnosticRGBSumScale + 0.5f), memory_order_relaxed);
        atomic_fetch_add_explicit(&details[3], uint(clamp(coreRGB.z, 0.0f, 8.0f) * kDiagnosticRGBSumScale + 0.5f), memory_order_relaxed);
        atomic_fetch_add_explicit(&details[4], uint(clamp(coreSaturation, 0.0f, 1.0f) * kDiagnosticChromaSumScale + 0.5f), memory_order_relaxed);
        atomic_fetch_add_explicit(&details[5], uint((saturationDelta + 0.5f) * kDiagnosticChromaSumScale + 0.5f), memory_order_relaxed);
        atomic_fetch_max_explicit(&details[6], uint(inputLuminance * 256.0f + 0.5f), memory_order_relaxed);
        atomic_fetch_max_explicit(&details[7], uint(tone.expandedLuminance * 256.0f + 0.5f), memory_order_relaxed);
        atomic_fetch_max_explicit(&details[8], uint(coreLuminance * 256.0f + 0.5f), memory_order_relaxed);
    }
}

inline float p010LumaSignal(float stored, constant SDRToHDRParameters& p);

// Luma signal of one texel for the three input layouts (0 NV12, 1 P010,
// 2 BGRA). Only the luma plane is read so guidance costs no chroma traffic.
template <typename Texture>
inline float guidanceLumaSignal(Texture texture, uint2 position, uint layout,
                                constant SDRToHDRParameters& p) {
    if (layout == 0u) {
        return (texture.read(position).r - p.yOffset) * p.yScale;
    }
    if (layout == 1u) {
        return p010LumaSignal(texture.read(position).r, p);
    }
    return dot(texture.read(position).rgb, kBT709Luma);
}

inline float guidanceStoredToSignal(float stored, uint layout, constant SDRToHDRParameters& p) {
    return layout == 0u ? (stored - p.yOffset) * p.yScale : p010LumaSignal(stored, p);
}

// Range-weighted (bilateral) accumulator in the signal domain.
struct GuidanceAccumulator {
    float center;
    float inverseTwoSigmaSquared;
    float weightSum;
    float valueSum;

    inline void add(float value) {
        float difference = value - center;
        float weight = exp(-difference * difference * inverseTwoSigmaSquared);
        weightSum += weight;
        valueSum += weight * value;
    }
};

inline GuidanceAccumulator makeGuidanceAccumulator(float center, constant SDRToHDRParameters& p,
                                                   float toleranceOverride = -1.0f) {
    float tolerance = max(toleranceOverride > 0.0f ? toleranceOverride : p.gainGuidanceTolerance, 1e-4f);
    return GuidanceAccumulator{center, 1.0f / (2.0f * tolerance * tolerance), 0.0f, 0.0f};
}

inline bool guidanceIsTextureAdaptive(constant SDRToHDRParameters& p) {
    return p.gainGuidanceTextureHigh > p.gainGuidanceTextureLow;
}

inline float guidanceRatioFromAccumulator(GuidanceAccumulator a, constant SDRToHDRParameters& p) {
    float centerLinear = inverseTransfer(a.center, p);
    if (centerLinear <= 1e-6f) {
        return 1.0f;
    }
    float guidedLinear = inverseTransfer(a.valueSum / a.weightSum, p);
    return clamp(guidedLinear / centerLinear, 0.25f, 4.0f);
}

// Ratio between the linear light of the noise-gated local mean luma and the
// pixel's own luma: neighbours within the tolerance are averaged, neighbours
// across a real edge get ~zero weight, so the ratio is ~1 at edges and the
// gain follows the local base level inside flat regions.
//
// The (2r+1)^2 window is visited as (r+1)^2 2x2 blocks whose last column/row
// contributes only its left/top texels, in the fixed order w, z, x, y
// (MSL gather order: x=(i0,j1) y=(i1,j1) z=(i1,j0) w=(i0,j0)). The gather
// path and the per-texel reference path use the same order, so their float
// sums and the output are bit-identical.

inline bool guidanceCanSkipFlatMidtone(float centerSignal, constant SDRToHDRParameters& p) {
    if (p.toneCurveRevision != 2u || p.sceneStatisticsValid == 0u || p.perceptualImpact > 0.0f) {
        return false;
    }
    float shadowFloor = clamp(p.sceneShadowFloor, 0.001f, 0.20f);
    float shadowTop = min(max(p.sceneShadowTop, shadowFloor + 0.025f), 0.60f);
    float shoulderStart = 0.68f - 0.20f * clamp(p.contrastStrength, 0.0f, 1.0f);
    if (shoulderStart <= shadowTop + 0.08f) return false;
    float margin = 3.0f * p.gainGuidanceTolerance;
    if (centerSignal <= margin) return false;
    float lowLinear = inverseTransfer(max(centerSignal - margin, 0.0f), p);
    float highLinear = inverseTransfer(min(centerSignal + margin, 1.0f), p);
    return lowLinear > shadowTop + 0.005f && highLinear < shoulderStart - 0.005f;
}

// Reference path: one edge-clamped read per window texel. Used for BGRA,
// radius 3-4, and when gainGuidanceReferencePath is set (tests).
template <typename Texture>
inline float gainGuidanceRatioReference(Texture texture, uint2 gid, uint layout, int radius,
                                        constant SDRToHDRParameters& p) {
    float centerSignal = guidanceLumaSignal(texture, gid, layout, p);
    if (!guidanceIsTextureAdaptive(p) && guidanceCanSkipFlatMidtone(centerSignal, p)) {
        return 1.0f;
    }
    int2 last = int2(texture.get_width() - 1, texture.get_height() - 1);
    float tolerance = -1.0f;
    if (guidanceIsTextureAdaptive(p)) {
        // First pass: unweighted local standard deviation of the window.
        float sum = 0.0f, sumSquares = 0.0f;
        int count = 0;
        for (int dy = -radius; dy <= radius; ++dy) {
            for (int dx = -radius; dx <= radius; ++dx) {
                float v = guidanceLumaSignal(texture, uint2(clamp(int2(gid) + int2(dx, dy), int2(0), last)), layout, p);
                sum += v;
                sumSquares += v * v;
                ++count;
            }
        }
        float mean = sum / float(count);
        float deviation = sqrt(max(sumSquares / float(count) - mean * mean, 0.0f));
        float texture01 = smoothStepSafe(p.gainGuidanceTextureLow, p.gainGuidanceTextureHigh, deviation);
        tolerance = mix(p.gainGuidanceTolerance, p.gainGuidanceMinimumTolerance, texture01);
    }
    GuidanceAccumulator a = makeGuidanceAccumulator(centerSignal, p, tolerance);
    for (int by = 0; by <= radius; ++by) {
        for (int bx = 0; bx <= radius; ++bx) {
            int2 origin = int2(gid) + int2(2 * bx - radius, 2 * by - radius);
            a.add(guidanceLumaSignal(texture, uint2(clamp(origin, int2(0), last)), layout, p));
            if (bx < radius) {
                a.add(guidanceLumaSignal(texture, uint2(clamp(origin + int2(1, 0), int2(0), last)), layout, p));
            }
            if (by < radius) {
                a.add(guidanceLumaSignal(texture, uint2(clamp(origin + int2(0, 1), int2(0), last)), layout, p));
                if (bx < radius) {
                    a.add(guidanceLumaSignal(texture, uint2(clamp(origin + int2(1, 1), int2(0), last)), layout, p));
                }
            }
        }
    }
    return guidanceRatioFromAccumulator(a, p);
}

// Gather path for single-channel luma (NV12/P010): (r+1)^2 gathers replace
// (2r+1)^2 reads (9 instead of 25 at radius 2). clamp_to_edge matches the
// reference's per-coordinate clamp, and gather returns unfiltered texels.
template <int Radius>
inline float gainGuidanceRatioGather(texture2d<float, access::sample> texture, uint2 gid, uint layout,
                                     constant SDRToHDRParameters& p) {
    float centerSignal = guidanceLumaSignal(texture, gid, layout, p);
    if (guidanceCanSkipFlatMidtone(centerSignal, p)) {
        return 1.0f;
    }
    constexpr sampler gatherSampler(coord::normalized, address::clamp_to_edge, filter::nearest);
    float2 inverseSize = 1.0f / float2(texture.get_width(), texture.get_height());
    GuidanceAccumulator a = makeGuidanceAccumulator(centerSignal, p);
    for (int by = 0; by <= Radius; ++by) {
        for (int bx = 0; bx <= Radius; ++bx) {
            int2 origin = int2(gid) + int2(2 * bx - Radius, 2 * by - Radius);
            float4 g = texture.gather(gatherSampler, (float2(origin) + 1.0f) * inverseSize);
            a.add(guidanceStoredToSignal(g.w, layout, p));
            if (bx < Radius) {
                a.add(guidanceStoredToSignal(g.z, layout, p));
            }
            if (by < Radius) {
                a.add(guidanceStoredToSignal(g.x, layout, p));
                if (bx < Radius) {
                    a.add(guidanceStoredToSignal(g.y, layout, p));
                }
            }
        }
    }
    return guidanceRatioFromAccumulator(a, p);
}

inline float gainGuidanceRatio(texture2d<float, access::sample> texture, uint2 gid, uint layout,
                               constant SDRToHDRParameters& p) {
    if (p.gainGuidanceRadius == 0u) {
        return 1.0f;
    }
    int radius = int(min(p.gainGuidanceRadius, 4u));
    if (p.gainGuidanceReferencePath == 0u && !guidanceIsTextureAdaptive(p)) {
        if (radius == 2) { return gainGuidanceRatioGather<2>(texture, gid, layout, p); }
        if (radius == 1) { return gainGuidanceRatioGather<1>(texture, gid, layout, p); }
    }
    return gainGuidanceRatioReference(texture, gid, layout, radius, p);
}

inline float gainGuidanceRatio(texture2d<float, access::read> texture, uint2 gid, uint layout,
                               constant SDRToHDRParameters& p) {
    if (p.gainGuidanceRadius == 0u) {
        return 1.0f;
    }
    return gainGuidanceRatioReference(texture, gid, layout, int(min(p.gainGuidanceRadius, 4u)), p);
}

// How skin-like a signal RGB is (0...1): red is the largest channel, hue
// from -25 degrees (pink) to 60 (cream yellow), saturation 0.025-0.55, with
// soft edges. Pale pink (255,238,238) and cream-lit (252,244,200) toon skin
// count; neutral white, cool and strongly saturated colours do not. Mirrors HDRReference.skinHighlightWeight.
inline float skinHighlightWeight(float3 s) {
    // HSV hue: red-max covers pink to yellow (-60..60), green-max covers
    // yellow to green (60..180). The brightest cream-lit toon skin often has
    // green a hair above red (246, 252, 218: hue 71), and compression noise
    // flips the order pixel to pixel, so a red-max-only test leaves blotches.
    if (s.b > s.r && s.b > s.g) return 0.0f;
    float high = max(s.r, s.g);
    float range = high - min(s.r, min(s.g, s.b));
    if (range <= 1e-5f || high <= 1e-5f) return 0.0f;
    float hue = s.r >= s.g ? 60.0f * (s.g - s.b) / range : 120.0f + 60.0f * (s.b - s.r) / range;
    float saturation = range / high;
    float hueWeight = smoothStepSafe(-35.0f, -20.0f, hue) * (1.0f - smoothStepSafe(76.0f, 86.0f, hue));
    float saturationWeight = smoothStepSafe(0.025f, 0.06f, saturation) * (1.0f - smoothStepSafe(0.40f, 0.55f, saturation));
    // Past pure yellow only pale cream counts; vivid yellow-green is not skin.
    float yellowLimit = mix(1.0f, 1.0f - smoothStepSafe(0.22f, 0.32f, saturation), smoothStepSafe(58.0f, 66.0f, hue));
    return hueWeight * saturationWeight * yellowLimit;
}

// Compresses luminance above `ceiling`: the slope eases from 1 to 0.02 over
// about 0.1, so skin shading keeps its order but settles just above the
// ceiling (about 1.0-1.1x paper white) instead of reaching specular
// brightness. Mirrors HDRReference.skinRolledLuminance.
inline float skinRolledLuminance(float y, float ceiling) {
    float over = y - ceiling;
    return over <= 0.0f ? y : ceiling + over * (0.02f + 0.98f * 0.1f / (0.1f + over));
}

inline float2 reconstructedChroma(texture2d<float, access::read> uvTexture, uint2 lumaPosition, constant SDRToHDRParameters& p);
inline float2 p010ChromaSignal(float2 stored, constant SDRToHDRParameters& p);
inline float2 p010ChromaSignalInterpolated(float2 stored, constant SDRToHDRParameters& p);

// Skin region test for skin highlight protection. 16 samples on two rings
// (radius r and 2r, r = 1.2% of the frame height) around a bright warm or
// neutral pixel return two fractions:
// x: samples at least 85% as bright as the pixel. About 1 inside a broad area
//    and 0.5 at its edge (face edges next to dark hair); 0 for a small
//    specular on darker surroundings, which keeps its expansion.
// y: samples that are also skin-coloured. A highlight of any colour
//    surrounded by equally bright skin (a toon nose or cheek highlight) is
//    part of the skin; an eye glint on the iris or a glint on darker skin
//    is not.
// Non-candidates return (1, 0) and pay no extra reads.
struct SkinRegionCounter {
    float bright = 0.0f;
    float skin = 0.0f;
};

inline void countSkinRegionSample(thread SkinRegionCounter& counter, float3 rgb, float threshold) {
    float3 s = clamp(rgb, 0.0f, 1.0f);
    if (dot(s, kBT709Luma) >= threshold) {
        counter.bright += 1.0f;
        counter.skin += skinHighlightWeight(s) >= 0.5f ? 1.0f : 0.0f;
    }
}

inline bool skinRegionCandidate(float3 s, constant SDRToHDRParameters& p) {
    return p.skinHighlightProtection > 0.0f && dot(s, kBT709Luma) >= 0.5f && s.r + 0.02f >= s.b;
}

constant float2 kSkinRingDirections[8] = {
    float2(1.0f, 0.0f), float2(0.70710678f, 0.70710678f), float2(0.0f, 1.0f), float2(-0.70710678f, 0.70710678f),
    float2(-1.0f, 0.0f), float2(-0.70710678f, -0.70710678f), float2(0.0f, -1.0f), float2(0.70710678f, -0.70710678f)
};

// NV12 (layout 0) and P010 (layout 1).
template <typename YTexture>
inline float2 skinRegion(YTexture yTexture, texture2d<float, access::read> uvTexture, uint2 gid, uint layout,
                         float3 signal, constant SDRToHDRParameters& p) {
    float3 s = clamp(signal, 0.0f, 1.0f);
    if (!skinRegionCandidate(s, p)) return float2(1.0f, 0.0f);
    float threshold = dot(s, kBT709Luma) * 0.85f;
    float radius = max(4.0f, float(yTexture.get_height()) * 0.012f);
    int2 last = int2(int(yTexture.get_width()) - 1, int(yTexture.get_height()) - 1);
    SkinRegionCounter counter;
    for (uint i = 0; i < 8u; ++i) {
        for (uint ring = 1; ring <= 2u; ++ring) {
            uint2 q = uint2(clamp(int2(gid) + int2(round(kSkinRingDirections[i] * radius * float(ring))), int2(0), last));
            float stored = yTexture.read(q).r;
            float y = layout == 0u ? (stored - p.yOffset) * p.yScale : p010LumaSignal(stored, p);
            float2 uv = reconstructedChroma(uvTexture, q, p);
            if (layout == 1u) uv = p010ChromaSignalInterpolated(uv, p);
            countSkinRegionSample(counter, ycbcrToRGB(y, uv, p), threshold);
        }
    }
    return float2(counter.bright, counter.skin) / 16.0f;
}

// BGRA.
inline float2 skinRegion(texture2d<float, access::read> texture, uint2 gid, float3 signal, constant SDRToHDRParameters& p) {
    float3 s = clamp(signal, 0.0f, 1.0f);
    if (!skinRegionCandidate(s, p)) return float2(1.0f, 0.0f);
    float threshold = dot(s, kBT709Luma) * 0.85f;
    float radius = max(4.0f, float(texture.get_height()) * 0.012f);
    int2 last = int2(int(texture.get_width()) - 1, int(texture.get_height()) - 1);
    SkinRegionCounter counter;
    for (uint i = 0; i < 8u; ++i) {
        for (uint ring = 1; ring <= 2u; ++ring) {
            uint2 q = uint2(clamp(int2(gid) + int2(round(kSkinRingDirections[i] * radius * float(ring))), int2(0), last));
            countSkinRegionSample(counter, texture.read(q).rgb, threshold);
        }
    }
    return float2(counter.bright, counter.skin) / 16.0f;
}

// Area-aware highlights. A low-resolution bright-area mask of the frame
// (highlightAreaCoverage* -> Mean -> Max -> Tent, at the end of this file)
// tells a small light from a broad bright surface; the broad surface keeps
// only part of the expansion above the bright knee. Mirrors
// HDRReference.highlightArea*; the constants are twins of
// HDRConfiguration.highlightArea*.
constant float kHighlightAreaBrightLow = 0.25f;
constant float kHighlightAreaBrightHigh = 0.60f;
constant float kHighlightAreaBroadLow = 0.30f;
constant float kHighlightAreaBroadHigh = 0.70f;
constant float kHighlightAreaMaximumReduction = 0.75f;
constexpr sampler kHighlightAreaSampler(coord::normalized, address::clamp_to_edge, filter::linear);

inline float highlightAreaShoulderStart(constant SDRToHDRParameters& p) {
    return 0.68f - 0.20f * clamp(p.contrastStrength, 0.0f, 1.0f);
}

inline float highlightAreaKnee(constant SDRToHDRParameters& p) {
    float start = highlightAreaShoulderStart(p);
    return start + kHighlightAreaBrightLow * (1.0f - start);
}

inline float highlightAreaBrightness(float luminance, constant SDRToHDRParameters& p) {
    float start = highlightAreaShoulderStart(p);
    float span = 1.0f - start;
    return smoothStepSafe(start + kHighlightAreaBrightLow * span, start + kHighlightAreaBrightHigh * span, luminance);
}

// The mask value at the centre of frame pixel gid; 0 when the feature is off.
inline float highlightAreaAt(texture2d<float, access::sample> areaMask, uint2 gid, uint2 frameSize,
                             constant SDRToHDRParameters& p) {
    if (!(p.highlightAreaAwareness > 0.0f || p.perceptualImpact > 0.0f)) return 0.0f;
    return areaMask.sample(kHighlightAreaSampler, (float2(gid) + 0.5f) / float2(frameSize), level(0.0f)).r;
}

// Broad bright surfaces held at SDR (HDRWindow). A second mask, built from
// the input codes' SDR luminance (sRGB EOTF, BT.709 luma), finds broad bright
// surfaces; a pixel there is pulled from its on-screen luminance towards its
// SDR luminance. Mirrors HDRReference.broadSurface* and the hold in
// HDRReference.process; the constants are twins of
// HDRConfiguration.broadSurfaceBrightLow/High.
constant float kBroadSurfaceBrightLow = 0.15f;
constant float kBroadSurfaceBrightHigh = 0.60f;

inline float sdrDisplayLuminance(float3 signal) {
    float3 s = clamp(signal, 0.0f, 1.0f);
    return dot(float3(inverseSRGB(s.r), inverseSRGB(s.g), inverseSRGB(s.b)), kBT709Luma);
}

inline float broadSurfaceBrightness(float3 signal) {
    return smoothStepSafe(kBroadSurfaceBrightLow, kBroadSurfaceBrightHigh, sdrDisplayLuminance(signal));
}

// The broad-surface mask value at the centre of frame pixel gid; 0 when off.
inline float broadSurfaceAt(texture2d<float, access::sample> broadMask, uint2 gid, uint2 frameSize,
                            constant SDRToHDRParameters& p) {
    if (!(p.broadSurfaceSDR > 0.0f)) return 0.0f;
    return broadMask.sample(kHighlightAreaSampler, (float2(gid) + 0.5f) / float2(frameSize), level(0.0f)).r;
}

// Linear BT.2020 <-> Display P3 (D65 both), and Display P3 luminance weights
// (columns; twins of HDRColorMath.bt2020ToDisplayP3, displayP3ToBT2020,
// displayP3Luminance).
constant float3x3 kBT2020ToDisplayP3 = float3x3(
    float3(1.34357825f, -0.0652974528f, 0.00282178726f),
    float3(-0.282179671f, 1.07578792f, -0.0195984945f),
    float3(-0.0613985821f, -0.0104904631f, 1.01677671f)
);
constant float3x3 kDisplayP3ToBT2020 = float3x3(
    float3(0.753833034f, 0.045743849f, -0.00121034035f),
    float3(0.198597369f, 0.94177722f, 0.0176017173f),
    float3(0.0475695966f, 0.0124789312f, 0.983608623f)
);
constant float3 kDisplayP3Luma = float3(0.228974495f, 0.691740266f, 0.0792852397f);

// Mirrors HDRColorMath.limitToDisplayP3: toward neutral at constant luminance
// until no Display P3 channel is negative. Colours inside Display P3 come back
// unchanged.
inline float3 limitToDisplayP3(float3 bt2020) {
    float3 p3 = kBT2020ToDisplayP3 * bt2020;
    float low = min(p3.x, min(p3.y, p3.z));
    if (!(low < 0.0f)) return bt2020;
    float y = dot(p3, kDisplayP3Luma);
    float scale = y > 0.0f ? clamp(y / max(y - low, 1e-12f), 0.0f, 1.0f) : 1.0f;
    return kDisplayP3ToBT2020 * max(float3(y) + (p3 - float3(y)) * scale, 0.0f);
}

// BT.2100 ICtCp (PQ) of linear BT.2020 in nits, and back (columns; twins of
// HDRColorMath.ictcp(bt2020Nits:) and bt2020Nits(ictcp:), which run in Double).
constant float3x3 kICtCpLMSFromBT2020 = float3x3(
    float3(1688.0f, 683.0f, 99.0f) / 4096.0f,
    float3(2146.0f, 2951.0f, 309.0f) / 4096.0f,
    float3(262.0f, 462.0f, 3688.0f) / 4096.0f
);
constant float3x3 kICtCpLMSFromICtCp = float3x3(
    float3(1.0f, 1.0f, 1.0f),
    float3(0.008609037037932761f, -0.008609037037932752f, 0.5600313357106791f),
    float3(0.11102962500302598f, -0.11102962500302593f, -0.3206271749873188f)
);
constant float3x3 kICtCpBT2020FromLMS = float3x3(
    float3(3.4366066943330789f, -0.79132955559892892f, -0.025949899690592672f),
    float3(-2.5064521186562705f, 1.9836004517922912f, -0.098913714711726455f),
    float3(0.069845424323191518f, -0.19227089619336202f, 1.1248636144023192f)
);

// pqEncode and pqDecode for the colour step only, with powr: every base is
// non-negative (clamped to 0...1, or a ratio of clamped positive terms). The
// shared pqEncode and pqDecode, which other paths and v9 use, keep pow.
inline float3 colourStepPQEncode(float3 normalizedLuminance) {
    constexpr float m1 = 2610.0f / 16384.0f;
    constexpr float m2 = 2523.0f / 32.0f;
    constexpr float c1 = 3424.0f / 4096.0f;
    constexpr float c2 = 2413.0f / 128.0f;
    constexpr float c3 = 2392.0f / 128.0f;
    float3 powered = powr(clamp(normalizedLuminance, 0.0f, 1.0f), float3(m1));
    return powr((c1 + c2 * powered) / (1.0f + c3 * powered), float3(m2));
}

inline float3 colourStepPQDecode(float3 signal) {
    constexpr float m1 = 2610.0f / 16384.0f;
    constexpr float m2 = 2523.0f / 32.0f;
    constexpr float c1 = 3424.0f / 4096.0f;
    constexpr float c2 = 2413.0f / 128.0f;
    constexpr float c3 = 2392.0f / 128.0f;
    float3 powered = powr(clamp(signal, 0.0f, 1.0f), float3(1.0f / m2));
    return powr(max(powered - c1, 0.0f) / max(c2 - c3 * powered, 1e-6f), float3(1.0f / m1));
}

// The same transform, arranged so that a neutral colour gives Ct = Cp = 0
// exactly in Float32: the LMS rows sum to 1, so LMS = M (rgb - g) + g; and
// the Ct and Cp rows sum to 0, so they are taken from the PQ differences
// L - M and S - M ((6610, -13613, 7003) and (17933, -17390, -543) / 4096).
inline float3 ictcpFromBT2020Nits(float3 nits) {
    float3 rgb = max(nits, 0.0f);
    float3 lms = kICtCpLMSFromBT2020 * (rgb - float3(rgb.g)) + float3(rgb.g);
    float3 pq = colourStepPQEncode(lms / 10000.0f);
    float dl = pq.x - pq.y, ds = pq.z - pq.y;
    return float3(0.5f * (pq.x + pq.y), (6610.0f * dl + 7003.0f * ds) / 4096.0f, (17933.0f * dl - 543.0f * ds) / 4096.0f);
}

// Back to linear BT.2020 nits, neutral-exact as well: the BT.2020-from-LMS
// rows sum to 1, so rgb = M (lms - M) + M. A neutral ICtCp (Ct = Cp = 0) gives
// PQ L = M = S (the I column is 1), so L = M = S and an exactly grey result.
inline float3 bt2020NitsFromICtCp(float3 itp) {
    float3 pq = kICtCpLMSFromICtCp * itp;
    float3 lms = colourStepPQDecode(pq) * 10000.0f;
    return kICtCpBT2020FromLMS * (lms - float3(lms.y)) + float3(lms.y);
}

// The colour step of youtube-hlg-lut-v2's forms (ii) (table 3) and (iii)
// (table 4), after the curve and level, on relative linear BT.2020 (SDR white
// 1). Mirrors HDRColorMath.youtubeColourStep: (Ct, Cp) += (2 dT, dP) or *=
// exp2(scale) at SDR white 203.30556 nits, rescaled to the BT.2020 luminance it
// had, then the Display P3 limit; at strength 0 only the limit. In Float32 the
// step is a plain round trip, neutral-exact both ways: grey in gives Ct = Cp =
// 0, which neither the scale nor the (zero on the diagonal) offsets move, and
// an exactly grey result.
//
// It sits in transformSignalRGB only, so no caller of linearizeSignal sees it:
// accumulateDebug, transformSignalRGB itself, estimate{NV12,P010,BGRA}TemporalLuminance
// and highlightAreaCoverage{NV12,P010,BGRA} (`rg -n "linearizeSignal\(" Sources/HDRCore/Shaders`).
inline float3 youtubeColourStep(float3 bt2020, float3 signal, constant SDRToHDRParameters& p, float2 v2Sample,
                                bool haveV2Sample) {
    float strength = p.youtubeChromaTrim;
    if (!(strength > 0.0f)) return limitToDisplayP3(bt2020);
    constexpr float kWhite = 203.30556f;
    float3 nits = bt2020 * kWhite;
    float3 itp = ictcpFromBT2020Nits(nits);
    float3 moved = itp;
    if (kYouTubeTrimTable == 4u) {
        float2 offset = youtubeTrimLUTV2Offset(signal) * strength;
        moved.y += 2.0f * offset.x;
        moved.z += offset.y;
    } else {
        // The curve's own read of kYouTubeTrimLUTV2Scale at this signal, when it ran.
        float scale = (haveV2Sample ? v2Sample : youtubeTrimLUTV2Sample(signal)).y;
        moved.yz *= exp2(strength * scale);
    }
    float3 out = bt2020NitsFromICtCp(moved);
    float before = dot(nits, kBT2020Luma), after = dot(out, kBT2020Luma);
    if (!(after > 1e-9f) || !(before > 0.0f)) return limitToDisplayP3(bt2020);
    return limitToDisplayP3(out * (before / after) / kWhite);
}

inline float3 transformSignalRGB(float3 signal, constant SDRToHDRParameters& p, float guidanceRatio = 1.0f,
                                 float2 region = float2(1.0f, 0.0f), float area = 0.0f, float broad = 0.0f) {
    float2 v2Sample = float2(0.0f);
    bool haveV2Sample = false;
    float3 linear = linearizeSignal(signal, p, v2Sample, haveV2Sample);
    float luminance = max(dot(linear, kBT709Luma), 0.0f);
    float impact = clamp(p.perceptualImpact, 0.0f, 1.0f);
    bool isYouTubeDecode = (p.transferFunction == 6u || p.transferFunction == 7u);
    float3 clampedSignal = clamp(signal, 0.0f, 1.0f);
    float skinW = impact > 0.0f ? skinHighlightWeight(clampedSignal) : 0.0f;
    float maxLinear = clamp(max(linear.x, max(linear.y, linear.z)), 0.0f, 1.0f);
    float driverLuminance = luminance;
    if (impact > 0.0f && !isYouTubeDecode) {
        float emissiveMix = min(1.0f, impact * 1.35f) * (1.0f - skinW) * smoothStepSafe(0.30f, 0.80f, maxLinear);
        driverLuminance = mix(luminance, maxLinear, emissiveMix);
    }
    float gain;
    float expandedLuminance;
    if (guidanceRatio == 1.0f) {
        float driverExpanded = toneExpand(driverLuminance, p);
        // Preserve near-black light; only exact black requires a divide guard.
        gain = driverLuminance > 0.0f ? driverExpanded / driverLuminance : 0.0f;
        expandedLuminance = (impact > 0.0f && !isYouTubeDecode) ? luminance * gain : driverExpanded;
    } else {
        // The gain is evaluated at the noise-gated local luminance and applied
        // to the pixel itself: sub-tolerance fluctuations (grain, compression
        // blocks, quantization steps) keep their source log-contrast instead
        // of being stretched by the curve's local slope, while edges above
        // the tolerance fall outside the gate and keep their per-pixel gain.
        float guidedLuminance = driverLuminance * guidanceRatio;
        gain = guidedLuminance > 0.0f ? toneExpand(guidedLuminance, p) / guidedLuminance : 0.0f;
        expandedLuminance = luminance * gain;
    }
    if (p.highlightAreaAwareness > 0.0f && area > 0.0f) {
        // The luminance the curve was evaluated at (the guided one on guided kernels).
        float curveLuminance = guidanceRatio == 1.0f ? driverLuminance : driverLuminance * guidanceRatio;
        float knee = highlightAreaKnee(p);
        if (curveLuminance > knee) {
            // Reduce only the expansion above the knee: continuous at the
            // knee, order-preserving, never below the unexpanded luminance.
            float curveExpanded = curveLuminance * gain;
            float kneeExpanded = toneExpand(knee, p);
            float reduction = p.highlightAreaAwareness * kHighlightAreaMaximumReduction *
                smoothStepSafe(kHighlightAreaBroadLow, kHighlightAreaBroadHigh, area);
            if (impact > 0.0f) {
                float sMax = max(clampedSignal.x, max(clampedSignal.y, clampedSignal.z));
                float breakthrough = 1.0f - 0.35f * impact * smoothStepSafe(0.92f, 1.0f, sMax) *
                    (1.0f - smoothStepSafe(0.55f, 0.85f, area));
                reduction *= breakthrough;
            }
            float reduced = kneeExpanded + (curveExpanded - kneeExpanded) * (1.0f - reduction);
            gain = min(curveExpanded, max(reduced, curveLuminance)) / curveLuminance;
            expandedLuminance = luminance * gain;
        }
    }
    if (impact > 0.0f && !isYouTubeDecode) {
        float toeDepth = 0.0f;
        if (p.transferFunction == 0u || p.transferFunction == 1u) {
            toeDepth = 0.28f * impact;
        } else if (p.transferFunction == 8u) {
            toeDepth = 0.10f * impact;
        }
        if (toeDepth > 0.0f) {
            float toeBand = smoothStepSafe(0.0015f, 0.018f, luminance) * (1.0f - smoothStepSafe(0.08f, 0.30f, luminance));
            float shadowFactor = 1.0f - toeDepth * toeBand;
            gain *= shadowFactor;
            expandedLuminance *= shadowFactor;
        }
    }
    // Output level (YouTube decodes): the curve, the area reduction and the
    // saturation compensation work before it, skin protection after it in
    // on-screen units. Mirrors HDRReference.process.
    gain *= p.outputLevel;
    expandedLuminance *= p.outputLevel;
    if (impact > 0.0f && isYouTubeDecode && p.highlightAreaAwareness > 0.0f && area > 0.0f && expandedLuminance > 1.10f) {
        float ytReduction = 0.72f * impact * p.highlightAreaAwareness *
            smoothStepSafe(kHighlightAreaBroadLow, kHighlightAreaBroadHigh, area);
        float held = 1.10f + (expandedLuminance - 1.10f) * (1.0f - ytReduction);
        gain *= held / expandedLuminance;
        expandedLuminance = held;
    }
    if (impact > 0.0f && expandedLuminance > 0.0f) {
        float coreCeiling = (p.outputMode == 0 ? min(p.peakRatio, p.masteringHeadroom) : p.peakRatio) * p.outputLevel;
        if (expandedLuminance < coreCeiling) {
            float smallArea = 1.0f - smoothStepSafe(0.10f, 0.42f, max(area, broad));
            float coreSignal = isYouTubeDecode ? clamp(expandedLuminance / max(p.outputLevel, 1.0f), 0.0f, 1.0f) : driverLuminance;
            float coreBoost = 1.0f + 0.52f * impact * smallArea * (1.0f - skinW) * smoothStepSafe(0.60f, 0.98f, coreSignal);
            if (coreBoost > 1.0f) {
                float boosted = (coreBoost * expandedLuminance) /
                    max(1.0f + (coreBoost - 1.0f) * (expandedLuminance / max(coreCeiling, 1e-6f)), 1e-6f);
                gain *= boosted / expandedLuminance;
                expandedLuminance = boosted;
            }
        }
    }
    if (p.skinHighlightProtection > 0.0f && expandedLuminance > p.skinHighlightCeiling) {
        float weight = max(skinHighlightWeight(clampedSignal) * smoothStepSafe(0.05f, 0.20f, region.x),
                           smoothStepSafe(0.25f, 0.50f, region.y)) * p.skinHighlightProtection;
        if (weight > 0.0f) {
            float protectedLuminance = mix(expandedLuminance, skinRolledLuminance(expandedLuminance, p.skinHighlightCeiling), weight);
            gain *= protectedLuminance / expandedLuminance;
            expandedLuminance = protectedLuminance;
        }
    }
    if (p.broadSurfaceSDR > 0.0f && broad > 0.0f && expandedLuminance > 0.0f) {
        float weight = p.broadSurfaceSDR * smoothStepSafe(kHighlightAreaBroadLow, kHighlightAreaBroadHigh, broad);
        float sdr = sdrDisplayLuminance(signal);
        if (weight > 0.0f && expandedLuminance > sdr) {
            float held = expandedLuminance - weight * (expandedLuminance - sdr);
            gain *= held / expandedLuminance;
            expandedLuminance = held;
        }
    }
    float3 expanded = linear * gain;
    // Use the fixed output-domain peak as the upper edge. Using the sample
    // itself as edge1 made every value >= 1.001 land at t=1, collapsing the
    // entire highlight chroma transition into a 0.1% luminance interval.
    float chromaReduction = clamp(
        p.saturationCompensation * smoothStepSafe(1.0f, max(1.001f, p.peakRatio), expandedLuminance / p.outputLevel) * 0.35f,
        0.0f,
        1.0f
    );
    if (impact > 0.0f) {
        chromaReduction *= (1.0f - 0.75f * impact * (1.0f - skinW));
    }
    expanded = mix(expanded, float3(expandedLuminance), chromaReduction);

    float3 bt2020 = kBT709ToBT2020 * expanded;
    // youtube-hlg-lut-v2 forms (ii) and (iii): the colour step after the
    // curve, compiled only into builds whose trim is effective.
    if (kYouTubeTrimCompiled && kYouTubeTrimTable >= 3u) {
        bt2020 = youtubeColourStep(bt2020, clampedSignal, p, v2Sample, haveV2Sample);
    }
    if (impact > 0.0f) {
        if (!isYouTubeDecode) {
            float baseChroma = max(p.chromaExpansion, 1.0f + 0.22f * impact);
            float hiChroma = 0.30f * impact * smoothStepSafe(0.45f, 0.95f, maxLinear);
            float factor = 1.0f + (baseChroma + hiChroma - 1.0f) * (1.0f - skinW);
            bt2020 = limitToDisplayP3(expandChroma(bt2020, factor));
        } else {
            float factor = 1.0f + 0.12f * impact * (1.0f - skinW) * smoothStepSafe(1.5f, 4.0f, expandedLuminance);
            bt2020 = limitToDisplayP3(expandChroma(bt2020, factor));
        }
    } else if (p.chromaExpansion > 1.0f) {
        float factor = 1.0f + (p.chromaExpansion - 1.0f) * (1.0f - skinHighlightWeight(clampedSignal));
        bt2020 = expandChroma(bt2020, factor);
    }
    float outputPeakRatio = (p.outputMode == 0 ? min(p.peakRatio, p.masteringHeadroom) : p.peakRatio) * p.outputLevel;
    bt2020 = gamutCompress(bt2020, dot(bt2020, kBT2020Luma), outputPeakRatio);
    bt2020 = clamp(bt2020, 0.0f, outputPeakRatio);

    if (p.outputMode == 0) {
        return bt2020;
    }
    return float3(
        pqEncode(bt2020.x * p.paperWhiteNits / 10000.0f),
        pqEncode(bt2020.y * p.paperWhiteNits / 10000.0f),
        pqEncode(bt2020.z * p.paperWhiteNits / 10000.0f)
    );
}

// Apple P010 stores ten valid bits in the most-significant bits of each
// little-endian 16-bit plane sample. A .r16Unorm/.rg16Unorm read is normalized
// by Metal against 65535, so recover the integer code value before applying
// the 10-bit range coefficients supplied by ColorManagement.swift.
inline float p010CodeFromUnorm(float stored) {
    return clamp(round(stored * 65535.0f / 64.0f), 0.0f, 1023.0f);
}

inline float p010LumaSignal(float stored, constant SDRToHDRParameters& p) {
    float code = p010CodeFromUnorm(stored) / 1023.0f;
    return (code - p.yOffset) * p.yScale;
}

inline float2 p010ChromaSignal(float2 stored, constant SDRToHDRParameters& p) {
    return float2(
        p010CodeFromUnorm(stored.x) / 1023.0f,
        p010CodeFromUnorm(stored.y) / 1023.0f
    );
}

// Bilinear chroma reconstruction produces values between two stored 10-bit
// codes. Rounding them back to whole codes throws that precision away and
// adds a second quantisation step to every reconstructed chroma sample.
// Use this for interpolated chroma; keep p010ChromaSignal for raw reads.
inline float2 p010ChromaSignalInterpolated(float2 stored, constant SDRToHDRParameters& p) {
    return clamp(stored * (65535.0f / 64.0f), 0.0f, 1023.0f) / 1023.0f;
}

// The coordinate of a luma sample is expressed in luma pixel-edge units,
// with the first luma pixel centered at (0.5, 0.5). The geometry resolver
// supplies the first chroma sample center in the same units. A texture
// coordinate of zero therefore addresses that first chroma sample, and each
// following chroma sample is two luma pixels farther away.
inline float2 reconstructedChroma(
    texture2d<float, access::read> uvTexture,
    uint2 lumaPosition,
    constant SDRToHDRParameters& p
) {
    uint2 lastPosition = uint2(
        uvTexture.get_width() - 1,
        uvTexture.get_height() - 1
    );

    if (p.chromaReconstructionMode == 0u) {
        uint2 nearestPosition = uint2(
            min(lumaPosition.x / 2, lastPosition.x),
            min(lumaPosition.y / 2, lastPosition.y)
        );
        return uvTexture.read(nearestPosition).rg;
    }

    float2 lumaCenter = float2(lumaPosition) + 0.5f;
    float2 chromaCoordinate = (
        lumaCenter - float2(p.chromaSampleCenterX, p.chromaSampleCenterY)
    ) / 2.0f;
    chromaCoordinate = clamp(chromaCoordinate, 0.0f, float2(lastPosition));

    uint2 lowerPosition = uint2(floor(chromaCoordinate));
    uint2 upperPosition = min(lowerPosition + uint2(1), lastPosition);
    float2 fraction = chromaCoordinate - float2(lowerPosition);

    float2 lowerRow = mix(
        uvTexture.read(lowerPosition).rg,
        uvTexture.read(uint2(upperPosition.x, lowerPosition.y)).rg,
        fraction.x
    );
    float2 upperRow = mix(
        uvTexture.read(uint2(lowerPosition.x, upperPosition.y)).rg,
        uvTexture.read(upperPosition).rg,
        fraction.x
    );
    return mix(lowerRow, upperRow, fraction.y);
}

// SDR luma deblock (HDRConfiguration.sdrDeblockStrength), from tools/deblock-reference (deblock_reference.py and
// draft/SDRDeblock.metal.draft). Textures, all in 8-bit code units (stored Y x 255):
//   atlas   rgba32Float, width ceil(W/8). Levels 8, 16, 32, 64, 128 stacked vertically; level L has ceil(H/L) rows
//           and ceil(W/L) used columns. Texel = (mean, min, max, pixelCount).
//   corners r32Float, width ceil(W/8) + 2. Level L has ceil(H/L) + 2 rows and ceil(W/L) + 2 used columns: the
//           weight (0 or 1) of each group corner, 1 when every quad touching it is usable.
inline uint deblockGroups(uint pixels, uint level) {
    return (pixels + level - 1u) / level;
}

// Atlas row origin of a level. cellRows = ceil(H/8).
inline uint deblockLevelRow(uint level, uint cellRows) {
    uint row = 0u;
    uint rows = cellRows;
    for (uint l = 8u; l < level; l *= 2u) {
        row += rows;
        rows = (rows + 1u) / 2u;
    }
    return row;
}

// Corner-texture row origin of a level: each level has ceil(H/L) + 2 corner rows.
inline uint deblockCornerRow(uint level, uint cellRows) {
    uint row = 0u;
    uint rows = cellRows;
    for (uint l = 8u; l < level; l *= 2u) {
        row += rows + 2u;
        rows = (rows + 1u) / 2u;
    }
    return row;
}

// One thread per 8x8 cell. Only pixels inside the frame count (right and bottom cells may be partial).
kernel void sdrDeblockCellStats(
    texture2d<float, access::read> yTexture [[texture(0)]],
    texture2d<float, access::write> atlas [[texture(1)]],
    uint2 cell [[thread_position_in_grid]]
) {
    uint width = yTexture.get_width();
    uint height = yTexture.get_height();
    if (cell.x >= deblockGroups(width, 8u) || cell.y >= deblockGroups(height, 8u)) {
        return;
    }
    uint2 origin = cell * 8u;
    uint2 end = min(origin + 8u, uint2(width, height));
    float sum = 0.0f;
    float lo = 1.0e9f;
    float hi = -1.0e9f;
    for (uint y = origin.y; y < end.y; ++y) {
        for (uint x = origin.x; x < end.x; ++x) {
            // rint: the stored 8-bit code exactly, so min/max compare as integers (range 0 is "constant").
            float code = rint(yTexture.read(uint2(x, y)).r * 255.0f);
            sum += code;
            lo = min(lo, code);
            hi = max(hi, code);
        }
    }
    float count = float((end.x - origin.x) * (end.y - origin.y));
    atlas.write(float4(sum / count, lo, hi, count), cell);
}

// One thread per group of level 2*fromLevel. levels = (fromLevel, cellRows). Run for 8, 16, 32, 64 in order.
kernel void sdrDeblockReduce(
    texture2d<float, access::read_write> atlas [[texture(0)]],
    constant uint2& levels [[buffer(0)]],
    constant uint2& frameSize [[buffer(1)]],
    uint2 group [[thread_position_in_grid]]
) {
    uint from = levels.x;
    uint to = from * 2u;
    uint2 fromGroups = uint2(deblockGroups(frameSize.x, from), deblockGroups(frameSize.y, from));
    uint2 toGroups = uint2(deblockGroups(frameSize.x, to), deblockGroups(frameSize.y, to));
    if (group.x >= toGroups.x || group.y >= toGroups.y) {
        return;
    }
    uint fromRow = deblockLevelRow(from, levels.y);
    uint toRow = deblockLevelRow(to, levels.y);
    float weighted = 0.0f;
    float count = 0.0f;
    float lo = 1.0e9f;
    float hi = -1.0e9f;
    for (uint dy = 0u; dy < 2u; ++dy) {
        for (uint dx = 0u; dx < 2u; ++dx) {
            uint2 child = group * 2u + uint2(dx, dy);
            if (child.x >= fromGroups.x || child.y >= fromGroups.y) {
                continue;
            }
            float4 s = atlas.read(uint2(child.x, fromRow + child.y));
            weighted += s.x * s.w;
            count += s.w;
            lo = min(lo, s.y);
            hi = max(hi, s.z);
        }
    }
    atlas.write(float4(weighted / count, lo, hi, count), uint2(group.x, toRow + group.y));
}

// Quad usability: the quad between group centres q-1 and q (per axis), groups clamped to the grid. Above level 8 the
// border quads (index 0 and n) are never usable: the group mean held flat to the frame edge can sit half a code off.
// Union gate (design): the four groups' union range <= rangeCodes. Gradient gate: each group's own range and the
// difference between neighbouring group means <= rangeCodes, so a steady slope across the quad still counts.
inline bool deblockQuadUsable(texture2d<float, access::read> atlas, int2 quad, int2 groups, uint level,
                              uint levelRow, float rangeCodes, bool gradientGate) {
    if (level > 8u && (quad.x <= 0 || quad.y <= 0 || quad.x >= groups.x || quad.y >= groups.y)) {
        return false;
    }
    int2 g0 = clamp(quad - 1, int2(0), groups - 1);
    int2 g1 = clamp(quad, int2(0), groups - 1);
    float4 s[4];
    for (int i = 0; i < 4; ++i) {
        int2 g = int2((i & 1) ? g1.x : g0.x, (i & 2) ? g1.y : g0.y);
        s[i] = atlas.read(uint2(uint(g.x), levelRow + uint(g.y)));
    }
    if (gradientGate) {
        float span = max(max(s[0].z - s[0].y, s[1].z - s[1].y), max(s[2].z - s[2].y, s[3].z - s[3].y));
        float step = max(max(abs(s[0].x - s[1].x), abs(s[2].x - s[3].x)),
                         max(abs(s[0].x - s[2].x), abs(s[1].x - s[3].x)));
        return span <= rangeCodes && step <= rangeCodes;
    }
    float lo = min(min(s[0].y, s[1].y), min(s[2].y, s[3].y));
    float hi = max(max(s[0].z, s[1].z), max(s[2].z, s[3].z));
    return hi - lo <= rangeCodes;
}

// One thread per corner of one level. params = (level, cellRows, frame width, frame height);
// gate = (rangeCodes, 1 for the gradient gate else 0) in buffer 1.
// Corner k touches quads k-1 and k per axis (clamped to 0...n). 16 atlas reads per corner, on a grid 1/64 of the
// frame or smaller, so the main kernel needs only four corner reads per level.
kernel void sdrDeblockCorners(
    texture2d<float, access::read> atlas [[texture(0)]],
    texture2d<float, access::write> corners [[texture(1)]],
    constant uint4& params [[buffer(0)]],
    constant float2& gate [[buffer(1)]],
    uint2 corner [[thread_position_in_grid]]
) {
    uint level = params.x;
    int2 groups = int2(int(deblockGroups(params.z, level)), int(deblockGroups(params.w, level)));
    if (int(corner.x) > groups.x + 1 || int(corner.y) > groups.y + 1) {
        return;
    }
    uint levelRow = deblockLevelRow(level, params.y);
    int2 k = int2(corner);
    float weight = 1.0f;
    for (int i = 0; i < 4 && weight > 0.0f; ++i) {
        int2 quad = clamp(k - 1 + int2(i & 1, (i >> 1) & 1), int2(0), groups);
        if (!deblockQuadUsable(atlas, quad, groups, level, levelRow, gate.x, gate.y > 0.5f)) {
            weight = 0.0f;
        }
    }
    corners.write(float4(weight), uint2(corner.x, deblockCornerRow(level, params.y) + corner.y));
}

// value_L and w_L at one level for one pixel (reference: level_value_and_weight).
inline float2 deblockLevelSample(texture2d<float, access::read> atlas, texture2d<float, access::read> corners,
                                 uint2 gid, uint level, uint cellRows, uint2 frameSize) {
    int2 groups = int2(int(deblockGroups(frameSize.x, level)), int(deblockGroups(frameSize.y, level)));
    float2 t = (float2(gid) + 0.5f) / float(level) - 0.5f;
    float2 base = floor(t);
    float2 f = t - base;
    int2 i0 = int2(base);
    int2 g0 = clamp(i0, int2(0), groups - 1);
    int2 g1 = clamp(i0 + 1, int2(0), groups - 1);
    uint row = deblockLevelRow(level, cellRows);
    float m00 = atlas.read(uint2(uint(g0.x), row + uint(g0.y))).x;
    float m10 = atlas.read(uint2(uint(g1.x), row + uint(g0.y))).x;
    float m01 = atlas.read(uint2(uint(g0.x), row + uint(g1.y))).x;
    float m11 = atlas.read(uint2(uint(g1.x), row + uint(g1.y))).x;
    float value = mix(mix(m00, m10, f.x), mix(m01, m11, f.x), f.y);
    uint2 q = uint2(i0 + 1);  // quad index; its corners are q and q+1
    uint cornerRow = deblockCornerRow(level, cellRows);
    float c00 = corners.read(uint2(q.x, cornerRow + q.y)).x;
    float c10 = corners.read(uint2(q.x + 1u, cornerRow + q.y)).x;
    float c01 = corners.read(uint2(q.x, cornerRow + q.y + 1u)).x;
    float c11 = corners.read(uint2(q.x + 1u, cornerRow + q.y + 1u)).x;
    float weight = mix(mix(c00, c10, f.x), mix(c01, c11, f.x), f.y);
    return float2(value, weight);
}

// Deblocked stored value (0...1 like centre) or a negative number when no level acts here (the caller then runs
// dequantize as today). Top-down with early exit: result = w_top v_top + (1 - w_top) (w_next v_next + ...) + rest
// x centre, which equals the reference's bottom-up mix. A flat sky interior stops at the first level.
// knobs = (strength, clamp codes); maxLevel 0 = block estimate (8/16/32), else 64 or 128.
inline float deblockStored(texture2d<float, access::read> atlas, texture2d<float, access::read> corners,
                           uint2 gid, float centre, uint2 frameSize,
                           int maxLevel, float2 knobs) {
    uint cellRows = deblockGroups(frameSize.y, 8u);
    uint top = uint(maxLevel);
    if (top == 0u) {
        // Block estimate: the largest of 8/16/32 whose aligned group is constant.
        top = 8u;
        for (uint level = 16u; level <= 32u; level *= 2u) {
            float4 s = atlas.read(uint2(gid.x / level, deblockLevelRow(level, cellRows) + gid.y / level));
            if (s.z - s.y == 0.0f) {
                top = level;
            }
        }
    }
    float centreCodes = rint(centre * 255.0f);
    float sum = 0.0f;
    float remaining = 1.0f;
    for (uint level = top; level >= 8u && remaining > 0.0f; level /= 2u) {
        float2 vw = deblockLevelSample(atlas, corners, gid, level, cellRows, frameSize);
        sum += remaining * vw.y * vw.x;
        remaining *= 1.0f - vw.y;
    }
    if (remaining >= 1.0f) {
        return -1.0f;
    }
    float value = sum + remaining * centreCodes;
    value = clamp(value, centreCodes - knobs.y, centreCodes + knobs.y);
    return mix(centreCodes, value, min(knobs.x, 1.0f)) / 255.0f;
}

// The deblocked stored value at gid, or a negative number where it does not act.
template <typename YTexture>
inline float deblockLumaStored(YTexture yTexture, texture2d<float, access::read> atlas,
                               texture2d<float, access::read> corners, uint2 gid, float centre,
                               int maxLevel, float2 knobs) {
    return deblockStored(atlas, corners, gid, centre,
                         uint2(yTexture.get_width(), yTexture.get_height()), maxLevel, knobs);
}

// Realtime kernels: no gain-guidance code at all, so the unguided path keeps
// its pre-guidance register footprint and speed. Guided variants follow.
// 8-bit dequantisation before expansion (HDRConfiguration.sdrDequantizeStrength).
// The inverse tone curve spreads the top of an 8-bit signal over hundreds of
// nits, so one stored code becomes a visible band. A range-gated 5x5 mean
// recovers sub-code precision in areas that differ only by quantisation:
// neighbours more than about 1.5 codes away (edges, texture) get no weight,
// and the result never leaves the centre code's quantisation interval.
template <typename YTexture>
inline float nv12LumaSignal(YTexture yTexture, texture2d<float, access::read> deblockAtlas,
                            texture2d<float, access::read> deblockCorners, uint2 gid,
                            constant SDRToHDRParameters& p) {
    float centre = yTexture.read(gid).r;
    // The deblock runs first; with strength 0 this is the previous code exactly (the textures are not read).
    if (p.sdrDeblockStrength > 0.0f) {
        float deblocked = deblockLumaStored(yTexture, deblockAtlas, deblockCorners, gid, centre,
                                            p.sdrDeblockMaxLevel, float2(p.sdrDeblockStrength, p.sdrDeblockClampCodes));
        if (deblocked >= 0.0f) {
            return (deblocked - p.yOffset) * p.yScale;  // dequantize is skipped where the deblock acted
        }
    }
    if (p.sdrDequantizeStrength <= 0.0f) {
        return (centre - p.yOffset) * p.yScale;
    }
    const float codeStep = 1.0f / 255.0f;
    const float rangeCodes = 1.5f;
    int2 last = int2(int(yTexture.get_width()) - 1, int(yTexture.get_height()) - 1);
    float sum = 0.0f;
    float weights = 0.0f;
    for (int dy = -2; dy <= 2; ++dy) {
        for (int dx = -2; dx <= 2; ++dx) {
            float v = yTexture.read(uint2(clamp(int2(gid) + int2(dx, dy), int2(0), last))).r;
            float w = clamp(rangeCodes + 0.5f - abs(v - centre) / codeStep, 0.0f, 1.0f);
            sum += w * v;
            weights += w;
        }
    }
    float smoothed = clamp(sum / max(weights, 1.0f), centre - 0.5f * codeStep, centre + 0.5f * codeStep);
    float stored = mix(centre, smoothed, min(p.sdrDequantizeStrength, 1.0f));
    return (stored - p.yOffset) * p.yScale;
}

// Probe for tests and the reference check: the stored luma the deblock feeds to the curve, x 255 (the centre code
// where it does not act). params = (strength, clamp codes, range codes, unused); modes = (maxLevel, gate).
kernel void sdrDeblockLumaProbe(
    texture2d<float, access::read> yTexture [[texture(0)]],
    texture2d<float, access::read> deblockAtlas [[texture(5)]],
    texture2d<float, access::read> deblockCorners [[texture(6)]],
    constant float4& params [[buffer(0)]],
    constant int2& modes [[buffer(1)]],
    device float* outCodes [[buffer(2)]],
    uint2 gid [[thread_position_in_grid]]
) {
    uint width = yTexture.get_width();
    if (gid.x >= width || gid.y >= yTexture.get_height()) {
        return;
    }
    float centre = yTexture.read(gid).r;
    float deblocked = deblockLumaStored(yTexture, deblockAtlas, deblockCorners, gid, centre, modes.x,
                                        params.xy);
    outCodes[gid.y * width + gid.x] = (deblocked >= 0.0f ? deblocked : centre) * 255.0f;
}

kernel void sdrNV12ToHDR(
    texture2d<float, access::read> yTexture [[texture(0)]],
    texture2d<float, access::read> uvTexture [[texture(1)]],
    texture2d<half, access::write> outputTexture [[texture(2)]],
    texture2d<float, access::sample> areaMask [[texture(3)]],
    texture2d<float, access::sample> broadMask [[texture(4)]],
    texture2d<float, access::read> deblockAtlas [[texture(5)]],
    texture2d<float, access::read> deblockCorners [[texture(6)]],
    constant SDRToHDRParameters& p [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x >= outputTexture.get_width() || gid.y >= outputTexture.get_height()) {
        return;
    }
    float y = nv12LumaSignal(yTexture, deblockAtlas, deblockCorners, gid, p);
    float2 uv = reconstructedChroma(uvTexture, gid, p);
    float3 signalRGB = ycbcrToRGB(y, uv, p);
    outputTexture.write(half4(float4(transformSignalRGB(signalRGB, p, 1.0f, skinRegion(yTexture, uvTexture, gid, 0u, signalRGB, p), highlightAreaAt(areaMask, gid, uint2(outputTexture.get_width(), outputTexture.get_height()), p), broadSurfaceAt(broadMask, gid, uint2(outputTexture.get_width(), outputTexture.get_height()), p)), 1.0f)), gid);
}

kernel void sdrP010ToHDR(
    texture2d<float, access::read> yTexture [[texture(0)]],
    texture2d<float, access::read> uvTexture [[texture(1)]],
    texture2d<half, access::write> outputTexture [[texture(2)]],
    texture2d<float, access::sample> areaMask [[texture(3)]],
    texture2d<float, access::sample> broadMask [[texture(4)]],
    constant SDRToHDRParameters& p [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x >= outputTexture.get_width() || gid.y >= outputTexture.get_height()) {
        return;
    }
    float y = p010LumaSignal(yTexture.read(gid).r, p);
    float2 uv = p010ChromaSignalInterpolated(reconstructedChroma(uvTexture, gid, p), p);
    float3 signalRGB = ycbcrToRGB(y, uv, p);
    outputTexture.write(half4(float4(transformSignalRGB(signalRGB, p, 1.0f, skinRegion(yTexture, uvTexture, gid, 1u, signalRGB, p), highlightAreaAt(areaMask, gid, uint2(outputTexture.get_width(), outputTexture.get_height()), p), broadSurfaceAt(broadMask, gid, uint2(outputTexture.get_width(), outputTexture.get_height()), p)), 1.0f)), gid);
}

kernel void sdrBGRA8ToHDR(
    texture2d<float, access::read> inputTexture [[texture(0)]],
    texture2d<half, access::write> outputTexture [[texture(1)]],
    texture2d<float, access::sample> areaMask [[texture(2)]],
    texture2d<float, access::sample> broadMask [[texture(3)]],
    constant SDRToHDRParameters& p [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x >= outputTexture.get_width() || gid.y >= outputTexture.get_height()) {
        return;
    }
    float4 input = inputTexture.read(gid);
    outputTexture.write(half4(float4(transformSignalRGB(input.rgb, p, 1.0f, skinRegion(inputTexture, gid, input.rgb, p), highlightAreaAt(areaMask, gid, uint2(outputTexture.get_width(), outputTexture.get_height()), p), broadSurfaceAt(broadMask, gid, uint2(outputTexture.get_width(), outputTexture.get_height()), p)), 1.0f)), gid);
}

// Gain-guided variants, selected only when HDRGainGuidance is enabled.
kernel void sdrNV12ToHDRGuided(
    texture2d<float, access::sample> yTexture [[texture(0)]],
    texture2d<float, access::read> uvTexture [[texture(1)]],
    texture2d<half, access::write> outputTexture [[texture(2)]],
    texture2d<float, access::sample> areaMask [[texture(3)]],
    texture2d<float, access::sample> broadMask [[texture(4)]],
    texture2d<float, access::read> deblockAtlas [[texture(5)]],
    texture2d<float, access::read> deblockCorners [[texture(6)]],
    constant SDRToHDRParameters& p [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x >= outputTexture.get_width() || gid.y >= outputTexture.get_height()) {
        return;
    }
    float y = nv12LumaSignal(yTexture, deblockAtlas, deblockCorners, gid, p);
    float2 uv = reconstructedChroma(uvTexture, gid, p);
    float3 signalRGB = ycbcrToRGB(y, uv, p);
    float guidance = gainGuidanceRatio(yTexture, gid, 0u, p);
    outputTexture.write(half4(float4(transformSignalRGB(signalRGB, p, guidance, skinRegion(yTexture, uvTexture, gid, 0u, signalRGB, p), highlightAreaAt(areaMask, gid, uint2(outputTexture.get_width(), outputTexture.get_height()), p), broadSurfaceAt(broadMask, gid, uint2(outputTexture.get_width(), outputTexture.get_height()), p)), 1.0f)), gid);
}

kernel void sdrP010ToHDRGuided(
    texture2d<float, access::sample> yTexture [[texture(0)]],
    texture2d<float, access::read> uvTexture [[texture(1)]],
    texture2d<half, access::write> outputTexture [[texture(2)]],
    texture2d<float, access::sample> areaMask [[texture(3)]],
    texture2d<float, access::sample> broadMask [[texture(4)]],
    constant SDRToHDRParameters& p [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x >= outputTexture.get_width() || gid.y >= outputTexture.get_height()) {
        return;
    }
    float y = p010LumaSignal(yTexture.read(gid).r, p);
    float2 uv = p010ChromaSignalInterpolated(reconstructedChroma(uvTexture, gid, p), p);
    float3 signalRGB = ycbcrToRGB(y, uv, p);
    float guidance = gainGuidanceRatio(yTexture, gid, 1u, p);
    outputTexture.write(half4(float4(transformSignalRGB(signalRGB, p, guidance, skinRegion(yTexture, uvTexture, gid, 1u, signalRGB, p), highlightAreaAt(areaMask, gid, uint2(outputTexture.get_width(), outputTexture.get_height()), p), broadSurfaceAt(broadMask, gid, uint2(outputTexture.get_width(), outputTexture.get_height()), p)), 1.0f)), gid);
}

kernel void sdrBGRA8ToHDRGuided(
    texture2d<float, access::read> inputTexture [[texture(0)]],
    texture2d<half, access::write> outputTexture [[texture(1)]],
    texture2d<float, access::sample> areaMask [[texture(2)]],
    texture2d<float, access::sample> broadMask [[texture(3)]],
    constant SDRToHDRParameters& p [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x >= outputTexture.get_width() || gid.y >= outputTexture.get_height()) {
        return;
    }
    float4 input = inputTexture.read(gid);
    float guidance = gainGuidanceRatio(inputTexture, gid, 2u, p);
    outputTexture.write(half4(float4(transformSignalRGB(input.rgb, p, guidance, skinRegion(inputTexture, gid, input.rgb, p), highlightAreaAt(areaMask, gid, uint2(outputTexture.get_width(), outputTexture.get_height()), p), broadSurfaceAt(broadMask, gid, uint2(outputTexture.get_width(), outputTexture.get_height()), p)), 1.0f)), gid);
}

kernel void sdrNV12ToHDRDebug(
    texture2d<float, access::sample> yTexture [[texture(0)]],
    texture2d<float, access::read> uvTexture [[texture(1)]],
    texture2d<half, access::write> outputTexture [[texture(2)]],
    texture2d<float, access::sample> areaMask [[texture(3)]],
    texture2d<float, access::sample> broadMask [[texture(4)]],
    texture2d<float, access::read> deblockAtlas [[texture(5)]],
    texture2d<float, access::read> deblockCorners [[texture(6)]],
    constant SDRToHDRParameters& p [[buffer(0)]],
    device HDRDebugStats* stats [[buffer(1)]],
    device atomic_uint* histograms [[buffer(2)]],
    device atomic_uint* details [[buffer(3)]],
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x >= outputTexture.get_width() || gid.y >= outputTexture.get_height()) {
        return;
    }
    float y = nv12LumaSignal(yTexture, deblockAtlas, deblockCorners, gid, p);
    float3 signalRGB = ycbcrToRGB(y, reconstructedChroma(uvTexture, gid, p), p);
    float3 output = transformSignalRGB(signalRGB, p, gainGuidanceRatio(yTexture, gid, 0u, p), skinRegion(yTexture, uvTexture, gid, 0u, signalRGB, p), highlightAreaAt(areaMask, gid, uint2(outputTexture.get_width(), outputTexture.get_height()), p), broadSurfaceAt(broadMask, gid, uint2(outputTexture.get_width(), outputTexture.get_height()), p));
    outputTexture.write(half4(float4(output, 1.0f)), gid);
    accumulateDebug(signalRGB, output, p, stats, histograms, details, gid,
                    outputTexture.get_width(), outputTexture.get_height());
}

kernel void sdrP010ToHDRDebug(
    texture2d<float, access::sample> yTexture [[texture(0)]],
    texture2d<float, access::read> uvTexture [[texture(1)]],
    texture2d<half, access::write> outputTexture [[texture(2)]],
    texture2d<float, access::sample> areaMask [[texture(3)]],
    texture2d<float, access::sample> broadMask [[texture(4)]],
    constant SDRToHDRParameters& p [[buffer(0)]],
    device HDRDebugStats* stats [[buffer(1)]],
    device atomic_uint* histograms [[buffer(2)]],
    device atomic_uint* details [[buffer(3)]],
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x >= outputTexture.get_width() || gid.y >= outputTexture.get_height()) {
        return;
    }
    float y = p010LumaSignal(yTexture.read(gid).r, p);
    float3 signalRGB = ycbcrToRGB(y, p010ChromaSignalInterpolated(reconstructedChroma(uvTexture, gid, p), p), p);
    float3 output = transformSignalRGB(signalRGB, p, gainGuidanceRatio(yTexture, gid, 1u, p), skinRegion(yTexture, uvTexture, gid, 1u, signalRGB, p), highlightAreaAt(areaMask, gid, uint2(outputTexture.get_width(), outputTexture.get_height()), p), broadSurfaceAt(broadMask, gid, uint2(outputTexture.get_width(), outputTexture.get_height()), p));
    outputTexture.write(half4(float4(output, 1.0f)), gid);
    accumulateDebug(signalRGB, output, p, stats, histograms, details, gid,
                    outputTexture.get_width(), outputTexture.get_height());
}

kernel void sdrBGRA8ToHDRDebug(
    texture2d<float, access::read> inputTexture [[texture(0)]],
    texture2d<half, access::write> outputTexture [[texture(1)]],
    texture2d<float, access::sample> areaMask [[texture(2)]],
    texture2d<float, access::sample> broadMask [[texture(3)]],
    constant SDRToHDRParameters& p [[buffer(0)]],
    device HDRDebugStats* stats [[buffer(1)]],
    device atomic_uint* histograms [[buffer(2)]],
    device atomic_uint* details [[buffer(3)]],
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x >= outputTexture.get_width() || gid.y >= outputTexture.get_height()) {
        return;
    }
    float3 signalRGB = inputTexture.read(gid).rgb;
    float3 output = transformSignalRGB(signalRGB, p, gainGuidanceRatio(inputTexture, gid, 2u, p), skinRegion(inputTexture, gid, signalRGB, p), highlightAreaAt(areaMask, gid, uint2(outputTexture.get_width(), outputTexture.get_height()), p), broadSurfaceAt(broadMask, gid, uint2(outputTexture.get_width(), outputTexture.get_height()), p));
    outputTexture.write(half4(float4(output, 1.0f)), gid);
    accumulateDebug(signalRGB, output, p, stats, histograms, details, gid,
                    outputTexture.get_width(), outputTexture.get_height());
}

// MARK: Sample-only render (offline calibration)
//
// The offline evaluator reads only a gridWidth x gridHeight set of output
// pixels. These kernels run the production per-pixel body at exactly those
// pixels and write them into a gridWidth x gridHeight texture, instead of
// rendering the whole frame and copying the points out. Every input read
// (luma, chroma reconstruction, skin, gain guidance, mask sampling) uses the
// full-resolution position, so each written value is the value the full
// kernel would have produced at that pixel. The grid position uses the same
// integer formula as HDRCoreOfflineEvaluator: min(g * size / grid, size - 1).
inline uint2 sampledSourcePosition(uint2 gid, uint2 grid, uint2 source) {
    return uint2(
        min(gid.x * source.x / grid.x, source.x - 1u),
        min(gid.y * source.y / grid.y, source.y - 1u)
    );
}

kernel void sdrNV12ToHDRSampled(
    texture2d<float, access::read> yTexture [[texture(0)]],
    texture2d<float, access::read> uvTexture [[texture(1)]],
    texture2d<half, access::write> outputTexture [[texture(2)]],
    texture2d<float, access::sample> areaMask [[texture(3)]],
    texture2d<float, access::sample> broadMask [[texture(4)]],
    texture2d<float, access::read> deblockAtlas [[texture(5)]],
    texture2d<float, access::read> deblockCorners [[texture(6)]],
    constant SDRToHDRParameters& p [[buffer(0)]],
    uint2 cell [[thread_position_in_grid]]
) {
    uint2 grid = uint2(outputTexture.get_width(), outputTexture.get_height());
    if (cell.x >= grid.x || cell.y >= grid.y) {
        return;
    }
    uint2 size = uint2(yTexture.get_width(), yTexture.get_height());
    uint2 gid = sampledSourcePosition(cell, grid, size);
    float y = nv12LumaSignal(yTexture, deblockAtlas, deblockCorners, gid, p);
    float2 uv = reconstructedChroma(uvTexture, gid, p);
    float3 signalRGB = ycbcrToRGB(y, uv, p);
    outputTexture.write(half4(float4(transformSignalRGB(signalRGB, p, 1.0f, skinRegion(yTexture, uvTexture, gid, 0u, signalRGB, p), highlightAreaAt(areaMask, gid, size, p), broadSurfaceAt(broadMask, gid, size, p)), 1.0f)), cell);
}

kernel void sdrP010ToHDRSampled(
    texture2d<float, access::read> yTexture [[texture(0)]],
    texture2d<float, access::read> uvTexture [[texture(1)]],
    texture2d<half, access::write> outputTexture [[texture(2)]],
    texture2d<float, access::sample> areaMask [[texture(3)]],
    texture2d<float, access::sample> broadMask [[texture(4)]],
    constant SDRToHDRParameters& p [[buffer(0)]],
    uint2 cell [[thread_position_in_grid]]
) {
    uint2 grid = uint2(outputTexture.get_width(), outputTexture.get_height());
    if (cell.x >= grid.x || cell.y >= grid.y) {
        return;
    }
    uint2 size = uint2(yTexture.get_width(), yTexture.get_height());
    uint2 gid = sampledSourcePosition(cell, grid, size);
    float y = p010LumaSignal(yTexture.read(gid).r, p);
    float2 uv = p010ChromaSignalInterpolated(reconstructedChroma(uvTexture, gid, p), p);
    float3 signalRGB = ycbcrToRGB(y, uv, p);
    outputTexture.write(half4(float4(transformSignalRGB(signalRGB, p, 1.0f, skinRegion(yTexture, uvTexture, gid, 1u, signalRGB, p), highlightAreaAt(areaMask, gid, size, p), broadSurfaceAt(broadMask, gid, size, p)), 1.0f)), cell);
}

kernel void sdrBGRA8ToHDRSampled(
    texture2d<float, access::read> inputTexture [[texture(0)]],
    texture2d<half, access::write> outputTexture [[texture(1)]],
    texture2d<float, access::sample> areaMask [[texture(2)]],
    texture2d<float, access::sample> broadMask [[texture(3)]],
    constant SDRToHDRParameters& p [[buffer(0)]],
    uint2 cell [[thread_position_in_grid]]
) {
    uint2 grid = uint2(outputTexture.get_width(), outputTexture.get_height());
    if (cell.x >= grid.x || cell.y >= grid.y) {
        return;
    }
    uint2 size = uint2(inputTexture.get_width(), inputTexture.get_height());
    uint2 gid = sampledSourcePosition(cell, grid, size);
    float4 input = inputTexture.read(gid);
    outputTexture.write(half4(float4(transformSignalRGB(input.rgb, p, 1.0f, skinRegion(inputTexture, gid, input.rgb, p), highlightAreaAt(areaMask, gid, size, p), broadSurfaceAt(broadMask, gid, size, p)), 1.0f)), cell);
}

kernel void sdrNV12ToHDRGuidedSampled(
    texture2d<float, access::sample> yTexture [[texture(0)]],
    texture2d<float, access::read> uvTexture [[texture(1)]],
    texture2d<half, access::write> outputTexture [[texture(2)]],
    texture2d<float, access::sample> areaMask [[texture(3)]],
    texture2d<float, access::sample> broadMask [[texture(4)]],
    texture2d<float, access::read> deblockAtlas [[texture(5)]],
    texture2d<float, access::read> deblockCorners [[texture(6)]],
    constant SDRToHDRParameters& p [[buffer(0)]],
    uint2 cell [[thread_position_in_grid]]
) {
    uint2 grid = uint2(outputTexture.get_width(), outputTexture.get_height());
    if (cell.x >= grid.x || cell.y >= grid.y) {
        return;
    }
    uint2 size = uint2(yTexture.get_width(), yTexture.get_height());
    uint2 gid = sampledSourcePosition(cell, grid, size);
    float y = nv12LumaSignal(yTexture, deblockAtlas, deblockCorners, gid, p);
    float2 uv = reconstructedChroma(uvTexture, gid, p);
    float3 signalRGB = ycbcrToRGB(y, uv, p);
    float guidance = gainGuidanceRatio(yTexture, gid, 0u, p);
    outputTexture.write(half4(float4(transformSignalRGB(signalRGB, p, guidance, skinRegion(yTexture, uvTexture, gid, 0u, signalRGB, p), highlightAreaAt(areaMask, gid, size, p), broadSurfaceAt(broadMask, gid, size, p)), 1.0f)), cell);
}

kernel void sdrP010ToHDRGuidedSampled(
    texture2d<float, access::sample> yTexture [[texture(0)]],
    texture2d<float, access::read> uvTexture [[texture(1)]],
    texture2d<half, access::write> outputTexture [[texture(2)]],
    texture2d<float, access::sample> areaMask [[texture(3)]],
    texture2d<float, access::sample> broadMask [[texture(4)]],
    constant SDRToHDRParameters& p [[buffer(0)]],
    uint2 cell [[thread_position_in_grid]]
) {
    uint2 grid = uint2(outputTexture.get_width(), outputTexture.get_height());
    if (cell.x >= grid.x || cell.y >= grid.y) {
        return;
    }
    uint2 size = uint2(yTexture.get_width(), yTexture.get_height());
    uint2 gid = sampledSourcePosition(cell, grid, size);
    float y = p010LumaSignal(yTexture.read(gid).r, p);
    float2 uv = p010ChromaSignalInterpolated(reconstructedChroma(uvTexture, gid, p), p);
    float3 signalRGB = ycbcrToRGB(y, uv, p);
    float guidance = gainGuidanceRatio(yTexture, gid, 1u, p);
    outputTexture.write(half4(float4(transformSignalRGB(signalRGB, p, guidance, skinRegion(yTexture, uvTexture, gid, 1u, signalRGB, p), highlightAreaAt(areaMask, gid, size, p), broadSurfaceAt(broadMask, gid, size, p)), 1.0f)), cell);
}

kernel void sdrBGRA8ToHDRGuidedSampled(
    texture2d<float, access::read> inputTexture [[texture(0)]],
    texture2d<half, access::write> outputTexture [[texture(1)]],
    texture2d<float, access::sample> areaMask [[texture(2)]],
    texture2d<float, access::sample> broadMask [[texture(3)]],
    constant SDRToHDRParameters& p [[buffer(0)]],
    uint2 cell [[thread_position_in_grid]]
) {
    uint2 grid = uint2(outputTexture.get_width(), outputTexture.get_height());
    if (cell.x >= grid.x || cell.y >= grid.y) {
        return;
    }
    uint2 size = uint2(inputTexture.get_width(), inputTexture.get_height());
    uint2 gid = sampledSourcePosition(cell, grid, size);
    float4 input = inputTexture.read(gid);
    float guidance = gainGuidanceRatio(inputTexture, gid, 2u, p);
    outputTexture.write(half4(float4(transformSignalRGB(input.rgb, p, guidance, skinRegion(inputTexture, gid, input.rgb, p), highlightAreaAt(areaMask, gid, size, p), broadSurfaceAt(broadMask, gid, size, p)), 1.0f)), cell);
}

inline uint sceneHistogramBin(float luminance, uint strategy) {
    float clamped = clamp(luminance, 0.0f, 0.999999f);
    if (strategy == 0u) {
        return min(uint(clamped * 16.0f), 15u);
    }
    if (strategy == 2u) {
        float logValue = clamp(luminance, exp2(-16.0f), 1.0f);
        float normalized = (log2(logValue) + 16.0f) / 16.0f;
        return min(max(uint(normalized * 64.0f), 0u), 63u);
    }
    if (strategy == 3u) {
        if (clamped < 0.125f) {
            return min(uint(clamped / 0.125f * 32.0f), 31u);
        }
        return min(32u + uint((clamped - 0.125f) / 0.875f * 32.0f), 63u);
    }
    return min(uint(clamped * 64.0f), 63u);
}

// A 16x9 sparse proxy (144 reads) estimates source luminance asynchronously.
// It is independent of output resolution and does not read the HDR texture.
kernel void estimateNV12TemporalLuminance(
    texture2d<float, access::read> yTexture [[texture(0)]],
    texture2d<float, access::read> uvTexture [[texture(1)]],
    constant SDRToHDRParameters& p [[buffer(0)]],
    device TemporalLumaStats* stats [[buffer(1)]],
    uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= 16 || gid.y >= 9) return;
    uint2 position = uint2(
        min((gid.x * yTexture.get_width() + yTexture.get_width() / 2) / 16, yTexture.get_width() - 1),
        min((gid.y * yTexture.get_height() + yTexture.get_height() / 2) / 9, yTexture.get_height() - 1)
    );
    float y = (yTexture.read(position).r - p.yOffset) * p.yScale;
    float3 signalRGB = ycbcrToRGB(y, reconstructedChroma(uvTexture, position, p), p);
    float3 linearRGB = linearizeSignal(signalRGB, p);
    float luminance = clamp(dot(linearRGB, kBT709Luma), 0.0f, 1.0f);
    atomic_fetch_add_explicit(&stats->linearLuminanceSum, uint(luminance * 65535.0f + 0.5f), memory_order_relaxed);
    atomic_fetch_add_explicit(&stats->sampleCount, 1u, memory_order_relaxed);
    if (p.toneCurveRevision >= 2) {
        uint bin = sceneHistogramBin(luminance, p.histogramStrategy);
        atomic_fetch_add_explicit(&stats->histogram[bin], 1u, memory_order_relaxed);
    }
}

kernel void estimateP010TemporalLuminance(
    texture2d<float, access::read> yTexture [[texture(0)]],
    texture2d<float, access::read> uvTexture [[texture(1)]],
    constant SDRToHDRParameters& p [[buffer(0)]],
    device TemporalLumaStats* stats [[buffer(1)]],
    uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= 16 || gid.y >= 9) return;
    uint2 position = uint2(
        min((gid.x * yTexture.get_width() + yTexture.get_width() / 2) / 16, yTexture.get_width() - 1),
        min((gid.y * yTexture.get_height() + yTexture.get_height() / 2) / 9, yTexture.get_height() - 1)
    );
    float y = p010LumaSignal(yTexture.read(position).r, p);
    float3 signalRGB = ycbcrToRGB(y, p010ChromaSignalInterpolated(reconstructedChroma(uvTexture, position, p), p), p);
    float3 linearRGB = linearizeSignal(signalRGB, p);
    float luminance = clamp(dot(linearRGB, kBT709Luma), 0.0f, 1.0f);
    atomic_fetch_add_explicit(&stats->linearLuminanceSum, uint(luminance * 65535.0f + 0.5f), memory_order_relaxed);
    atomic_fetch_add_explicit(&stats->sampleCount, 1u, memory_order_relaxed);
    if (p.toneCurveRevision >= 2) {
        uint bin = sceneHistogramBin(luminance, p.histogramStrategy);
        atomic_fetch_add_explicit(&stats->histogram[bin], 1u, memory_order_relaxed);
    }
}

kernel void estimateBGRATemporalLuminance(
    texture2d<float, access::read> inputTexture [[texture(0)]],
    constant SDRToHDRParameters& p [[buffer(0)]],
    device TemporalLumaStats* stats [[buffer(1)]],
    uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= 16 || gid.y >= 9) return;
    uint2 position = uint2(
        min((gid.x * inputTexture.get_width() + inputTexture.get_width() / 2) / 16, inputTexture.get_width() - 1),
        min((gid.y * inputTexture.get_height() + inputTexture.get_height() / 2) / 9, inputTexture.get_height() - 1)
    );
    float3 linear = linearizeSignal(inputTexture.read(position).rgb, p);
    float luminance = clamp(dot(linear, kBT709Luma), 0.0f, 1.0f);
    atomic_fetch_add_explicit(&stats->linearLuminanceSum, uint(luminance * 65535.0f + 0.5f), memory_order_relaxed);
    atomic_fetch_add_explicit(&stats->sampleCount, 1u, memory_order_relaxed);
    if (p.toneCurveRevision >= 2) {
        uint bin = sceneHistogramBin(luminance, p.histogramStrategy);
        atomic_fetch_add_explicit(&stats->histogram[bin], 1u, memory_order_relaxed);
    }
}

// MARK: Dense scene statistics (HDRConfiguration.sceneStatisticsGridWidth > 16)
//
// Same point layout as the 16x9 estimator, generalised to a grid x grid.y
// lattice of cell centres (grid.y = grid.x * 9 / 16). Each threadgroup builds
// its own histogram, sum and count in threadgroup memory and adds them to the
// shared buffer once, so a 256x144 grid costs 64 + 2 device atomics per
// threadgroup rather than per sample. The 16-bit-scaled luminance sum stays
// inside 32 bits up to 65,536 samples (256x144 = 36,864).
inline uint2 denseStatisticsPosition(uint2 gid, uint2 grid, uint2 size) {
    return uint2(
        min((gid.x * size.x + size.x / 2u) / grid.x, size.x - 1u),
        min((gid.y * size.y + size.y / 2u) / grid.y, size.y - 1u)
    );
}

inline void denseStatisticsBegin(threadgroup atomic_uint* localHistogram,
                                 threadgroup atomic_uint* localTotals,
                                 uint lid, uint threadCount) {
    for (uint i = lid; i < 64u; i += threadCount) {
        atomic_store_explicit(&localHistogram[i], 0u, memory_order_relaxed);
    }
    if (lid < 2u) {
        atomic_store_explicit(&localTotals[lid], 0u, memory_order_relaxed);
    }
    threadgroup_barrier(mem_flags::mem_threadgroup);
}

inline void denseStatisticsAdd(float luminance, constant SDRToHDRParameters& p,
                               threadgroup atomic_uint* localHistogram,
                               threadgroup atomic_uint* localTotals) {
    atomic_fetch_add_explicit(&localTotals[0], uint(luminance * 65535.0f + 0.5f), memory_order_relaxed);
    atomic_fetch_add_explicit(&localTotals[1], 1u, memory_order_relaxed);
    if (p.toneCurveRevision >= 2) {
        uint bin = sceneHistogramBin(luminance, p.histogramStrategy);
        atomic_fetch_add_explicit(&localHistogram[bin], 1u, memory_order_relaxed);
    }
}

inline void denseStatisticsFlush(device TemporalLumaStats* stats,
                                 threadgroup atomic_uint* localHistogram,
                                 threadgroup atomic_uint* localTotals,
                                 uint lid, uint threadCount) {
    threadgroup_barrier(mem_flags::mem_threadgroup);
    for (uint i = lid; i < 64u; i += threadCount) {
        uint count = atomic_load_explicit(&localHistogram[i], memory_order_relaxed);
        if (count > 0u) {
            atomic_fetch_add_explicit(&stats->histogram[i], count, memory_order_relaxed);
        }
    }
    if (lid == 0u) {
        uint sum = atomic_load_explicit(&localTotals[0], memory_order_relaxed);
        uint count = atomic_load_explicit(&localTotals[1], memory_order_relaxed);
        if (count > 0u) {
            atomic_fetch_add_explicit(&stats->linearLuminanceSum, sum, memory_order_relaxed);
            atomic_fetch_add_explicit(&stats->sampleCount, count, memory_order_relaxed);
        }
    }
}

kernel void estimateNV12TemporalLuminanceDense(
    texture2d<float, access::read> yTexture [[texture(0)]],
    texture2d<float, access::read> uvTexture [[texture(1)]],
    constant SDRToHDRParameters& p [[buffer(0)]],
    device TemporalLumaStats* stats [[buffer(1)]],
    constant uint2& grid [[buffer(2)]],
    uint2 gid [[thread_position_in_grid]],
    uint lid [[thread_index_in_threadgroup]],
    uint2 threadsPerGroup [[threads_per_threadgroup]]) {
    threadgroup atomic_uint localHistogram[64];
    threadgroup atomic_uint localTotals[2];
    uint threadCount = threadsPerGroup.x * threadsPerGroup.y;
    denseStatisticsBegin(localHistogram, localTotals, lid, threadCount);
    if (gid.x < grid.x && gid.y < grid.y) {
        uint2 position = denseStatisticsPosition(gid, grid, uint2(yTexture.get_width(), yTexture.get_height()));
        float y = (yTexture.read(position).r - p.yOffset) * p.yScale;
        float3 signalRGB = ycbcrToRGB(y, reconstructedChroma(uvTexture, position, p), p);
        float luminance = clamp(dot(linearizeSignal(signalRGB, p), kBT709Luma), 0.0f, 1.0f);
        denseStatisticsAdd(luminance, p, localHistogram, localTotals);
    }
    denseStatisticsFlush(stats, localHistogram, localTotals, lid, threadCount);
}

kernel void estimateP010TemporalLuminanceDense(
    texture2d<float, access::read> yTexture [[texture(0)]],
    texture2d<float, access::read> uvTexture [[texture(1)]],
    constant SDRToHDRParameters& p [[buffer(0)]],
    device TemporalLumaStats* stats [[buffer(1)]],
    constant uint2& grid [[buffer(2)]],
    uint2 gid [[thread_position_in_grid]],
    uint lid [[thread_index_in_threadgroup]],
    uint2 threadsPerGroup [[threads_per_threadgroup]]) {
    threadgroup atomic_uint localHistogram[64];
    threadgroup atomic_uint localTotals[2];
    uint threadCount = threadsPerGroup.x * threadsPerGroup.y;
    denseStatisticsBegin(localHistogram, localTotals, lid, threadCount);
    if (gid.x < grid.x && gid.y < grid.y) {
        uint2 position = denseStatisticsPosition(gid, grid, uint2(yTexture.get_width(), yTexture.get_height()));
        float y = p010LumaSignal(yTexture.read(position).r, p);
        float3 signalRGB = ycbcrToRGB(y, p010ChromaSignalInterpolated(reconstructedChroma(uvTexture, position, p), p), p);
        float luminance = clamp(dot(linearizeSignal(signalRGB, p), kBT709Luma), 0.0f, 1.0f);
        denseStatisticsAdd(luminance, p, localHistogram, localTotals);
    }
    denseStatisticsFlush(stats, localHistogram, localTotals, lid, threadCount);
}

kernel void estimateBGRATemporalLuminanceDense(
    texture2d<float, access::read> inputTexture [[texture(0)]],
    constant SDRToHDRParameters& p [[buffer(0)]],
    device TemporalLumaStats* stats [[buffer(1)]],
    constant uint2& grid [[buffer(2)]],
    uint2 gid [[thread_position_in_grid]],
    uint lid [[thread_index_in_threadgroup]],
    uint2 threadsPerGroup [[threads_per_threadgroup]]) {
    threadgroup atomic_uint localHistogram[64];
    threadgroup atomic_uint localTotals[2];
    uint threadCount = threadsPerGroup.x * threadsPerGroup.y;
    denseStatisticsBegin(localHistogram, localTotals, lid, threadCount);
    if (gid.x < grid.x && gid.y < grid.y) {
        uint2 position = denseStatisticsPosition(gid, grid, uint2(inputTexture.get_width(), inputTexture.get_height()));
        float luminance = clamp(dot(linearizeSignal(inputTexture.read(position).rgb, p), kBT709Luma), 0.0f, 1.0f);
        denseStatisticsAdd(luminance, p, localHistogram, localTotals);
    }
    denseStatisticsFlush(stats, localHistogram, localTotals, lid, threadCount);
}

// MARK: Bright-area mask (area-aware highlights)
//
// Four passes over a mask of at most 256x68 texels: coverage (how much of
// each cell is bright, from a 4x4 grid of source points), a 5x5 mean (a
// region must span several cells to score high), a 7x7 maximum (carries a
// broad surface's interior value out to its border, so there is no rim) and
// a 3x3 tent. Mirrors HDRReference.highlightAreaMask.

inline uint2 highlightAreaPoint(uint2 cell, uint px, uint py, uint2 source, uint2 mask) {
    float x = (float(cell.x) + (float(px) + 0.5f) / 4.0f) * float(source.x) / float(mask.x);
    float y = (float(cell.y) + (float(py) + 0.5f) / 4.0f) * float(source.y) / float(mask.y);
    return uint2(min(uint(x), source.x - 1u), min(uint(y), source.y - 1u));
}

inline float areaMaskSampleBrightness(float3 linearRGB, constant SDRToHDRParameters& p) {
    float lum = max(dot(linearRGB, kBT709Luma), 0.0f);
    if (p.perceptualImpact > 0.0f && (p.transferFunction == 6u || p.transferFunction == 7u)) {
        lum = mix(lum, clamp(lum * p.outputLevel * 0.85f, 0.0f, 1.0f), clamp(p.perceptualImpact, 0.0f, 1.0f));
    }
    return highlightAreaBrightness(lum, p);
}

kernel void highlightAreaCoverageNV12(
    texture2d<float, access::read> yTexture [[texture(0)]],
    texture2d<float, access::read> uvTexture [[texture(1)]],
    texture2d<float, access::write> mask [[texture(2)]],
    constant SDRToHDRParameters& p [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]) {
    uint2 maskSize = uint2(mask.get_width(), mask.get_height());
    if (gid.x >= maskSize.x || gid.y >= maskSize.y) return;
    uint2 source = uint2(yTexture.get_width(), yTexture.get_height());
    float sum = 0.0f;
    for (uint py = 0u; py < 4u; ++py) {
        for (uint px = 0u; px < 4u; ++px) {
            uint2 position = highlightAreaPoint(gid, px, py, source, maskSize);
            float y = (yTexture.read(position).r - p.yOffset) * p.yScale;
            float3 linearRGB = linearizeSignal(ycbcrToRGB(y, reconstructedChroma(uvTexture, position, p), p), p);
            sum += areaMaskSampleBrightness(linearRGB, p);
        }
    }
    mask.write(float4(sum / 16.0f), gid);
}

kernel void highlightAreaCoverageP010(
    texture2d<float, access::read> yTexture [[texture(0)]],
    texture2d<float, access::read> uvTexture [[texture(1)]],
    texture2d<float, access::write> mask [[texture(2)]],
    constant SDRToHDRParameters& p [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]) {
    uint2 maskSize = uint2(mask.get_width(), mask.get_height());
    if (gid.x >= maskSize.x || gid.y >= maskSize.y) return;
    uint2 source = uint2(yTexture.get_width(), yTexture.get_height());
    float sum = 0.0f;
    for (uint py = 0u; py < 4u; ++py) {
        for (uint px = 0u; px < 4u; ++px) {
            uint2 position = highlightAreaPoint(gid, px, py, source, maskSize);
            float y = p010LumaSignal(yTexture.read(position).r, p);
            float3 linearRGB = linearizeSignal(
                ycbcrToRGB(y, p010ChromaSignalInterpolated(reconstructedChroma(uvTexture, position, p), p), p), p);
            sum += areaMaskSampleBrightness(linearRGB, p);
        }
    }
    mask.write(float4(sum / 16.0f), gid);
}

kernel void highlightAreaCoverageBGRA(
    texture2d<float, access::read> inputTexture [[texture(0)]],
    texture2d<float, access::write> mask [[texture(1)]],
    constant SDRToHDRParameters& p [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]) {
    uint2 maskSize = uint2(mask.get_width(), mask.get_height());
    if (gid.x >= maskSize.x || gid.y >= maskSize.y) return;
    uint2 source = uint2(inputTexture.get_width(), inputTexture.get_height());
    float sum = 0.0f;
    for (uint py = 0u; py < 4u; ++py) {
        for (uint px = 0u; px < 4u; ++px) {
            float3 linearRGB = linearizeSignal(inputTexture.read(highlightAreaPoint(gid, px, py, source, maskSize)).rgb, p);
            sum += areaMaskSampleBrightness(linearRGB, p);
        }
    }
    mask.write(float4(sum / 16.0f), gid);
}

// Broad-surface coverage (HDRWindow): the same 4x4 points per cell, with
// the brightness of each point's SDR luminance. The mean, max and tent
// passes below are shared with the area-aware mask.
kernel void broadSurfaceCoverageNV12(
    texture2d<float, access::read> yTexture [[texture(0)]],
    texture2d<float, access::read> uvTexture [[texture(1)]],
    texture2d<float, access::write> mask [[texture(2)]],
    constant SDRToHDRParameters& p [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]) {
    uint2 maskSize = uint2(mask.get_width(), mask.get_height());
    if (gid.x >= maskSize.x || gid.y >= maskSize.y) return;
    uint2 source = uint2(yTexture.get_width(), yTexture.get_height());
    float sum = 0.0f;
    for (uint py = 0u; py < 4u; ++py) {
        for (uint px = 0u; px < 4u; ++px) {
            uint2 position = highlightAreaPoint(gid, px, py, source, maskSize);
            float y = (yTexture.read(position).r - p.yOffset) * p.yScale;
            sum += broadSurfaceBrightness(ycbcrToRGB(y, reconstructedChroma(uvTexture, position, p), p));
        }
    }
    mask.write(float4(sum / 16.0f), gid);
}

kernel void broadSurfaceCoverageP010(
    texture2d<float, access::read> yTexture [[texture(0)]],
    texture2d<float, access::read> uvTexture [[texture(1)]],
    texture2d<float, access::write> mask [[texture(2)]],
    constant SDRToHDRParameters& p [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]) {
    uint2 maskSize = uint2(mask.get_width(), mask.get_height());
    if (gid.x >= maskSize.x || gid.y >= maskSize.y) return;
    uint2 source = uint2(yTexture.get_width(), yTexture.get_height());
    float sum = 0.0f;
    for (uint py = 0u; py < 4u; ++py) {
        for (uint px = 0u; px < 4u; ++px) {
            uint2 position = highlightAreaPoint(gid, px, py, source, maskSize);
            float y = p010LumaSignal(yTexture.read(position).r, p);
            sum += broadSurfaceBrightness(ycbcrToRGB(y, p010ChromaSignalInterpolated(reconstructedChroma(uvTexture, position, p), p), p));
        }
    }
    mask.write(float4(sum / 16.0f), gid);
}

kernel void broadSurfaceCoverageBGRA(
    texture2d<float, access::read> inputTexture [[texture(0)]],
    texture2d<float, access::write> mask [[texture(1)]],
    constant SDRToHDRParameters& p [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]) {
    uint2 maskSize = uint2(mask.get_width(), mask.get_height());
    if (gid.x >= maskSize.x || gid.y >= maskSize.y) return;
    uint2 source = uint2(inputTexture.get_width(), inputTexture.get_height());
    float sum = 0.0f;
    for (uint py = 0u; py < 4u; ++py) {
        for (uint px = 0u; px < 4u; ++px) {
            sum += broadSurfaceBrightness(inputTexture.read(highlightAreaPoint(gid, px, py, source, maskSize)).rgb);
        }
    }
    mask.write(float4(sum / 16.0f), gid);
}

inline float highlightAreaRead(texture2d<float, access::read> source, int2 position) {
    int2 last = int2(int(source.get_width()) - 1, int(source.get_height()) - 1);
    return source.read(uint2(clamp(position, int2(0), last))).r;
}

kernel void highlightAreaMean(
    texture2d<float, access::read> source [[texture(0)]],
    texture2d<float, access::write> destination [[texture(1)]],
    uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= destination.get_width() || gid.y >= destination.get_height()) return;
    float sum = 0.0f;
    for (int dy = -2; dy <= 2; ++dy) {
        for (int dx = -2; dx <= 2; ++dx) sum += highlightAreaRead(source, int2(gid) + int2(dx, dy));
    }
    destination.write(float4(sum / 25.0f), gid);
}

kernel void highlightAreaMax(
    texture2d<float, access::read> source [[texture(0)]],
    texture2d<float, access::write> destination [[texture(1)]],
    uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= destination.get_width() || gid.y >= destination.get_height()) return;
    float value = 0.0f;
    for (int dy = -3; dy <= 3; ++dy) {
        for (int dx = -3; dx <= 3; ++dx) value = max(value, highlightAreaRead(source, int2(gid) + int2(dx, dy)));
    }
    destination.write(float4(value), gid);
}

kernel void highlightAreaTent(
    texture2d<float, access::read> source [[texture(0)]],
    texture2d<float, access::write> destination [[texture(1)]],
    uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= destination.get_width() || gid.y >= destination.get_height()) return;
    float sum = 0.0f;
    for (int dy = -1; dy <= 1; ++dy) {
        for (int dx = -1; dx <= 1; ++dx) {
            sum += highlightAreaRead(source, int2(gid) + int2(dx, dy)) * float((2 - abs(dx)) * (2 - abs(dy)));
        }
    }
    destination.write(float4(sum / 16.0f), gid);
}
