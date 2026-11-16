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
// True: the trim reads youtube-hlg-lut-v1 (kYouTubeTrimLUT) instead of the
// 13x3 grid (HDRConfiguration.youtubeTrimTable, MetalContext.Kernels).
constant bool kYouTubeTrimLUTConstant [[function_constant(1)]];
constant bool kYouTubeTrimLUTCompiled = is_function_constant_defined(kYouTubeTrimLUTConstant) ? kYouTubeTrimLUTConstant : false;

// BEGIN youtube-hlg-lut-v1 (generated by dataset/analysis/emit_youtube_lut.py)
// 17^3 knots over SDR R'G'B' codes; index = (r * 17 + g) * 17 + b. Twin: HDRColorMath.youtubeTrimLUT.
constant int kYouTubeTrimLUTKnots = 17;
constant float2 kYouTubeTrimLUT[4913] = {
    float2(-1.4794495105743408f, 0.0f), float2(-1.4794495105743408f, 0.0f), float2(0.0f, 0.5f), float2(0.0f, -0.018454892560839653f),
    float2(-0.18826141953468323f, 0.11515453457832336f), float2(-0.2056373804807663f, 0.13898900151252747f), float2(-0.034074511379003525f, 0.08617262542247772f), float2(-0.003119501518085599f, 0.05240030214190483f),
    float2(0.0f, 0.06970218569040298f), float2(0.0f, 0.03407874330878258f), float2(0.0f, -0.020597252994775772f), float2(0.0f, -0.029232798144221306f),
    float2(0.0f, -0.0010709457565099f), float2(-0.14303535223007202f, 0.012021039612591267f), float2(-0.3505190908908844f, 0.018810903653502464f), float2(-0.6212708353996277f, 0.031030261889100075f),
    float2(-0.7949126362800598f, 0.03214763477444649f), float2(-1.4794495105743408f, 0.0f), float2(-1.4794495105743408f, 0.0f), float2(-1.472481608390808f, 0.17472293972969055f),
    float2(-1.2121087312698364f, 0.5f), float2(-0.9131601452827454f, 0.4048245847225189f), float2(-0.6999009251594543f, 0.41139277815818787f), float2(-0.5775655508041382f, 0.4128427505493164f),
    float2(-0.5118294954299927f, 0.43542808294296265f), float2(-0.36642390489578247f, 0.20465578138828278f), float2(-0.4136185348033905f, 0.16957305371761322f), float2(-0.4494296908378601f, 0.19373400509357452f),
    float2(-0.4305976927280426f, 0.1605398952960968f), float2(-0.39231446385383606f, 0.09363123774528503f), float2(-0.4120800197124481f, 0.0349808931350708f), float2(-0.5370765924453735f, 0.004315842408686876f),
    float2(-0.7237504720687866f, -0.005049005150794983f), float2(-0.8811273574829102f, -0.0053182002156972885f), float2(-1.4877755641937256f, 0.03176797181367874f), float2(-1.2787500619888306f, 0.13680380582809448f),
    float2(-0.9245890378952026f, -0.05062202364206314f), float2(-0.9276213645935059f, -0.09696134179830551f), float2(-0.9874442219734192f, 0.3645252287387848f), float2(-0.8836507797241211f, 0.43898120522499084f),
    float2(-0.8071113228797913f, 0.5f), float2(-0.7367091774940491f, 0.5f), float2(-0.690781831741333f, 0.5f), float2(-0.5726562142372131f, 0.49856773018836975f),
    float2(-0.5154836773872375f, 0.34853890538215637f), float2(-0.5588703751564026f, 0.24884773790836334f), float2(-0.5792885422706604f, 0.16338127851486206f), float2(-0.6289169192314148f, 0.1307935267686844f),
    float2(-0.7472641468048096f, 0.05050630494952202f), float2(-0.8510202765464783f, -0.014186546206474304f), float2(-1.0109946727752686f, -0.037110835313797f), float2(-1.3926814794540405f, 0.15755915641784668f),
    float2(-1.1406960487365723f, 0.278768390417099f), float2(-0.9690607786178589f, 0.3342912793159485f), float2(-0.8942111134529114f, 0.2886052429676056f), float2(-0.9464675188064575f, 0.3749934434890747f),
    float2(-0.8235557675361633f, 0.29661110043525696f), float2(-0.7707746028900146f, 0.353023499250412f), float2(-0.7513852715492249f, 0.4288649559020996f), float2(-0.7461522817611694f, 0.48642152547836304f),
    float2(-0.730802059173584f, 0.5f), float2(-0.6986703276634216f, 0.5f), float2(-0.6574037671089172f, 0.5f), float2(-0.6107248067855835f, 0.36401253938674927f),
    float2(-0.6381160020828247f, 0.09960511326789856f), float2(-0.7462195754051208f, 0.010387890972197056f), float2(-0.9291374087333679f, -0.05496792867779732f), float2(-1.1167651414871216f, -0.08018828928470612f),
    float2(-1.2752177715301514f, 0.13523784279823303f), float2(-1.0136348009109497f, 0.21433913707733154f), float2(-0.8888095617294312f, 0.2931699752807617f), float2(-0.8220048546791077f, 0.28607138991355896f),
    float2(-0.8159859776496887f, 0.3013124465942383f), float2(-0.8365799188613892f, 0.30145710706710815f), float2(-0.7762833833694458f, 0.2590201795101166f), float2(-0.6701507568359375f, 0.25927677750587463f),
    float2(-0.6775131225585938f, 0.36221396923065186f), float2(-0.6727680563926697f, 0.40703386068344116f), float2(-0.7108222246170044f, 0.5f), float2(-0.71242755651474f, 0.5f),
    float2(-0.7206197381019592f, 0.5f), float2(-0.697343647480011f, 0.48751816153526306f), float2(-0.7349933385848999f, 0.2427818775177002f), float2(-0.8756279945373535f, -0.056313905864953995f),
    float2(-1.0356818437576294f, -0.2631659209728241f), float2(-1.2030658721923828f, 0.06248798221349716f), float2(-0.9353392720222473f, 0.11624220013618469f), float2(-0.7860636711120605f, 0.18657450377941132f),
    float2(-0.7468103766441345f, 0.25583499670028687f), float2(-0.7284597158432007f, 0.2637358605861664f), float2(-0.7749953866004944f, 0.3064987361431122f), float2(-0.7868223190307617f, 0.31571826338768005f),
    float2(-0.727213442325592f, 0.2881655991077423f), float2(-0.679934561252594f, 0.2969951629638672f), float2(-0.6217449307441711f, 0.29440027475357056f), float2(-0.6244762539863586f, 0.3425282835960388f),
    float2(-0.6874732971191406f, 0.5f), float2(-0.7417687177658081f, 0.5f), float2(-0.736411452293396f, 0.5f), float2(-0.7679480314254761f, 0.5f),
    float2(-0.9155389070510864f, 0.5f), float2(-0.9916387796401978f, 0.052635613828897476f), float2(-1.127915620803833f, -0.016332296654582024f), float2(-0.896918773651123f, 0.02358134277164936f),
    float2(-0.7229757308959961f, 0.09117640554904938f), float2(-0.655527651309967f, 0.20405693352222443f), float2(-0.654918909072876f, 0.2797061502933502f), float2(-0.6702862977981567f, 0.2741083800792694f),
    float2(-0.7553794384002686f, 0.3224875330924988f), float2(-0.7823017835617065f, 0.32662248611450195f), float2(-0.7260273098945618f, 0.29339057207107544f), float2(-0.6412540078163147f, 0.2783781886100769f),
    float2(-0.6008040904998779f, 0.2650485038757324f), float2(-0.5726172924041748f, 0.2782663106918335f), float2(-0.6251803040504456f, 0.4741348922252655f), float2(-0.7146198749542236f, 0.5f),
    float2(-0.7705703377723694f, 0.5f), float2(-0.8456354737281799f, 0.5f), float2(-0.8470152616500854f, 0.2721804678440094f), float2(-1.0288925170898438f, -0.07667800039052963f),
    float2(-0.8939082026481628f, -0.052415478974580765f), float2(-0.7194237112998962f, 0.006276783999055624f), float2(-0.6061962842941284f, 0.11855127662420273f), float2(-0.6162539720535278f, 0.2604427933692932f),
    float2(-0.6109188795089722f, 0.2684827148914337f), float2(-0.7140884399414062f, 0.2956666052341461f), float2(-0.806415319442749f, 0.3447358012199402f), float2(-0.792267382144928f, 0.31104978919029236f),
    float2(-0.6761389374732971f, 0.25392869114875793f), float2(-0.6132758855819702f, 0.2579832971096039f), float2(-0.5919259786605835f, 0.2845921218395233f), float2(-0.5650148391723633f, 0.2572392225265503f),
    float2(-0.5961098074913025f, 0.3164578676223755f), float2(-0.6981884241104126f, 0.4885043501853943f), float2(-0.8388187885284424f, 0.5f), float2(-0.7994009256362915f, 0.4137086570262909f),
    float2(-0.9225021004676819f, -0.1046612486243248f), float2(-0.885576605796814f, -0.09801948815584183f), float2(-0.774154007434845f, -0.06165909394621849f), float2(-0.6315826773643494f, 0.02055693417787552f),
    float2(-0.556745171546936f, 0.14064227044582367f), float2(-0.5650785565376282f, 0.22466987371444702f), float2(-0.6732921004295349f, 0.2894338071346283f), float2(-0.7935377359390259f, 0.3451472818851471f),
    float2(-0.8333045244216919f, 0.34441277384757996f), float2(-0.7830591201782227f, 0.3024270534515381f), float2(-0.7038614153862f, 0.2816362679004669f), float2(-0.6410509347915649f, 0.2655439078807831f),
    float2(-0.6400095820426941f, 0.2995554208755493f), float2(-0.6385491490364075f, 0.32953232526779175f), float2(-0.6377803087234497f, 0.2674957513809204f), float2(-0.7722343802452087f, 0.39517128467559814f),
    float2(-0.8513719439506531f, 0.4740511178970337f), float2(-0.8151851296424866f, -0.10216384381055832f), float2(-0.842932939529419f, -0.1148562878370285f), float2(-0.8296570181846619f, -0.10951868444681168f),
    float2(-0.7069892883300781f, -0.055742047727108f), float2(-0.5867681503295898f, 0.03608591482043266f), float2(-0.5740718245506287f, 0.15394587814807892f), float2(-0.6472788453102112f, 0.266163170337677f),
    float2(-0.7824223041534424f, 0.3417165279388428f), float2(-0.8343544006347656f, 0.37909257411956787f), float2(-0.8364097476005554f, 0.3672963082790375f), float2(-0.7876071929931641f, 0.346536785364151f),
    float2(-0.7305681109428406f, 0.31424596905708313f), float2(-0.7171499729156494f, 0.29662325978279114f), float2(-0.7095308899879456f, 0.30944809317588806f), float2(-0.7070587277412415f, 0.3203597366809845f),
    float2(-0.7703569531440735f, 0.3643825352191925f), float2(-0.8630551695823669f, 0.5f), float2(-0.7172824144363403f, -0.08269314467906952f), float2(-0.7858144640922546f, -0.11112237721681595f),
    float2(-0.8394713401794434f, -0.13012313842773438f), float2(-0.7949912548065186f, -0.10651931166648865f), float2(-0.671787440776825f, -0.030632682144641876f), float2(-0.6339008212089539f, 0.07532995194196701f),
    float2(-0.6682722568511963f, 0.21262980997562408f), float2(-0.7458571791648865f, 0.32430973649024963f), float2(-0.7712681889533997f, 0.4031458795070648f), float2(-0.822857677936554f, 0.4149192273616791f),
    float2(-0.8317583203315735f, 0.4142068326473236f), float2(-0.8060899376869202f, 0.4075773060321808f), float2(-0.7911891937255859f, 0.3486349284648895f), float2(-0.7825048565864563f, 0.2929469347000122f),
    float2(-0.7734026908874512f, 0.29162850975990295f), float2(-0.8077631592750549f, 0.3480064570903778f), float2(-0.8695574402809143f, 0.5f), float2(-0.6465836763381958f, -0.05474228039383888f),
    float2(-0.722298800945282f, -0.09166675806045532f), float2(-0.7929306030273438f, -0.12189064919948578f), float2(-0.8254299163818359f, -0.12767882645130157f), float2(-0.7694433331489563f, -0.07962946593761444f),
    float2(-0.7165485620498657f, 0.01321711391210556f), float2(-0.7057291865348816f, 0.14529377222061157f), float2(-0.7310035824775696f, 0.27770331501960754f), float2(-0.7590427398681641f, 0.3774844706058502f),
    float2(-0.8214890360832214f, 0.42094507813453674f), float2(-0.861882746219635f, 0.4652050733566284f), float2(-0.8567683696746826f, 0.4941093325614929f), float2(-0.8455207347869873f, 0.43178099393844604f),
    float2(-0.8382744789123535f, 0.32768669724464417f), float2(-0.8322523236274719f, 0.27802708745002747f), float2(-0.8428537845611572f, 0.3038674592971802f), float2(-0.8851496577262878f, 0.5f),
    float2(-0.6088675856590271f, -0.025768859311938286f), float2(-0.6726564168930054f, -0.06578701734542847f), float2(-0.7410228848457336f, -0.1010344848036766f), float2(-0.8037419319152832f, -0.1219015121459961f),
    float2(-0.829231321811676f, -0.1090618446469307f), float2(-0.7963201999664307f, -0.04074706882238388f), float2(-0.7604137063026428f, 0.07333022356033325f), float2(-0.7567359805107117f, 0.2095334231853485f),
    float2(-0.788593053817749f, 0.33992353081703186f), float2(-0.848774254322052f, 0.41721102595329285f), float2(-0.8970993757247925f, 0.47771430015563965f), float2(-0.9024202823638916f, 0.5f),
    float2(-0.8879312872886658f, 0.47356119751930237f), float2(-0.8767788410186768f, 0.37469664216041565f), float2(-0.8773244619369507f, 0.30282264947891235f), float2(-0.8849514126777649f, 0.30076268315315247f),
    float2(-0.9157958626747131f, 0.46096688508987427f), float2(-0.603309690952301f, -0.0012593045830726624f), float2(-0.6472735404968262f, -0.04021778702735901f), float2(-0.7052725553512573f, -0.0770326629281044f),
    float2(-0.7799513339996338f, -0.10775679349899292f), float2(-0.8547736406326294f, -0.12081166356801987f), float2(-0.8727756142616272f, -0.08579867333173752f), float2(-0.844366729259491f, 0.004252161830663681f),
    float2(-0.8327122926712036f, 0.12877018749713898f), float2(-0.857676088809967f, 0.26748618483543396f), float2(-0.9066991806030273f, 0.3792470097541809f), float2(-0.9512389898300171f, 0.45236071944236755f),
    float2(-0.9456901550292969f, 0.4793204665184021f), float2(-0.912865161895752f, 0.4500259459018707f), float2(-0.890379011631012f, 0.3847734034061432f), float2(-0.9017372727394104f, 0.33375442028045654f),
    float2(-0.9332084059715271f, 0.3173726797103882f), float2(-0.9723056554794312f, 0.38852840662002563f), float2(-0.6252866983413696f, 0.017287829890847206f), float2(-0.6469160318374634f, -0.018080761656165123f),
    float2(-0.6889916062355042f, -0.05337143316864967f), float2(-0.7621546983718872f, -0.08727075159549713f), float2(-0.8581382036209106f, -0.11253192275762558f), float2(-0.9408773183822632f, -0.111082524061203f),
    float2(-0.9662907719612122f, -0.06029754877090454f), float2(-0.9591236114501953f, 0.03190621733665466f), float2(-0.9580152034759521f, 0.15096983313560486f), float2(-0.9768581986427307f, 0.2734141945838928f),
    float2(-0.9966980218887329f, 0.3653728663921356f), float2(-0.96864914894104f, 0.40897125005722046f), float2(-0.9076374769210815f, 0.4001947343349457f), float2(-0.8680567741394043f, 0.36541447043418884f),
    float2(-0.8869255781173706f, 0.3371473252773285f), float2(-0.9653663039207458f, 0.3296475112438202f), float2(-1.078404426574707f, 0.35748061537742615f), float2(-0.6694796085357666f, 0.03062213957309723f),
    float2(-0.6666316986083984f, 0.0006121387123130262f), float2(-0.6874023079872131f, -0.03069981187582016f), float2(-0.7549588680267334f, -0.06420208513736725f), float2(-0.8726089596748352f, -0.09731841832399368f),
    float2(-1.0170912742614746f, -0.12133567780256271f), float2(-1.1312600374221802f, -0.12043669074773788f), float2(-1.1293253898620605f, -0.08176469802856445f), float2(-1.083281397819519f, 0.002232526196166873f),
    float2(-1.0390667915344238f, 0.11631061881780624f), float2(-1.0024027824401855f, 0.22594095766544342f), float2(-0.9341913461685181f, 0.302416056394577f), float2(-0.8461539149284363f, 0.33305007219314575f),
    float2(-0.7993823289871216f, 0.33737513422966003f), float2(-0.8294363021850586f, 0.33258628845214844f), float2(-0.9497259259223938f, 0.34014275670051575f), float2(-1.1293162107467651f, 0.3653810918331146f),
    float2(-0.729239284992218f, 0.04088760167360306f), float2(-0.6977511644363403f, 0.01711658574640751f), float2(-0.6927677392959595f, -0.008776580914855003f), float2(-0.7551578879356384f, -0.040756963193416595f),
    float2(-0.899542510509491f, -0.08091413229703903f), float2(-1.104870319366455f, -0.1274661123752594f), float2(-1.2918403148651123f, -0.17334578931331635f), float2(-1.310117483139038f, -0.21135352551937103f),
    float2(-1.2247869968414307f, -0.16803765296936035f), float2(-1.0952949523925781f, -0.05952607840299606f), float2(-0.9697556495666504f, 0.06415124237537384f), float2(-0.8460711240768433f, 0.17321445047855377f),
    float2(-0.7437689900398254f, 0.2567322552204132f), float2(-0.6888761520385742f, 0.3104756474494934f), float2(-0.7282832264900208f, 0.32807081937789917f), float2(-0.8754702210426331f, 0.34937620162963867f),
    float2(-1.053574800491333f, 0.3736405074596405f), float2(-1.4794495105743408f, 0.0f), float2(-1.4794495105743408f, 0.0f), float2(-0.64659583568573f, -0.11089375615119934f),
    float2(-0.4478757381439209f, -0.04642067849636078f), float2(-0.21034903824329376f, 7.102613017195836e-05f), float2(-0.08260689675807953f, -0.02278473973274231f), float2(0.0f, -0.09929249435663223f),
    float2(0.0f, -0.1308414787054062f), float2(0.0f, -0.09222850203514099f), float2(0.0f, -0.04342838376760483f), float2(0.0f, -0.027029559016227722f),
    float2(0.0f, -0.02032928168773651f), float2(0.0f, -0.005373980849981308f), float2(-0.13300453126430511f, 0.004547831602394581f), float2(-0.33635979890823364f, 0.016989780589938164f),
    float2(-0.5855122208595276f, 0.02847791463136673f), float2(-0.6977238655090332f, 0.027540985494852066f), float2(-1.4794495105743408f, 0.0f), float2(-1.4794495105743408f, 0.0f),
    float2(-1.3643945455551147f, 0.20363649725914001f), float2(-1.1187169551849365f, 0.31017810106277466f), float2(-0.8739363551139832f, 0.2719787657260895f), float2(-0.7759757041931152f, 0.2810623347759247f),
    float2(-0.6533007025718689f, 0.21339154243469238f), float2(-0.47730302810668945f, 0.1340865194797516f), float2(-0.2943824529647827f, 0.08067583292722702f), float2(-0.17192885279655457f, 0.04373950883746147f),
    float2(-0.16219063103199005f, 0.017473051324486732f), float2(-0.14903755486011505f, 0.012609178200364113f), float2(-0.19018572568893433f, 0.002984844148159027f), float2(-0.2728363871574402f, -0.007313036359846592f),
    float2(-0.4225682020187378f, -0.011818510480225086f), float2(-0.6408910155296326f, -0.014709132723510265f), float2(-0.7714381814002991f, -0.01652979850769043f), float2(-1.1810282468795776f, -0.05380544066429138f),
    float2(-0.894310712814331f, -0.02749904990196228f), float2(-0.9654518365859985f, -0.04766596108675003f), float2(-0.9931889176368713f, 0.047669418156147f), float2(-0.9090003371238708f, 0.026818353682756424f),
    float2(-0.8089034557342529f, 0.029621487483382225f), float2(-0.6689860224723816f, 0.016255924478173256f), float2(-0.5674653053283691f, 0.0011575842509046197f), float2(-0.5053017139434814f, 0.06367289274930954f),
    float2(-0.4414210319519043f, 0.07883260399103165f), float2(-0.3961358368396759f, 0.029960166662931442f), float2(-0.3974373936653137f, -0.0004962087841704488f), float2(-0.37398844957351685f, -0.011455640196800232f),
    float2(-0.4181089699268341f, -0.010304463095963001f), float2(-0.5322838425636292f, -0.04489459842443466f), float2(-0.725040078163147f, -0.06653479486703873f), float2(-0.9147101044654846f, -0.0705055445432663f),
    float2(-1.0312976837158203f, 0.11753909289836884f), float2(-0.8680537939071655f, 0.08837845176458359f), float2(-0.8390125036239624f, 0.04668117314577103f), float2(-0.8053395748138428f, 0.07050411403179169f),
    float2(-0.77204829454422f, -0.0022386901546269655f), float2(-0.763811469078064f, -0.012926588766276836f), float2(-0.7504618763923645f, 0.004095436539500952f), float2(-0.70649653673172f, 0.004943855106830597f),
    float2(-0.6398304104804993f, 0.0065499236807227135f), float2(-0.580471932888031f, 0.022123638540506363f), float2(-0.5262802839279175f, -0.015357940457761288f), float2(-0.5016720294952393f, -0.016282061114907265f),
    float2(-0.4895322620868683f, -0.02277459390461445f), float2(-0.5178170800209045f, -0.05399954319000244f), float2(-0.6099932789802551f, -0.12549501657485962f), float2(-0.7774775624275208f, -0.1678437888622284f),
    float2(-0.9431137442588806f, -0.15186657011508942f), float2(-0.9502968192100525f, 0.13232429325580597f), float2(-0.8156684637069702f, 0.10488545149564743f), float2(-0.752764880657196f, 0.07143271714448929f),
    float2(-0.7283658981323242f, 0.018452763557434082f), float2(-0.6914406418800354f, 0.01969406194984913f), float2(-0.6889633536338806f, 0.0209373626857996f), float2(-0.6933631300926208f, 0.034164585173130035f),
    float2(-0.6873648166656494f, 0.03680801019072533f), float2(-0.665972113609314f, 0.046208273619413376f), float2(-0.638917863368988f, 0.06563374400138855f), float2(-0.6144047975540161f, 0.08849887549877167f),
    float2(-0.5733206272125244f, 0.05139456316828728f), float2(-0.5569068789482117f, 0.0522751659154892f), float2(-0.56634521484375f, 0.010092899203300476f), float2(-0.6310685276985168f, -0.0930655226111412f),
    float2(-0.7830200791358948f, -0.2850301265716553f), float2(-0.8938045501708984f, -0.31506267189979553f), float2(-0.9013046622276306f, 0.0822172686457634f), float2(-0.7700133323669434f, 0.07816478610038757f),
    float2(-0.6899305582046509f, 0.06745694577693939f), float2(-0.6657781600952148f, 0.034183189272880554f), float2(-0.6256183385848999f, 0.005331546999514103f), float2(-0.618533194065094f, 0.03005051426589489f),
    float2(-0.6312089562416077f, 0.05518634617328644f), float2(-0.6234080195426941f, 0.031570617109537125f), float2(-0.6199196577072144f, 0.03132212907075882f), float2(-0.6094542741775513f, 0.041299909353256226f),
    float2(-0.62393718957901f, 0.06932451575994492f), float2(-0.6044011116027832f, 0.09674430638551712f), float2(-0.5937489867210388f, 0.11518889665603638f), float2(-0.5899184346199036f, 0.09310784935951233f),
    float2(-0.6296011805534363f, 0.08766873180866241f), float2(-0.7566975951194763f, -0.040415361523628235f), float2(-0.9297938942909241f, -0.3444993197917938f), float2(-0.8585136532783508f, 0.021962115541100502f),
    float2(-0.7467820644378662f, 0.03422870486974716f), float2(-0.6625048518180847f, 0.04412469640374184f), float2(-0.6256090998649597f, 0.04042590409517288f), float2(-0.5958879590034485f, 0.01914972811937332f),
    float2(-0.5715444087982178f, 0.018283002078533173f), float2(-0.6034398674964905f, 0.06386826932430267f), float2(-0.6139116287231445f, 0.0705050602555275f), float2(-0.5927181839942932f, 0.056557994335889816f),
    float2(-0.558342456817627f, 0.04437848925590515f), float2(-0.5882742404937744f, 0.04890749230980873f), float2(-0.5934857726097107f, 0.05151986703276634f), float2(-0.5764332413673401f, 0.1364225447177887f),
    float2(-0.5901815891265869f, 0.14547614753246307f), float2(-0.6152377128601074f, 0.11012682318687439f), float2(-0.702361524105072f, 0.10964363813400269f), float2(-0.8018439412117004f, -0.032924097031354904f),
    float2(-0.8102926015853882f, -0.026131855323910713f), float2(-0.7335380911827087f, -0.01194446999579668f), float2(-0.659008264541626f, 0.006224655546247959f), float2(-0.6079161167144775f, 0.026162058115005493f),
    float2(-0.5807230472564697f, 0.03991349786520004f), float2(-0.5694799423217773f, 0.0388568677008152f), float2(-0.6085613965988159f, 0.0670274868607521f), float2(-0.6517247557640076f, 0.11396940052509308f),
    float2(-0.6242847442626953f, 0.10147659480571747f), float2(-0.5543838143348694f, 0.05592725798487663f), float2(-0.5412735342979431f, 0.053614843636751175f), float2(-0.5546648502349854f, 0.08179917931556702f),
    float2(-0.5509166717529297f, 0.11056666076183319f), float2(-0.5768265724182129f, 0.15815885365009308f), float2(-0.6203879117965698f, 0.17230667173862457f), float2(-0.6891460418701172f, 0.16003167629241943f),
    float2(-0.6835896372795105f, 0.08436256647109985f), float2(-0.7548462748527527f, -0.05390411615371704f), float2(-0.7196560502052307f, -0.04633649066090584f), float2(-0.6696270108222961f, -0.030800344422459602f),
    float2(-0.6149352192878723f, -0.003456337144598365f), float2(-0.5787274241447449f, 0.031284790486097336f), float2(-0.5794714689254761f, 0.052145350724458694f), float2(-0.6229304671287537f, 0.07826318591833115f),
    float2(-0.6805782914161682f, 0.12601278722286224f), float2(-0.7012737989425659f, 0.15421713888645172f), float2(-0.6707514524459839f, 0.1229635626077652f), float2(-0.6059422492980957f, 0.08640889823436737f),
    float2(-0.5611907839775085f, 0.08238860964775085f), float2(-0.5850945711135864f, 0.11525030434131622f), float2(-0.5997336506843567f, 0.15053412318229675f), float2(-0.6138511300086975f, 0.10932160913944244f),
    float2(-0.6788435578346252f, 0.12245316803455353f), float2(-0.680773913860321f, 0.11334969103336334f), float2(-0.6954100728034973f, -0.061619292944669724f), float2(-0.6977959871292114f, -0.06423688679933548f),
    float2(-0.6819708347320557f, -0.0583377331495285f), float2(-0.6401251554489136f, -0.03593869507312775f), float2(-0.6008288264274597f, 0.000988408108241856f), float2(-0.5967757105827332f, 0.04586205631494522f),
    float2(-0.6318498253822327f, 0.08852206915616989f), float2(-0.6923374533653259f, 0.13286754488945007f), float2(-0.7373225688934326f, 0.18197055160999298f), float2(-0.7442176342010498f, 0.1902678906917572f),
    float2(-0.7083045840263367f, 0.1565641462802887f), float2(-0.6578975915908813f, 0.13091537356376648f), float2(-0.6584489941596985f, 0.12879016995429993f), float2(-0.6580771207809448f, 0.14202649891376495f),
    float2(-0.6599524617195129f, 0.14212074875831604f), float2(-0.7088919281959534f, 0.16540546715259552f), float2(-0.7380644679069519f, 0.18280477821826935f), float2(-0.639222264289856f, -0.054814085364341736f),
    float2(-0.6691594123840332f, -0.06742007285356522f), float2(-0.6852337718009949f, -0.0729738399386406f), float2(-0.6710389852523804f, -0.0615244098007679f), float2(-0.6411471366882324f, -0.0299603920429945f),
    float2(-0.6298105716705322f, 0.02064318023622036f), float2(-0.6461189389228821f, 0.08050300180912018f), float2(-0.6865720152854919f, 0.13900309801101685f), float2(-0.7250168919563293f, 0.20005591213703156f),
    float2(-0.7608777284622192f, 0.23941928148269653f), float2(-0.7653018236160278f, 0.23342940211296082f), float2(-0.7501903176307678f, 0.22078143060207367f), float2(-0.7414282560348511f, 0.1928418129682541f),
    float2(-0.7292478084564209f, 0.1644284874200821f), float2(-0.7251686453819275f, 0.173082172870636f), float2(-0.7544187903404236f, 0.21992355585098267f), float2(-0.7643399834632874f, 0.22186443209648132f),
    float2(-0.5953460931777954f, -0.03940167278051376f), float2(-0.6379767060279846f, -0.05933903157711029f), float2(-0.6733299493789673f, -0.0742519423365593f), float2(-0.6889028549194336f, -0.07545796781778336f),
    float2(-0.6817659139633179f, -0.054566431790590286f), float2(-0.6703325510025024f, -0.007585306651890278f), float2(-0.6690158247947693f, 0.06328804045915604f), float2(-0.687884509563446f, 0.13893820345401764f),
    float2(-0.7202742099761963f, 0.2100382298231125f), float2(-0.7667263746261597f, 0.2699321210384369f), float2(-0.7994813323020935f, 0.30459052324295044f), float2(-0.804792582988739f, 0.3115402162075043f),
    float2(-0.7982923984527588f, 0.27374300360679626f), float2(-0.7899507880210876f, 0.2136889398097992f), float2(-0.780095100402832f, 0.18118971586227417f), float2(-0.7847524285316467f, 0.1869450807571411f),
    float2(-0.7750774621963501f, 0.20898863673210144f), float2(-0.5697852373123169f, -0.020724069327116013f), float2(-0.613037645816803f, -0.04490841552615166f), float2(-0.6553456783294678f, -0.06606867164373398f),
    float2(-0.6907962560653687f, -0.07773107290267944f), float2(-0.7098709344863892f, -0.07044404000043869f), float2(-0.7101042866706848f, -0.03495930880308151f), float2(-0.7031199336051941f, 0.0313037745654583f),
    float2(-0.7107678651809692f, 0.11591795086860657f), float2(-0.740669846534729f, 0.20580437779426575f), float2(-0.7885012626647949f, 0.2868747413158417f), float2(-0.8306019306182861f, 0.3483690321445465f),
    float2(-0.8441075682640076f, 0.36726096272468567f), float2(-0.8360783457756042f, 0.3282352089881897f), float2(-0.826504111289978f, 0.2614623010158539f), float2(-0.8182139992713928f, 0.19917714595794678f),
    float2(-0.8135642409324646f, 0.16911768913269043f), float2(-0.8123319745063782f, 0.19222597777843475f), float2(-0.5643236041069031f, -0.0027260894421488047f), float2(-0.600752055644989f, -0.028281457722187042f),
    float2(-0.6417534947395325f, -0.052789416164159775f), float2(-0.6879080533981323f, -0.0724576935172081f), float2(-0.7304921746253967f, -0.0792962908744812f), float2(-0.7552326321601868f, -0.06182408705353737f),
    float2(-0.7619853019714355f, -0.012357075698673725f), float2(-0.7699075937271118f, 0.0663544163107872f), float2(-0.7954703569412231f, 0.16305148601531982f), float2(-0.8373610377311707f, 0.26166877150535583f),
    float2(-0.8758861422538757f, 0.3464434742927551f), float2(-0.8797950744628906f, 0.37585705518722534f), float2(-0.8568590879440308f, 0.34182387590408325f), float2(-0.8380224704742432f, 0.278935968875885f),
    float2(-0.8382733464241028f, 0.21966888010501862f), float2(-0.8534011840820312f, 0.17122183740139008f), float2(-0.8707118034362793f, 0.15478894114494324f), float2(-0.5784754753112793f, 0.012596869841217995f),
    float2(-0.604232668876648f, -0.01203618012368679f), float2(-0.6375647783279419f, -0.037320297211408615f), float2(-0.6874516606330872f, -0.061787199229002f), float2(-0.7510291934013367f, -0.08098835498094559f),
    float2(-0.8142271637916565f, -0.08601443469524384f), float2(-0.859282374382019f, -0.0655229389667511f), float2(-0.8791779279708862f, -0.012077266350388527f), float2(-0.8909443020820618f, 0.07241608202457428f),
    float2(-0.9070439338684082f, 0.17675910890102386f), float2(-0.9189084768295288f, 0.2757594883441925f), float2(-0.8985937833786011f, 0.3299708962440491f), float2(-0.8493571877479553f, 0.31621596217155457f),
    float2(-0.8173577785491943f, 0.2728807330131531f), float2(-0.8272377848625183f, 0.22963127493858337f), float2(-0.8763753175735474f, 0.19206899404525757f), float2(-0.9386159181594849f, 0.16589714586734772f),
    float2(-0.6074231266975403f, 0.02482844889163971f), float2(-0.6224649548530579f, 0.002820010297000408f), float2(-0.6434633731842041f, -0.021142039448022842f), float2(-0.692664623260498f, -0.04803569242358208f),
    float2(-0.7775295972824097f, -0.07793162018060684f), float2(-0.8904018998146057f, -0.10749303549528122f), float2(-1.0034587383270264f, -0.12777434289455414f), float2(-1.0477367639541626f, -0.12046483904123306f),
    float2(-1.0357213020324707f, -0.06420127302408218f), float2(-0.9928598403930664f, 0.03791471943259239f), float2(-0.9415135383605957f, 0.14732272922992706f), float2(-0.876366913318634f, 0.22823825478553772f),
    float2(-0.8011823296546936f, 0.25410065054893494f), float2(-0.7608838081359863f, 0.24820545315742493f), float2(-0.7781235575675964f, 0.23164524137973785f), float2(-0.8519372344017029f, 0.21976782381534576f),
    float2(-0.9542598128318787f, 0.21679265797138214f), float2(-0.6457669734954834f, 0.03515298664569855f), float2(-0.6485631465911865f, 0.01619739457964897f), float2(-0.6549919247627258f, -0.005062644369900227f),
    float2(-0.7019237875938416f, -0.03321260213851929f), float2(-0.8090372681617737f, -0.07300830632448196f), float2(-0.9737825393676758f, -0.12752725183963776f), float2(-1.1579946279525757f, -0.19399449229240417f),
    float2(-1.2525080442428589f, -0.25118356943130493f), float2(-1.2249054908752441f, -0.23461998999118805f), float2(-1.092453956604004f, -0.12673026323318481f), float2(-0.9501222372055054f, -0.0032532617915421724f),
    float2(-0.8240317702293396f, 0.10154806077480316f), float2(-0.7258646488189697f, 0.17233127355575562f), float2(-0.6785003542900085f, 0.21252651512622833f), float2(-0.6982249617576599f, 0.2292003631591797f),
    float2(-0.7840080261230469f, 0.24187421798706055f), float2(-0.892680287361145f, 0.25370311737060547f), float2(-0.7021790742874146f, 0.18812693655490875f), float2(-0.6742566823959351f, -0.010396363213658333f),
    float2(-0.7216161489486694f, -0.08231668919324875f), float2(-0.8253215551376343f, 0.11432462185621262f), float2(-0.613470196723938f, 0.13730879127979279f), float2(-0.3616655468940735f, 0.06732173264026642f),
    float2(-0.2635643780231476f, 0.0577702634036541f), float2(-0.1631435602903366f, 0.04063757508993149f), float2(-0.05379843711853027f, 0.016572104766964912f), float2(-0.015100913122296333f, 0.008092422969639301f),
    float2(0.0f, 0.005265273153781891f), float2(-0.02311420999467373f, 0.005347415339201689f), float2(-0.09560427069664001f, 0.003282049437984824f), float2(-0.20534366369247437f, 0.005813939031213522f),
    float2(-0.38854965567588806f, 0.01856956258416176f), float2(-0.6220892071723938f, 0.023421192541718483f), float2(-0.7944391369819641f, 0.022112134844064713f), float2(-1.0614900588989258f, -0.2102358490228653f),
    float2(-1.2443245649337769f, 0.3454269766807556f), float2(-1.226025104522705f, 0.5f), float2(-1.0960053205490112f, 0.43547290563583374f), float2(-0.9475392699241638f, 0.3203093111515045f),
    float2(-0.7761263251304626f, 0.2519504725933075f), float2(-0.7386587858200073f, 0.2186403125524521f), float2(-0.8556622266769409f, 0.2488395720720291f), float2(-0.9974474310874939f, 0.28511977195739746f),
    float2(-0.7675574421882629f, 0.20355497300624847f), float2(-0.4572102725505829f, 0.11009427905082703f), float2(-0.30146196484565735f, 0.06662333756685257f), float2(-0.28385886549949646f, 0.03443518280982971f),
    float2(-0.32915401458740234f, 0.011771129444241524f), float2(-0.47317880392074585f, 0.001078321016393602f), float2(-0.6804777383804321f, -0.013112337328493595f), float2(-0.8198348879814148f, -0.02258099801838398f),
    float2(-1.0165960788726807f, -0.027661006897687912f), float2(-0.9188998341560364f, 0.09882031381130219f), float2(-1.104303002357483f, 0.2799983024597168f), float2(-1.0116676092147827f, 0.2719302773475647f),
    float2(-0.95163494348526f, 0.30365991592407227f), float2(-0.8709158301353455f, 0.34614768624305725f), float2(-0.7778023481369019f, 0.3653501570224762f), float2(-0.6252478957176208f, 0.32037580013275146f),
    float2(-0.5789320468902588f, 0.2355337142944336f), float2(-0.5710023045539856f, 0.16175515949726105f), float2(-0.5277228951454163f, 0.10167196393013f), float2(-0.45703044533729553f, 0.0630343034863472f),
    float2(-0.4321587383747101f, 0.04007893055677414f), float2(-0.4572219252586365f, 0.009172913618385792f), float2(-0.5565539598464966f, -0.03616157919168472f), float2(-0.7362931966781616f, -0.062416922301054f),
    float2(-0.9061456918716431f, -0.07503751665353775f), float2(-0.8613894581794739f, 0.11018409579992294f), float2(-0.8126036524772644f, 0.04991280660033226f), float2(-0.8300380706787109f, -0.04372351989150047f),
    float2(-0.8201150894165039f, -0.1717766374349594f), float2(-0.8331568241119385f, -0.010108385235071182f), float2(-0.7977625131607056f, -0.021964162588119507f), float2(-0.7671272158622742f, -0.021389327943325043f),
    float2(-0.7418416738510132f, 0.01611386425793171f), float2(-0.6861977577209473f, 0.05861993506550789f), float2(-0.6291427612304688f, 0.08793597668409348f), float2(-0.5854883790016174f, 0.08372925966978073f),
    float2(-0.5655258297920227f, 0.04451778158545494f), float2(-0.5552128553390503f, 0.020485011860728264f), float2(-0.5738416910171509f, -0.026202181354165077f), float2(-0.6512504816055298f, -0.10630731284618378f),
    float2(-0.7922750115394592f, -0.1635989099740982f), float2(-0.9391038417816162f, -0.15950222313404083f), float2(-0.7717486023902893f, 0.11571306735277176f), float2(-0.7300865054130554f, 0.0634726956486702f),
    float2(-0.7241647243499756f, 0.05379802733659744f), float2(-0.7380172610282898f, -2.5238825401174836e-05f), float2(-0.736363410949707f, 0.09151992201805115f), float2(-0.7121630311012268f, 0.008490033447742462f),
    float2(-0.7126095294952393f, -0.033195625990629196f), float2(-0.7058431506156921f, -0.04998406022787094f), float2(-0.7045219540596008f, -0.053732965141534805f), float2(-0.6673243045806885f, -0.027989160269498825f),
    float2(-0.6223853230476379f, -0.0037154790479689837f), float2(-0.5846920609474182f, -0.019915185868740082f), float2(-0.5781294107437134f, -0.017369583249092102f), float2(-0.5983015298843384f, -0.06234892085194588f),
    float2(-0.67214035987854f, -0.15974955260753632f), float2(-0.8180665373802185f, -0.31242117285728455f), float2(-0.9174200296401978f, -0.3174517750740051f), float2(-0.7165003418922424f, 0.08487452566623688f),
    float2(-0.6743306517601013f, 0.06080939248204231f), float2(-0.6490952372550964f, 0.04716264829039574f), float2(-0.6570325493812561f, 0.0122285271063447f), float2(-0.6540622711181641f, -0.025728845968842506f),
    float2(-0.637945830821991f, 0.0034138751216232777f), float2(-0.645348072052002f, -0.008336984552443027f), float2(-0.6351531147956848f, -0.015530234202742577f), float2(-0.6436452269554138f, -0.011384855024516582f),
    float2(-0.6485498547554016f, 0.015235635451972485f), float2(-0.6374828219413757f, 0.018560301512479782f), float2(-0.6161463260650635f, 0.016135236248373985f), float2(-0.595016598701477f, 0.010747062973678112f),
    float2(-0.5946968793869019f, -0.005338812246918678f), float2(-0.6473760008811951f, -0.0020643386524170637f), float2(-0.779097318649292f, -0.15782366693019867f), float2(-0.9314221739768982f, -0.43173637986183167f),
    float2(-0.6787500381469727f, 0.04755537584424019f), float2(-0.6435980796813965f, 0.04062454402446747f), float2(-0.6193754076957703f, 0.025464704260230064f), float2(-0.6199089288711548f, -0.013086219318211079f),
    float2(-0.6101618409156799f, -0.0690375342965126f), float2(-0.5853816270828247f, -0.05365131050348282f), float2(-0.5853785872459412f, -0.006073175463825464f), float2(-0.5864436626434326f, -0.004553528036922216f),
    float2(-0.575925886631012f, -0.01795961707830429f), float2(-0.5767064094543457f, -0.019849607720971107f), float2(-0.6045028567314148f, -0.011864387430250645f), float2(-0.5926766991615295f, 0.011011489666998386f),
    float2(-0.5827648639678955f, 0.03070574812591076f), float2(-0.5900522470474243f, 0.017469100654125214f), float2(-0.6219509243965149f, 0.027137303724884987f), float2(-0.7188464403152466f, 0.052437152713537216f),
    float2(-0.8007832765579224f, -0.1351480633020401f), float2(-0.648996114730835f, 0.013949336484074593f), float2(-0.6236237287521362f, 0.013538260012865067f), float2(-0.607604444026947f, 0.0046581095084548f),
    float2(-0.6017791032791138f, -0.02061566151678562f), float2(-0.5889570713043213f, -0.056059081107378006f), float2(-0.574274480342865f, -0.0682244673371315f), float2(-0.5809465050697327f, -0.044113945215940475f),
    float2(-0.5916261672973633f, -0.011930588632822037f), float2(-0.5707603096961975f, -0.0013663816498592496f), float2(-0.5405212640762329f, -0.016687925904989243f), float2(-0.5385296940803528f, -0.019369833171367645f),
    float2(-0.5557656288146973f, -0.004145084880292416f), float2(-0.5597720146179199f, 0.014703284949064255f), float2(-0.572454571723938f, 0.036466944962739944f), float2(-0.6129587888717651f, 0.03442152589559555f),
    float2(-0.6859590411186218f, 0.04219391942024231f), float2(-0.703189492225647f, 0.048453740775585175f), float2(-0.621721625328064f, -0.010835372842848301f), float2(-0.60772705078125f, -0.01014561764895916f),
    float2(-0.5981335043907166f, -0.012534337118268013f), float2(-0.5927947163581848f, -0.020918862894177437f), float2(-0.5885952711105347f, -0.03466521576046944f), float2(-0.5858738422393799f, -0.050685327500104904f),
    float2(-0.602181613445282f, -0.05686004459857941f), float2(-0.6234057545661926f, -0.034148700535297394f), float2(-0.6258625388145447f, 0.00945926271378994f), float2(-0.6117035150527954f, 0.010632332414388657f),
    float2(-0.5816525816917419f, -0.01232264842838049f), float2(-0.5578376054763794f, -0.009114991873502731f), float2(-0.5822793841362f, 0.013592352159321308f), float2(-0.5910998582839966f, 0.04348296672105789f),
    float2(-0.61968994140625f, 0.045953504741191864f), float2(-0.675255537033081f, 0.05004227161407471f), float2(-0.6951679587364197f, 0.05514287203550339f), float2(-0.5950035452842712f, -0.024479994550347328f),
    float2(-0.5937191843986511f, -0.02551579475402832f), float2(-0.5917131900787354f, -0.025505218654870987f), float2(-0.5914369225502014f, -0.024459805339574814f), float2(-0.5944046974182129f, -0.023782163858413696f),
    float2(-0.6009677648544312f, -0.02612346038222313f), float2(-0.6216762065887451f, -0.038270190358161926f), float2(-0.6490193009376526f, -0.038725171238183975f), float2(-0.6695076823234558f, 0.007276213262230158f),
    float2(-0.6735145449638367f, 0.05775465443730354f), float2(-0.6611831784248352f, 0.04112856835126877f), float2(-0.6388441324234009f, 0.0178545992821455f), float2(-0.6386541724205017f, 0.02014971151947975f),
    float2(-0.6351579427719116f, 0.04613545536994934f), float2(-0.6509095430374146f, 0.08498499542474747f), float2(-0.709273099899292f, 0.12605270743370056f), float2(-0.7427305579185486f, 0.13546240329742432f),
    float2(-0.5697982311248779f, -0.02767920307815075f), float2(-0.5806708335876465f, -0.03200548142194748f), float2(-0.5886008143424988f, -0.03377539664506912f), float2(-0.5954012274742126f, -0.03203481435775757f),
    float2(-0.6054998636245728f, -0.02719196304678917f), float2(-0.61753910779953f, -0.019928917288780212f), float2(-0.6323210597038269f, -0.012548070400953293f), float2(-0.6574261784553528f, -0.0016132682794705033f),
    float2(-0.6836081147193909f, 0.039823830127716064f), float2(-0.7034677267074585f, 0.09863808006048203f), float2(-0.7067358493804932f, 0.10453976690769196f), float2(-0.7114907503128052f, 0.09152684360742569f),
    float2(-0.7115150094032288f, 0.07969282567501068f), float2(-0.6980360150337219f, 0.06921356916427612f), float2(-0.6984183192253113f, 0.09556036442518234f), float2(-0.7394068837165833f, 0.15691837668418884f),
    float2(-0.7746469974517822f, 0.17592042684555054f), float2(-0.5488724708557129f, -0.02300628274679184f), float2(-0.5692745447158813f, -0.031442105770111084f), float2(-0.5869864821434021f, -0.03761628270149231f),
    float2(-0.6012365221977234f, -0.039494387805461884f), float2(-0.6155912280082703f, -0.035547226667404175f), float2(-0.6289235949516296f, -0.02307632379233837f), float2(-0.6408466696739197f, 0.0010978971840813756f),
    float2(-0.6614149808883667f, 0.03462599590420723f), float2(-0.6885091066360474f, 0.08442438393831253f), float2(-0.7172718644142151f, 0.14810322225093842f), float2(-0.7389577031135559f, 0.18562771379947662f),
    float2(-0.754673421382904f, 0.1852710098028183f), float2(-0.759732723236084f, 0.15782657265663147f), float2(-0.7541462779045105f, 0.12009259313344955f), float2(-0.7464754581451416f, 0.09774267673492432f),
    float2(-0.7568002939224243f, 0.10437523573637009f), float2(-0.7632606029510498f, 0.11476750671863556f), float2(-0.5356166958808899f, -0.013478389009833336f), float2(-0.5611097812652588f, -0.025742147117853165f),
    float2(-0.5851361751556396f, -0.03670768812298775f), float2(-0.6068776845932007f, -0.04388725385069847f), float2(-0.6263220310211182f, -0.04398823902010918f), float2(-0.6432337760925293f, -0.03263510391116142f),
    float2(-0.6566427946090698f, -0.004250348545610905f), float2(-0.6740436553955078f, 0.04167557135224342f), float2(-0.7018283009529114f, 0.10450869053602219f), float2(-0.7377410531044006f, 0.17745071649551392f),
    float2(-0.7715551257133484f, 0.24043908715248108f), float2(-0.7884703278541565f, 0.2563956081867218f), float2(-0.7904754281044006f, 0.21893291175365448f), float2(-0.7855791449546814f, 0.16222858428955078f),
    float2(-0.7792114615440369f, 0.11160184442996979f), float2(-0.7807452082633972f, 0.08707589656114578f), float2(-0.7877219915390015f, 0.09065217524766922f), float2(-0.531946063041687f, -0.001986893592402339f),
    float2(-0.5581744313240051f, -0.016765566542744637f), float2(-0.584977388381958f, -0.03131146356463432f), float2(-0.6129795908927917f, -0.0438729003071785f), float2(-0.6414840817451477f, -0.05109502747654915f),
    float2(-0.6694060564041138f, -0.048395153135061264f), float2(-0.6938938498497009f, -0.028956057503819466f), float2(-0.7154514789581299f, 0.013257762417197227f), float2(-0.7418691515922546f, 0.07829898595809937f),
    float2(-0.7758074402809143f, 0.16022062301635742f), float2(-0.807163655757904f, 0.2420869767665863f), float2(-0.8157075047492981f, 0.2757599651813507f), float2(-0.8046939969062805f, 0.24539656937122345f),
    float2(-0.7943795919418335f, 0.18632109463214874f), float2(-0.7940664291381836f, 0.12741869688034058f), float2(-0.8098390102386475f, 0.08190611004829407f), float2(-0.8379033207893372f, 0.06496255844831467f),
    float2(-0.5387155413627625f, 0.009433704428374767f), float2(-0.5626972913742065f, -0.0062737357802689075f), float2(-0.5891062617301941f, -0.022755643352866173f), float2(-0.6221439242362976f, -0.039954688400030136f),
    float2(-0.6641305685043335f, -0.05661682039499283f), float2(-0.714198887348175f, -0.06954353302717209f), float2(-0.7653317451477051f, -0.07201963663101196f), float2(-0.8047022223472595f, -0.052080657333135605f),
    float2(-0.8287490606307983f, 0.0014799642376601696f), float2(-0.8441250324249268f, 0.08651174604892731f), float2(-0.8484826683998108f, 0.17931264638900757f), float2(-0.8307759761810303f, 0.2388075888156891f),
    float2(-0.7957069873809814f, 0.2295103222131729f), float2(-0.7746133804321289f, 0.1861196756362915f), float2(-0.7813013195991516f, 0.1385490447282791f), float2(-0.8221543431282043f, 0.0957183837890625f),
    float2(-0.8781672120094299f, 0.06747284531593323f), float2(-0.5540405511856079f, 0.019885137677192688f), float2(-0.5760608911514282f, 0.004576012026518583f), float2(-0.5997471213340759f, -0.012485343031585217f),
    float2(-0.6356325149536133f, -0.033415716141462326f), float2(-0.692897617816925f, -0.06047097593545914f), float2(-0.775601863861084f, -0.09397768974304199f), float2(-0.8728049397468567f, -0.12898671627044678f),
    float2(-0.952283501625061f, -0.14941111207008362f), float2(-0.979602038860321f, -0.12392180413007736f), float2(-0.9500287771224976f, -0.039163704961538315f), float2(-0.8921037316322327f, 0.06383935362100601f),
    float2(-0.8248286247253418f, 0.14517410099506378f), float2(-0.7593477368354797f, 0.171625554561615f), float2(-0.7253721952438354f, 0.16298307478427887f), float2(-0.7346810698509216f, 0.14150743186473846f),
    float2(-0.7860806584358215f, 0.12132591754198074f), float2(-0.8592655062675476f, 0.11077115684747696f), float2(-0.5738947987556458f, 0.02957611158490181f), float2(-0.596352219581604f, 0.015133511275053024f),
    float2(-0.6153135895729065f, -0.0017083061393350363f), float2(-0.6514511108398438f, -0.025840522721409798f), float2(-0.7243647575378418f, -0.06348703056573868f), float2(-0.8436964750289917f, -0.11957800388336182f),
    float2(-0.9961775541305542f, -0.1913331001996994f), float2(-1.1362025737762451f, -0.25806283950805664f), float2(-1.1901390552520752f, -0.27352479100227356f), float2(-1.0886465311050415f, -0.18975237011909485f),
    float2(-0.9418641328811646f, -0.07324086129665375f), float2(-0.8088047504425049f, 0.02843806892633438f), float2(-0.7108739018440247f, 0.09422329068183899f), float2(-0.6640123128890991f, 0.127826526761055f),
    float2(-0.6688433885574341f, 0.14057371020317078f), float2(-0.7146465182304382f, 0.14357411861419678f), float2(-0.7808582186698914f, 0.1422114074230194f), float2(-0.6933034658432007f, 0.06850668787956238f),
    float2(-0.748687744140625f, 0.17957113683223724f), float2(-0.6211323142051697f, 0.16191484034061432f), float2(-0.6996236443519592f, 0.21833540499210358f), float2(-0.7138206958770752f, 0.2487979382276535f),
    float2(-0.5999510288238525f, 0.20669099688529968f), float2(-0.3175792098045349f, 0.11865128576755524f), float2(-0.20484338700771332f, 0.0833808034658432f), float2(-0.16667263209819794f, 0.06726851314306259f),
    float2(-0.13837940990924835f, 0.046843159943819046f), float2(-0.10207553207874298f, 0.032489433884620667f), float2(-0.14296963810920715f, 0.026159292086958885f), float2(-0.21099598705768585f, 0.02173442579805851f),
    float2(-0.29845231771469116f, 0.01971501298248768f), float2(-0.44193822145462036f, 0.02276998944580555f), float2(-0.6141382455825806f, 0.01969459280371666f), float2(-0.7392022609710693f, 0.017500124871730804f),
    float2(-0.765125036239624f, 0.02866375260055065f), float2(-1.07826566696167f, 0.16297589242458344f), float2(-0.9770311713218689f, 0.1698964238166809f), float2(-0.76755291223526f, 0.029707515612244606f),
    float2(-0.7990838885307312f, 0.06205682083964348f), float2(-0.6793944239616394f, 0.07012820243835449f), float2(-0.5256848931312561f, 0.07904273271560669f), float2(-0.4755627512931824f, 0.07215434312820435f),
    float2(-0.5277614593505859f, 0.09201852977275848f), float2(-0.6008556485176086f, 0.10830950736999512f), float2(-0.590083122253418f, 0.11561550199985504f), float2(-0.5345044136047363f, 0.10502300411462784f),
    float2(-0.477728933095932f, 0.07530093938112259f), float2(-0.45776236057281494f, 0.04099591448903084f), float2(-0.5422093272209167f, 0.021027343347668648f), float2(-0.684399425983429f, 0.0001475495519116521f),
    float2(-0.7440750002861023f, -0.019592832773923874f), float2(-1.0188719034194946f, 0.04154198616743088f), float2(-0.988658607006073f, 0.11415335536003113f), float2(-1.0829592943191528f, 0.26278653740882874f),
    float2(-1.012218952178955f, 0.2960970401763916f), float2(-0.8947256803512573f, 0.23007364571094513f), float2(-0.8526132702827454f, 0.2037787139415741f), float2(-0.7822150588035583f, 0.2091260403394699f),
    float2(-0.7024590969085693f, 0.20073215663433075f), float2(-0.6104140281677246f, 0.15723267197608948f), float2(-0.6334220767021179f, 0.12961478531360626f), float2(-0.6643998622894287f, 0.11745265871286392f),
    float2(-0.5984726548194885f, 0.09273029118776321f), float2(-0.5674608945846558f, 0.06336692720651627f), float2(-0.562221109867096f, 0.032109249383211136f), float2(-0.6449765563011169f, 0.00010019362525781617f),
    float2(-0.7953491806983948f, -0.0324331633746624f), float2(-0.894180953502655f, -0.06325914710760117f), float2(-0.8537595272064209f, 0.0778292641043663f), float2(-0.7942344546318054f, 0.0101203303784132f),
    float2(-0.8365511894226074f, 0.011418678797781467f), float2(-0.9337196350097656f, 0.13146783411502838f), float2(-0.8342313766479492f, 0.1984015554189682f), float2(-0.8317782282829285f, 0.255677729845047f),
    float2(-0.7789762616157532f, 0.26012054085731506f), float2(-0.7434692978858948f, 0.2820400297641754f), float2(-0.7050639390945435f, 0.22362084686756134f), float2(-0.6574779152870178f, 0.1787351816892624f),
    float2(-0.6076430082321167f, 0.12106495350599289f), float2(-0.5655941367149353f, 0.05985039472579956f), float2(-0.5663986206054688f, 0.007499359082430601f), float2(-0.5909491181373596f, -0.0395563505589962f),
    float2(-0.6731352806091309f, -0.09777141362428665f), float2(-0.8234072327613831f, -0.14692966639995575f), float2(-0.9734976291656494f, -0.1569141298532486f), float2(-0.7327643036842346f, 0.09421632438898087f),
    float2(-0.7262090444564819f, 0.04880237579345703f), float2(-0.7708474397659302f, 0.08572361618280411f), float2(-0.7312333583831787f, -0.02086794748902321f), float2(-0.7405773997306824f, -0.09846381098031998f),
    float2(-0.7341504096984863f, 0.025593237951397896f), float2(-0.7097571492195129f, 0.029058046638965607f), float2(-0.7167878746986389f, -0.008929029107093811f), float2(-0.7188200950622559f, -0.01306128315627575f),
    float2(-0.6852614879608154f, 0.036990709602832794f), float2(-0.6409900784492493f, 0.05263369902968407f), float2(-0.6101261973381042f, 0.03406141698360443f), float2(-0.599219560623169f, 0.007067840080708265f),
    float2(-0.6157166361808777f, -0.06919443607330322f), float2(-0.6846213340759277f, -0.189413920044899f), float2(-0.8219391703605652f, -0.296440064907074f), float2(-0.9581531882286072f, -0.29981741309165955f),
    float2(-0.6521821022033691f, 0.08348812907934189f), float2(-0.6548083424568176f, 0.0550009161233902f), float2(-0.6641135811805725f, 0.061911050230264664f), float2(-0.6760355830192566f, 0.07705549895763397f),
    float2(-0.6895518898963928f, -0.011369647458195686f), float2(-0.6723431348800659f, 0.027484126389026642f), float2(-0.6472362279891968f, 0.0003094964486081153f), float2(-0.6467382907867432f, -0.012058175168931484f),
    float2(-0.6596949100494385f, -0.019644076004624367f), float2(-0.6580543518066406f, -0.01468294020742178f), float2(-0.6394919753074646f, -0.026486217975616455f), float2(-0.6133627891540527f, 0.006102990359067917f),
    float2(-0.5987918376922607f, 0.0028769250493496656f), float2(-0.6094898581504822f, -0.01816011220216751f), float2(-0.662677526473999f, -0.1002565324306488f), float2(-0.789501965045929f, -0.3156048357486725f),
    float2(-0.9383808374404907f, -0.5060083270072937f), float2(-0.5986610054969788f, 0.062489427626132965f), float2(-0.6012440323829651f, 0.04253692924976349f), float2(-0.6056414842605591f, 0.03013722598552704f),
    float2(-0.6252999305725098f, 0.026956602931022644f), float2(-0.6452642679214478f, -0.020000016316771507f), float2(-0.6150533556938171f, -0.012378767132759094f), float2(-0.5786437392234802f, 0.049476783722639084f),
    float2(-0.5809561014175415f, 0.011085334233939648f), float2(-0.5726531147956848f, 0.0007099811336956918f), float2(-0.5900895595550537f, -0.00794043019413948f), float2(-0.6235195398330688f, -0.023796387016773224f),
    float2(-0.5805545449256897f, 0.028878875076770782f), float2(-0.5770608186721802f, 0.016691653057932854f), float2(-0.594422459602356f, 0.009039275348186493f), float2(-0.6450140476226807f, 0.03718464821577072f),
    float2(-0.7713353633880615f, -0.01422184519469738f), float2(-0.8583533763885498f, -0.30890583992004395f), float2(-0.5639663338661194f, 0.04015671834349632f), float2(-0.5682166814804077f, 0.026101185008883476f),
    float2(-0.5787935853004456f, 0.008212105371057987f), float2(-0.5996249318122864f, -0.015133214183151722f), float2(-0.6129468679428101f, -0.045432209968566895f), float2(-0.5925429463386536f, -0.054612405598163605f),
    float2(-0.562922477722168f, -0.022511743009090424f), float2(-0.5622369050979614f, -0.006400667130947113f), float2(-0.5456068515777588f, 0.011941229924559593f), float2(-0.5398814082145691f, -0.001677613821811974f),
    float2(-0.5580520629882812f, -0.02692904882133007f), float2(-0.5726099610328674f, -0.023983987048268318f), float2(-0.569135308265686f, -0.008647417649626732f), float2(-0.5838356614112854f, 0.004898218438029289f),
    float2(-0.6263700723648071f, 0.01891147904098034f), float2(-0.7099359035491943f, 0.05106012895703316f), float2(-0.7562777400016785f, 0.033104922622442245f), float2(-0.5427855253219604f, 0.019948860630393028f),
    float2(-0.5486981868743896f, 0.010711053386330605f), float2(-0.5611768364906311f, -0.0027363488916307688f), float2(-0.5805647373199463f, -0.022304341197013855f), float2(-0.5967820882797241f, -0.04448151960968971f),
    float2(-0.5903609991073608f, -0.06160690635442734f), float2(-0.5822286605834961f, -0.0779680535197258f), float2(-0.5864811539649963f, -0.07724720984697342f), float2(-0.5855423212051392f, -0.04142771288752556f),
    float2(-0.583121120929718f, -0.01889578066766262f), float2(-0.5749338269233704f, -0.02773277461528778f), float2(-0.5690523982048035f, -0.027306536212563515f), float2(-0.5935677886009216f, -0.016307557001709938f),
    float2(-0.6038970351219177f, -0.002260220469906926f), float2(-0.6317688226699829f, 0.00809396430850029f), float2(-0.6939557790756226f, 0.019164245575666428f), float2(-0.7156417369842529f, 0.04345112666487694f),
    float2(-0.5296958684921265f, 0.004725720267742872f), float2(-0.5368916988372803f, -0.0008495722431689501f), float2(-0.5489456653594971f, -0.00798487477004528f), float2(-0.5670092701911926f, -0.017820298671722412f),
    float2(-0.5861124396324158f, -0.029922228306531906f), float2(-0.5942698121070862f, -0.04236755147576332f), float2(-0.6068705916404724f, -0.07533369958400726f), float2(-0.6192227005958557f, -0.10782924294471741f),
    float2(-0.6269513368606567f, -0.08682026714086533f), float2(-0.6310752630233765f, -0.014233590103685856f), float2(-0.6347746253013611f, 0.003689133794978261f), float2(-0.6351485252380371f, -0.01928933896124363f),
    float2(-0.640040397644043f, -0.018669944256544113f), float2(-0.6378526091575623f, 0.016016868874430656f), float2(-0.660347044467926f, 0.05086090788245201f), float2(-0.7126917243003845f, 0.05889144167304039f),
    float2(-0.7481361627578735f, 0.06013860926032066f), float2(-0.5206465721130371f, -0.004174643196165562f), float2(-0.5295829176902771f, -0.007861427962779999f), float2(-0.5416238307952881f, -0.011703277006745338f),
    float2(-0.5595255494117737f, -0.01688099093735218f), float2(-0.5821877121925354f, -0.024467695504426956f), float2(-0.6026168465614319f, -0.03489692136645317f), float2(-0.6218865513801575f, -0.05423492565751076f),
    float2(-0.6384800672531128f, -0.07225573062896729f), float2(-0.6531949639320374f, -0.054995495826005936f), float2(-0.6642451882362366f, 0.01076116319745779f), float2(-0.6745354533195496f, 0.04938579350709915f),
    float2(-0.6898292899131775f, 0.03693100064992905f), float2(-0.6960576176643372f, 0.016194194555282593f), float2(-0.6871817111968994f, 0.023398039862513542f), float2(-0.6942561864852905f, 0.051165588200092316f),
    float2(-0.7348952889442444f, 0.09067798405885696f), float2(-0.777527391910553f, 0.11121515929698944f), float2(-0.5138890147209167f, -0.00698280381038785f), float2(-0.5256204605102539f, -0.010892318561673164f),
    float2(-0.5388639569282532f, -0.01480080746114254f), float2(-0.5562775731086731f, -0.019475050270557404f), float2(-0.5794144868850708f, -0.025660179555416107f), float2(-0.6041017770767212f, -0.03223159536719322f),
    float2(-0.6248661279678345f, -0.03526188060641289f), float2(-0.6436086297035217f, -0.026923157274723053f), float2(-0.6633855104446411f, 0.003971409518271685f), float2(-0.6803692579269409f, 0.05965432897210121f),
    float2(-0.6962222456932068f, 0.10910309106111526f), float2(-0.7157310843467712f, 0.11233782023191452f), float2(-0.7296003699302673f, 0.08191248029470444f), float2(-0.7298791408538818f, 0.054920494556427f),
    float2(-0.7297393679618835f, 0.04114357382059097f), float2(-0.7511613368988037f, 0.047640468925237656f), float2(-0.7744458317756653f, 0.08274980634450912f), float2(-0.5095061659812927f, -0.0044916183687746525f),
    float2(-0.5242533683776855f, -0.010271272622048855f), float2(-0.5396126508712769f, -0.0163185466080904f), float2(-0.5575855374336243f, -0.023016002029180527f), float2(-0.5799939632415771f, -0.030096404254436493f),
    float2(-0.6050117611885071f, -0.034717485308647156f), float2(-0.6276890635490417f, -0.030040517449378967f), float2(-0.6485645174980164f, -0.008731833659112453f), float2(-0.6724650859832764f, 0.03240353986620903f),
    float2(-0.696325957775116f, 0.08925187587738037f), float2(-0.7191078662872314f, 0.1468985378742218f), float2(-0.7370275855064392f, 0.16755232214927673f), float2(-0.7483001947402954f, 0.13540855050086975f),
    float2(-0.753363311290741f, 0.08741892874240875f), float2(-0.7565051913261414f, 0.047683898359537125f), float2(-0.7745819091796875f, 0.03534133359789848f), float2(-0.7937538623809814f, 0.05066031962633133f),
    float2(-0.508125364780426f, 0.0013060453347861767f), float2(-0.5253433585166931f, -0.006574681960046291f), float2(-0.543099582195282f, -0.015098645351827145f), float2(-0.5630081295967102f, -0.024783547967672348f),
    float2(-0.5874074697494507f, -0.03526516631245613f), float2(-0.6169553399085999f, -0.04400799795985222f), float2(-0.6473828554153442f, -0.04444482922554016f), float2(-0.6740255355834961f, -0.02715664729475975f),
    float2(-0.6996116638183594f, 0.01428668200969696f), float2(-0.7250015735626221f, 0.07643897831439972f), float2(-0.746101438999176f, 0.1429993063211441f), float2(-0.7554080486297607f, 0.1772768199443817f),
    float2(-0.7559970617294312f, 0.159805029630661f), float2(-0.7591946125030518f, 0.11232435703277588f), float2(-0.7670852541923523f, 0.06178741529583931f), float2(-0.792047381401062f, 0.029361966997385025f),
    float2(-0.8391155004501343f, 0.03257664293050766f), float2(-0.5103108882904053f, 0.008608547039330006f), float2(-0.5295279026031494f, -0.0006811890052631497f), float2(-0.5498133897781372f, -0.011084911413490772f),
    float2(-0.5729486346244812f, -0.024013031274080276f), float2(-0.6032465100288391f, -0.040452856570482254f), float2(-0.6443260908126831f, -0.05971353501081467f), float2(-0.6934928894042969f, -0.07742331922054291f),
    float2(-0.7403021454811096f, -0.08254998922348022f), float2(-0.7728938460350037f, -0.056890446692705154f), float2(-0.79038006067276f, 0.006866605952382088f), float2(-0.7904529571533203f, 0.08548107743263245f),
    float2(-0.7721767425537109f, 0.13919448852539062f), float2(-0.7489557266235352f, 0.14206315577030182f), float2(-0.7383995056152344f, 0.10954038053750992f), float2(-0.749457061290741f, 0.06811655312776566f),
    float2(-0.7903693318367004f, 0.035682957619428635f), float2(-0.8610731959342957f, 0.032432958483695984f), float2(-0.5156887173652649f, 0.016319476068019867f), float2(-0.5373690128326416f, 0.0064272573217749596f),
    float2(-0.5602683424949646f, -0.005228984635323286f), float2(-0.5873982906341553f, -0.021430283784866333f), float2(-0.625625491142273f, -0.045693960040807724f), float2(-0.6852281093597412f, -0.08012950420379639f),
    float2(-0.7662134766578674f, -0.12276794761419296f), float2(-0.8538793921470642f, -0.16274957358837128f), float2(-0.9117920994758606f, -0.17000840604305267f), float2(-0.9110119342803955f, -0.11188185214996338f),
    float2(-0.859396755695343f, -0.01904923841357231f), float2(-0.7896825075149536f, 0.057050470262765884f), float2(-0.7279400825500488f, 0.08881360292434692f), float2(-0.695996105670929f, 0.08635710924863815f),
    float2(-0.7027879953384399f, 0.06841433048248291f), float2(-0.7479283809661865f, 0.05086427927017212f), float2(-0.8247602581977844f, 0.047468528151512146f), float2(-0.5226686000823975f, 0.024027638137340546f),
    float2(-0.5479670166969299f, 0.013953359797596931f), float2(-0.5735970139503479f, 0.001380408531986177f), float2(-0.6044908165931702f, -0.018241675570607185f), float2(-0.6510621905326843f, -0.05115305632352829f),
    float2(-0.7322617769241333f, -0.10279981791973114f), float2(-0.8528324365615845f, -0.17216530442237854f), float2(-0.9959789514541626f, -0.2452627569437027f), float2(-1.1061698198318481f, -0.288700670003891f),
    float2(-1.0793787240982056f, -0.2480180710554123f), float2(-0.9478269815444946f, -0.14564135670661926f), float2(-0.8100275993347168f, -0.04529706761240959f), float2(-0.7057830691337585f, 0.02239561639726162f),
    float2(-0.6494288444519043f, 0.05727170780301094f), float2(-0.6431583762168884f, 0.0690319612622261f), float2(-0.6816062927246094f, 0.06511000543832779f), float2(-0.7491915225982666f, 0.05247362703084946f),
    float2(-0.5693651437759399f, 0.07444674521684647f), float2(-0.48428285121917725f, 0.14314645528793335f), float2(-0.5524587035179138f, 0.21295376121997833f), float2(-0.6595813632011414f, 0.2584308981895447f),
    float2(-0.7061583995819092f, 0.27847495675086975f), float2(-0.6780518293380737f, 0.25803062319755554f), float2(-0.511593222618103f, 0.19875650107860565f), float2(-0.3680459260940552f, 0.14920252561569214f),
    float2(-0.25006332993507385f, 0.11292622983455658f), float2(-0.1934821903705597f, 0.0782848596572876f), float2(-0.19404897093772888f, 0.06131153553724289f), float2(-0.23495838046073914f, 0.04921935871243477f),
    float2(-0.2870078980922699f, 0.04166652634739876f), float2(-0.3590819537639618f, 0.03577832505106926f), float2(-0.4750364422798157f, 0.03141961246728897f), float2(-0.6022045016288757f, 0.0219115037471056f),
    float2(-0.6785598993301392f, 0.012795768678188324f), float2(-0.5336129069328308f, 0.08087585866451263f), float2(-1.0745279788970947f, 0.1727491021156311f), float2(-0.7866423726081848f, 0.15039068460464478f),
    float2(-0.6430773735046387f, 0.08128376305103302f), float2(-0.6557840704917908f, 0.08112119138240814f), float2(-0.5931225419044495f, 0.04072628915309906f), float2(-0.5250958800315857f, 0.03591606393456459f),
    float2(-0.4797331392765045f, 0.04831625893712044f), float2(-0.4163617193698883f, 0.057003140449523926f), float2(-0.4160780906677246f, 0.055137597024440765f), float2(-0.46712571382522583f, 0.06305242329835892f),
    float2(-0.5356691479682922f, 0.0842282846570015f), float2(-0.533819317817688f, 0.07385639101266861f), float2(-0.5206504464149475f, 0.04045306146144867f), float2(-0.589239239692688f, 0.030417349189519882f),
    float2(-0.6747642755508423f, 0.022049766033887863f), float2(-0.6587885618209839f, 0.004038712475448847f), float2(-0.8822844624519348f, 0.054937515407800674f), float2(-0.9087492823600769f, 0.08148527890443802f),
    float2(-1.0893887281417847f, 0.2472989410161972f), float2(-0.8295403718948364f, 0.1586296409368515f), float2(-0.77080899477005f, 0.08683700859546661f), float2(-0.7686759233474731f, 0.08399356156587601f),
    float2(-0.717229425907135f, 0.09517232328653336f), float2(-0.6674979329109192f, 0.08989030122756958f), float2(-0.6247601509094238f, 0.09065068513154984f), float2(-0.5773141980171204f, 0.08324550092220306f),
    float2(-0.5819944739341736f, 0.07036035507917404f), float2(-0.6399620771408081f, 0.07726086676120758f), float2(-0.6628196239471436f, 0.06451325863599777f), float2(-0.6566174626350403f, 0.03938239440321922f),
    float2(-0.738054096698761f, 0.027106966823339462f), float2(-0.862870991230011f, 0.02266383171081543f), float2(-0.8681102991104126f, 0.009686117060482502f), float2(-0.8620731234550476f, 0.06916841119527817f),
    float2(-0.7670245170593262f, 0.006012756377458572f), float2(-0.8505218029022217f, 0.04293622449040413f), float2(-0.9604756236076355f, 0.2165525257587433f), float2(-0.879776656627655f, 0.2906011641025543f),
    float2(-0.7973896265029907f, 0.23274220526218414f), float2(-0.7831969261169434f, 0.21341150999069214f), float2(-0.7413257360458374f, 0.1919323354959488f), float2(-0.7042739987373352f, 0.164305180311203f),
    float2(-0.6636478900909424f, 0.13310246169567108f), float2(-0.634104311466217f, 0.0999545231461525f), float2(-0.5937978029251099f, 0.05946296826004982f), float2(-0.5979262590408325f, 0.014066841453313828f),
    float2(-0.6253890991210938f, -0.020813943818211555f), float2(-0.7022696733474731f, -0.07060092687606812f), float2(-0.8524876832962036f, -0.11989578604698181f), float2(-0.9888028502464294f, -0.13848833739757538f),
    float2(-0.7576777338981628f, 0.08578115701675415f), float2(-0.7353358268737793f, 0.024176284670829773f), float2(-0.7525308728218079f, 0.037892043590545654f), float2(-0.7515416741371155f, 0.0480450801551342f),
    float2(-0.7828702926635742f, 0.0758625939488411f), float2(-0.7544145584106445f, 0.21132051944732666f), float2(-0.7357084155082703f, 0.2665598690509796f), float2(-0.7489708065986633f, 0.2304469645023346f),
    float2(-0.7331463694572449f, 0.19385340809822083f), float2(-0.7001338601112366f, 0.15348899364471436f), float2(-0.6597709655761719f, 0.10673009604215622f), float2(-0.6323895454406738f, 0.040438659489154816f),
    float2(-0.6135919690132141f, -0.025154605507850647f), float2(-0.6276825070381165f, -0.08638771623373032f), float2(-0.6889814734458923f, -0.17859725654125214f), float2(-0.8178951144218445f, -0.2548065483570099f),
    float2(-0.9201080203056335f, -0.24744045734405518f), float2(-0.6621997952461243f, 0.09121666848659515f), float2(-0.6677258610725403f, 0.04100840166211128f), float2(-0.6867687702178955f, 0.052108198404312134f),
    float2(-0.7250022292137146f, 0.1340569257736206f), float2(-0.6341622471809387f, 0.015463273040950298f), float2(-0.6697736978530884f, -0.11639218777418137f), float2(-0.6563884019851685f, 0.019783558323979378f),
    float2(-0.631536602973938f, 0.04502364993095398f), float2(-0.6529498100280762f, -0.005508437752723694f), float2(-0.6638271808624268f, -0.01069488376379013f), float2(-0.647118091583252f, 0.013528047129511833f),
    float2(-0.6201730966567993f, 0.01211860403418541f), float2(-0.6194450855255127f, -0.011569397523999214f), float2(-0.6197881102561951f, -0.07266601175069809f), float2(-0.662795901298523f, -0.21551436185836792f),
    float2(-0.7811384797096252f, -0.39332523941993713f), float2(-0.8969089388847351f, -0.45198383927345276f), float2(-0.5907689929008484f, 0.07717323303222656f), float2(-0.6030810475349426f, 0.040473174303770065f),
    float2(-0.6156970858573914f, 0.03144270181655884f), float2(-0.6356393098831177f, 0.06591822952032089f), float2(-0.6490300297737122f, 0.06654080748558044f), float2(-0.6499094367027283f, -0.0217842236161232f),
    float2(-0.6153985261917114f, -0.004444224294275045f), float2(-0.5788241028785706f, 0.01947624608874321f), float2(-0.5814533233642578f, 0.03305436298251152f), float2(-0.5939161777496338f, 0.004762930795550346f),
    float2(-0.6083803176879883f, 0.0016490346752107143f), float2(-0.5750017762184143f, 0.03135167434811592f), float2(-0.5892322659492493f, 0.028033100068569183f), float2(-0.6069703698158264f, -0.005799558013677597f),
    float2(-0.6487736105918884f, -0.038813959807157516f), float2(-0.7609074711799622f, -0.23017044365406036f), float2(-0.8762583136558533f, -0.5597270727157593f), float2(-0.5445050001144409f, 0.05901704356074333f),
    float2(-0.5586271286010742f, 0.031972430646419525f), float2(-0.5758770704269409f, 0.012090959586203098f), float2(-0.6019939184188843f, 0.007641161326318979f), float2(-0.6277538537979126f, 0.012773816473782063f),
    float2(-0.6100382804870605f, 0.007330975029617548f), float2(-0.5589786171913147f, 0.029328269883990288f), float2(-0.5508790612220764f, 0.0451933853328228f), float2(-0.5515088438987732f, 0.04115665331482887f),
    float2(-0.5542675256729126f, 0.027655720710754395f), float2(-0.5762913823127747f, -0.01051720604300499f), float2(-0.5927645564079285f, -0.015118341892957687f), float2(-0.5777170658111572f, 0.014544212259352207f),
    float2(-0.587776243686676f, 0.02113148383796215f), float2(-0.632881760597229f, 0.031738024204969406f), float2(-0.7300596237182617f, 0.04895448312163353f), float2(-0.8177467584609985f, -0.13124223053455353f),
    float2(-0.5181817412376404f, 0.04109268635511398f), float2(-0.5333846211433411f, 0.022209463641047478f), float2(-0.5535533428192139f, 0.00341998809017241f), float2(-0.5809194445610046f, -0.012865492142736912f),
    float2(-0.6041281819343567f, -0.019631491973996162f), float2(-0.5961416959762573f, -0.015530472621321678f), float2(-0.5603659152984619f, -0.003864235943183303f), float2(-0.5516505837440491f, -0.004183340352028608f),
    float2(-0.5588564872741699f, -0.006357425358146429f), float2(-0.5620905756950378f, 0.002470005303621292f), float2(-0.5650614500045776f, -0.001624678960070014f), float2(-0.5722405314445496f, -0.01715860888361931f),
    float2(-0.5937342643737793f, -0.02168092504143715f), float2(-0.6065130233764648f, -0.010125573724508286f), float2(-0.6337218880653381f, -0.003451332449913025f), float2(-0.722756564617157f, 0.019969459623098373f),
    float2(-0.7579964399337769f, 0.05303942784667015f), float2(-0.5047698020935059f, 0.025435784831643105f), float2(-0.5193418264389038f, 0.013581298291683197f), float2(-0.5385961532592773f, 0.0008112601935863495f),
    float2(-0.5636295080184937f, -0.012593088671565056f), float2(-0.5880421996116638f, -0.023974576964974403f), float2(-0.5976267457008362f, -0.03133470192551613f), float2(-0.5983901619911194f, -0.05235881730914116f),
    float2(-0.5923010110855103f, -0.07609304040670395f), float2(-0.5987697839736938f, -0.08549439162015915f), float2(-0.6023899912834167f, -0.02722117304801941f), float2(-0.605396568775177f, 0.0009096368448808789f),
    float2(-0.6175937056541443f, -0.019708123058080673f), float2(-0.6389365196228027f, -0.025429287925362587f), float2(-0.6415486335754395f, -0.009289388544857502f), float2(-0.6600515246391296f, -0.0012688204878941178f),
    float2(-0.7249538898468018f, -0.003534958465024829f), float2(-0.7952890396118164f, 0.02817169390618801f), float2(-0.4988272786140442f, 0.013878598809242249f), float2(-0.5114776492118835f, 0.0069394782185554504f),
    float2(-0.5282145738601685f, -0.0009175104205496609f), float2(-0.5505231618881226f, -0.010031628422439098f), float2(-0.5772157907485962f, -0.02174934558570385f), float2(-0.6024199724197388f, -0.03648274019360542f),
    float2(-0.6206831336021423f, -0.06197754293680191f), float2(-0.6264046430587769f, -0.08166927099227905f), float2(-0.6319223642349243f, -0.07796351611614227f), float2(-0.63673335313797f, -0.025788618251681328f),
    float2(-0.6498609185218811f, 0.014644809998571873f), float2(-0.6690829396247864f, 0.007238550111651421f), float2(-0.6832138895988464f, -0.01870446279644966f), float2(-0.6811767816543579f, -0.0012427964247763157f),
    float2(-0.6948031783103943f, 0.023084377869963646f), float2(-0.7305387854576111f, 0.027460090816020966f), float2(-0.7609699964523315f, 0.03461659699678421f), float2(-0.4964001178741455f, 0.007155272178351879f),
    float2(-0.507244884967804f, 0.002730195177718997f), float2(-0.5210477113723755f, -0.0027370292227715254f), float2(-0.5408017635345459f, -0.01054284069687128f), float2(-0.5683605074882507f, -0.022225717082619667f),
    float2(-0.6004781126976013f, -0.037409860640764236f), float2(-0.6239413619041443f, -0.05263622850179672f), float2(-0.6352789402008057f, -0.05470450967550278f), float2(-0.6446422934532166f, -0.033365584909915924f),
    float2(-0.6529512405395508f, 0.007850407622754574f), float2(-0.667428731918335f, 0.04758160188794136f), float2(-0.6888192296028137f, 0.0515599399805069f), float2(-0.7053499221801758f, 0.019694019109010696f),
    float2(-0.7115827202796936f, -1.674016675679013e-05f), float2(-0.7246540188789368f, 0.002601104788482189f), float2(-0.7551947236061096f, 0.010437080636620522f), float2(-0.7727887630462646f, 0.04498429596424103f),
    float2(-0.49518483877182007f, 0.005057392176240683f), float2(-0.5056124925613403f, 0.001015826710499823f), float2(-0.5181733965873718f, -0.004283570684492588f), float2(-0.5361081957817078f, -0.012613615021109581f),
    float2(-0.5613953471183777f, -0.024949360638856888f), float2(-0.5907787084579468f, -0.03908849135041237f), float2(-0.6158873438835144f, -0.047783080488443375f), float2(-0.6338657736778259f, -0.04084991663694382f),
    float2(-0.6488204002380371f, -0.013662216253578663f), float2(-0.6635515093803406f, 0.028725583106279373f), float2(-0.6801354289054871f, 0.07115840911865234f), float2(-0.6989592909812927f, 0.0850674957036972f),
    float2(-0.7166065573692322f, 0.05898398533463478f), float2(-0.7289107441902161f, 0.024272507056593895f), float2(-0.7443795204162598f, -0.0031535206362605095f), float2(-0.7839953899383545f, -0.01499745063483715f),
    float2(-0.8048721551895142f, 0.01856902427971363f), float2(-0.49428144097328186f, 0.0063574183732271194f), float2(-0.5058709383010864f, 0.0016215442446991801f), float2(-0.5189840793609619f, -0.004534314386546612f),
    float2(-0.5362662672996521f, -0.01403158251196146f), float2(-0.5599555969238281f, -0.027820898219943047f), float2(-0.5892819762229919f, -0.04386910796165466f), float2(-0.619202196598053f, -0.0562843456864357f),
    float2(-0.6448279619216919f, -0.05575096234679222f), float2(-0.6657128930091858f, -0.03310789912939072f), float2(-0.6845417022705078f, 0.012127835303544998f), float2(-0.7005569934844971f, 0.061410222202539444f),
    float2(-0.7111552953720093f, 0.08633837103843689f), float2(-0.7202669382095337f, 0.07448782026767731f), float2(-0.7311628460884094f, 0.041101448237895966f), float2(-0.7468221187591553f, 0.004726413171738386f),
    float2(-0.7875725626945496f, -0.014830142259597778f), float2(-0.8494730591773987f, -0.002049605594947934f), float2(-0.49360600113868713f, 0.009673433378338814f), float2(-0.5075997114181519f, 0.004179311916232109f),
    float2(-0.5226648449897766f, -0.002874070778489113f), float2(-0.5408596396446228f, -0.013786816969513893f), float2(-0.5659819841384888f, -0.03046548366546631f), float2(-0.6007235646247864f, -0.05305873975157738f),
    float2(-0.6436330676078796f, -0.07861649245023727f), float2(-0.6877037286758423f, -0.09913501888513565f), float2(-0.7228352427482605f, -0.09890219569206238f), float2(-0.7450299263000488f, -0.05925152823328972f),
    float2(-0.7487403154373169f, 0.003612098516896367f), float2(-0.7348530888557434f, 0.05013510212302208f), float2(-0.7178998589515686f, 0.057977981865406036f), float2(-0.711828351020813f, 0.038664136081933975f),
    float2(-0.7275025248527527f, 0.008872764185070992f), float2(-0.7754181027412415f, -0.008669055067002773f), float2(-0.8578754663467407f, -0.008830082602798939f), float2(-0.4931953549385071f, 0.0139631861820817f),
    float2(-0.510610044002533f, 0.008053237572312355f), float2(-0.5288600325584412f, 0.00031616888009011745f), float2(-0.549410879611969f, -0.012318856082856655f), float2(-0.5776695013046265f, -0.033506229519844055f),
    float2(-0.6223223209381104f, -0.06607997417449951f), float2(-0.6874366998672485f, -0.10994559526443481f), float2(-0.766765832901001f, -0.15874381363391876f), float2(-0.8388634920120239f, -0.19360485672950745f),
    float2(-0.8726025223731995f, -0.17584912478923798f), float2(-0.839312732219696f, -0.09845508635044098f), float2(-0.7756739258766174f, -0.024565597996115685f), float2(-0.7136030197143555f, 0.012821578420698643f),
    float2(-0.6788889765739441f, 0.020046303048729897f), float2(-0.6828977465629578f, 0.009683137759566307f), float2(-0.7337932586669922f, -0.0035213064402341843f), float2(-0.8271467089653015f, -0.009273126721382141f),
    float2(-0.4928623139858246f, 0.018575772643089294f), float2(-0.5144796967506409f, 0.012499677017331123f), float2(-0.5374242663383484f, 0.004186907783150673f), float2(-0.5617266893386841f, -0.010427647270262241f),
    float2(-0.5924410820007324f, -0.03700900822877884f), float2(-0.6484031677246094f, -0.08115936815738678f), float2(-0.7410761713981628f, -0.14462675154209137f), float2(-0.8674236536026001f, -0.22043655812740326f),
    float2(-0.9967477917671204f, -0.28612765669822693f), float2(-1.0521302223205566f, -0.29632413387298584f), float2(-0.9581557512283325f, -0.21785834431648254f), float2(-0.8253763318061829f, -0.11885911971330643f),
    float2(-0.7121997475624084f, -0.04458446055650711f), float2(-0.6430037021636963f, -0.0022326952312141657f), float2(-0.6293414235115051f, 0.011986467987298965f), float2(-0.6778585314750671f, 0.0041624680161476135f),
    float2(-0.7813051342964172f, -0.0164859090000391f), float2(-0.5412611961364746f, 0.08500903099775314f), float2(-0.41540631651878357f, 0.1377464383840561f), float2(-0.5569669604301453f, 0.3018695116043091f),
    float2(-0.5577534437179565f, 0.2571854293346405f), float2(-0.6358060836791992f, 0.2743006944656372f), float2(-0.6524521112442017f, 0.27299898862838745f), float2(-0.5483661890029907f, 0.2212727963924408f),
    float2(-0.399495393037796f, 0.1641678661108017f), float2(-0.4071800112724304f, 0.15251480042934418f), float2(-0.3054924011230469f, 0.11319263279438019f), float2(-0.23498184978961945f, 0.0839686244726181f),
    float2(-0.25062334537506104f, 0.06724344938993454f), float2(-0.3046139180660248f, 0.057092078030109406f), float2(-0.3770754635334015f, 0.04847829416394234f), float2(-0.4753043055534363f, 0.03767763450741768f),
    float2(-0.5895444750785828f, 0.02641960233449936f), float2(-0.6685807108879089f, 0.013783370144665241f), float2(-0.4212251305580139f, 0.0811653658747673f), float2(-0.6597961783409119f, 0.08783269673585892f),
    float2(-0.5270498991012573f, 0.0624748058617115f), float2(-0.5358552932739258f, 0.027512578293681145f), float2(-0.5091444849967957f, 0.043987937271595f), float2(-0.5011113286018372f, 0.039327435195446014f),
    float2(-0.49114662408828735f, 0.03068706952035427f), float2(-0.42941784858703613f, 0.011465239338576794f), float2(-0.3895508944988251f, 0.01866835169494152f), float2(-0.3693498373031616f, 0.031925566494464874f),
    float2(-0.393119752407074f, 0.03760259971022606f), float2(-0.48749876022338867f, 0.061093516647815704f), float2(-0.5120440721511841f, 0.05506221204996109f), float2(-0.5075387358665466f, 0.027751920744776726f),
    float2(-0.5528197288513184f, 0.01485908031463623f), float2(-0.6245529651641846f, 0.013312053866684437f), float2(-0.6644445657730103f, 0.016554508358240128f), float2(-0.6939868330955505f, 0.07111642509698868f),
    float2(-0.8289919495582581f, 0.06611873209476471f), float2(-0.8985764384269714f, 0.19840028882026672f), float2(-0.7037635445594788f, 0.1271488517522812f), float2(-0.6628317832946777f, 0.08980706334114075f),
    float2(-0.6752796769142151f, 0.09259917587041855f), float2(-0.6454542875289917f, 0.07311331480741501f), float2(-0.6066741943359375f, 0.02826256863772869f), float2(-0.5743788480758667f, 0.03573077172040939f),
    float2(-0.5355132222175598f, 0.06440950930118561f), float2(-0.5406593084335327f, 0.05591036006808281f), float2(-0.6124008297920227f, 0.06457054615020752f), float2(-0.6350196599960327f, 0.046976588666439056f),
    float2(-0.6249487400054932f, 0.017077026888728142f), float2(-0.6683576107025146f, -0.0022245459258556366f), float2(-0.775722324848175f, 0.006009077653288841f), float2(-0.8690807223320007f, 0.05303876847028732f),
    float2(-0.8085043430328369f, 0.07942261546850204f), float2(-0.7465576529502869f, 0.015880895778536797f), float2(-0.7957999110221863f, 0.07727445662021637f), float2(-0.91323322057724f, 0.20920860767364502f),
    float2(-0.7840093970298767f, 0.17767392098903656f), float2(-0.6883789896965027f, 0.1030610054731369f), float2(-0.724724531173706f, 0.1038631722331047f), float2(-0.6974799633026123f, 0.10196243971586227f),
    float2(-0.6540522575378418f, 0.11243845522403717f), float2(-0.6255334615707397f, 0.10469819605350494f), float2(-0.6296585202217102f, 0.06352290511131287f), float2(-0.62432861328125f, 0.037828706204891205f),
    float2(-0.622856080532074f, 0.015985535457730293f), float2(-0.6398663520812988f, -0.01294037140905857f), float2(-0.7027775049209595f, -0.05691966786980629f), float2(-0.8565747737884521f, -0.09956052154302597f),
    float2(-1.0326635837554932f, -0.10674834996461868f), float2(-0.7852941751480103f, 0.0767679288983345f), float2(-0.7577652335166931f, 0.00728874746710062f), float2(-0.7240313291549683f, 0.017727026715874672f),
    float2(-0.769122838973999f, 0.060635462403297424f), float2(-0.9085890054702759f, 0.221859410405159f), float2(-0.7690793871879578f, 0.23989923298358917f), float2(-0.7200127840042114f, 0.22235679626464844f),
    float2(-0.7197183966636658f, 0.16450287401676178f), float2(-0.6994285583496094f, 0.1552143394947052f), float2(-0.6734539270401001f, 0.12159650027751923f), float2(-0.6638029217720032f, 0.0663696900010109f),
    float2(-0.6367093324661255f, 0.031066594645380974f), float2(-0.6285350322723389f, -0.017769277095794678f), float2(-0.6358540058135986f, -0.06747696548700333f), float2(-0.6989205479621887f, -0.1435970515012741f),
    float2(-0.8382743000984192f, -0.22779132425785065f), float2(-0.9619055390357971f, -0.25412309169769287f), float2(-0.6887900829315186f, 0.09282345324754715f), float2(-0.6893258690834045f, 0.026990579441189766f),
    float2(-0.6878021359443665f, 0.017702657729387283f), float2(-0.6886315941810608f, 0.08071484416723251f), float2(-0.6388817429542542f, 0.07612268626689911f), float2(-0.667543351650238f, 0.08056357502937317f),
    float2(-0.6890535950660706f, 0.19928626716136932f), float2(-0.6778611540794373f, 0.2264433652162552f), float2(-0.664203405380249f, 0.13150595128536224f), float2(-0.6655104160308838f, 0.0995049849152565f),
    float2(-0.6518238186836243f, 0.04973220080137253f), float2(-0.626208484172821f, -0.024380672723054886f), float2(-0.6285186409950256f, -0.06263099610805511f), float2(-0.6272680163383484f, -0.1180100217461586f),
    float2(-0.6710516810417175f, -0.24382540583610535f), float2(-0.781013548374176f, -0.36626848578453064f), float2(-0.8506031632423401f, -0.34951913356781006f), float2(-0.6140648126602173f, 0.0934213325381279f),
    float2(-0.6215996146202087f, 0.0372985303401947f), float2(-0.6309351921081543f, 0.0167576614767313f), float2(-0.6381335854530334f, 0.06275411695241928f), float2(-0.628951907157898f, 0.13831493258476257f),
    float2(-0.5917759537696838f, 0.020518960431218147f), float2(-0.6188777685165405f, -0.14905647933483124f), float2(-0.610682487487793f, 0.020611966028809547f), float2(-0.5775985717773438f, 0.07039622217416763f),
    float2(-0.5942561030387878f, 0.023201605305075645f), float2(-0.6209115982055664f, 0.011470125056803226f), float2(-0.6210078597068787f, -0.006796158384531736f), float2(-0.6091447472572327f, -0.037215057760477066f),
    float2(-0.6132885813713074f, -0.09241411834955215f), float2(-0.638137698173523f, -0.22983382642269135f), float2(-0.7324414849281311f, -0.46030211448669434f), float2(-0.8370473384857178f, -0.6119780540466309f),
    float2(-0.5665899515151978f, 0.07764881104230881f), float2(-0.5780439972877502f, 0.034892741590738297f), float2(-0.5929828882217407f, 0.010502632707357407f), float2(-0.6096717119216919f, 0.021637801080942154f),
    float2(-0.6234177350997925f, 0.05940870940685272f), float2(-0.6191134452819824f, 0.05066836252808571f), float2(-0.5956149101257324f, -0.02433551475405693f), float2(-0.5895463824272156f, -0.06645945459604263f),
    float2(-0.5588347911834717f, -0.0044218869879841805f), float2(-0.5591440796852112f, 0.02172991633415222f), float2(-0.5756663680076599f, 0.002388407476246357f), float2(-0.6061443090438843f, -0.015794817358255386f),
    float2(-0.5932040810585022f, 0.019221356138586998f), float2(-0.6006235480308533f, 0.01347429770976305f), float2(-0.6335871815681458f, -0.023902665823698044f), float2(-0.7281264662742615f, -0.14727751910686493f),
    float2(-0.8423374891281128f, -0.46884793043136597f), float2(-0.5352567434310913f, 0.059163108468055725f), float2(-0.5502654314041138f, 0.029530644416809082f), float2(-0.568795919418335f, 0.0066043115220963955f),
    float2(-0.5909526944160461f, -0.002743373392149806f), float2(-0.609628438949585f, 0.005226201843470335f), float2(-0.6037204265594482f, 0.02887430414557457f), float2(-0.5600818395614624f, 0.05084500461816788f),
    float2(-0.5528903603553772f, 0.017070312052965164f), float2(-0.5786516070365906f, -0.024153374135494232f), float2(-0.5824507474899292f, -0.008460726588964462f), float2(-0.58433598279953f, -0.008837721310555935f),
    float2(-0.579102635383606f, -0.0068641528487205505f), float2(-0.6073187589645386f, -0.004149544518440962f), float2(-0.6209458112716675f, 0.013443105854094028f), float2(-0.6338319182395935f, 0.006374451331794262f),
    float2(-0.7279360294342041f, 0.011729748919606209f), float2(-0.8120301961898804f, -0.020475292578339577f), float2(-0.5159177184104919f, 0.0423436313867569f), float2(-0.5317193865776062f, 0.02292950637638569f),
    float2(-0.5504223108291626f, 0.005136177875101566f), float2(-0.5729644298553467f, -0.008838891051709652f), float2(-0.5940669775009155f, -0.0161857008934021f), float2(-0.5987996459007263f, -0.010445131920278072f),
    float2(-0.583611011505127f, -0.0038079628720879555f), float2(-0.5715839266777039f, -0.01609799824655056f), float2(-0.5857563614845276f, -0.05351623520255089f), float2(-0.5926421284675598f, -0.018687238916754723f),
    float2(-0.6016440987586975f, -0.004030030686408281f), float2(-0.6133361458778381f, -0.015803512185811996f), float2(-0.6364184617996216f, -0.015388932079076767f), float2(-0.6500692963600159f, -0.011396829038858414f),
    float2(-0.6640921235084534f, -0.012185665778815746f), float2(-0.736862301826477f, -0.02883169986307621f), float2(-0.8135940432548523f, 0.014834431931376457f), float2(-0.5050668716430664f, 0.02896261215209961f),
    float2(-0.5192508101463318f, 0.01660834066569805f), float2(-0.5357787013053894f, 0.004231700208038092f), float2(-0.5567615032196045f, -0.007830392569303513f), float2(-0.5810578465461731f, -0.020327480509877205f),
    float2(-0.6026886105537415f, -0.03330039605498314f), float2(-0.6142714023590088f, -0.051780976355075836f), float2(-0.6136108636856079f, -0.06647737324237823f), float2(-0.6138028502464294f, -0.06836474686861038f),
    float2(-0.6194161772727966f, -0.03640857711434364f), float2(-0.6325979828834534f, -0.013012900948524475f), float2(-0.6504743099212646f, -0.021781060844659805f), float2(-0.6702393889427185f, -0.037369389086961746f),
    float2(-0.6753906607627869f, -0.0292207021266222f), float2(-0.6920850872993469f, -0.005741938017308712f), float2(-0.734304666519165f, -0.015078668482601643f), float2(-0.7746269702911377f, 0.017679942771792412f),
    float2(-0.49896517395973206f, 0.01979171670973301f), float2(-0.5100715160369873f, 0.011954344809055328f), float2(-0.5235929489135742f, 0.0031577826011925936f), float2(-0.5428870916366577f, -0.007833976298570633f),
    float2(-0.5697680711746216f, -0.02201632410287857f), float2(-0.6014308333396912f, -0.04042496159672737f), float2(-0.6227580904960632f, -0.06026928871870041f), float2(-0.6298819780349731f, -0.06951022893190384f),
    float2(-0.6309349536895752f, -0.05112604424357414f), float2(-0.6349461078643799f, -0.01697029545903206f), float2(-0.6486234068870544f, 0.007718016859143972f), float2(-0.6726963520050049f, -0.0013549408176913857f),
    float2(-0.6924649477005005f, -0.032517287880182266f), float2(-0.703313946723938f, -0.04339873418211937f), float2(-0.7211934328079224f, -0.01682651974260807f), float2(-0.7518153786659241f, -0.005034990143030882f),
    float2(-0.76961350440979f, 0.019646750763058662f), float2(-0.4948841631412506f, 0.01451534777879715f), float2(-0.5037406086921692f, 0.009075089357793331f), float2(-0.5151764154434204f, 0.0020986474119126797f),
    float2(-0.5326780080795288f, -0.0084947245195508f), float2(-0.558040976524353f, -0.023921940475702286f), float2(-0.5879565477371216f, -0.04307064041495323f), float2(-0.6124560236930847f, -0.05960541218519211f),
    float2(-0.6264363527297974f, -0.06321222335100174f), float2(-0.6336512565612793f, -0.045162998139858246f), float2(-0.6402797698974609f, -0.008996323682367802f), float2(-0.6534770131111145f, 0.02226492576301098f),
    float2(-0.6787089705467224f, 0.019407568499445915f), float2(-0.7057275176048279f, -0.011077472940087318f), float2(-0.7184399962425232f, -0.03417966142296791f), float2(-0.7332522869110107f, -0.04140101373195648f),
    float2(-0.7763302326202393f, -0.047594595700502396f), float2(-0.7933257818222046f, 0.0023848512209951878f), float2(-0.49142196774482727f, 0.012179316021502018f), float2(-0.49983474612236023f, 0.007788699585944414f),
    float2(-0.5105700492858887f, 0.001640317845158279f), float2(-0.5268816947937012f, -0.008661795407533646f), float2(-0.5504295229911804f, -0.024566885083913803f), float2(-0.5785719752311707f, -0.0446883887052536f),
    float2(-0.606107771396637f, -0.06387418508529663f), float2(-0.6277453303337097f, -0.07458089292049408f), float2(-0.6420754194259644f, -0.06811760365962982f), float2(-0.653812825679779f, -0.036950211971998215f),
    float2(-0.6676582098007202f, 0.003664936637505889f), float2(-0.6854883432388306f, 0.017544668167829514f), float2(-0.7058591842651367f, 0.001197866746224463f), float2(-0.717518150806427f, -0.024581067264080048f),
    float2(-0.7280774712562561f, -0.04805067554116249f), float2(-0.7760254740715027f, -0.06072942167520523f), float2(-0.8447073101997375f, -0.04539522901177406f), float2(-0.4880618751049042f, 0.011748316697776318f),
    float2(-0.49758386611938477f, 0.007925509475171566f), float2(-0.5087852478027344f, 0.002335652709007263f), float2(-0.524493932723999f, -0.007609534077346325f), float2(-0.5475475788116455f, -0.024102214723825455f),
    float2(-0.5784534811973572f, -0.04758363962173462f), float2(-0.6150491833686829f, -0.07605331391096115f), float2(-0.6520926356315613f, -0.10478387773036957f), float2(-0.6831849217414856f, -0.12385956943035126f),
    float2(-0.7068982124328613f, -0.11251827329397202f), float2(-0.7195892333984375f, -0.06661184877157211f), float2(-0.7149935364723206f, -0.02496345527470112f), float2(-0.7029140591621399f, -0.013413994573056698f),
    float2(-0.6955496072769165f, -0.02485463209450245f), float2(-0.7078693509101868f, -0.045980844646692276f), float2(-0.7570887207984924f, -0.058507319539785385f), float2(-0.8436876535415649f, -0.05575736612081528f),
    float2(-0.48461222648620605f, 0.012366103939712048f), float2(-0.4963328540325165f, 0.009128086268901825f), float2(-0.5090771317481995f, 0.0041322303004562855f), float2(-0.5250177979469299f, -0.005583588033914566f),
    float2(-0.5484299659729004f, -0.02349661849439144f), float2(-0.584844172000885f, -0.052636705338954926f), float2(-0.6367736458778381f, -0.09417854994535446f), float2(-0.701894998550415f, -0.14551705121994019f),
    float2(-0.7715743184089661f, -0.19629664719104767f), float2(-0.8262206315994263f, -0.21968111395835876f), float2(-0.8240086436271667f, -0.17348213493824005f), float2(-0.7742671966552734f, -0.10170059651136398f),
    float2(-0.7124048471450806f, -0.05419721081852913f), float2(-0.6709609031677246f, -0.03682814538478851f), float2(-0.6715601086616516f, -0.04199129715561867f), float2(-0.7242996096611023f, -0.05453488230705261f),
    float2(-0.8251100182533264f, -0.06132419779896736f), float2(-0.48104944825172424f, 0.013387397862970829f), float2(-0.49555152654647827f, 0.010835278779268265f), float2(-0.5107866525650024f, 0.006474709138274193f),
    float2(-0.5278381705284119f, -0.0031879195012152195f), float2(-0.551289439201355f, -0.02314078062772751f), float2(-0.5932260751724243f, -0.05905906483530998f), float2(-0.6635801196098328f, -0.11498874425888062f),
    float2(-0.7653805017471313f, -0.18936693668365479f), float2(-0.8861402273178101f, -0.2685633897781372f), float2(-0.9814746975898743f, -0.3188004195690155f), float2(-0.9578921794891357f, -0.28379324078559875f),
    float2(-0.84808349609375f, -0.19283722341060638f), float2(-0.7314879894256592f, -0.10724616050720215f), float2(-0.6496201753616333f, -0.05391133204102516f), float2(-0.629794716835022f, -0.036767955869436264f),
    float2(-0.6835534572601318f, -0.0454692468047142f), float2(-0.8077477216720581f, -0.0665731430053711f), float2(-0.47356685996055603f, 0.08469846099615097f), float2(-0.39839303493499756f, 0.1064487099647522f),
    float2(-0.41719770431518555f, 0.2614593207836151f), float2(-0.40213820338249207f, 0.23299236595630646f), float2(-0.4473530054092407f, 0.22659803926944733f), float2(-0.5564818978309631f, 0.2522384822368622f),
    float2(-0.5152146816253662f, 0.21967244148254395f), float2(-0.3829377293586731f, 0.1637047678232193f), float2(-0.36054205894470215f, 0.1474604457616806f), float2(-0.37093594670295715f, 0.1369437575340271f),
    float2(-0.3089556396007538f, 0.10965286940336227f), float2(-0.2669922709465027f, 0.08598355948925018f), float2(-0.2793768048286438f, 0.07279033213853836f), float2(-0.35617366433143616f, 0.06222002953290939f),
    float2(-0.4701182246208191f, 0.04642975330352783f), float2(-0.5769992470741272f, 0.03150638937950134f), float2(-0.6582927703857422f, 0.018901795148849487f), float2(-0.32671675086021423f, 0.08398985117673874f),
    float2(-0.43089473247528076f, 0.056175753474235535f), float2(-0.38103970885276794f, 0.0599081926047802f), float2(-0.40471789240837097f, -0.012463780120015144f), float2(-0.3892844617366791f, 0.007990686222910881f),
    float2(-0.42361772060394287f, 0.03514229506254196f), float2(-0.42991235852241516f, 0.037327900528907776f), float2(-0.37597543001174927f, 0.027382995933294296f), float2(-0.3374066948890686f, 0.007923614233732224f),
    float2(-0.3401542603969574f, 0.012135006487369537f), float2(-0.344814658164978f, 0.014860183000564575f), float2(-0.37462523579597473f, 0.018002435564994812f), float2(-0.41120025515556335f, 0.013461972586810589f),
    float2(-0.4496685862541199f, 0.006293958518654108f), float2(-0.5118007063865662f, 0.0030404399149119854f), float2(-0.5782478451728821f, 0.005607275292277336f), float2(-0.6245861053466797f, 0.01703985407948494f),
    float2(-0.5531900525093079f, 0.07140252739191055f), float2(-0.6299721598625183f, 0.058259833604097366f), float2(-0.7016795873641968f, 0.16832998394966125f), float2(-0.5694923996925354f, 0.09271803498268127f),
    float2(-0.5660313963890076f, 0.04076500982046127f), float2(-0.5645708441734314f, 0.07259248942136765f), float2(-0.542079508304596f, 0.0811757817864418f), float2(-0.5078108310699463f, 0.05920341983437538f),
    float2(-0.5000210404396057f, 0.01491459272801876f), float2(-0.4918128550052643f, 0.0164808239787817f), float2(-0.4801523685455322f, 0.020958786830306053f), float2(-0.49842333793640137f, 0.021460920572280884f),
    float2(-0.545176088809967f, 0.012026970274746418f), float2(-0.5728600025177002f, -0.006118945311754942f), float2(-0.6105586290359497f, -0.01882166787981987f), float2(-0.6716740727424622f, -0.009950054809451103f),
    float2(-0.7207907438278198f, 0.04154210537672043f), float2(-0.6838788390159607f, 0.10697869956493378f), float2(-0.6527920365333557f, 0.02910258248448372f), float2(-0.7329723834991455f, 0.06910308450460434f),
    float2(-0.7936215400695801f, 0.21463501453399658f), float2(-0.6782052516937256f, 0.15446752309799194f), float2(-0.6192076802253723f, 0.09739653021097183f), float2(-0.6476894617080688f, 0.13190852105617523f),
    float2(-0.6544148325920105f, 0.07311189919710159f), float2(-0.6423595547676086f, 0.04335573688149452f), float2(-0.6176038980484009f, 0.050269924104213715f), float2(-0.6102607250213623f, 0.04596912860870361f),
    float2(-0.6251106262207031f, 0.02881312556564808f), float2(-0.6470977067947388f, 0.021804893389344215f), float2(-0.661262571811676f, -0.0051040491089224815f), float2(-0.6881065964698792f, -0.048103928565979004f),
    float2(-0.7674248814582825f, -0.06705537438392639f), float2(-0.8629367351531982f, -0.03599092736840248f), float2(-0.7386144399642944f, 0.08711805939674377f), float2(-0.7181617021560669f, 0.0027393067721277475f),
    float2(-0.698914110660553f, 0.007257906254380941f), float2(-0.7326186299324036f, 0.08429781347513199f), float2(-0.868428647518158f, 0.2424628585577011f), float2(-0.7643676400184631f, 0.21747848391532898f),
    float2(-0.6183344721794128f, 0.12175928056240082f), float2(-0.6858251094818115f, 0.08737092465162277f), float2(-0.6712403297424316f, 0.10322347283363342f), float2(-0.6560604572296143f, 0.08026717603206635f),
    float2(-0.6586622595787048f, 0.0571802482008934f), float2(-0.6527853608131409f, 0.027407044544816017f), float2(-0.6427571177482605f, -0.028553055599331856f), float2(-0.6448376774787903f, -0.06701362878084183f),
    float2(-0.6927298307418823f, -0.12367021292448044f), float2(-0.7994745373725891f, -0.18826864659786224f), float2(-0.8691919445991516f, -0.18728916347026825f), float2(-0.6995494961738586f, 0.08828748017549515f),
    float2(-0.7034878730773926f, 0.015585892833769321f), float2(-0.6997108459472656f, -0.010462881065905094f), float2(-0.6458139419555664f, 0.021863188594579697f), float2(-0.6876102089881897f, 0.06913502514362335f),
    float2(-0.8264966607093811f, 0.23658545315265656f), float2(-0.680759847164154f, 0.209946408867836f), float2(-0.6596978902816772f, 0.1960274875164032f), float2(-0.6454716324806213f, 0.10645642131567001f),
    float2(-0.6468861103057861f, 0.06708546727895737f), float2(-0.649628221988678f, 0.03583497181534767f), float2(-0.6318700313568115f, 0.009217687882483006f), float2(-0.6190540194511414f, -0.05100582167506218f),
    float2(-0.622248113155365f, -0.08744999766349792f), float2(-0.6627323627471924f, -0.17890287935733795f), float2(-0.7606859803199768f, -0.2915155589580536f), float2(-0.8033202886581421f, -0.267923504114151f),
    float2(-0.6382784843444824f, 0.0960099846124649f), float2(-0.6436601877212524f, 0.030589574947953224f), float2(-0.6477425694465637f, -0.0058888839557766914f), float2(-0.6288400292396545f, 0.019423633813858032f),
    float2(-0.5806716084480286f, 0.10641016811132431f), float2(-0.5583335757255554f, 0.09735098481178284f), float2(-0.5957290530204773f, 0.05131150037050247f), float2(-0.6440972089767456f, 0.12204284220933914f),
    float2(-0.6373267769813538f, 0.11673948168754578f), float2(-0.6211091876029968f, 0.0367291234433651f), float2(-0.6073569655418396f, -0.005754518788307905f), float2(-0.6300556659698486f, -0.020569749176502228f),
    float2(-0.6209659576416016f, -0.09819117188453674f), float2(-0.6113872528076172f, -0.16022181510925293f), float2(-0.6276007294654846f, -0.27621927857398987f), float2(-0.724694550037384f, -0.47009244561195374f),
    float2(-0.8114755153656006f, -0.5005002617835999f), float2(-0.6006038784980774f, 0.09224584698677063f), float2(-0.6067683100700378f, 0.03648710250854492f), float2(-0.6185697317123413f, 0.001546006416901946f),
    float2(-0.6205610632896423f, 0.009660907089710236f), float2(-0.6011295318603516f, 0.06573248654603958f), float2(-0.5849266648292542f, 0.09848611801862717f), float2(-0.5452725291252136f, -0.02201450802385807f),
    float2(-0.5742923021316528f, -0.17632856965065002f), float2(-0.5972864627838135f, -0.09516285359859467f), float2(-0.5772786140441895f, -0.006938418373465538f), float2(-0.5887969136238098f, -0.032052282243967056f),
    float2(-0.6246488094329834f, -0.005783709231764078f), float2(-0.6347726583480835f, -0.004703477490693331f), float2(-0.6191061735153198f, -0.07987987995147705f), float2(-0.6306283473968506f, -0.22367742657661438f),
    float2(-0.703730046749115f, -0.4873785376548767f), float2(-0.7658215165138245f, -0.6561634540557861f), float2(-0.5747291445732117f, 0.07732758671045303f), float2(-0.5839548110961914f, 0.03507368639111519f),
    float2(-0.5973804593086243f, 0.004752339795231819f), float2(-0.6075538396835327f, -0.0021343750413507223f), float2(-0.608182966709137f, 0.01796957664191723f), float2(-0.5995664596557617f, 0.049524206668138504f),
    float2(-0.5832064151763916f, 0.01945195347070694f), float2(-0.5810639262199402f, -0.08850092440843582f), float2(-0.620290994644165f, -0.15216702222824097f), float2(-0.5803101658821106f, -0.07355359196662903f),
    float2(-0.5744429230690002f, -0.07712161540985107f), float2(-0.5931299924850464f, -0.07079844921827316f), float2(-0.6185760498046875f, -0.045907068997621536f), float2(-0.6312751173973083f, -0.033149950206279755f),
    float2(-0.6421900987625122f, -0.03964610397815704f), float2(-0.7059710621833801f, -0.11079677939414978f), float2(-0.7479878067970276f, -0.2834261655807495f), float2(-0.5523041486740112f, 0.05975130572915077f),
    float2(-0.56425541639328f, 0.030370213091373444f), float2(-0.5772991180419922f, 0.006069438997656107f), float2(-0.5908207297325134f, -0.008240152150392532f), float2(-0.6011260151863098f, -0.010430660098791122f),
    float2(-0.6002808809280396f, 0.0005504626897163689f), float2(-0.5870272517204285f, 0.0021931736264377832f), float2(-0.5685122013092041f, -0.018768612295389175f), float2(-0.5899650454521179f, -0.05510076507925987f),
    float2(-0.6051527857780457f, -0.054834190756082535f), float2(-0.6173425316810608f, -0.06193961948156357f), float2(-0.6208819150924683f, -0.07415454089641571f), float2(-0.628362238407135f, -0.051574207842350006f),
    float2(-0.6429699063301086f, -0.04112355038523674f), float2(-0.6563332676887512f, -0.03228188678622246f), float2(-0.7282693386077881f, -0.06595151126384735f), float2(-0.8302502632141113f, -0.06851658225059509f),
    float2(-0.5345618724822998f, 0.04445378854870796f), float2(-0.5460207462310791f, 0.024549491703510284f), float2(-0.5579707622528076f, 0.006330080796033144f), float2(-0.5724160075187683f, -0.008882320486009121f),
    float2(-0.588200569152832f, -0.020545048639178276f), float2(-0.6000954508781433f, -0.029143942520022392f), float2(-0.6023213863372803f, -0.04309466481208801f), float2(-0.5995299220085144f, -0.06943309307098389f),
    float2(-0.6042917370796204f, -0.06375229358673096f), float2(-0.6156145334243774f, -0.040763482451438904f), float2(-0.6353884339332581f, -0.04025639593601227f), float2(-0.6456465125083923f, -0.05248505622148514f),
    float2(-0.658844530582428f, -0.05392593517899513f), float2(-0.6682261228561401f, -0.048021916300058365f), float2(-0.6838563084602356f, -0.047482673078775406f), float2(-0.7355765104293823f, -0.07764226943254471f),
    float2(-0.8072335720062256f, -0.04264358431100845f), float2(-0.5201418995857239f, 0.03265605494379997f), float2(-0.5290301442146301f, 0.019481554627418518f), float2(-0.5395581722259521f, 0.00612105056643486f),
    float2(-0.5543792843818665f, -0.008013442158699036f), float2(-0.5743150115013123f, -0.023439286276698112f), float2(-0.5971313118934631f, -0.041755951941013336f), float2(-0.6134219765663147f, -0.06243032217025757f),
    float2(-0.6196326017379761f, -0.07730254530906677f), float2(-0.6232501268386841f, -0.06390289217233658f), float2(-0.628860592842102f, -0.03138747438788414f), float2(-0.6445282101631165f, -0.01876061037182808f),
    float2(-0.6665845513343811f, -0.03492853417992592f), float2(-0.6865857839584351f, -0.0702705830335617f), float2(-0.6973947286605835f, -0.07906026393175125f), float2(-0.7131706476211548f, -0.05242757126688957f),
    float2(-0.743838369846344f, -0.04407993704080582f), float2(-0.7629470229148865f, -0.019475463777780533f), float2(-0.5083678364753723f, 0.024135423824191093f), float2(-0.51523357629776f, 0.015469061210751534f),
    float2(-0.524631679058075f, 0.005567740183323622f), float2(-0.5393574237823486f, -0.007208208553493023f), float2(-0.560713529586792f, -0.024146832525730133f), float2(-0.5864917039871216f, -0.04510151594877243f),
    float2(-0.6085768342018127f, -0.0652800127863884f), float2(-0.6212864518165588f, -0.07596619427204132f), float2(-0.6268064975738525f, -0.06802685558795929f), float2(-0.6295897364616394f, -0.037213992327451706f),
    float2(-0.6399511098861694f, -0.012811957858502865f), float2(-0.6703206896781921f, -0.026867620646953583f), float2(-0.7101743817329407f, -0.06513232737779617f), float2(-0.7215917110443115f, -0.08876174688339233f),
    float2(-0.7285685539245605f, -0.09100881218910217f), float2(-0.7680691480636597f, -0.08685553818941116f), float2(-0.7796304225921631f, -0.013151075690984726f), float2(-0.4994818866252899f, 0.018228407949209213f),
    float2(-0.5053718090057373f, 0.012499513104557991f), float2(-0.5138934850692749f, 0.005165105685591698f), float2(-0.5282102227210999f, -0.005993641447275877f), float2(-0.5500056147575378f, -0.022684380412101746f),
    float2(-0.5768903493881226f, -0.04448385909199715f), float2(-0.6021883487701416f, -0.06668779999017715f), float2(-0.6211286187171936f, -0.08419803529977798f), float2(-0.6315725445747375f, -0.09125721454620361f),
    float2(-0.6380218267440796f, -0.07522743195295334f), float2(-0.6482762694358826f, -0.043636854737997055f), float2(-0.670866072177887f, -0.03333504870533943f), float2(-0.7057421803474426f, -0.05655315890908241f),
    float2(-0.7212417125701904f, -0.08548276871442795f), float2(-0.7206653952598572f, -0.10770062357187271f), float2(-0.7620018720626831f, -0.11140533536672592f), float2(-0.8257670998573303f, -0.06183142215013504f),
    float2(-0.49293166399002075f, 0.014153718948364258f), float2(-0.49863797426223755f, 0.010605812072753906f), float2(-0.506584644317627f, 0.005436403211206198f), float2(-0.5199859142303467f, -0.0037965192459523678f),
    float2(-0.5415902733802795f, -0.019382495433092117f), float2(-0.5710467100143433f, -0.04224928468465805f), float2(-0.6038015484809875f, -0.07091356813907623f), float2(-0.6338207721710205f, -0.10281895101070404f),
    float2(-0.6606108546257019f, -0.13309721648693085f), float2(-0.6830301880836487f, -0.14726673066616058f), float2(-0.6984827518463135f, -0.12697403132915497f), float2(-0.7015898823738098f, -0.08518853038549423f),
    float2(-0.696922242641449f, -0.06878335028886795f), float2(-0.6909318566322327f, -0.08097648620605469f), float2(-0.6937487721443176f, -0.10310443490743637f), float2(-0.7360039949417114f, -0.11753623932600021f),
    float2(-0.8279996514320374f, -0.10700049251317978f), float2(-0.4877265393733978f, 0.011180800385773182f), float2(-0.4938321113586426f, 0.009593190625309944f), float2(-0.5015534162521362f, 0.006492124870419502f),
    float2(-0.5138508081436157f, -0.0007429737015627325f), float2(-0.5346960425376892f, -0.015350527130067348f), float2(-0.5676466822624207f, -0.04054751247167587f), float2(-0.6112778186798096f, -0.07834874093532562f),
    float2(-0.6606131196022034f, -0.1282145380973816f), float2(-0.7186424732208252f, -0.18678419291973114f), float2(-0.7768596410751343f, -0.2390514761209488f), float2(-0.8058030009269714f, -0.2426377683877945f),
    float2(-0.7771124243736267f, -0.17381486296653748f), float2(-0.7212053537368774f, -0.11173351854085922f), float2(-0.672139585018158f, -0.08692061901092529f), float2(-0.6620404124259949f, -0.09032516926527023f),
    float2(-0.7066541314125061f, -0.10585450381040573f), float2(-0.8040316104888916f, -0.1135900467634201f), float2(-0.4831123948097229f, 0.00868565309792757f), float2(-0.4898328185081482f, 0.009028942324221134f),
    float2(-0.49757879972457886f, 0.007982421666383743f), float2(-0.5089144110679626f, 0.002672986127436161f), float2(-0.5286058783531189f, -0.011282884515821934f), float2(-0.5630133152008057f, -0.039449870586395264f),
    float2(-0.6167334318161011f, -0.08719438314437866f), float2(-0.6927385926246643f, -0.15664510428905487f), float2(-0.7909811735153198f, -0.24152347445487976f), float2(-0.8910348415374756f, -0.3176375925540924f),
    float2(-0.9350603818893433f, -0.3357989192008972f), float2(-0.8701298236846924f, -0.26493605971336365f), float2(-0.7639355659484863f, -0.16779890656471252f), float2(-0.667089581489563f, -0.09990376979112625f),
    float2(-0.6319267153739929f, -0.07724863290786743f), float2(-0.6752334833145142f, -0.08619192987680435f), float2(-0.7873429656028748f, -0.10652720183134079f), float2(-0.2949645221233368f, 0.0927773267030716f),
    float2(-0.4232710003852844f, 0.08875524997711182f), float2(-0.3480408787727356f, 0.22510085999965668f), float2(-0.35671913623809814f, 0.25031575560569763f), float2(-0.3652099370956421f, 0.22452564537525177f),
    float2(-0.42078346014022827f, 0.220357745885849f), float2(-0.45492908358573914f, 0.225631445646286f), float2(-0.42407506704330444f, 0.18553189933300018f), float2(-0.37834101915359497f, 0.15246106684207916f),
    float2(-0.37222039699554443f, 0.13134431838989258f), float2(-0.33488792181015015f, 0.11030159145593643f), float2(-0.3192215859889984f, 0.0940973162651062f), float2(-0.3096543550491333f, 0.082427017390728f),
    float2(-0.35554394125938416f, 0.07510175555944443f), float2(-0.47712278366088867f, 0.06006929650902748f), float2(-0.5969944000244141f, 0.0411987341940403f), float2(-0.6689926385879517f, 0.027057630941271782f),
    float2(-0.2370489239692688f, 0.07176478207111359f), float2(-0.3850444257259369f, 0.029884735122323036f), float2(-0.3209374248981476f, 0.04452396184206009f), float2(-0.3114589750766754f, -0.03381257504224777f),
    float2(-0.3290102481842041f, -0.0041653793305158615f), float2(-0.3693002164363861f, 0.011641263961791992f), float2(-0.4045369327068329f, 0.018057765439152718f), float2(-0.3809334933757782f, 0.032349083572626114f),
    float2(-0.34543800354003906f, 0.016318589448928833f), float2(-0.3321731388568878f, 0.0047997646033763885f), float2(-0.3310258090496063f, -0.004964333027601242f), float2(-0.3445768654346466f, -0.0069693634286522865f),
    float2(-0.3625924289226532f, -0.007620069198310375f), float2(-0.40821605920791626f, -0.006149072200059891f), float2(-0.48308873176574707f, -0.004969852045178413f), float2(-0.5568729639053345f, 0.0005562638398259878f),
    float2(-0.6084648966789246f, 0.013999070040881634f), float2(-0.4758009612560272f, 0.06553487479686737f), float2(-0.5257788300514221f, 0.04604267328977585f), float2(-0.596907377243042f, 0.12932980060577393f),
    float2(-0.48861566185951233f, 0.07786232233047485f), float2(-0.4874795973300934f, 0.023891106247901917f), float2(-0.4809313118457794f, 0.03305007889866829f), float2(-0.4921359419822693f, 0.023111987859010696f),
    float2(-0.4675922393798828f, 0.04241809621453285f), float2(-0.45495280623435974f, 0.019799061119556427f), float2(-0.4505816102027893f, -0.004302131477743387f), float2(-0.44569313526153564f, -0.017018258571624756f),
    float2(-0.4362137019634247f, -0.015859130769968033f), float2(-0.45333561301231384f, -0.020412102341651917f), float2(-0.4991304874420166f, -0.033337850123643875f), float2(-0.5569448471069336f, -0.03572467714548111f),
    float2(-0.6114257574081421f, -0.0201281551271677f), float2(-0.6383037567138672f, 0.017481908202171326f), float2(-0.602623462677002f, 0.10272058099508286f), float2(-0.5764382481575012f, 0.03506994992494583f),
    float2(-0.630581259727478f, 0.06645778566598892f), float2(-0.6799336671829224f, 0.17100296914577484f), float2(-0.624065101146698f, 0.08981513977050781f), float2(-0.5641853213310242f, 0.04590833559632301f),
    float2(-0.5899678468704224f, 0.07791823148727417f), float2(-0.5817956328392029f, 0.0729127824306488f), float2(-0.572727620601654f, 0.04364119470119476f), float2(-0.573607325553894f, 0.010333770886063576f),
    float2(-0.5622984766960144f, 0.00016071007121354342f), float2(-0.5419163107872009f, 0.01719363033771515f), float2(-0.5530427694320679f, 0.0044794161804020405f), float2(-0.5984345078468323f, -0.03287091478705406f),
    float2(-0.6480991244316101f, -0.05572698637843132f), float2(-0.7076988220214844f, -0.05617251619696617f), float2(-0.7322402000427246f, -0.024161141365766525f), float2(-0.6478977203369141f, 0.09926262497901917f),
    float2(-0.6461461782455444f, 0.009729938581585884f), float2(-0.6342095136642456f, 0.003954570274800062f), float2(-0.6966050267219543f, 0.09034308046102524f), float2(-0.7535784840583801f, 0.2035222202539444f),
    float2(-0.718660295009613f, 0.16408993303775787f), float2(-0.6003976464271545f, 0.10914577543735504f), float2(-0.6240430474281311f, 0.09646584093570709f), float2(-0.6388564705848694f, 0.0407903827726841f),
    float2(-0.6474657654762268f, 0.009326241910457611f), float2(-0.635741114616394f, 0.010010555386543274f), float2(-0.6297629475593567f, 0.007739681750535965f), float2(-0.6359376311302185f, -0.020985515788197517f),
    float2(-0.6522298455238342f, -0.06526276469230652f), float2(-0.6841939687728882f, -0.11230621486902237f), float2(-0.7637627124786377f, -0.1550363451242447f), float2(-0.7812923789024353f, -0.13178814947605133f),
    float2(-0.6633853316307068f, 0.09146033227443695f), float2(-0.6725282073020935f, 0.00797661580145359f), float2(-0.6663161516189575f, -0.023351045325398445f), float2(-0.6740866899490356f, 0.02518072910606861f),
    float2(-0.6639369130134583f, 0.07490789890289307f), float2(-0.766406774520874f, 0.18578974902629852f), float2(-0.6735171675682068f, 0.15305572748184204f), float2(-0.6009690165519714f, 0.10106148570775986f),
    float2(-0.6294618844985962f, 0.057843469083309174f), float2(-0.6353293657302856f, 0.03757964447140694f), float2(-0.6526352763175964f, 0.017628762871026993f), float2(-0.6483991742134094f, 0.010612144134938717f),
    float2(-0.6308848857879639f, -0.038125038146972656f), float2(-0.6325825452804565f, -0.09339921176433563f), float2(-0.6695159077644348f, -0.16858167946338654f), float2(-0.757794201374054f, -0.259871244430542f),
    float2(-0.7621945738792419f, -0.2304179072380066f), float2(-0.6539772748947144f, 0.08497027307748795f), float2(-0.6582553386688232f, 0.01904398202896118f), float2(-0.6552191972732544f, -0.02209632284939289f),
    float2(-0.6371874809265137f, -0.015342685393989086f), float2(-0.6022056341171265f, 0.0321449413895607f), float2(-0.5925197005271912f, 0.06752565503120422f), float2(-0.7093111276626587f, 0.10865114629268646f),
    float2(-0.6341913342475891f, 0.07062013447284698f), float2(-0.612580418586731f, 0.04479530081152916f), float2(-0.6034768223762512f, -0.004965304862707853f), float2(-0.6082518696784973f, -0.06808511912822723f),
    float2(-0.6259442567825317f, -0.06297441571950912f), float2(-0.6118852496147156f, -0.09969267249107361f), float2(-0.6098622679710388f, -0.16092410683631897f), float2(-0.6345853209495544f, -0.23199686408042908f),
    float2(-0.7082265615463257f, -0.35025694966316223f), float2(-0.7616183161735535f, -0.3721061646938324f), float2(-0.6260184049606323f, 0.09206763654947281f), float2(-0.6342734098434448f, 0.031447239220142365f),
    float2(-0.6385869979858398f, -0.012852508574724197f), float2(-0.6273016333580017f, -0.021847091615200043f), float2(-0.5900192856788635f, 0.03391524404287338f), float2(-0.5372030735015869f, 0.11097484827041626f),
    float2(-0.5656926035881042f, -0.04223419353365898f), float2(-0.5762041211128235f, -0.03295624628663063f), float2(-0.6497332453727722f, 0.024097561836242676f), float2(-0.6244851350784302f, -0.005584671627730131f),
    float2(-0.6100015044212341f, -0.04167861118912697f), float2(-0.599033772945404f, -0.07804455608129501f), float2(-0.6413100957870483f, -0.05764720216393471f), float2(-0.6267006397247314f, -0.1523623913526535f),
    float2(-0.6264879107475281f, -0.30239981412887573f), float2(-0.6927840113639832f, -0.5342905521392822f), float2(-0.7417405843734741f, -0.5650582909584045f), float2(-0.611884593963623f, 0.08977540582418442f),
    float2(-0.6198923587799072f, 0.03702595457434654f), float2(-0.6264038681983948f, -0.0033720345236361027f), float2(-0.6235170364379883f, -0.016390495002269745f), float2(-0.6062231063842773f, 0.01165884267538786f),
    float2(-0.5752078890800476f, 0.05877569690346718f), float2(-0.5622876286506653f, 0.012447861954569817f), float2(-0.5382593274116516f, -0.19912368059158325f), float2(-0.5885933041572571f, -0.2631528973579407f),
    float2(-0.6048987507820129f, -0.18695545196533203f), float2(-0.6145795583724976f, -0.11057475209236145f), float2(-0.6128961443901062f, -0.0891704335808754f), float2(-0.6203029751777649f, -0.05778982490301132f),
    float2(-0.6480448842048645f, -0.05820295214653015f), float2(-0.6498136520385742f, -0.1624024212360382f), float2(-0.6913454532623291f, -0.4189898371696472f), float2(-0.6891775131225586f, -0.5742204189300537f),
    float2(-0.5989332795143127f, 0.07713588327169418f), float2(-0.6057348251342773f, 0.03634718433022499f), float2(-0.6108580827713013f, 0.0035981449764221907f), float2(-0.6131269931793213f, -0.013266779482364655f),
    float2(-0.6092382669448853f, -0.010858982801437378f), float2(-0.5980689525604248f, 0.0017065651481971145f), float2(-0.5839304327964783f, -0.0057215215638279915f), float2(-0.5722177028656006f, -0.08230972290039062f),
    float2(-0.5902166962623596f, -0.1596875786781311f), float2(-0.6203718185424805f, -0.17446544766426086f), float2(-0.6293922662734985f, -0.15777228772640228f), float2(-0.6246554255485535f, -0.1646520346403122f),
    float2(-0.6261051297187805f, -0.13103172183036804f), float2(-0.6498887538909912f, -0.10324675589799881f), float2(-0.6635627150535583f, -0.1066170409321785f), float2(-0.7128986716270447f, -0.14451411366462708f),
    float2(-0.7653727531433105f, -0.1894225925207138f), float2(-0.5786623358726501f, 0.06194259971380234f), float2(-0.582831621170044f, 0.03253588080406189f), float2(-0.5875714421272278f, 0.007110323291271925f),
    float2(-0.5938310623168945f, -0.011473042890429497f), float2(-0.598505973815918f, -0.02206125110387802f), float2(-0.5995864272117615f, -0.028320278972387314f), float2(-0.5973048210144043f, -0.04209103435277939f),
    float2(-0.6000046730041504f, -0.08379576355218887f), float2(-0.6056704521179199f, -0.09954144805669785f), float2(-0.616126537322998f, -0.0781150609254837f), float2(-0.6413230299949646f, -0.08179327100515366f),
    float2(-0.6574423313140869f, -0.09111503511667252f), float2(-0.6618734002113342f, -0.112057626247406f), float2(-0.670852541923523f, -0.0987301766872406f), float2(-0.684908390045166f, -0.11151351779699326f),
    float2(-0.7392110228538513f, -0.14322486519813538f), float2(-0.8503056764602661f, -0.15218806266784668f), float2(-0.5548497438430786f, 0.04709641635417938f), float2(-0.5576755404472351f, 0.027108797803521156f),
    float2(-0.5629925727844238f, 0.008079728111624718f), float2(-0.5718013644218445f, -0.00952401477843523f), float2(-0.5826740264892578f, -0.02512126788496971f), float2(-0.5950261354446411f, -0.041326865553855896f),
    float2(-0.6061245203018188f, -0.0608724020421505f), float2(-0.616918683052063f, -0.08423827588558197f), float2(-0.6282438635826111f, -0.09074651449918747f), float2(-0.6367388367652893f, -0.06606729328632355f),
    float2(-0.6521945595741272f, -0.04751463234424591f), float2(-0.6702926158905029f, -0.06215784326195717f), float2(-0.682823121547699f, -0.09098580479621887f), float2(-0.6899091005325317f, -0.09806240350008011f),
    float2(-0.7050963044166565f, -0.09198494255542755f), float2(-0.7439824938774109f, -0.12411341071128845f), float2(-0.7806681990623474f, -0.08143778145313263f), float2(-0.532446563243866f, 0.03433655947446823f),
    float2(-0.5357525944709778f, 0.021385133266448975f), float2(-0.5417720079421997f, 0.0077691092155873775f), float2(-0.5521087646484375f, -0.007202250882983208f), float2(-0.567209780216217f, -0.02426629513502121f),
    float2(-0.586356520652771f, -0.044187504798173904f), float2(-0.6055461764335632f, -0.06524744629859924f), float2(-0.6205875873565674f, -0.08265482634305954f), float2(-0.6317068338394165f, -0.08786279708147049f),
    float2(-0.6394708752632141f, -0.07256817817687988f), float2(-0.6481197476387024f, -0.05156857520341873f), float2(-0.6704796552658081f, -0.06260601431131363f), float2(-0.7051817774772644f, -0.09671465307474136f),
    float2(-0.7134217023849487f, -0.12100853025913239f), float2(-0.7206792831420898f, -0.12750673294067383f), float2(-0.7724422812461853f, -0.13803642988204956f), float2(-0.7873187065124512f, -0.08368745446205139f),
    float2(-0.5166064500808716f, 0.024322137236595154f), float2(-0.5195894837379456f, 0.016373809427022934f), float2(-0.5252833962440491f, 0.00727443303912878f), float2(-0.5362404584884644f, -0.004594006109982729f),
    float2(-0.5538512468338013f, -0.02062414586544037f), float2(-0.5771034359931946f, -0.041126083582639694f), float2(-0.6015000343322754f, -0.06429729610681534f), float2(-0.6213588714599609f, -0.08675675839185715f),
    float2(-0.6345082521438599f, -0.10305863618850708f), float2(-0.641972541809082f, -0.1052822396159172f), float2(-0.6483408808708191f, -0.09054522961378098f), float2(-0.665063202381134f, -0.07946881651878357f),
    float2(-0.7020544409751892f, -0.09993963688611984f), float2(-0.7245690822601318f, -0.13093005120754242f), float2(-0.7177529335021973f, -0.16015538573265076f), float2(-0.7492323517799377f, -0.16578403115272522f),
    float2(-0.7867804765701294f, -0.0484510138630867f), float2(-0.50681471824646f, 0.016591409221291542f), float2(-0.508887767791748f, 0.012501027435064316f), float2(-0.5134989619255066f, 0.007193559780716896f),
    float2(-0.5238175392150879f, -0.001351577928289771f), float2(-0.5424051284790039f, -0.0152076855301857f), float2(-0.5694587826728821f, -0.03581341356039047f), float2(-0.6010485887527466f, -0.06338408589363098f),
    float2(-0.6272310018539429f, -0.09622567892074585f), float2(-0.6501491069793701f, -0.13290050625801086f), float2(-0.6706666350364685f, -0.16687078773975372f), float2(-0.6847267150878906f, -0.17975859344005585f),
    float2(-0.6925020813941956f, -0.14849437773227692f), float2(-0.6910630464553833f, -0.12012559175491333f), float2(-0.6887603402137756f, -0.13041532039642334f), float2(-0.6855790615081787f, -0.1592632532119751f),
    float2(-0.7153741717338562f, -0.1748589277267456f), float2(-0.7922029495239258f, -0.13381318747997284f), float2(-0.5007039904594421f, 0.010339302010834217f), float2(-0.5015594959259033f, 0.009624884463846684f),
    float2(-0.5046709775924683f, 0.007761243265122175f), float2(-0.5134661793708801f, 0.002561210421845317f), float2(-0.5316253900527954f, -0.008897950872778893f), float2(-0.5615114569664001f, -0.029911471530795097f),
    float2(-0.600493848323822f, -0.06339433789253235f), float2(-0.6369320750236511f, -0.10966077446937561f), float2(-0.680220901966095f, -0.170106440782547f), float2(-0.7319384217262268f, -0.23966988921165466f),
    float2(-0.7770556807518005f, -0.29253050684928894f), float2(-0.7750323414802551f, -0.2521344721317291f), float2(-0.7272162437438965f, -0.1733022928237915f), float2(-0.6746411919593811f, -0.13588260114192963f),
    float2(-0.653960645198822f, -0.13660107553005219f), float2(-0.687177836894989f, -0.1548178791999817f), float2(-0.769165575504303f, -0.16687323153018951f), float2(-0.4962088465690613f, 0.0047598835080862045f),
    float2(-0.4955986738204956f, 0.0072464593686163425f), float2(-0.4970291256904602f, 0.00870823860168457f), float2(-0.5039438009262085f, 0.006815159693360329f), float2(-0.5204363465309143f, -0.0022352151572704315f),
    float2(-0.5496370792388916f, -0.023616382852196693f), float2(-0.5910010933876038f, -0.06307033449411392f), float2(-0.6440633535385132f, -0.12495625019073486f), float2(-0.7171415686607361f, -0.2090461254119873f),
    float2(-0.8062276244163513f, -0.3011664152145386f), float2(-0.8816654682159424f, -0.3632429838180542f), float2(-0.876063883304596f, -0.3346650004386902f), float2(-0.7940782904624939f, -0.235166534781456f),
    float2(-0.687147319316864f, -0.14727409183979034f), float2(-0.6335944533348083f, -0.11329413950443268f), float2(-0.6625834107398987f, -0.1251346319913864f), float2(-0.7513319253921509f, -0.15354324877262115f),
    float2(-0.3449811637401581f, 0.08349280804395676f), float2(-0.4570864140987396f, 0.0527375228703022f), float2(-0.37431275844573975f, 0.21748203039169312f), float2(-0.36076444387435913f, 0.2419523298740387f),
    float2(-0.3502146303653717f, 0.21359476447105408f), float2(-0.41250863671302795f, 0.22253035008907318f), float2(-0.46260136365890503f, 0.23033608496189117f), float2(-0.4639740586280823f, 0.2007567584514618f),
    float2(-0.43910685181617737f, 0.16292639076709747f), float2(-0.4446500539779663f, 0.14515112340450287f), float2(-0.40129929780960083f, 0.12190857529640198f), float2(-0.37033525109291077f, 0.09456806629896164f),
    float2(-0.37796416878700256f, 0.08325120061635971f), float2(-0.39079511165618896f, 0.07567249238491058f), float2(-0.4923689365386963f, 0.06854131817817688f), float2(-0.6608068943023682f, 0.05314942076802254f),
    float2(-0.7839818000793457f, 0.035964611917734146f), float2(-0.3173556625843048f, 0.06659504771232605f), float2(-0.38560429215431213f, -0.000282240507658571f), float2(-0.3205321431159973f, 0.0010879364563152194f),
    float2(-0.29028668999671936f, -0.045253951102495193f), float2(-0.31273478269577026f, -0.009423162788152695f), float2(-0.36208802461624146f, -0.0006457908893935382f), float2(-0.39028286933898926f, 0.007627887651324272f),
    float2(-0.3976534307003021f, 0.017067652195692062f), float2(-0.393330454826355f, 0.005287897307425737f), float2(-0.389609158039093f, -0.0013842767802998424f), float2(-0.3670438528060913f, -0.011850382201373577f),
    float2(-0.3593165874481201f, -0.018640004098415375f), float2(-0.36501461267471313f, -0.017253438010811806f), float2(-0.4002801477909088f, -0.012634564191102982f), float2(-0.4800225794315338f, -0.009539194405078888f),
    float2(-0.5724067687988281f, -0.004131237976253033f), float2(-0.6439781785011292f, 0.006657830905169249f), float2(-0.4374711215496063f, 0.061411816626787186f), float2(-0.46303409337997437f, 0.028633857145905495f),
    float2(-0.4838239848613739f, 0.06318072974681854f), float2(-0.4692649841308594f, 0.04102480784058571f), float2(-0.46144434809684753f, -0.0071169789880514145f), float2(-0.45342108607292175f, 0.009179937653243542f),
    float2(-0.45527592301368713f, -0.012486212886869907f), float2(-0.4524376392364502f, -0.00932263769209385f), float2(-0.4401599168777466f, -0.005946079734712839f), float2(-0.4373854696750641f, -0.021017657592892647f),
    float2(-0.4434521794319153f, -0.04249383509159088f), float2(-0.4390966296195984f, -0.04758318141102791f), float2(-0.4320012032985687f, -0.04430089890956879f), float2(-0.47330883145332336f, -0.046566810458898544f),
    float2(-0.5390152335166931f, -0.04602425917983055f), float2(-0.596796452999115f, -0.036427516490221024f), float2(-0.6302390098571777f, -0.008913686498999596f), float2(-0.56111079454422f, 0.0873522087931633f),
    float2(-0.5445243716239929f, 0.02827988751232624f), float2(-0.577210545539856f, 0.0419725701212883f), float2(-0.5932196974754333f, 0.0949290320277214f), float2(-0.5706340074539185f, 0.038224320858716965f),
    float2(-0.5496039986610413f, 0.02977658063173294f), float2(-0.5574218034744263f, 0.01626405492424965f), float2(-0.5455387830734253f, 0.02703479677438736f), float2(-0.5168241858482361f, 0.060750264674425125f),
    float2(-0.5226479768753052f, 0.025992855429649353f), float2(-0.5371019840240479f, -0.023780621588230133f), float2(-0.5314379930496216f, -0.03483770415186882f), float2(-0.5246623754501343f, -0.039966437965631485f),
    float2(-0.5572012662887573f, -0.05769520252943039f), float2(-0.6134119629859924f, -0.07032126188278198f), float2(-0.6774534583091736f, -0.0666918009519577f), float2(-0.7102426886558533f, -0.0405580960214138f),
    float2(-0.591839075088501f, 0.09781242907047272f), float2(-0.5939092636108398f, 0.022406190633773804f), float2(-0.6052834391593933f, 0.022725792601704597f), float2(-0.6242289543151855f, 0.06412746012210846f),
    float2(-0.7127012610435486f, 0.09539912641048431f), float2(-0.6364333629608154f, 0.03627336025238037f), float2(-0.5878826975822449f, 0.02827652357518673f), float2(-0.600612998008728f, 0.03666108846664429f),
    float2(-0.5979271531105042f, 0.03329873085021973f), float2(-0.6070444583892822f, 0.004044453613460064f), float2(-0.6177201867103577f, -0.046237144619226456f), float2(-0.6055324077606201f, -0.04686114564538002f),
    float2(-0.6013109087944031f, -0.05162987485527992f), float2(-0.6177021265029907f, -0.07786637544631958f), float2(-0.6596829295158386f, -0.11150971800088882f), float2(-0.7358508706092834f, -0.13555757701396942f),
    float2(-0.7841179966926575f, -0.11755897104740143f), float2(-0.6281590461730957f, 0.0849895104765892f), float2(-0.6276648640632629f, 0.011646008118987083f), float2(-0.6176981925964355f, -0.007496849168092012f),
    float2(-0.6350692510604858f, 0.015878591686487198f), float2(-0.6789102554321289f, 0.0871010571718216f), float2(-0.7556472420692444f, 0.12001826614141464f), float2(-0.6842633485794067f, 0.07066860049962997f),
    float2(-0.6163337230682373f, 0.04846198111772537f), float2(-0.6040040254592896f, 0.02188848704099655f), float2(-0.6223626136779785f, -0.025562427937984467f), float2(-0.6443694233894348f, -0.056871477514505386f),
    float2(-0.6367306113243103f, -0.0456310510635376f), float2(-0.6241035461425781f, -0.05290253832936287f), float2(-0.625914990901947f, -0.09461730718612671f), float2(-0.6712936162948608f, -0.16548144817352295f),
    float2(-0.7589304447174072f, -0.24336448311805725f), float2(-0.7953158617019653f, -0.22529256343841553f), float2(-0.656615138053894f, 0.07266723364591599f), float2(-0.646767795085907f, 0.015272526070475578f),
    float2(-0.615803599357605f, -0.009807870723307133f), float2(-0.6171212792396545f, -0.023856868967413902f), float2(-0.5934299230575562f, 0.0029990002512931824f), float2(-0.6197611689567566f, 0.04724714159965515f),
    float2(-0.6612631678581238f, 0.02725135162472725f), float2(-0.6256412267684937f, 0.001913535757921636f), float2(-0.565132737159729f, -0.013146667741239071f), float2(-0.5733064413070679f, -0.021728314459323883f),
    float2(-0.5969206690788269f, -0.07845727354288101f), float2(-0.6343584656715393f, -0.07458095997571945f), float2(-0.6330767273902893f, -0.062167223542928696f), float2(-0.6160022020339966f, -0.12340433150529861f),
    float2(-0.6424118876457214f, -0.20588845014572144f), float2(-0.7156633734703064f, -0.30934953689575195f), float2(-0.7536014914512634f, -0.3232966959476471f), float2(-0.6505013108253479f, 0.07695336639881134f),
    float2(-0.6507687568664551f, 0.023717574775218964f), float2(-0.6425658464431763f, -0.016679024323821068f), float2(-0.629838228225708f, -0.042902324348688126f), float2(-0.6091788411140442f, -0.03615061566233635f),
    float2(-0.5651547908782959f, 0.027618644759058952f), float2(-0.5777742266654968f, -0.04876483604311943f), float2(-0.6791096925735474f, -0.037744566798210144f), float2(-0.6448402404785156f, 0.04012443870306015f),
    float2(-0.620204746723175f, -0.0593978650867939f), float2(-0.606243371963501f, -0.07642008364200592f), float2(-0.6156441569328308f, -0.1434321403503418f), float2(-0.640285074710846f, -0.12633484601974487f),
    float2(-0.6295610070228577f, -0.17028219997882843f), float2(-0.6326457262039185f, -0.27462348341941833f), float2(-0.6837766170501709f, -0.377201110124588f), float2(-0.7331222295761108f, -0.4077562093734741f),
    float2(-0.638450562953949f, 0.08634331077337265f), float2(-0.6471656560897827f, 0.032998427748680115f), float2(-0.6472410559654236f, -0.009578466415405273f), float2(-0.6359786987304688f, -0.032916951924562454f),
    float2(-0.6169036626815796f, -0.028615977615118027f), float2(-0.5806652307510376f, 0.011132926680147648f), float2(-0.5463863015174866f, 0.004255844280123711f), float2(-0.5737329125404358f, -0.19736281037330627f),
    float2(-0.5786523818969727f, -0.0633469894528389f), float2(-0.6388656497001648f, 0.005537169985473156f), float2(-0.6595438122749329f, -0.03148489445447922f), float2(-0.647002100944519f, -0.05749313533306122f),
    float2(-0.6347755789756775f, -0.1332436501979828f), float2(-0.659722089767456f, -0.1244155764579773f), float2(-0.6546003818511963f, -0.22716541588306427f), float2(-0.6907426118850708f, -0.4935358762741089f),
    float2(-0.714449942111969f, -0.6064642667770386f), float2(-0.6390282511711121f, 0.08667269349098206f), float2(-0.6420161724090576f, 0.03815693408250809f), float2(-0.6393154859542847f, -0.00044435245217755437f),
    float2(-0.6339561939239502f, -0.0227966345846653f), float2(-0.6225135326385498f, -0.025606151670217514f), float2(-0.6068107485771179f, -0.016579166054725647f), float2(-0.5884125828742981f, -0.01568041741847992f),
    float2(-0.5750803351402283f, -0.11820164322853088f), float2(-0.544732928276062f, -0.3310806453227997f), float2(-0.6283044219017029f, -0.2174995392560959f), float2(-0.6446934342384338f, -0.30910825729370117f),
    float2(-0.6643781661987305f, -0.16970014572143555f), float2(-0.6380630135536194f, -0.1444159746170044f), float2(-0.6374614238739014f, -0.14079409837722778f), float2(-0.6706472635269165f, -0.15482302010059357f),
    float2(-0.7075986862182617f, -0.35962003469467163f), float2(-0.7007936239242554f, -0.5274851322174072f), float2(-0.6242090463638306f, 0.07833903282880783f), float2(-0.6206845045089722f, 0.03862859681248665f),
    float2(-0.6177274584770203f, 0.00628228485584259f), float2(-0.616400957107544f, -0.01561354286968708f), float2(-0.613031804561615f, -0.027370452880859375f), float2(-0.6099706888198853f, -0.03517443314194679f),
    float2(-0.607006311416626f, -0.049061525613069534f), float2(-0.6059132814407349f, -0.09611332416534424f), float2(-0.6088045239448547f, -0.1857641190290451f), float2(-0.6307498216629028f, -0.1916215717792511f),
    float2(-0.6537917256355286f, -0.20489230751991272f), float2(-0.6671003699302673f, -0.18466892838478088f), float2(-0.667762041091919f, -0.18712414801120758f), float2(-0.663083016872406f, -0.18247993290424347f),
    float2(-0.6887558698654175f, -0.13817138969898224f), float2(-0.7435616254806519f, -0.20636716485023499f), float2(-0.8072436451911926f, -0.23290619254112244f), float2(-0.5934354066848755f, 0.061822131276130676f),
    float2(-0.5899384021759033f, 0.03410886973142624f), float2(-0.5890331864356995f, 0.009290697984397411f), float2(-0.5914920568466187f, -0.011405852623283863f), float2(-0.5960082411766052f, -0.027800997719168663f),
    float2(-0.6031880974769592f, -0.04301535338163376f), float2(-0.6119313836097717f, -0.061404626816511154f), float2(-0.6227689981460571f, -0.09227479994297028f), float2(-0.6380541920661926f, -0.13426735997200012f),
    float2(-0.6547094583511353f, -0.1468716561794281f), float2(-0.6700354218482971f, -0.10955186933279037f), float2(-0.6787451505661011f, -0.11533549427986145f), float2(-0.6822706460952759f, -0.11879155039787292f),
    float2(-0.6836826205253601f, -0.12357298284769058f), float2(-0.6974859833717346f, -0.14625127613544464f), float2(-0.7386007308959961f, -0.17315024137496948f), float2(-0.8128088712692261f, -0.17349958419799805f),
    float2(-0.5613566040992737f, 0.044476911425590515f), float2(-0.5607205629348755f, 0.026823095977306366f), float2(-0.5623220205307007f, 0.009408130310475826f), float2(-0.5683003664016724f, -0.007791535463184118f),
    float2(-0.5784042477607727f, -0.024818914011120796f), float2(-0.592890202999115f, -0.04275907948613167f), float2(-0.6098442077636719f, -0.06282865256071091f), float2(-0.6261550188064575f, -0.08720672130584717f),
    float2(-0.6433950662612915f, -0.1136070191860199f), float2(-0.6620705723762512f, -0.12787939608097076f), float2(-0.6766086220741272f, -0.11228044331073761f), float2(-0.6836967468261719f, -0.10562817752361298f),
    float2(-0.6937932372093201f, -0.1205204501748085f), float2(-0.6900131106376648f, -0.12935149669647217f), float2(-0.6958416104316711f, -0.15061381459236145f), float2(-0.7457866668701172f, -0.17535215616226196f),
    float2(-0.7674856781959534f, -0.1309194415807724f), float2(-0.5387991070747375f, 0.030009891837835312f), float2(-0.5389193296432495f, 0.0196224432438612f), float2(-0.5415522456169128f, 0.008587762713432312f),
    float2(-0.5491611361503601f, -0.004035760648548603f), float2(-0.5628814101219177f, -0.019059820100665092f), float2(-0.5821544528007507f, -0.0372328944504261f), float2(-0.6040310263633728f, -0.059244636446237564f),
    float2(-0.6247916221618652f, -0.08549289405345917f), float2(-0.6426249742507935f, -0.11411869525909424f), float2(-0.6569337844848633f, -0.13798554241657257f), float2(-0.6663510799407959f, -0.1433904469013214f),
    float2(-0.6735667586326599f, -0.13474372029304504f), float2(-0.6900949478149414f, -0.13997836410999298f), float2(-0.7016257643699646f, -0.16139687597751617f), float2(-0.6927564740180969f, -0.19028940796852112f),
    float2(-0.71420818567276f, -0.2140653431415558f), float2(-0.7451890110969543f, -0.11695518344640732f), float2(-0.5265404582023621f, 0.018862729892134666f), float2(-0.5255427956581116f, 0.013889835216104984f),
    float2(-0.5268408060073853f, 0.008136731572449207f), float2(-0.5338708758354187f, 6.75852206768468e-05f), float2(-0.5494017601013184f, -0.0120620122179389f), float2(-0.5720622539520264f, -0.0296926349401474f),
    float2(-0.5984590649604797f, -0.05436931550502777f), float2(-0.624333381652832f, -0.08752435445785522f), float2(-0.6463280916213989f, -0.1290319412946701f), float2(-0.6665743589401245f, -0.17688007652759552f),
    float2(-0.6828197240829468f, -0.21636058390140533f), float2(-0.6889734864234924f, -0.2154446840286255f), float2(-0.6799767017364502f, -0.17725451290607452f), float2(-0.6737897992134094f, -0.17546847462654114f),
    float2(-0.6642274856567383f, -0.2025519758462906f), float2(-0.6837191581726074f, -0.22520340979099274f), float2(-0.7477640509605408f, -0.16417966783046722f), float2(-0.5211589336395264f, 0.010022780857980251f),
    float2(-0.5169240236282349f, 0.00956296268850565f), float2(-0.5154812932014465f, 0.008358332328498363f), float2(-0.5207571983337402f, 0.00460844486951828f), float2(-0.5359756350517273f, -0.004294736310839653f),
    float2(-0.560177206993103f, -0.021186286583542824f), float2(-0.5892426371574402f, -0.049116142094135284f), float2(-0.6207801699638367f, -0.09161580353975296f), float2(-0.6547150015830994f, -0.15073758363723755f),
    float2(-0.6965121626853943f, -0.2270321547985077f), float2(-0.7422224879264832f, -0.3063848316669464f), float2(-0.7621961832046509f, -0.32839342951774597f), float2(-0.7187405824661255f, -0.24930457770824432f),
    float2(-0.667045533657074f, -0.19054250419139862f), float2(-0.6394897699356079f, -0.18271486461162567f), float2(-0.6597298979759216f, -0.20360292494297028f), float2(-0.7221956849098206f, -0.2202274352312088f),
    float2(-0.5175686478614807f, 0.0019429109524935484f), float2(-0.5097957849502563f, 0.005785645451396704f), float2(-0.5053495168685913f, 0.008927951566874981f), float2(-0.5082302093505859f, 0.009450136683881283f),
    float2(-0.5209257006645203f, 0.004096686374396086f), float2(-0.5432385802268982f, -0.01163568627089262f), float2(-0.5732686519622803f, -0.043266311287879944f), float2(-0.6116245985031128f, -0.09659802168607712f),
    float2(-0.6645002961158752f, -0.17496155202388763f), float2(-0.7347100973129272f, -0.27216920256614685f), float2(-0.80836421251297f, -0.36105629801750183f), float2(-0.8410668969154358f, -0.38720065355300903f),
    float2(-0.7866707444190979f, -0.3139837682247162f), float2(-0.6909739375114441f, -0.21060127019882202f), float2(-0.6257771849632263f, -0.15716654062271118f), float2(-0.6397330164909363f, -0.17120017111301422f),
    float2(-0.7093855142593384f, -0.2123630791902542f), float2(-0.37107256054878235f, 0.07343953847885132f), float2(-0.48323410749435425f, 0.02221216820180416f), float2(-0.40462037920951843f, 0.1759183257818222f),
    float2(-0.387652188539505f, 0.23049432039260864f), float2(-0.3610350787639618f, 0.20108021795749664f), float2(-0.38279545307159424f, 0.1976679116487503f), float2(-0.45929384231567383f, 0.22974632680416107f),
    float2(-0.48369747400283813f, 0.224050372838974f), float2(-0.4764789640903473f, 0.18220385909080505f), float2(-0.48161160945892334f, 0.15369868278503418f), float2(-0.4631063938140869f, 0.13839229941368103f),
    float2(-0.4241383969783783f, 0.10233087092638016f), float2(-0.41273680329322815f, 0.07775388658046722f), float2(-0.4248652458190918f, 0.07459820061922073f), float2(-0.5133539438247681f, 0.07473671436309814f),
    float2(-0.6752873063087463f, 0.06737663596868515f), float2(-0.8121091723442078f, 0.046447280794382095f), float2(-0.35588186979293823f, 0.06755521893501282f), float2(-0.39088523387908936f, -0.011988267302513123f),
    float2(-0.3240434229373932f, -0.02713097631931305f), float2(-0.28338655829429626f, -0.038130633533000946f), float2(-0.29950252175331116f, -0.010548802092671394f), float2(-0.3449956774711609f, -0.005361019168049097f),
    float2(-0.3655160069465637f, 0.011455405503511429f), float2(-0.40194156765937805f, 0.01339232549071312f), float2(-0.41577214002609253f, -0.001080474816262722f), float2(-0.4226939082145691f, -0.0010057224426418543f),
    float2(-0.4076557755470276f, 0.0009024580358527601f), float2(-0.3853242099285126f, -0.011475457809865475f), float2(-0.37970176339149475f, -0.02009202167391777f), float2(-0.40971410274505615f, -0.017428142949938774f),
    float2(-0.4846496880054474f, -0.013540166430175304f), float2(-0.5810565948486328f, -0.009404685348272324f), float2(-0.667634129524231f, -0.0018981406465172768f), float2(-0.4207506775856018f, 0.0686810240149498f),
    float2(-0.452432781457901f, 0.0075860763899981976f), float2(-0.45337340235710144f, 0.009130122140049934f), float2(-0.4420981705188751f, 0.0323331393301487f), float2(-0.44233354926109314f, -0.007047721184790134f),
    float2(-0.4476645588874817f, -0.0016613519983366132f), float2(-0.44035106897354126f, -0.008893311023712158f), float2(-0.45182308554649353f, -0.03556527569890022f), float2(-0.4328835606575012f, -0.03767134249210358f),
    float2(-0.427578866481781f, -0.03182356059551239f), float2(-0.4391934871673584f, -0.038766518235206604f), float2(-0.4508773982524872f, -0.05265091359615326f), float2(-0.4394547641277313f, -0.05328737571835518f),
    float2(-0.46432971954345703f, -0.05197828263044357f), float2(-0.5302363038063049f, -0.0522434376180172f), float2(-0.598979115486145f, -0.048995524644851685f), float2(-0.6567424535751343f, -0.0358496829867363f),
    float2(-0.5215280652046204f, 0.07713960111141205f), float2(-0.5309588313102722f, 0.013345134444534779f), float2(-0.5508888959884644f, 0.021086690947413445f), float2(-0.5483384728431702f, 0.05292203277349472f),
    float2(-0.5461602210998535f, -0.0004848723765462637f), float2(-0.5486698150634766f, 0.000522763526532799f), float2(-0.5397640466690063f, 0.0069506121799349785f), float2(-0.5319761037826538f, -0.015336423180997372f),
    float2(-0.49820539355278015f, 0.029616527259349823f), float2(-0.4925377666950226f, 0.0194755420088768f), float2(-0.5059505105018616f, -0.013484607450664043f), float2(-0.5203843116760254f, -0.04341324418783188f),
    float2(-0.5158717036247253f, -0.055311575531959534f), float2(-0.5350260138511658f, -0.06260282546281815f), float2(-0.5938553810119629f, -0.07267539948225021f), float2(-0.6655474305152893f, -0.07414809614419937f),
    float2(-0.7226935029029846f, -0.0651887059211731f), float2(-0.5757762789726257f, 0.10380157083272934f), float2(-0.5763376951217651f, 0.024111635982990265f), float2(-0.5964879989624023f, 0.01464909315109253f),
    float2(-0.6203775405883789f, 0.026609154418110847f), float2(-0.6339874267578125f, 0.018554678186774254f), float2(-0.5973767042160034f, -0.009857323952019215f), float2(-0.5837400555610657f, -0.00852464884519577f),
    float2(-0.5906925201416016f, -0.010671867989003658f), float2(-0.5667220950126648f, 0.04206604138016701f), float2(-0.5673467516899109f, 0.018837593495845795f), float2(-0.5802444815635681f, -0.029021183028817177f),
    float2(-0.5859760642051697f, -0.05854584276676178f), float2(-0.5845701098442078f, -0.06921478360891342f), float2(-0.5935915112495422f, -0.07810640335083008f), float2(-0.6418187022209167f, -0.1067139208316803f),
    float2(-0.7165457606315613f, -0.12598712742328644f), float2(-0.7877057194709778f, -0.11911142617464066f), float2(-0.5921170711517334f, 0.0914214625954628f), float2(-0.5907959938049316f, 0.022245554253458977f),
    float2(-0.5974105596542358f, 0.00750847440212965f), float2(-0.6144188046455383f, 0.014159032143652439f), float2(-0.6641736030578613f, 0.051131125539541245f), float2(-0.7081458568572998f, 0.030724018812179565f),
    float2(-0.6397024989128113f, -0.024578649550676346f), float2(-0.6130540370941162f, -0.04056469723582268f), float2(-0.6103625297546387f, -0.03114417940378189f), float2(-0.6071893572807312f, -0.03409168869256973f),
    float2(-0.6296679973602295f, -0.07510063797235489f), float2(-0.6320908665657043f, -0.09519442170858383f), float2(-0.6228882074356079f, -0.08628023415803909f), float2(-0.621721625328064f, -0.10331335663795471f),
    float2(-0.6649815440177917f, -0.15949402749538422f), float2(-0.7502906322479248f, -0.22224657237529755f), float2(-0.8216452598571777f, -0.2181120067834854f), float2(-0.640656054019928f, 0.07068616151809692f),
    float2(-0.6237056255340576f, 0.014710514806210995f), float2(-0.5868942737579346f, 0.003917886409908533f), float2(-0.5988460183143616f, -0.009453041478991508f), float2(-0.6170898079872131f, -0.00028687441954389215f),
    float2(-0.652711033821106f, 0.056959427893161774f), float2(-0.6708815097808838f, -0.008098826743662357f), float2(-0.6233405470848083f, -0.033271219581365585f), float2(-0.5878615975379944f, -0.048631567507982254f),
    float2(-0.5751895904541016f, -0.048978693783283234f), float2(-0.6029174327850342f, -0.08792456239461899f), float2(-0.6353896856307983f, -0.1075187623500824f), float2(-0.6366384029388428f, -0.08705984055995941f),
    float2(-0.6259011030197144f, -0.12332199513912201f), float2(-0.6527338624000549f, -0.1965808868408203f), float2(-0.7249011397361755f, -0.2884833514690399f), float2(-0.807102620601654f, -0.3401437997817993f),
    float2(-0.6640486717224121f, 0.06391086429357529f), float2(-0.6523507237434387f, 0.016163505613803864f), float2(-0.6235730051994324f, -0.009542476385831833f), float2(-0.5956499576568604f, -0.02108173817396164f),
    float2(-0.6038236021995544f, -0.04262394458055496f), float2(-0.5935900211334229f, -0.029570793733000755f), float2(-0.5925256013870239f, -0.04435378685593605f), float2(-0.6147875785827637f, -0.07700343430042267f),
    float2(-0.6172365546226501f, -0.0709415003657341f), float2(-0.5715362429618835f, -0.1152602806687355f), float2(-0.5812429785728455f, -0.12666146457195282f), float2(-0.6116806864738464f, -0.147701695561409f),
    float2(-0.6425528526306152f, -0.12139907479286194f), float2(-0.6366795897483826f, -0.12229655683040619f), float2(-0.644349217414856f, -0.226882204413414f), float2(-0.6887152791023254f, -0.3312262296676636f),
    float2(-0.7389680743217468f, -0.36268728971481323f), float2(-0.6672089099884033f, 0.06859856843948364f), float2(-0.6652345657348633f, 0.021420622244477272f), float2(-0.6542938351631165f, -0.014522182755172253f),
    float2(-0.6323406100273132f, -0.033432796597480774f), float2(-0.6215746998786926f, -0.047137025743722916f), float2(-0.6148443818092346f, -0.05911435931921005f), float2(-0.5757432579994202f, -0.06162930652499199f),
    float2(-0.6268712282180786f, -0.1490851193666458f), float2(-0.6805894374847412f, -0.057654138654470444f), float2(-0.6454273462295532f, 0.006079643964767456f), float2(-0.6348519921302795f, -0.08443765342235565f),
    float2(-0.6354600787162781f, -0.09391316771507263f), float2(-0.6632094979286194f, -0.14733247458934784f), float2(-0.6601374745368958f, -0.1820371448993683f), float2(-0.6631901860237122f, -0.2502397298812866f),
    float2(-0.6954721212387085f, -0.44002076983451843f), float2(-0.7224239706993103f, -0.4568180739879608f), float2(-0.6664589643478394f, 0.07774779200553894f), float2(-0.6613479256629944f, 0.031082715839147568f),
    float2(-0.6542792320251465f, -0.006654587108641863f), float2(-0.6449006199836731f, -0.029632600024342537f), float2(-0.6363735198974609f, -0.042014844715595245f), float2(-0.6301767230033875f, -0.054592639207839966f),
    float2(-0.6140473484992981f, -0.06851298362016678f), float2(-0.6246032118797302f, -0.14235074818134308f), float2(-0.6023014187812805f, -0.32209500670433044f), float2(-0.6157044768333435f, -0.03006744012236595f),
    float2(-0.6514737606048584f, -0.027634358033537865f), float2(-0.6586244106292725f, -0.0931854322552681f), float2(-0.6809120178222656f, -0.07439860701560974f), float2(-0.665396511554718f, -0.20549945533275604f),
    float2(-0.6734741926193237f, -0.26405078172683716f), float2(-0.7051165699958801f, -0.4809148609638214f), float2(-0.7016665935516357f, -0.5940055847167969f), float2(-0.6556044816970825f, 0.08205657452344894f),
    float2(-0.647182047367096f, 0.038503386080265045f), float2(-0.6408206224441528f, 0.0030624009668827057f), float2(-0.6360909938812256f, -0.02130633033812046f), float2(-0.6316851377487183f, -0.0375230498611927f),
    float2(-0.6302774548530579f, -0.05213461443781853f), float2(-0.6307670474052429f, -0.06975830346345901f), float2(-0.6314947009086609f, -0.11241887509822845f), float2(-0.6203530430793762f, -0.23739945888519287f),
    float2(-0.6146638989448547f, -0.3522234559059143f), float2(-0.6613524556159973f, -0.2688091993331909f), float2(-0.6698958873748779f, -0.3404785394668579f), float2(-0.6826567649841309f, -0.2550174295902252f),
    float2(-0.6743119955062866f, -0.1880645453929901f), float2(-0.6671371459960938f, -0.187402606010437f), float2(-0.7137308120727539f, -0.2922513782978058f), float2(-0.7134010791778564f, -0.3887763023376465f),
    float2(-0.6256240606307983f, 0.07152983546257019f), float2(-0.6189188957214355f, 0.037712011486291885f), float2(-0.614248514175415f, 0.008434669114649296f), float2(-0.6126241683959961f, -0.014823791570961475f),
    float2(-0.6145738363265991f, -0.03324536979198456f), float2(-0.6201940178871155f, -0.04928549379110336f), float2(-0.6288202404975891f, -0.06781084835529327f), float2(-0.6374953985214233f, -0.1021803468465805f),
    float2(-0.6485235095024109f, -0.17024393379688263f), float2(-0.6693742871284485f, -0.2628633677959442f), float2(-0.6856780648231506f, -0.26573389768600464f), float2(-0.6883495450019836f, -0.2304975688457489f),
    float2(-0.692426323890686f, -0.23863087594509125f), float2(-0.6966994404792786f, -0.21127867698669434f), float2(-0.7050929069519043f, -0.1888241022825241f), float2(-0.7482632398605347f, -0.21547144651412964f),
    float2(-0.8205580711364746f, -0.2577100396156311f), float2(-0.5890446901321411f, 0.0522664412856102f), float2(-0.5859193205833435f, 0.0302530936896801f), float2(-0.5840734243392944f, 0.009557647630572319f),
    float2(-0.5865780115127563f, -0.009261964820325375f), float2(-0.5943430662155151f, -0.026788556948304176f), float2(-0.6063520312309265f, -0.04347196966409683f), float2(-0.6209479570388794f, -0.062136210501194f),
    float2(-0.6361462473869324f, -0.09060656279325485f), float2(-0.6563411355018616f, -0.13771384954452515f), float2(-0.6888623237609863f, -0.20223230123519897f), float2(-0.7126961946487427f, -0.22137504816055298f),
    float2(-0.6988589763641357f, -0.17603178322315216f), float2(-0.6943320631980896f, -0.18435870110988617f), float2(-0.6866590976715088f, -0.1592385470867157f), float2(-0.6886430978775024f, -0.1717425286769867f),
    float2(-0.730450451374054f, -0.2195654958486557f), float2(-0.7888777852058411f, -0.21308019757270813f), float2(-0.5611909031867981f, 0.03440092131495476f), float2(-0.5597822070121765f, 0.021853968501091003f),
    float2(-0.5599461197853088f, 0.0091179758310318f), float2(-0.5650894045829773f, -0.0042356569319963455f), float2(-0.5771635174751282f, -0.018847085535526276f), float2(-0.5936066508293152f, -0.03513822704553604f),
    float2(-0.6113980412483215f, -0.055125750601291656f), float2(-0.6308273673057556f, -0.08351236581802368f), float2(-0.6524812579154968f, -0.12531554698944092f), float2(-0.6747714877128601f, -0.17550896108150482f),
    float2(-0.6881964206695557f, -0.20963439345359802f), float2(-0.688068687915802f, -0.20961476862430573f), float2(-0.6850665211677551f, -0.19922055304050446f), float2(-0.6775264739990234f, -0.19296328723430634f),
    float2(-0.6642470359802246f, -0.2048187404870987f), float2(-0.6783474087715149f, -0.2354935109615326f), float2(-0.7200232148170471f, -0.19601377844810486f), float2(-0.5467431545257568f, 0.020728910341858864f),
    float2(-0.5442102551460266f, 0.01496131718158722f), float2(-0.5432034134864807f, 0.008632892742753029f), float2(-0.547879695892334f, 0.0006691486341878772f), float2(-0.5617057085037231f, -0.010473020374774933f),
    float2(-0.5809456706047058f, -0.025781355798244476f), float2(-0.6014008522033691f, -0.047427646815776825f), float2(-0.6238563656806946f, -0.07955238968133926f), float2(-0.6459784507751465f, -0.12555430829524994f),
    float2(-0.6668941974639893f, -0.18529267609119415f), float2(-0.6838332414627075f, -0.248275488615036f), float2(-0.6900734901428223f, -0.2860303521156311f), float2(-0.6780603528022766f, -0.26044049859046936f),
    float2(-0.6595160365104675f, -0.23343221843242645f), float2(-0.6413332223892212f, -0.24079130589962006f), float2(-0.6442881226539612f, -0.25759220123291016f), float2(-0.6798340082168579f, -0.18629328906536102f),
    float2(-0.543929398059845f, 0.010394461452960968f), float2(-0.5353686809539795f, 0.009821482934057713f), float2(-0.5297317504882812f, 0.008771650493144989f), float2(-0.5321746468544006f, 0.00580654526129365f),
    float2(-0.5448501706123352f, -0.0013744472526013851f), float2(-0.5646429657936096f, -0.015193264931440353f), float2(-0.5863147377967834f, -0.038706354796886444f), float2(-0.6123771071434021f, -0.07692227512598038f),
    float2(-0.6392032504081726f, -0.13330969214439392f), float2(-0.6704111695289612f, -0.2105865627527237f), float2(-0.7074624300003052f, -0.3036753535270691f), float2(-0.7366374135017395f, -0.381664514541626f),
    float2(-0.710565984249115f, -0.343991756439209f), float2(-0.6555585265159607f, -0.2668125629425049f), float2(-0.6196351647377014f, -0.2413553148508072f), float2(-0.6266934275627136f, -0.25150296092033386f),
    float2(-0.666402280330658f, -0.24153968691825867f), float2(-0.5411444902420044f, 0.00044367494410835207f), float2(-0.5270407199859619f, 0.005027217324823141f), float2(-0.5172126293182373f, 0.009139594621956348f),
    float2(-0.5168176889419556f, 0.011137832887470722f), float2(-0.5262599587440491f, 0.008246286772191525f), float2(-0.5433430671691895f, -0.0034717044327408075f), float2(-0.5655817985534668f, -0.02906813845038414f),
    float2(-0.5935373306274414f, -0.07446470856666565f), float2(-0.6300487518310547f, -0.14437271654605865f), float2(-0.679090678691864f, -0.2379169762134552f), float2(-0.7354100942611694f, -0.3390144407749176f),
    float2(-0.7733376026153564f, -0.4067572057247162f), float2(-0.7464495897293091f, -0.38195690512657166f), float2(-0.6679990887641907f, -0.2873617112636566f), float2(-0.6021657586097717f, -0.223327174782753f),
    float2(-0.6059769988059998f, -0.23784370720386505f), float2(-0.6580990552902222f, -0.2790580093860626f), float2(-0.4480994939804077f, 0.055467717349529266f), float2(-0.461572527885437f, 0.00597502151504159f),
    float2(-0.42924609780311584f, 0.11599233746528625f), float2(-0.4276289641857147f, 0.23470112681388855f), float2(-0.4096423089504242f, 0.18445736169815063f), float2(-0.4269270896911621f, 0.20202411711215973f),
    float2(-0.4644327163696289f, 0.23292289674282074f), float2(-0.4989725351333618f, 0.22830063104629517f), float2(-0.5239668488502502f, 0.2064822018146515f), float2(-0.5207569599151611f, 0.17312218248844147f),
    float2(-0.5161572694778442f, 0.15431466698646545f), float2(-0.4873920977115631f, 0.12473844736814499f), float2(-0.45260700583457947f, 0.08749603480100632f), float2(-0.46286892890930176f, 0.07612977176904678f),
    float2(-0.5455443263053894f, 0.07447518408298492f), float2(-0.6657180190086365f, 0.07507398724555969f), float2(-0.7206302881240845f, 0.06337111443281174f), float2(-0.3596913516521454f, 0.07037221640348434f),
    float2(-0.37868085503578186f, -0.01328763272613287f), float2(-0.3361806273460388f, -0.03814523294568062f), float2(-0.3028658628463745f, -0.03493286669254303f), float2(-0.3172599971294403f, -0.02498086728155613f),
    float2(-0.3459787964820862f, -0.01512350607663393f), float2(-0.37122493982315063f, 0.006500517018139362f), float2(-0.39005476236343384f, 0.011393279768526554f), float2(-0.4075155258178711f, 0.0011986064491793513f),
    float2(-0.42462673783302307f, 0.004666748456656933f), float2(-0.42792534828186035f, 0.01088712364435196f), float2(-0.4331261217594147f, 0.005390767939388752f), float2(-0.42331844568252563f, -0.008457879535853863f),
    float2(-0.43606504797935486f, -0.017672430723905563f), float2(-0.4944445490837097f, -0.01970975659787655f), float2(-0.5840591192245483f, -0.014140262268483639f), float2(-0.6714086532592773f, -0.0027956070844084024f),
    float2(-0.4029587209224701f, 0.0813901349902153f), float2(-0.44411545991897583f, 0.002996360417455435f), float2(-0.4384365677833557f, -0.018390696495771408f), float2(-0.4386778771877289f, 0.00153372623026371f),
    float2(-0.43246564269065857f, -0.006464928388595581f), float2(-0.4422828257083893f, -0.024932999163866043f), float2(-0.43843182921409607f, -0.020330021157860756f), float2(-0.4381226599216461f, -0.04020863026380539f),
    float2(-0.418288916349411f, -0.05579008907079697f), float2(-0.41850611567497253f, -0.038088299334049225f), float2(-0.43582990765571594f, -0.0258034560829401f), float2(-0.46156206727027893f, -0.046154044568538666f),
    float2(-0.4612925946712494f, -0.051820918917655945f), float2(-0.4691530466079712f, -0.052133701741695404f), float2(-0.5244182348251343f, -0.05941520258784294f), float2(-0.6079401969909668f, -0.05812373012304306f),
    float2(-0.6872285008430481f, -0.04713701456785202f), float2(-0.4827080965042114f, 0.08690732717514038f), float2(-0.5216519832611084f, 0.009305903688073158f), float2(-0.5297687649726868f, 5.7166336773661897e-05f),
    float2(-0.516873300075531f, 0.01997276209294796f), float2(-0.5209667086601257f, 0.006477951537817717f), float2(-0.5356521606445312f, -0.020646654069423676f), float2(-0.5298348665237427f, -0.005450814496725798f),
    float2(-0.5144813656806946f, -0.02704445645213127f), float2(-0.4889054596424103f, -0.026915833353996277f), float2(-0.4842764139175415f, -0.009676419198513031f), float2(-0.4982098937034607f, -0.009400742128491402f),
    float2(-0.5160825848579407f, -0.04536066949367523f), float2(-0.5172252655029297f, -0.06000837683677673f), float2(-0.5270531177520752f, -0.06175181269645691f), float2(-0.582393229007721f, -0.07299661636352539f),
    float2(-0.6649702191352844f, -0.07978156208992004f), float2(-0.7400009632110596f, -0.07505347579717636f), float2(-0.57538902759552f, 0.09280724078416824f), float2(-0.568449854850769f, 0.0159258171916008f),
    float2(-0.578202486038208f, 0.0015372791094705462f), float2(-0.5883139371871948f, 0.010014776140451431f), float2(-0.5931193828582764f, -0.0021291631273925304f), float2(-0.5881239771842957f, -0.024538200348615646f),
    float2(-0.5847784876823425f, -0.010428122244775295f), float2(-0.5730592012405396f, -0.00105326680932194f), float2(-0.555793821811676f, 0.023412831127643585f), float2(-0.5563231706619263f, 0.0062083653174340725f),
    float2(-0.5609166622161865f, -0.011746149510145187f), float2(-0.5683826208114624f, -0.04423161968588829f), float2(-0.5756733417510986f, -0.07090359181165695f), float2(-0.5839701890945435f, -0.0768643394112587f),
    float2(-0.6322912573814392f, -0.09833459556102753f), float2(-0.7146123051643372f, -0.1190306544303894f), float2(-0.7858579158782959f, -0.11659815907478333f), float2(-0.5904284715652466f, 0.10449022799730301f),
    float2(-0.5788833498954773f, 0.027900075539946556f), float2(-0.5911909937858582f, 0.005696642212569714f), float2(-0.6058207154273987f, 0.011841336265206337f), float2(-0.6402856111526489f, 0.016655318439006805f),
    float2(-0.650135338306427f, -0.05285808816552162f), float2(-0.6196121573448181f, -0.06075993925333023f), float2(-0.6059339642524719f, -0.04601654037833214f), float2(-0.6124241948127747f, -0.050276778638362885f),
    float2(-0.6085070967674255f, -0.045379895716905594f), float2(-0.6036011576652527f, -0.05518200993537903f), float2(-0.6102267503738403f, -0.0868239551782608f), float2(-0.6167312264442444f, -0.10505703836679459f),
    float2(-0.6217562556266785f, -0.10845251381397247f), float2(-0.66066974401474f, -0.1435442566871643f), float2(-0.7420910596847534f, -0.19845442473888397f), float2(-0.802702784538269f, -0.20015060901641846f),
    float2(-0.6134790778160095f, 0.08525802940130234f), float2(-0.5991025567054749f, 0.01894312910735607f), float2(-0.5952423214912415f, -0.0010440078331157565f), float2(-0.6079573631286621f, -0.005553339142352343f),
    float2(-0.6320662498474121f, -0.0030195657163858414f), float2(-0.6499959826469421f, 0.015911512076854706f), float2(-0.651905357837677f, -0.06781347841024399f), float2(-0.629684329032898f, -0.07217971980571747f),
    float2(-0.6115329265594482f, -0.07695527374744415f), float2(-0.6208190321922302f, -0.09104181081056595f), float2(-0.6074027419090271f, -0.10202756524085999f), float2(-0.608536958694458f, -0.11980073153972626f),
    float2(-0.6247434616088867f, -0.12808699905872345f), float2(-0.6332367658615112f, -0.1483338624238968f), float2(-0.6614497303962708f, -0.2010156512260437f), float2(-0.7340421676635742f, -0.28326448798179626f),
    float2(-0.8032112121582031f, -0.31488004326820374f), float2(-0.6540406346321106f, 0.06567592918872833f), float2(-0.6394641995429993f, 0.013166762888431549f), float2(-0.6149174571037292f, -0.011648442596197128f),
    float2(-0.5855674743652344f, -0.008626078255474567f), float2(-0.6083771586418152f, -0.02867152914404869f), float2(-0.617174506187439f, -0.02390691451728344f), float2(-0.6278436779975891f, -0.04781866446137428f),
    float2(-0.6221266984939575f, -0.11124197393655777f), float2(-0.6022087335586548f, -0.09460364282131195f), float2(-0.5810257792472839f, -0.1284985989332199f), float2(-0.5845478773117065f, -0.13650308549404144f),
    float2(-0.6008185744285583f, -0.14147907495498657f), float2(-0.6405143141746521f, -0.1246149092912674f), float2(-0.6483563184738159f, -0.12753218412399292f), float2(-0.6554908156394958f, -0.21359139680862427f),
    float2(-0.7043313980102539f, -0.3279692232608795f), float2(-0.7521638870239258f, -0.3603203594684601f), float2(-0.6768892407417297f, 0.0565364807844162f), float2(-0.6682267785072327f, 0.01131766103208065f),
    float2(-0.6519447565078735f, -0.018151402473449707f), float2(-0.6157660484313965f, -0.018178759142756462f), float2(-0.6015334725379944f, -0.019144071266055107f), float2(-0.6337113380432129f, -0.04898799955844879f),
    float2(-0.6215094327926636f, -0.0621730238199234f), float2(-0.6087028980255127f, -0.08842823654413223f), float2(-0.6242169737815857f, -0.12474921345710754f), float2(-0.6293583512306213f, -0.1182343065738678f),
    float2(-0.6003646850585938f, -0.17808537185192108f), float2(-0.6102840900421143f, -0.183120995759964f), float2(-0.6365236043930054f, -0.19419638812541962f), float2(-0.6536261439323425f, -0.18508902192115784f),
    float2(-0.6694647073745728f, -0.21818600594997406f), float2(-0.7083352208137512f, -0.39514440298080444f), float2(-0.7335823774337769f, -0.4230140745639801f), float2(-0.679892361164093f, 0.05952882766723633f),
    float2(-0.6720574498176575f, 0.017907777801156044f), float2(-0.6635872721672058f, -0.014619308523833752f), float2(-0.6523057222366333f, -0.03173521161079407f), float2(-0.6424591541290283f, -0.040192365646362305f),
    float2(-0.6519455313682556f, -0.07233905047178268f), float2(-0.6397783160209656f, -0.10154490172863007f), float2(-0.6451438069343567f, -0.13270647823810577f), float2(-0.6436667442321777f, -0.2050049751996994f),
    float2(-0.6871280074119568f, -0.08805481344461441f), float2(-0.6615742444992065f, -0.019083140417933464f), float2(-0.658191442489624f, -0.09717455506324768f), float2(-0.6528760194778442f, -0.1550094038248062f),
    float2(-0.6710190773010254f, -0.24581165611743927f), float2(-0.6881438493728638f, -0.3384668529033661f), float2(-0.7167640328407288f, -0.4616486132144928f), float2(-0.7310235500335693f, -0.49896737933158875f),
    float2(-0.6693551540374756f, 0.06729962676763535f), float2(-0.661699652671814f, 0.02807295136153698f), float2(-0.6556220650672913f, -0.004572333302348852f), float2(-0.6524655222892761f, -0.02800060622394085f),
    float2(-0.6508932113647461f, -0.04547205567359924f), float2(-0.6538103818893433f, -0.06877736747264862f), float2(-0.657721221446991f, -0.09678180515766144f), float2(-0.6623815894126892f, -0.14090070128440857f),
    float2(-0.652479887008667f, -0.2220795750617981f), float2(-0.6570788025856018f, -0.327578067779541f), float2(-0.6702039837837219f, -0.0719207301735878f), float2(-0.6705520153045654f, -0.010217687115073204f),
    float2(-0.673577070236206f, -0.15554162859916687f), float2(-0.6865860819816589f, -0.17363546788692474f), float2(-0.6917232275009155f, -0.4491184651851654f), float2(-0.7272539138793945f, -0.5892197489738464f),
    float2(-0.753772497177124f, -0.7364025115966797f), float2(-0.6452994346618652f, 0.06690040975809097f), float2(-0.6388984322547913f, 0.03278656303882599f), float2(-0.6344825029373169f, 0.0030862651765346527f),
    float2(-0.633453905582428f, -0.01977366954088211f), float2(-0.6368318796157837f, -0.03959636390209198f), float2(-0.6428455710411072f, -0.05917860195040703f), float2(-0.6523830890655518f, -0.08330798894166946f),
    float2(-0.6616441011428833f, -0.11983324587345123f), float2(-0.6667261123657227f, -0.17755526304244995f), float2(-0.6706481575965881f, -0.28572139143943787f), float2(-0.6780430674552917f, -0.3748506009578705f),
    float2(-0.694758951663971f, -0.23976922035217285f), float2(-0.7074239253997803f, -0.35912320017814636f), float2(-0.7081728577613831f, -0.2757962644100189f), float2(-0.7111815214157104f, -0.24471016228199005f),
    float2(-0.7070082426071167f, -0.327381432056427f), float2(-0.7502739429473877f, -0.3703346252441406f), float2(-0.6113658547401428f, 0.054108116775751114f), float2(-0.6073698997497559f, 0.029443763196468353f),
    float2(-0.6057004332542419f, 0.006987797562032938f), float2(-0.607912003993988f, -0.012168366461992264f), float2(-0.6150467991828918f, -0.029996545985341072f), float2(-0.6259152293205261f, -0.04771241918206215f),
    float2(-0.6386538743972778f, -0.06815870851278305f), float2(-0.652578592300415f, -0.09924499690532684f), float2(-0.6715070009231567f, -0.15256810188293457f), float2(-0.6969018578529358f, -0.23946237564086914f),
    float2(-0.7153443098068237f, -0.3278990387916565f), float2(-0.7050690054893494f, -0.314481258392334f), float2(-0.7075510621070862f, -0.3113797605037689f), float2(-0.7110452651977539f, -0.2784571945667267f),
    float2(-0.7118196487426758f, -0.27038758993148804f), float2(-0.7435515522956848f, -0.2961193025112152f), float2(-0.8048206567764282f, -0.30677181482315063f), float2(-0.5802526473999023f, 0.036772388964891434f),
    float2(-0.5794951319694519f, 0.02245362289249897f), float2(-0.5798848271369934f, 0.008438518270850182f), float2(-0.5845650434494019f, -0.005524305161088705f), float2(-0.5950880646705627f, -0.020117636770009995f),
    float2(-0.6095792055130005f, -0.03608362004160881f), float2(-0.6247774958610535f, -0.05559944361448288f), float2(-0.6422033905982971f, -0.08523218333721161f), float2(-0.6651597619056702f, -0.1353711485862732f),
    float2(-0.6893986463546753f, -0.20777034759521484f), float2(-0.7024810314178467f, -0.28411540389060974f), float2(-0.6972680687904358f, -0.31933459639549255f), float2(-0.686739444732666f, -0.2929944694042206f),
    float2(-0.6808149814605713f, -0.27351197600364685f), float2(-0.657426118850708f, -0.24213473498821259f), float2(-0.6684247851371765f, -0.26746460795402527f), float2(-0.6998587846755981f, -0.2685711979866028f),
    float2(-0.561616837978363f, 0.022239794954657555f), float2(-0.5603917837142944f, 0.016001876443624496f), float2(-0.559918224811554f, 0.009024996310472488f), float2(-0.5643697381019592f, 0.0005688316887244582f),
    float2(-0.5767312049865723f, -0.010323969647288322f), float2(-0.594883918762207f, -0.024792194366455078f), float2(-0.6116162538528442f, -0.04458918049931526f), float2(-0.6298414468765259f, -0.07614585012197495f),
    float2(-0.6513419151306152f, -0.12666654586791992f), float2(-0.6724826693534851f, -0.19854968786239624f), float2(-0.6861197352409363f, -0.2833589017391205f), float2(-0.6883231401443481f, -0.3563280999660492f),
    float2(-0.6771602034568787f, -0.3670162856578827f), float2(-0.6577394604682922f, -0.3270912170410156f), float2(-0.6347448825836182f, -0.30704444646835327f), float2(-0.6220948696136475f, -0.29645904898643494f),
    float2(-0.6271158456802368f, -0.24305611848831177f), float2(-0.5564603209495544f, 0.010769350454211235f), float2(-0.5489200353622437f, 0.010590660385787487f), float2(-0.54304438829422f, 0.009468497708439827f),
    float2(-0.5452734231948853f, 0.006493671331554651f), float2(-0.5561119914054871f, 8.251232065958902e-05f), float2(-0.5734935998916626f, -0.012086049653589725f), float2(-0.5913159847259521f, -0.032918691635131836f),
    float2(-0.610880970954895f, -0.06820634752511978f), float2(-0.6320279240608215f, -0.12340542674064636f), float2(-0.6557302474975586f, -0.20209652185440063f), float2(-0.6799789667129517f, -0.30072182416915894f),
    float2(-0.6989967823028564f, -0.4031834900379181f), float2(-0.6945720911026001f, -0.4467793405056f), float2(-0.6487166881561279f, -0.38990336656570435f), float2(-0.6088702082633972f, -0.3536514639854431f),
    float2(-0.6018093824386597f, -0.32984086871147156f), float2(-0.6233305335044861f, -0.25712111592292786f), float2(-0.5541697144508362f, 0.0002548095944803208f), float2(-0.5388058423995972f, 0.005443034693598747f),
    float2(-0.5270411372184753f, 0.009936213493347168f), float2(-0.5260259509086609f, 0.012440089136362076f), float2(-0.5338761806488037f, 0.010725644417107105f), float2(-0.5481394529342651f, 0.0012634826125577092f),
    float2(-0.5658276677131653f, -0.020611736923456192f), float2(-0.5860052704811096f, -0.060504596680402756f), float2(-0.6099331974983215f, -0.12343538552522659f), float2(-0.640755295753479f, -0.21073929965496063f),
    float2(-0.676216721534729f, -0.31335705518722534f), float2(-0.7021684646606445f, -0.4051707983016968f), float2(-0.693131685256958f, -0.4426186680793762f), float2(-0.6353474259376526f, -0.40121299028396606f),
    float2(-0.5747637748718262f, -0.34576308727264404f), float2(-0.5718761086463928f, -0.3519793450832367f), float2(-0.625718891620636f, -0.37759333848953247f), float2(-0.4825901985168457f, 0.06484352797269821f),
    float2(-0.45930495858192444f, 0.0005284310900606215f), float2(-0.4518701136112213f, 0.040160614997148514f), float2(-0.45575737953186035f, 0.20074772834777832f), float2(-0.44820842146873474f, 0.18105286359786987f),
    float2(-0.46331003308296204f, 0.1913444697856903f), float2(-0.498665988445282f, 0.24630188941955566f), float2(-0.5140868425369263f, 0.23684728145599365f), float2(-0.53691565990448f, 0.2193223237991333f),
    float2(-0.5460568070411682f, 0.19821728765964508f), float2(-0.5462069511413574f, 0.1725962609052658f), float2(-0.512282133102417f, 0.1391213983297348f), float2(-0.48910588026046753f, 0.10693029314279556f),
    float2(-0.5062035918235779f, 0.07906609773635864f), float2(-0.5816899538040161f, 0.06814540922641754f), float2(-0.6717067360877991f, 0.07256112992763519f), float2(-0.6671395897865295f, 0.08110621571540833f),
    float2(-0.36795574426651f, 0.07829265296459198f), float2(-0.37858128547668457f, -0.00792450550943613f), float2(-0.3581920862197876f, -0.038913793861866f), float2(-0.3282391130924225f, -0.02666555903851986f),
    float2(-0.3618223965167999f, -0.015358413569629192f), float2(-0.3709977865219116f, -0.016121482476592064f), float2(-0.39945006370544434f, 0.005665941163897514f), float2(-0.401968389749527f, 0.0152535829693079f),
    float2(-0.40473878383636475f, 0.009078861214220524f), float2(-0.4138696789741516f, 0.013439005240797997f), float2(-0.4306947886943817f, 0.012785601429641247f), float2(-0.4433598518371582f, 0.004950366448611021f),
    float2(-0.45623403787612915f, -0.002097886987030506f), float2(-0.4701244831085205f, -0.013726280070841312f), float2(-0.5172110795974731f, -0.018730739131569862f), float2(-0.596281111240387f, -0.013409222476184368f),
    float2(-0.6728105545043945f, 0.0015317628858610988f), float2(-0.42636895179748535f, 0.08181113004684448f), float2(-0.4268856644630432f, 0.004595099948346615f), float2(-0.42118802666664124f, -0.029332289472222328f),
    float2(-0.426657110452652f, -0.025591466575860977f), float2(-0.44466641545295715f, -0.030866436660289764f), float2(-0.45157909393310547f, -0.03755277022719383f), float2(-0.454540491104126f, -0.04058913141489029f),
    float2(-0.4444938898086548f, -0.047900959849357605f), float2(-0.4247021973133087f, -0.05537008121609688f), float2(-0.4043644070625305f, -0.05392065644264221f), float2(-0.42397961020469666f, -0.046560756862163544f),
    float2(-0.4568021297454834f, -0.053900301456451416f), float2(-0.474978506565094f, -0.05443088710308075f), float2(-0.48369818925857544f, -0.05369948595762253f), float2(-0.5284392833709717f, -0.057334527373313904f),
    float2(-0.6168505549430847f, -0.05638613551855087f), float2(-0.7102051973342896f, -0.04701237753033638f), float2(-0.49383923411369324f, 0.08816400170326233f), float2(-0.4997697174549103f, 0.013098867610096931f),
    float2(-0.5072525143623352f, -0.007808429654687643f), float2(-0.5074829459190369f, -0.005331880878657103f), float2(-0.5172761678695679f, -0.01205274648964405f), float2(-0.5350965857505798f, -0.027314450591802597f),
    float2(-0.5305594205856323f, -0.029513517394661903f), float2(-0.5163512825965881f, -0.045138631016016006f), float2(-0.49980390071868896f, -0.045739755034446716f), float2(-0.47538521885871887f, -0.04224281385540962f),
    float2(-0.4845356345176697f, -0.03615971654653549f), float2(-0.5040991902351379f, -0.05205191671848297f), float2(-0.517370879650116f, -0.060210712254047394f), float2(-0.5302704572677612f, -0.060654167085886f),
    float2(-0.5751135349273682f, -0.07079818099737167f), float2(-0.6686200499534607f, -0.07812909781932831f), float2(-0.7655863761901855f, -0.07556365430355072f), float2(-0.5666518211364746f, 0.08311408013105392f),
    float2(-0.557001531124115f, 0.012180062010884285f), float2(-0.5615056157112122f, -0.00409071147441864f), float2(-0.5720270276069641f, 0.00011197089042980224f), float2(-0.570486307144165f, -0.015973811969161034f),
    float2(-0.5868699550628662f, -0.0453973188996315f), float2(-0.5852789282798767f, -0.020565271377563477f), float2(-0.5719455480575562f, -0.018089327961206436f), float2(-0.5628914833068848f, -0.004674785770475864f),
    float2(-0.5547671914100647f, -0.014959555119276047f), float2(-0.5570335984230042f, -0.016950182616710663f), float2(-0.5601686835289001f, -0.03771264851093292f), float2(-0.5663802623748779f, -0.05868829786777496f),
    float2(-0.5781776309013367f, -0.06876138597726822f), float2(-0.6198832392692566f, -0.08672603219747543f), float2(-0.708764374256134f, -0.10639638453722f), float2(-0.7999445796012878f, -0.11155667901039124f),
    float2(-0.5934450626373291f, 0.09246526658535004f), float2(-0.5828561186790466f, 0.02161587029695511f), float2(-0.588016927242279f, -0.0019246330484747887f), float2(-0.5998842716217041f, 0.003970118705183268f),
    float2(-0.6183851361274719f, -0.00923330057412386f), float2(-0.6203927993774414f, -0.07901264727115631f), float2(-0.6137163043022156f, -0.07968258857727051f), float2(-0.5995717644691467f, -0.035035453736782074f),
    float2(-0.5978407263755798f, -0.03263454884290695f), float2(-0.594153106212616f, -0.037937141954898834f), float2(-0.5956398248672485f, -0.04658236727118492f), float2(-0.5915324091911316f, -0.060499031096696854f),
    float2(-0.5987201929092407f, -0.0818975493311882f), float2(-0.6160444021224976f, -0.0976145789027214f), float2(-0.65373694896698f, -0.12225916981697083f), float2(-0.729600727558136f, -0.16603747010231018f),
    float2(-0.7904368042945862f, -0.17203058302402496f), float2(-0.6036361455917358f, 0.09750403463840485f), float2(-0.5866286754608154f, 0.028981979936361313f), float2(-0.6002478003501892f, -0.006970599759370089f),
    float2(-0.606804609298706f, -0.0040828762575984f), float2(-0.6218141913414001f, -0.004971650894731283f), float2(-0.6233351230621338f, -0.01347661018371582f), float2(-0.6336278319358826f, -0.11390871554613113f),
    float2(-0.6302157640457153f, -0.08763307332992554f), float2(-0.6138396859169006f, -0.08128757774829865f), float2(-0.6194279789924622f, -0.09367068856954575f), float2(-0.6176435947418213f, -0.10226239264011383f),
    float2(-0.6040762662887573f, -0.11182311177253723f), float2(-0.6080055236816406f, -0.12577883899211884f), float2(-0.6304992437362671f, -0.14970949292182922f), float2(-0.665401041507721f, -0.18450896441936493f),
    float2(-0.7375614047050476f, -0.25878608226776123f), float2(-0.7903019785881042f, -0.2726879119873047f), float2(-0.6366454362869263f, 0.07902762293815613f), float2(-0.6193422079086304f, 0.019708184525370598f),
    float2(-0.6131317615509033f, -0.014529752545058727f), float2(-0.6017050743103027f, -0.011258801445364952f), float2(-0.6210334897041321f, -0.02537139132618904f), float2(-0.6297198534011841f, -0.03473524749279022f),
    float2(-0.626736044883728f, -0.06350421905517578f), float2(-0.6278074383735657f, -0.1353660672903061f), float2(-0.6112419366836548f, -0.10717284679412842f), float2(-0.6095625162124634f, -0.11487627029418945f),
    float2(-0.626367449760437f, -0.1362425833940506f), float2(-0.6166446805000305f, -0.14703591167926788f), float2(-0.6170839071273804f, -0.15425674617290497f), float2(-0.6369221806526184f, -0.16811028122901917f),
    float2(-0.6618931293487549f, -0.21559616923332214f), float2(-0.7224549651145935f, -0.3271382749080658f), float2(-0.763970673084259f, -0.3384028673171997f), float2(-0.670072615146637f, 0.058138467371463776f),
    float2(-0.6585623621940613f, 0.010257123969495296f), float2(-0.6505619883537292f, -0.020337093621492386f), float2(-0.6273408532142639f, -0.021699395030736923f), float2(-0.613486647605896f, -0.017764639109373093f),
    float2(-0.6387436389923096f, -0.04576173797249794f), float2(-0.6351132392883301f, -0.06839459389448166f), float2(-0.6382260918617249f, -0.10477892309427261f), float2(-0.6264837384223938f, -0.17047956585884094f),
    float2(-0.6214642524719238f, -0.13409844040870667f), float2(-0.6092319488525391f, -0.18692642450332642f), float2(-0.6179507374763489f, -0.1939685344696045f), float2(-0.6495646834373474f, -0.17122644186019897f),
    float2(-0.6695656180381775f, -0.1692579835653305f), float2(-0.6775839924812317f, -0.20490184426307678f), float2(-0.709953248500824f, -0.3336870074272156f), float2(-0.7218707799911499f, -0.36528414487838745f),
    float2(-0.6845465898513794f, 0.04831874743103981f), float2(-0.675851047039032f, 0.00829154159873724f), float2(-0.671018660068512f, -0.022037116810679436f), float2(-0.661933183670044f, -0.033317048102617264f),
    float2(-0.6443794369697571f, -0.025669364258646965f), float2(-0.6538122296333313f, -0.0479104109108448f), float2(-0.6459132432937622f, -0.06900797039270401f), float2(-0.6454033255577087f, -0.0758344829082489f),
    float2(-0.6365213990211487f, -0.12949973344802856f), float2(-0.6545224785804749f, -0.1508583277463913f), float2(-0.6608718633651733f, -0.1440027356147766f), float2(-0.6409405469894409f, -0.22896605730056763f),
    float2(-0.65874844789505f, -0.2027517855167389f), float2(-0.6763386726379395f, -0.25410526990890503f), float2(-0.6886737942695618f, -0.2685094475746155f), float2(-0.7140964269638062f, -0.3356150984764099f),
    float2(-0.7293843626976013f, -0.4104583263397217f), float2(-0.6775478720664978f, 0.049793750047683716f), float2(-0.6724967956542969f, 0.014266889542341232f), float2(-0.6697065830230713f, -0.014741848222911358f),
    float2(-0.6690943837165833f, -0.03239719569683075f), float2(-0.6685763001441956f, -0.04109660163521767f), float2(-0.6715477108955383f, -0.060991015285253525f), float2(-0.6743508577346802f, -0.09558621793985367f),
    float2(-0.6742187142372131f, -0.12848375737667084f), float2(-0.6685561537742615f, -0.147382453083992f), float2(-0.6700419783592224f, -0.21770606935024261f), float2(-0.6950349807739258f, -0.08188512176275253f),
    float2(-0.6719064712524414f, -0.07538935542106628f), float2(-0.6713205575942993f, -0.21041427552700043f), float2(-0.6881608963012695f, -0.21068191528320312f), float2(-0.7059007883071899f, -0.37315401434898376f),
    float2(-0.7456655502319336f, -0.5882388353347778f), float2(-0.7828509211540222f, -0.6860759854316711f), float2(-0.6566112637519836f, 0.05302773416042328f), float2(-0.6541163325309753f, 0.021556327119469643f),
    float2(-0.6537184119224548f, -0.0055716256611049175f), float2(-0.6564877033233643f, -0.025102317333221436f), float2(-0.6620380282402039f, -0.04122735187411308f), float2(-0.6679421067237854f, -0.06163908168673515f),
    float2(-0.6779209971427917f, -0.09550007432699203f), float2(-0.6867490410804749f, -0.13417142629623413f), float2(-0.686451256275177f, -0.17383389174938202f), float2(-0.6894804239273071f, -0.2604062259197235f),
    float2(-0.7097876071929932f, -0.32728856801986694f), float2(-0.7060886025428772f, -0.01649223268032074f), float2(-0.7018000483512878f, -0.02743403986096382f), float2(-0.7040736675262451f, -0.2634846568107605f),
    float2(-0.7095046639442444f, -0.382820188999176f), float2(-0.7477646470069885f, -0.6943042874336243f), float2(-0.76735520362854f, -0.7716500163078308f), float2(-0.6269463300704956f, 0.048672862350940704f),
    float2(-0.6264148950576782f, 0.02366756461560726f), float2(-0.6286881566047668f, 0.0017229770310223103f), float2(-0.6340001225471497f, -0.016317646950483322f), float2(-0.6421760320663452f, -0.03320261463522911f),
    float2(-0.651416540145874f, -0.05222541093826294f), float2(-0.6620237231254578f, -0.07806465029716492f), float2(-0.6746215224266052f, -0.11379172652959824f), float2(-0.6916521191596985f, -0.16271232068538666f),
    float2(-0.7190336585044861f, -0.2419797033071518f), float2(-0.737515926361084f, -0.3718213140964508f), float2(-0.7258926630020142f, -0.4323454797267914f), float2(-0.7332309484481812f, -0.2801155149936676f),
    float2(-0.7459797263145447f, -0.5846228003501892f), float2(-0.7367615103721619f, -0.45146432518959045f), float2(-0.747514545917511f, -0.4429550766944885f), float2(-0.7331153750419617f, -0.4328252971172333f),
    float2(-0.5946008563041687f, 0.03674404323101044f), float2(-0.5974218249320984f, 0.021102972328662872f), float2(-0.6016986966133118f, 0.00627057533711195f), float2(-0.6087034344673157f, -0.00797233171761036f),
    float2(-0.6185084581375122f, -0.02245808206498623f), float2(-0.630544126033783f, -0.03910840302705765f), float2(-0.6435108184814453f, -0.06053566932678223f), float2(-0.6595659255981445f, -0.09346488118171692f),
    float2(-0.6832756996154785f, -0.14683951437473297f), float2(-0.7093709111213684f, -0.22577068209648132f), float2(-0.7197555899620056f, -0.3331637978553772f), float2(-0.708774745464325f, -0.4299851655960083f),
    float2(-0.7022315859794617f, -0.4367254078388214f), float2(-0.7042720913887024f, -0.4424431324005127f), float2(-0.6908876895904541f, -0.39632782340049744f), float2(-0.7148131132125854f, -0.4132545590400696f),
    float2(-0.6944481134414673f, -0.3646884858608246f), float2(-0.5696486234664917f, 0.02417701482772827f), float2(-0.573516309261322f, 0.016969507560133934f), float2(-0.5777205228805542f, 0.00898295920342207f),
    float2(-0.5839266777038574f, -0.00043513934360817075f), float2(-0.5949023365974426f, -0.011431572027504444f), float2(-0.610572338104248f, -0.02592196874320507f), float2(-0.6252468228340149f, -0.04586667940020561f),
    float2(-0.6416577100753784f, -0.07873853296041489f), float2(-0.6629955768585205f, -0.13343657553195953f), float2(-0.6840810775756836f, -0.2140851616859436f), float2(-0.6927983164787292f, -0.3157561123371124f),
    float2(-0.6883482336997986f, -0.42870819568634033f), float2(-0.6782867312431335f, -0.5089330077171326f), float2(-0.6683617830276489f, -0.48621824383735657f), float2(-0.6539841294288635f, -0.4775969088077545f),
    float2(-0.6356898546218872f, -0.4188266396522522f), float2(-0.5770630836486816f, -0.34211742877960205f), float2(-0.5544283390045166f, 0.013144091702997684f), float2(-0.5539205074310303f, 0.012440862134099007f),
    float2(-0.5544919371604919f, 0.010611658915877342f), float2(-0.5588511824607849f, 0.006703839637339115f), float2(-0.5691257119178772f, -1.661884380155243e-05f), float2(-0.5857064127922058f, -0.012079395353794098f),
    float2(-0.6013525128364563f, -0.03220474720001221f), float2(-0.615965723991394f, -0.06673938035964966f), float2(-0.6334668397903442f, -0.12357261031866074f), float2(-0.6520058512687683f, -0.20633697509765625f),
    float2(-0.6651322245597839f, -0.31018999218940735f), float2(-0.6719111204147339f, -0.4298032522201538f), float2(-0.6718782782554626f, -0.5357813835144043f), float2(-0.6474609971046448f, -0.5578385591506958f),
    float2(-0.611142098903656f, -0.569738507270813f), float2(-0.5967910885810852f, -0.48366793990135193f), float2(-0.6002662777900696f, -0.31082481145858765f), float2(-0.5439424514770508f, 0.0030097397975623608f),
    float2(-0.5364015102386475f, 0.007905012927949429f), float2(-0.5313370227813721f, 0.011900382116436958f), float2(-0.5327451229095459f, 0.013772081583738327f), float2(-0.5406339764595032f, 0.01181001402437687f),
    float2(-0.5536777377128601f, 0.0029889335855841637f), float2(-0.5688262581825256f, -0.017297642305493355f), float2(-0.5840602517127991f, -0.055024657398462296f), float2(-0.600089967250824f, -0.11598164588212967f),
    float2(-0.6184340715408325f, -0.20196224749088287f), float2(-0.637653648853302f, -0.30591338872909546f), float2(-0.6512396335601807f, -0.4113593101501465f), float2(-0.6474092602729797f, -0.4956188499927521f),
    float2(-0.6154937744140625f, -0.5372627973556519f), float2(-0.5672079920768738f, -0.5368443131446838f), float2(-0.5492125153541565f, -0.5119324326515198f), float2(-0.5903130173683167f, -0.49489516019821167f),
    float2(-0.5259627103805542f, 0.0763435810804367f), float2(-0.5085790157318115f, 0.0023306722287088633f), float2(-0.49311360716819763f, -0.004367572255432606f), float2(-0.5161486268043518f, 0.10975348204374313f),
    float2(-0.5217115879058838f, 0.18610568344593048f), float2(-0.48003631830215454f, 0.1267528384923935f), float2(-0.5254656076431274f, 0.1864837408065796f), float2(-0.5703265070915222f, 0.23401065170764923f),
    float2(-0.5955697298049927f, 0.2391514927148819f), float2(-0.5974135398864746f, 0.21224351227283478f), float2(-0.583629310131073f, 0.18780726194381714f), float2(-0.5436137914657593f, 0.14869733154773712f),
    float2(-0.5337290167808533f, 0.11823606491088867f), float2(-0.5616326928138733f, 0.08613624423742294f), float2(-0.6228010654449463f, 0.06394845247268677f), float2(-0.6846504807472229f, 0.06855513900518417f),
    float2(-0.6760854721069336f, 0.09670393913984299f), float2(-0.3984789550304413f, 0.07783762365579605f), float2(-0.38690081238746643f, -0.004675926640629768f), float2(-0.38609978556632996f, -0.040007371455430984f),
    float2(-0.39071449637413025f, -0.031783875077962875f), float2(-0.4235328137874603f, -0.009206581860780716f), float2(-0.4131912589073181f, -0.021945899352431297f), float2(-0.43500298261642456f, -0.004634755197912455f),
    float2(-0.46336841583251953f, 0.01867670938372612f), float2(-0.45625725388526917f, 0.024260984733700752f), float2(-0.4415743947029114f, 0.021850919350981712f), float2(-0.44502073526382446f, 0.014032161794602871f),
    float2(-0.4466027319431305f, 0.000724818033631891f), float2(-0.4618688225746155f, -0.0012831272324547172f), float2(-0.49477243423461914f, -0.007872319780290127f), float2(-0.5520426630973816f, -0.014423002488911152f),
    float2(-0.6222639083862305f, -0.010541272349655628f), float2(-0.6870627999305725f, 0.00808168388903141f), float2(-0.45579081773757935f, 0.076124407351017f), float2(-0.4200391471385956f, 0.004942442290484905f),
    float2(-0.4218422770500183f, -0.028304876759648323f), float2(-0.4396788477897644f, -0.03598516434431076f), float2(-0.469455361366272f, -0.0417042076587677f), float2(-0.4853140413761139f, -0.027912963181734085f),
    float2(-0.4852931797504425f, -0.03835051506757736f), float2(-0.4830915629863739f, -0.04500928148627281f), float2(-0.46809622645378113f, -0.04681222140789032f), float2(-0.42882511019706726f, -0.05265370383858681f),
    float2(-0.4118596613407135f, -0.06173161417245865f), float2(-0.42505088448524475f, -0.06744660437107086f), float2(-0.45677655935287476f, -0.06013450399041176f), float2(-0.49661991000175476f, -0.053525228053331375f),
    float2(-0.5485198497772217f, -0.052659567445516586f), float2(-0.6312339901924133f, -0.05098770186305046f), float2(-0.7303680777549744f, -0.04139991104602814f), float2(-0.5361800789833069f, 0.08616818487644196f),
    float2(-0.49644988775253296f, 0.014932503923773766f), float2(-0.5016269683837891f, -0.011280257254838943f), float2(-0.5031343698501587f, -0.019370010122656822f), float2(-0.5235295295715332f, -0.03903191536664963f),
    float2(-0.5481931567192078f, -0.042678847908973694f), float2(-0.5477122664451599f, -0.04442353546619415f), float2(-0.5416611433029175f, -0.050693579018116f), float2(-0.5316728949546814f, -0.05425712466239929f),
    float2(-0.5017350912094116f, -0.05669315904378891f), float2(-0.47098273038864136f, -0.06348667293787003f), float2(-0.4703293740749359f, -0.0713021382689476f), float2(-0.5016308426856995f, -0.07023791968822479f),
    float2(-0.5393407344818115f, -0.06431124359369278f), float2(-0.5824499130249023f, -0.06678412109613419f), float2(-0.665986180305481f, -0.06991741061210632f), float2(-0.7737160325050354f, -0.06684722751379013f),
    float2(-0.5818818807601929f, 0.08132156729698181f), float2(-0.5570048093795776f, 0.012508255429565907f), float2(-0.5555142760276794f, -0.00661550834774971f), float2(-0.5629060864448547f, -0.011460626497864723f),
    float2(-0.5581936836242676f, -0.036236755549907684f), float2(-0.5962170362472534f, -0.07030859589576721f), float2(-0.6118189096450806f, -0.04044732823967934f), float2(-0.5951667428016663f, -0.039797112345695496f),
    float2(-0.5860838294029236f, -0.04776689410209656f), float2(-0.5752983093261719f, -0.04162722826004028f), float2(-0.5586324334144592f, -0.040683429688215256f), float2(-0.5522649884223938f, -0.05285513028502464f),
    float2(-0.5561279058456421f, -0.0658770203590393f), float2(-0.578620195388794f, -0.07001693546772003f), float2(-0.6177628636360168f, -0.07995074987411499f), float2(-0.6886925101280212f, -0.08825215697288513f),
    float2(-0.7745746374130249f, -0.08782815933227539f), float2(-0.6042272448539734f, 0.07325635850429535f), float2(-0.5867906212806702f, 0.0134088434278965f), float2(-0.5849630832672119f, -0.006991764530539513f),
    float2(-0.597804069519043f, -0.008942506276071072f), float2(-0.6077299118041992f, -0.02697949856519699f), float2(-0.6146706342697144f, -0.08927179127931595f), float2(-0.6271180510520935f, -0.10750416666269302f),
    float2(-0.621723473072052f, -0.051692117005586624f), float2(-0.6145600080490112f, -0.05246150493621826f), float2(-0.6122207045555115f, -0.0568624883890152f), float2(-0.611018180847168f, -0.05354408547282219f),
    float2(-0.5952394008636475f, -0.057741280645132065f), float2(-0.5927037000656128f, -0.0758771076798439f), float2(-0.611423134803772f, -0.08863457292318344f), float2(-0.6502685546875f, -0.10264337062835693f),
    float2(-0.7201535701751709f, -0.13384169340133667f), float2(-0.7821032404899597f, -0.14180098474025726f), float2(-0.614337146282196f, 0.08397255837917328f), float2(-0.5900730490684509f, 0.02185443788766861f),
    float2(-0.5971620678901672f, -0.011217240244150162f), float2(-0.6141533255577087f, -0.012921608984470367f), float2(-0.6276922225952148f, -0.01707908697426319f), float2(-0.6280837059020996f, -0.03930479660630226f),
    float2(-0.6282057762145996f, -0.1591465324163437f), float2(-0.6307233572006226f, -0.1369214653968811f), float2(-0.6177543997764587f, -0.09420963376760483f), float2(-0.6172680258750916f, -0.1072031781077385f),
    float2(-0.6209774613380432f, -0.09714314341545105f), float2(-0.6150286793708801f, -0.09357243776321411f), float2(-0.6211333870887756f, -0.11714370548725128f), float2(-0.6395314335823059f, -0.139783576130867f),
    float2(-0.676855742931366f, -0.16419675946235657f), float2(-0.743068277835846f, -0.22238972783088684f), float2(-0.787677526473999f, -0.2300846427679062f), float2(-0.6326583623886108f, 0.08597300201654434f),
    float2(-0.6068704128265381f, 0.025077596306800842f), float2(-0.6059677004814148f, -0.012382974848151207f), float2(-0.6162862181663513f, -0.016571566462516785f), float2(-0.6288493275642395f, -0.020771414041519165f),
    float2(-0.6338415741920471f, -0.02762925811111927f), float2(-0.625f, -0.08078542351722717f), float2(-0.6298627853393555f, -0.1774386614561081f), float2(-0.6285308003425598f, -0.11880955100059509f),
    float2(-0.6186681389808655f, -0.11743182688951492f), float2(-0.6377649903297424f, -0.1244487389922142f), float2(-0.6369509696960449f, -0.13971342146396637f), float2(-0.6339033842086792f, -0.1816004365682602f),
    float2(-0.6491538882255554f, -0.20446719229221344f), float2(-0.6847353577613831f, -0.2391490489244461f), float2(-0.7446725964546204f, -0.3171885907649994f), float2(-0.7851458787918091f, -0.32723188400268555f),
    float2(-0.6626864671707153f, 0.070350281894207f), float2(-0.6435590982437134f, 0.017463458701968193f), float2(-0.6382978558540344f, -0.015650734305381775f), float2(-0.6378562450408936f, -0.024424079805612564f),
    float2(-0.6364266872406006f, -0.02897416427731514f), float2(-0.651265561580658f, -0.05321309342980385f), float2(-0.6600176095962524f, -0.08636271953582764f), float2(-0.650575578212738f, -0.1302558034658432f),
    float2(-0.6444932818412781f, -0.18953712284564972f), float2(-0.6348639726638794f, -0.15877580642700195f), float2(-0.6458919644355774f, -0.15986402332782745f), float2(-0.6514645218849182f, -0.17199307680130005f),
    float2(-0.6549926996231079f, -0.19013142585754395f), float2(-0.663533627986908f, -0.19919420778751373f), float2(-0.6870086193084717f, -0.22534242272377014f), float2(-0.7248139977455139f, -0.30831295251846313f),
    float2(-0.7521432638168335f, -0.3637051582336426f), float2(-0.6855271458625793f, 0.05229752138257027f), float2(-0.6752780079841614f, 0.008599827997386456f), float2(-0.6730377078056335f, -0.02170475572347641f),
    float2(-0.6729270219802856f, -0.032020483165979385f), float2(-0.661650538444519f, -0.027961840853095055f), float2(-0.6584188342094421f, -0.03751438111066818f), float2(-0.6654422283172607f, -0.07156236469745636f),
    float2(-0.673021674156189f, -0.08903239667415619f), float2(-0.6658510565757751f, -0.1468113362789154f), float2(-0.6588789224624634f, -0.23651911318302155f), float2(-0.6715157628059387f, -0.19309565424919128f),
    float2(-0.6576165556907654f, -0.2502921223640442f), float2(-0.667629063129425f, -0.23157013952732086f), float2(-0.6886910200119019f, -0.23840822279453278f), float2(-0.7059910297393799f, -0.24797023832798004f),
    float2(-0.7141249179840088f, -0.27522847056388855f), float2(-0.730316698551178f, -0.36485764384269714f), float2(-0.6861342191696167f, 0.044220492243766785f), float2(-0.6845936179161072f, 0.007138282060623169f),
    float2(-0.6857816576957703f, -0.020523525774478912f), float2(-0.689643383026123f, -0.03417360037565231f), float2(-0.6915208101272583f, -0.037422653287649155f), float2(-0.6835039854049683f, -0.03925039991736412f),
    float2(-0.6817494630813599f, -0.06745079159736633f), float2(-0.6775723099708557f, -0.11719765514135361f), float2(-0.6793098449707031f, -0.10755301266908646f), float2(-0.6838645935058594f, -0.15894432365894318f),
    float2(-0.6825286149978638f, -0.18870964646339417f), float2(-0.7019631862640381f, -0.2184710055589676f), float2(-0.6973318457603455f, -0.29608386754989624f), float2(-0.7055244445800781f, -0.2980918288230896f),
    float2(-0.7269483804702759f, -0.35955938696861267f), float2(-0.7299298048019409f, -0.37572580575942993f), float2(-0.7376282215118408f, -0.380842924118042f), float2(-0.6689450740814209f, 0.04348096251487732f),
    float2(-0.6730055212974548f, 0.011323489248752594f), float2(-0.6789712309837341f, -0.01472191046923399f), float2(-0.686562716960907f, -0.030773164704442024f), float2(-0.6942916512489319f, -0.04070758447051048f),
    float2(-0.6974319219589233f, -0.05498411878943443f), float2(-0.7009004950523376f, -0.0867844671010971f), float2(-0.7055837512016296f, -0.13462141156196594f), float2(-0.7016713619232178f, -0.15883877873420715f),
    float2(-0.6926344037055969f, -0.15912875533103943f), float2(-0.6992356777191162f, -0.24077264964580536f), float2(-0.7010551691055298f, -0.18826770782470703f), float2(-0.6960393786430359f, -0.20159092545509338f),
    float2(-0.7083285450935364f, -0.347794771194458f), float2(-0.715737521648407f, -0.42672255635261536f), float2(-0.7493368983268738f, -0.6368314027786255f), float2(-0.784400463104248f, -0.7097434997558594f),
    float2(-0.641218364238739f, 0.042813897132873535f), float2(-0.647622287273407f, 0.016496099531650543f), float2(-0.6568634510040283f, -0.005631971638649702f), float2(-0.6673972606658936f, -0.021837804466485977f),
    float2(-0.6780061721801758f, -0.03563101962208748f), float2(-0.6851902008056641f, -0.05400754138827324f), float2(-0.6918287873268127f, -0.08297864347696304f), float2(-0.7019265294075012f, -0.12413058429956436f),
    float2(-0.7122429609298706f, -0.16923034191131592f), float2(-0.722047746181488f, -0.22030901908874512f), float2(-0.7428796291351318f, -0.33832332491874695f), float2(-0.7363911867141724f, -0.4721684157848358f),
    float2(-0.7217621803283691f, 0.007886385545134544f), float2(-0.7216924428939819f, -0.04088199511170387f), float2(-0.7378575205802917f, -0.4806751608848572f), float2(-0.7347413301467896f, -0.8091972470283508f),
    float2(-0.725039541721344f, -0.727002739906311f), float2(-0.6071407794952393f, 0.03713797777891159f), float2(-0.6152387857437134f, 0.019023820757865906f), float2(-0.6257472038269043f, 0.002597074257209897f),
    float2(-0.6381271481513977f, -0.011733218096196651f), float2(-0.6501502394676208f, -0.025524763390421867f), float2(-0.6605812311172485f, -0.0426831990480423f), float2(-0.6713153719902039f, -0.06735900044441223f),
    float2(-0.6842613220214844f, -0.10468514263629913f), float2(-0.7038387656211853f, -0.16045546531677246f), float2(-0.7280288338661194f, -0.23754224181175232f), float2(-0.7401643395423889f, -0.33639028668403625f),
    float2(-0.7325584292411804f, -0.4675847291946411f), float2(-0.7259536981582642f, -0.5426493883132935f), float2(-0.7120684385299683f, -0.3360351622104645f), float2(-0.7129619121551514f, -0.7418837547302246f),
    float2(-0.7405929565429688f, -0.7328732013702393f), float2(-0.7050086855888367f, -0.5532053112983704f), float2(-0.5762114524841309f, 0.028717173263430595f), float2(-0.5845495462417603f, 0.01861494593322277f),
    float2(-0.5942273139953613f, 0.008329145610332489f), float2(-0.6053705215454102f, -0.0024215462617576122f), float2(-0.6169514656066895f, -0.013857323676347733f), float2(-0.6300497055053711f, -0.02885827049612999f),
    float2(-0.6436851024627686f, -0.051126498728990555f), float2(-0.6584978103637695f, -0.08739184588193893f), float2(-0.678432285785675f, -0.14663632214069366f), float2(-0.6989911198616028f, -0.23149879276752472f),
    float2(-0.7027535438537598f, -0.33518776297569275f), float2(-0.6919456720352173f, -0.4776676595211029f), float2(-0.6814130544662476f, -0.6687906980514526f), float2(-0.6748054623603821f, -0.7218207716941833f),
    float2(-0.6557075381278992f, -0.7960231900215149f), float2(-0.6543160080909729f, -0.7419053316116333f), float2(-0.6005680561065674f, -0.49023228883743286f), float2(-0.5519590973854065f, 0.019680719822645187f),
    float2(-0.5573803186416626f, 0.01647357828915119f), float2(-0.5639135241508484f, 0.012309771031141281f), float2(-0.571406364440918f, 0.006371860392391682f), float2(-0.58130943775177f, -0.0015414956724271178f),
    float2(-0.5948643088340759f, -0.014020253904163837f), float2(-0.6102177500724792f, -0.03552529960870743f), float2(-0.6238635182380676f, -0.07247454673051834f), float2(-0.6392566561698914f, -0.13309328258037567f),
    float2(-0.653952956199646f, -0.22058561444282532f), float2(-0.6603490710258484f, -0.3323277235031128f), float2(-0.6583656072616577f, -0.4713330566883087f), float2(-0.6531850695610046f, -0.6251024007797241f),
    float2(-0.6440815925598145f, -0.7341556549072266f), float2(-0.6181569695472717f, -0.8320631980895996f), float2(-0.5965965986251831f, -0.7718066573143005f), float2(-0.5046154260635376f, -0.4503956735134125f),
    float2(-0.5327861309051514f, 0.011030510999262333f), float2(-0.5320746898651123f, 0.01376492902636528f), float2(-0.5322496891021729f, 0.01550718117505312f), float2(-0.5349814295768738f, 0.015192809514701366f),
    float2(-0.5421577095985413f, 0.011601375415921211f), float2(-0.5531051158905029f, 0.0022932158317416906f), float2(-0.5665428042411804f, -0.017950627952814102f), float2(-0.5802077054977417f, -0.05639709532260895f),
    float2(-0.5937497615814209f, -0.12062176316976547f), float2(-0.6069315075874329f, -0.21383969485759735f), float2(-0.618043065071106f, -0.3291899263858795f), float2(-0.6238487362861633f, -0.446230947971344f),
    float2(-0.6207793951034546f, -0.5399948954582214f), float2(-0.6049603819847107f, -0.6062738299369812f), float2(-0.570131778717041f, -0.6460256576538086f), float2(-0.5310195684432983f, -0.6459338665008545f),
    float2(-0.5279959440231323f, -0.6326455473899841f), float2(-0.6221452355384827f, 0.07467535138130188f), float2(-0.6059749126434326f, 0.007352503482252359f), float2(-0.5891108512878418f, -0.010226020589470863f),
    float2(-0.6191334128379822f, 0.017692722380161285f), float2(-0.6030774712562561f, 0.12794052064418793f), float2(-0.5736269950866699f, 0.11619364470243454f), float2(-0.5740609169006348f, 0.11073637008666992f),
    float2(-0.6487876772880554f, 0.19190935790538788f), float2(-0.6950741410255432f, 0.23773351311683655f), float2(-0.7212408185005188f, 0.24311058223247528f), float2(-0.7022151947021484f, 0.2096329778432846f),
    float2(-0.6563721299171448f, 0.17190425097942352f), float2(-0.6320236325263977f, 0.13465505838394165f), float2(-0.6392269134521484f, 0.10051731020212173f), float2(-0.6820037364959717f, 0.07370161265134811f),
    float2(-0.7177528738975525f, 0.07605145871639252f), float2(-0.6979596614837646f, 0.11392676830291748f), float2(-0.4401007890701294f, 0.07334713637828827f), float2(-0.40991708636283875f, 0.0014152310322970152f),
    float2(-0.4431930184364319f, -0.038624513894319534f), float2(-0.4842086732387543f, -0.050174612551927567f), float2(-0.4993959665298462f, -0.02350098080933094f), float2(-0.49628835916519165f, -0.01677134446799755f),
    float2(-0.5094286799430847f, -0.018128054216504097f), float2(-0.5505136251449585f, 0.01721162721514702f), float2(-0.5487684011459351f, 0.03636389598250389f), float2(-0.5391374230384827f, 0.04567710682749748f),
    float2(-0.5283303260803223f, 0.03929905220866203f), float2(-0.5020836591720581f, 0.01953144371509552f), float2(-0.493539422750473f, 0.0026866041589528322f), float2(-0.5159120559692383f, -0.0054320599883794785f),
    float2(-0.5796310305595398f, -0.007911228574812412f), float2(-0.6518115997314453f, -0.0020660494919866323f), float2(-0.7281705737113953f, 0.020568545907735825f), float2(-0.46889442205429077f, 0.07230246812105179f),
    float2(-0.43585678935050964f, 0.010404814966022968f), float2(-0.4534915089607239f, -0.027371849864721298f), float2(-0.4774249792098999f, -0.04966546222567558f), float2(-0.5144294500350952f, -0.06238780915737152f),
    float2(-0.5479698777198792f, -0.03652055561542511f), float2(-0.55811607837677f, -0.029809655621647835f), float2(-0.5572887063026428f, -0.03954320773482323f), float2(-0.5411822199821472f, -0.041314832866191864f),
    float2(-0.5027301907539368f, -0.03648576885461807f), float2(-0.4607449173927307f, -0.04333820566534996f), float2(-0.43941664695739746f, -0.05622395500540733f), float2(-0.4475440979003906f, -0.06033824384212494f),
    float2(-0.48856279253959656f, -0.05641854926943779f), float2(-0.5566039681434631f, -0.0498184934258461f), float2(-0.6462456583976746f, -0.04369021952152252f), float2(-0.764657199382782f, -0.03222999721765518f),
    float2(-0.5778027772903442f, 0.08394480496644974f), float2(-0.516556441783905f, 0.018079906702041626f), float2(-0.5210139751434326f, -0.016098808497190475f), float2(-0.5262619853019714f, -0.036534711718559265f),
    float2(-0.5471816062927246f, -0.0635766014456749f), float2(-0.5914238691329956f, -0.06196901202201843f), float2(-0.5999861359596252f, -0.04878274351358414f), float2(-0.6009904146194458f, -0.04897434264421463f),
    float2(-0.5907551050186157f, -0.05824911221861839f), float2(-0.5531548857688904f, -0.054682083427906036f), float2(-0.5056178569793701f, -0.06543630361557007f), float2(-0.4761964976787567f, -0.07469101995229721f),
    float2(-0.48386767506599426f, -0.0775759369134903f), float2(-0.5275769829750061f, -0.07274357229471207f), float2(-0.589443564414978f, -0.0656597912311554f), float2(-0.6734546422958374f, -0.0598769374191761f),
    float2(-0.7814164757728577f, -0.053773183375597f), float2(-0.6393419504165649f, 0.08337100595235825f), float2(-0.5864983797073364f, 0.013286003842949867f), float2(-0.5703635811805725f, -0.012979774735867977f),
    float2(-0.5867882966995239f, -0.02778363786637783f), float2(-0.5830188989639282f, -0.05610305070877075f), float2(-0.6133336424827576f, -0.0983211100101471f), float2(-0.6475119590759277f, -0.08003050088882446f),
    float2(-0.6436043977737427f, -0.05039915814995766f), float2(-0.6312605738639832f, -0.06407348066568375f), float2(-0.6144511103630066f, -0.0625724047422409f), float2(-0.5899413824081421f, -0.06336995959281921f),
    float2(-0.5666160583496094f, -0.06996230036020279f), float2(-0.5589485168457031f, -0.08223850280046463f), float2(-0.5787261724472046f, -0.08333617448806763f), float2(-0.6294050216674805f, -0.08009116351604462f),
    float2(-0.6995328068733215f, -0.07702209800481796f), float2(-0.7694112658500671f, -0.06896739453077316f), float2(-0.6495395302772522f, 0.06293607503175735f), float2(-0.6188202500343323f, 0.005050577688962221f),
    float2(-0.6061829328536987f, -0.013432534411549568f), float2(-0.6228971481323242f, -0.020725082606077194f), float2(-0.6366013288497925f, -0.04736245051026344f), float2(-0.6349270939826965f, -0.11261735111474991f),
    float2(-0.6668803691864014f, -0.1626717895269394f), float2(-0.6763320565223694f, -0.08141249418258667f), float2(-0.6671263575553894f, -0.08296230435371399f), float2(-0.6589697599411011f, -0.08346454054117203f),
    float2(-0.6496740579605103f, -0.07493805885314941f), float2(-0.626365065574646f, -0.07366175204515457f), float2(-0.6101388335227966f, -0.08896157145500183f), float2(-0.6167289614677429f, -0.09830412268638611f),
    float2(-0.6619370579719543f, -0.10305114835500717f), float2(-0.7283674478530884f, -0.11174797266721725f), float2(-0.7798765897750854f, -0.10605433583259583f), float2(-0.6393895149230957f, 0.06349097937345505f),
    float2(-0.6062492728233337f, 0.009219227358698845f), float2(-0.6072800159454346f, -0.015657896175980568f), float2(-0.6291171908378601f, -0.021517181769013405f), float2(-0.6523492932319641f, -0.03581249713897705f),
    float2(-0.6447765827178955f, -0.0746881514787674f), float2(-0.6391152143478394f, -0.18430624902248383f), float2(-0.6626908779144287f, -0.19488272070884705f), float2(-0.6662338376045227f, -0.13919028639793396f),
    float2(-0.6553031206130981f, -0.13324694335460663f), float2(-0.6499355435371399f, -0.11575528234243393f), float2(-0.6457776427268982f, -0.10014598816633224f), float2(-0.6406636834144592f, -0.11138253659009933f),
    float2(-0.6496953964233398f, -0.13191962242126465f), float2(-0.6853475570678711f, -0.1471104770898819f), float2(-0.7510201334953308f, -0.17457665503025055f), float2(-0.8002768754959106f, -0.18576711416244507f),
    float2(-0.6434226632118225f, 0.07768312096595764f), float2(-0.6041091084480286f, 0.018711239099502563f), float2(-0.593908429145813f, -0.017381474375724792f), float2(-0.619768500328064f, -0.02651314251124859f),
    float2(-0.654554545879364f, -0.036881931126117706f), float2(-0.6597968935966492f, -0.04930669814348221f), float2(-0.6358177065849304f, -0.11016833037137985f), float2(-0.6311808824539185f, -0.226802259683609f),
    float2(-0.6540892124176025f, -0.19852131605148315f), float2(-0.6509286165237427f, -0.15801985561847687f), float2(-0.6513932347297668f, -0.15271475911140442f), float2(-0.6478546261787415f, -0.12556388974189758f),
    float2(-0.6495444774627686f, -0.15138830244541168f), float2(-0.6714429259300232f, -0.19414734840393066f), float2(-0.7043361067771912f, -0.23099066317081451f), float2(-0.7611117362976074f, -0.2754949927330017f),
    float2(-0.8075438737869263f, -0.29537084698677063f), float2(-0.6667667627334595f, 0.07926267385482788f), float2(-0.6348769068717957f, 0.02343808114528656f), float2(-0.6170932054519653f, -0.016291558742523193f),
    float2(-0.630218505859375f, -0.029705898836255074f), float2(-0.6555132269859314f, -0.03838835284113884f), float2(-0.6724490523338318f, -0.06078508868813515f), float2(-0.6745006442070007f, -0.09214672446250916f),
    float2(-0.6464788317680359f, -0.14509527385234833f), float2(-0.642816960811615f, -0.22653532028198242f), float2(-0.6549609303474426f, -0.17081701755523682f), float2(-0.6634808778762817f, -0.167830690741539f),
    float2(-0.6703001856803894f, -0.15796074271202087f), float2(-0.665046215057373f, -0.18822237849235535f), float2(-0.6842811703681946f, -0.24199174344539642f), float2(-0.7166809439659119f, -0.27125343680381775f),
    float2(-0.7681334614753723f, -0.3476356565952301f), float2(-0.8021770119667053f, -0.37404346466064453f), float2(-0.6907864212989807f, 0.06606048345565796f), float2(-0.6753019690513611f, 0.01755424775183201f),
    float2(-0.6681442260742188f, -0.01700594834983349f), float2(-0.6728094220161438f, -0.028712619096040726f), float2(-0.6806663274765015f, -0.035505589097738266f), float2(-0.6795979738235474f, -0.05200409144163132f),
    float2(-0.6907230615615845f, -0.086339071393013f), float2(-0.6988431215286255f, -0.12132175266742706f), float2(-0.6865005493164062f, -0.1774495393037796f), float2(-0.6764587759971619f, -0.2761222720146179f),
    float2(-0.6890631318092346f, -0.25929489731788635f), float2(-0.690935492515564f, -0.2197885662317276f), float2(-0.68972247838974f, -0.22055013477802277f), float2(-0.6947685480117798f, -0.25160902738571167f),
    float2(-0.7200031280517578f, -0.29311731457710266f), float2(-0.7457664012908936f, -0.3342515528202057f), float2(-0.7607381939888f, -0.3629540801048279f), float2(-0.6958902478218079f, 0.05205339193344116f),
    float2(-0.6972492337226868f, 0.010694831609725952f), float2(-0.7008591294288635f, -0.018446059897542f), float2(-0.7117976546287537f, -0.030109163373708725f), float2(-0.7213766574859619f, -0.03488917648792267f),
    float2(-0.7134413719177246f, -0.04208456352353096f), float2(-0.7057381272315979f, -0.06250196695327759f), float2(-0.7071664333343506f, -0.10607893764972687f), float2(-0.7076594829559326f, -0.13607096672058105f),
    float2(-0.705349862575531f, -0.20023111999034882f), float2(-0.7061406970024109f, -0.31932851672172546f), float2(-0.7125871181488037f, -0.2510894536972046f), float2(-0.716210663318634f, -0.2837999761104584f),
    float2(-0.7163869142532349f, -0.3034766614437103f), float2(-0.7318868041038513f, -0.3771313726902008f), float2(-0.7383483648300171f, -0.353569358587265f), float2(-0.7409651279449463f, -0.35198974609375f),
    float2(-0.6817381381988525f, 0.04370108246803284f), float2(-0.6942106485366821f, 0.007768087089061737f), float2(-0.706039309501648f, -0.01910160481929779f), float2(-0.7196578979492188f, -0.03367830812931061f),
    float2(-0.7351387143135071f, -0.04071422293782234f), float2(-0.7411596775054932f, -0.052885498851537704f), float2(-0.7377543449401855f, -0.07390371710062027f), float2(-0.7248241305351257f, -0.10380973666906357f),
    float2(-0.7222723960876465f, -0.155304953455925f), float2(-0.7121831178665161f, -0.15041254460811615f), float2(-0.7160384058952332f, -0.2268122136592865f), float2(-0.7131453156471252f, -0.332622230052948f),
    float2(-0.7216424345970154f, -0.33499693870544434f), float2(-0.7322483658790588f, -0.4203365743160248f), float2(-0.7419864535331726f, -0.4718918800354004f), float2(-0.7729196548461914f, -0.5789746642112732f),
    float2(-0.7495671510696411f, -0.4899946451187134f), float2(-0.6547467708587646f, 0.04274684190750122f), float2(-0.6705098152160645f, 0.01204752642661333f), float2(-0.6873727440834045f, -0.01186739094555378f),
    float2(-0.7043120861053467f, -0.02763681299984455f), float2(-0.7214332222938538f, -0.03845807909965515f), float2(-0.7314212918281555f, -0.0534946583211422f), float2(-0.735598623752594f, -0.08289945870637894f),
    float2(-0.7362642884254456f, -0.1228916272521019f), float2(-0.732020914554596f, -0.16178223490715027f), float2(-0.721605658531189f, -0.19727516174316406f), float2(-0.7077294588088989f, -0.22661471366882324f),
    float2(-0.7102681398391724f, -0.35972002148628235f), float2(-0.7147015333175659f, -0.3761546313762665f), float2(-0.7006577849388123f, -0.27761873602867126f), float2(-0.7227015495300293f, -0.5857880115509033f),
    float2(-0.7239804863929749f, -0.812174916267395f), float2(-0.7501506805419922f, -0.7593849897384644f), float2(-0.6204854249954224f, 0.043194472789764404f), float2(-0.6353040933609009f, 0.018491866067051888f),
    float2(-0.6523700952529907f, -0.0015990525716915727f), float2(-0.6712900996208191f, -0.016567112877964973f), float2(-0.6893311142921448f, -0.02942008338868618f), float2(-0.7018970251083374f, -0.04646700248122215f),
    float2(-0.7105617523193359f, -0.07527385652065277f), float2(-0.7163735628128052f, -0.11650201678276062f), float2(-0.7239106297492981f, -0.16681119799613953f), float2(-0.7260504364967346f, -0.22895056009292603f),
    float2(-0.7173641920089722f, -0.3062167763710022f), float2(-0.7159186601638794f, -0.43511512875556946f), float2(-0.704064667224884f, -0.6677926182746887f), float2(-0.6821242570877075f, -0.0657457560300827f),
    float2(-0.6824356317520142f, 0.04670896381139755f), float2(-0.7047768831253052f, -0.7204121351242065f), float2(-0.6592169404029846f, -0.8590170741081238f), float2(-0.5871613621711731f, 0.039316482841968536f),
    float2(-0.5989639163017273f, 0.022589776664972305f), float2(-0.6124399900436401f, 0.0076242489740252495f), float2(-0.6275957822799683f, -0.005267576780170202f), float2(-0.6424210667610168f, -0.01785944774746895f),
    float2(-0.655633807182312f, -0.03463447466492653f), float2(-0.6673251986503601f, -0.06075701490044594f), float2(-0.6780909895896912f, -0.1011870801448822f), float2(-0.6921461820602417f, -0.16193702816963196f),
    float2(-0.7035472393035889f, -0.2472265064716339f), float2(-0.6987105011940002f, -0.34950658679008484f), float2(-0.6868380308151245f, -0.4814661741256714f), float2(-0.6721674203872681f, -0.7219428420066833f),
    float2(-0.6614856123924255f, -0.8883514404296875f), float2(-0.6285692453384399f, -0.3673921227455139f), float2(-0.6678805947303772f, -1.0f), float2(-0.5999345183372498f, -0.7893384099006653f),
    float2(-0.5588347911834717f, 0.0328894779086113f), float2(-0.5657896399497986f, 0.023981554433703423f), float2(-0.5730172991752625f, 0.014966007322072983f), float2(-0.5809134840965271f, 0.00565773481503129f),
    float2(-0.5898487567901611f, -0.004459361080080271f), float2(-0.6002785563468933f, -0.018649784848093987f), float2(-0.6124786734580994f, -0.04228769987821579f), float2(-0.6255693435668945f, -0.08253209292888641f),
    float2(-0.6408706307411194f, -0.14792659878730774f), float2(-0.6549198031425476f, -0.2424638718366623f), float2(-0.6593201160430908f, -0.3623608946800232f), float2(-0.6533918380737305f, -0.5084710717201233f),
    float2(-0.6420892477035522f, -0.7127220034599304f), float2(-0.6306947469711304f, -0.8931217789649963f), float2(-0.6147249341011047f, -0.5840330719947815f), float2(-0.5910567045211792f, -1.0f),
    float2(-0.4541081488132477f, -0.7280990481376648f), float2(-0.5362928509712219f, 0.026471735909581184f), float2(-0.5346419811248779f, 0.02402672730386257f), float2(-0.5328803658485413f, 0.020849227905273438f),
    float2(-0.5321515798568726f, 0.016468701884150505f), float2(-0.534447968006134f, 0.010190261527895927f), float2(-0.5404465198516846f, -0.000424215744715184f), float2(-0.5506333708763123f, -0.021243996918201447f),
    float2(-0.5644407272338867f, -0.06131657585501671f), float2(-0.5809400081634521f, -0.13094155490398407f), float2(-0.5978243947029114f, -0.2364710569381714f), float2(-0.6094141602516174f, -0.37203726172447205f),
    float2(-0.6092594861984253f, -0.5083776712417603f), float2(-0.5997706651687622f, -0.5908924341201782f), float2(-0.588080108165741f, -0.5688903331756592f), float2(-0.5671535730361938f, -0.5150078535079956f),
    float2(-0.5107730627059937f, -0.6509126424789429f), float2(-0.4384429454803467f, -0.8140382170677185f), float2(-0.7911859154701233f, 0.06305127590894699f), float2(-0.7522614598274231f, 0.0012240791693329811f),
    float2(-0.7592611908912659f, -0.03102176822721958f), float2(-0.7949186563491821f, -0.05519185587763786f), float2(-0.7728257775306702f, 0.02652035839855671f), float2(-0.7673003673553467f, 0.13566578924655914f),
    float2(-0.7373271584510803f, 0.1287992000579834f), float2(-0.770254909992218f, 0.1569257378578186f), float2(-0.8344327807426453f, 0.2244679033756256f), float2(-0.8956979513168335f, 0.2785922884941101f),
    float2(-0.867051362991333f, 0.2328096628189087f), float2(-0.8300054669380188f, 0.19168463349342346f), float2(-0.7977281212806702f, 0.15033049881458282f), float2(-0.7701529860496521f, 0.11318652331829071f),
    float2(-0.7746749520301819f, 0.08811044692993164f), float2(-0.8011408448219299f, 0.08801230043172836f), float2(-0.8081429600715637f, 0.13120536506175995f), float2(-0.5062879323959351f, 0.0721888616681099f),
    float2(-0.4831339418888092f, 0.009245247580111027f), float2(-0.5781399607658386f, -0.02975674346089363f), float2(-0.6551701426506042f, -0.0636085793375969f), float2(-0.6624680757522583f, -0.06745536625385284f),
    float2(-0.6729118824005127f, -0.003766109934076667f), float2(-0.6927552819252014f, 0.011808723211288452f), float2(-0.6790192723274231f, 0.024800259619951248f), float2(-0.6811127066612244f, 0.04463057219982147f),
    float2(-0.6813478469848633f, 0.07173345237970352f), float2(-0.656501293182373f, 0.07552053779363632f), float2(-0.6254164576530457f, 0.054933007806539536f), float2(-0.6042792797088623f, 0.020659314468503f),
    float2(-0.5947586297988892f, 0.0014879510272294283f), float2(-0.621485710144043f, -0.0029758482705801725f), float2(-0.6940514445304871f, 0.0024797217920422554f), float2(-0.7923772931098938f, 0.028343312442302704f),
    float2(-0.5253865122795105f, 0.0771612673997879f), float2(-0.49100279808044434f, 0.017864353954792023f), float2(-0.5362558960914612f, -0.02130717970430851f), float2(-0.5963260531425476f, -0.05439575016498566f),
    float2(-0.6403074264526367f, -0.08846458792686462f), float2(-0.6871164441108704f, -0.058699313551187515f), float2(-0.7223320603370667f, -0.020842332392930984f), float2(-0.6928557753562927f, -0.029100673273205757f),
    float2(-0.6639188528060913f, -0.03404420241713524f), float2(-0.6280022859573364f, -0.022532889619469643f), float2(-0.5807633399963379f, -0.01463286392390728f), float2(-0.5482316613197327f, -0.02010924369096756f),
    float2(-0.5336222052574158f, -0.03774528577923775f), float2(-0.5455242395401001f, -0.04881535843014717f), float2(-0.5872906446456909f, -0.04835930094122887f), float2(-0.676270604133606f, -0.042308807373046875f),
    float2(-0.8069353103637695f, -0.027375368401408195f), float2(-0.6671290397644043f, 0.08199848234653473f), float2(-0.5683240294456482f, 0.021388862282037735f), float2(-0.5659789443016052f, -0.0165078267455101f),
    float2(-0.6001686453819275f, -0.046897560358047485f), float2(-0.6345184445381165f, -0.08807975798845291f), float2(-0.7012310028076172f, -0.10428079217672348f), float2(-0.723842203617096f, -0.07170580327510834f),
    float2(-0.716252863407135f, -0.054293837398290634f), float2(-0.6995624303817749f, -0.05351666361093521f), float2(-0.6606420874595642f, -0.05156124010682106f), float2(-0.6145868301391602f, -0.053864091634750366f),
    float2(-0.5789059400558472f, -0.05713587999343872f), float2(-0.5605530738830566f, -0.0634591206908226f), float2(-0.5726126432418823f, -0.07040335237979889f), float2(-0.624126136302948f, -0.06866145133972168f),
    float2(-0.7119079828262329f, -0.05919918790459633f), float2(-0.8141610622406006f, -0.046150363981723785f), float2(-0.7712565660476685f, 0.07882437109947205f), float2(-0.6535986661911011f, 0.014622393064200878f),
    float2(-0.6202818155288696f, -0.015391678549349308f), float2(-0.6428055763244629f, -0.038803473114967346f), float2(-0.6600497364997864f, -0.0809706300497055f), float2(-0.691676139831543f, -0.14446799457073212f),
    float2(-0.7421644926071167f, -0.14742763340473175f), float2(-0.7467620968818665f, -0.0827622041106224f), float2(-0.7387053966522217f, -0.07022424787282944f), float2(-0.7162714004516602f, -0.07137131690979004f),
    float2(-0.683833122253418f, -0.07228473573923111f), float2(-0.648889422416687f, -0.07531988620758057f), float2(-0.6262439489364624f, -0.08241782337427139f), float2(-0.6235068440437317f, -0.08827615529298782f),
    float2(-0.661594033241272f, -0.0853104516863823f), float2(-0.7442174553871155f, -0.07630467414855957f), float2(-0.8132101893424988f, -0.05863039940595627f), float2(-0.7829768657684326f, 0.05523284152150154f),
    float2(-0.7199754118919373f, 0.00029616098618134856f), float2(-0.6881144046783447f, -0.017681937664747238f), float2(-0.6955810189247131f, -0.033697254955768585f), float2(-0.7157008051872253f, -0.07230599224567413f),
    float2(-0.7002445459365845f, -0.1435692012310028f), float2(-0.74513179063797f, -0.22444653511047363f), float2(-0.7768097519874573f, -0.146221324801445f), float2(-0.7754308581352234f, -0.11223798245191574f),
    float2(-0.7674400210380554f, -0.11866876482963562f), float2(-0.7453873753547668f, -0.10427307337522507f), float2(-0.7182297110557556f, -0.09714413434267044f), float2(-0.6811370253562927f, -0.098152294754982f),
    float2(-0.6577854752540588f, -0.10991661995649338f), float2(-0.6785207986831665f, -0.11187060177326202f), float2(-0.7561692595481873f, -0.10510311275720596f), float2(-0.8172257542610168f, -0.08128553628921509f),
    float2(-0.7315330505371094f, 0.052450086921453476f), float2(-0.6979108452796936f, 0.0018186261877417564f), float2(-0.7109887599945068f, -0.01879664696753025f), float2(-0.7152649164199829f, -0.03142238408327103f),
    float2(-0.7153019905090332f, -0.0552566796541214f), float2(-0.7078726291656494f, -0.1122116670012474f), float2(-0.7100335359573364f, -0.22819317877292633f), float2(-0.7562897205352783f, -0.2875344753265381f),
    float2(-0.7768187522888184f, -0.19238588213920593f), float2(-0.7746984958648682f, -0.1883791834115982f), float2(-0.7519185543060303f, -0.16149908304214478f), float2(-0.7266820073127747f, -0.12715160846710205f),
    float2(-0.7024745345115662f, -0.12190014123916626f), float2(-0.6806023120880127f, -0.14013268053531647f), float2(-0.6884703636169434f, -0.15312179923057556f), float2(-0.7598227858543396f, -0.1516861468553543f),
    float2(-0.8309434056282043f, -0.14303672313690186f), float2(-0.6841740012168884f, 0.0674302950501442f), float2(-0.6398422122001648f, 0.011835834011435509f), float2(-0.6376342177391052f, -0.02076578140258789f),
    float2(-0.6782325506210327f, -0.0341317355632782f), float2(-0.710803747177124f, -0.048399362713098526f), float2(-0.723052978515625f, -0.08074047416448593f), float2(-0.7024121284484863f, -0.15882059931755066f),
    float2(-0.6937503814697266f, -0.2953653633594513f), float2(-0.735771656036377f, -0.31863096356391907f), float2(-0.7536010146141052f, -0.2713764011859894f), float2(-0.7267682552337646f, -0.22687113285064697f),
    float2(-0.7097545862197876f, -0.17507702112197876f), float2(-0.7038894295692444f, -0.1639956533908844f), float2(-0.699942946434021f, -0.189702570438385f), float2(-0.7040876746177673f, -0.20952071249485016f),
    float2(-0.7617013454437256f, -0.21807919442653656f), float2(-0.8262678384780884f, -0.21955589950084686f), float2(-0.6864817142486572f, 0.07979048043489456f), float2(-0.6461305022239685f, 0.022958744317293167f),
    float2(-0.615379273891449f, -0.019459804520010948f), float2(-0.6380586624145508f, -0.03709079697728157f), float2(-0.6878644824028015f, -0.045389872044324875f), float2(-0.7229993343353271f, -0.07116691768169403f),
    float2(-0.7323966026306152f, -0.1171998456120491f), float2(-0.6985108256340027f, -0.1952349692583084f), float2(-0.69541335105896f, -0.3249219059944153f), float2(-0.7173383235931396f, -0.2830091416835785f),
    float2(-0.7208009958267212f, -0.24538365006446838f), float2(-0.731510579586029f, -0.26562678813934326f), float2(-0.7121569514274597f, -0.22677081823349f), float2(-0.7217820286750793f, -0.24693189561367035f),
    float2(-0.744024395942688f, -0.2709462344646454f), float2(-0.7955926656723022f, -0.3226938843727112f), float2(-0.849098801612854f, -0.34009742736816406f), float2(-0.7075833678245544f, 0.07742395251989365f),
    float2(-0.6852193474769592f, 0.025318464264273643f), float2(-0.6587631106376648f, -0.014666639268398285f), float2(-0.6484687924385071f, -0.03603753447532654f), float2(-0.6726759672164917f, -0.04522694647312164f),
    float2(-0.7054200172424316f, -0.06414906680583954f), float2(-0.7371535897254944f, -0.09750883281230927f), float2(-0.7388588786125183f, -0.14440082013607025f), float2(-0.7268487811088562f, -0.2374383509159088f),
    float2(-0.7304531931877136f, -0.39702388644218445f), float2(-0.7310724258422852f, -0.325305312871933f), float2(-0.734161913394928f, -0.2857278883457184f), float2(-0.7289157509803772f, -0.2776009738445282f),
    float2(-0.7289882898330688f, -0.29528358578681946f), float2(-0.7489569187164307f, -0.3373429477214813f), float2(-0.7961881160736084f, -0.38390201330184937f), float2(-0.8319472670555115f, -0.38961318135261536f),
    float2(-0.7187875509262085f, 0.06542176753282547f), float2(-0.7131384015083313f, 0.02031056210398674f), float2(-0.7084354162216187f, -0.013375973328948021f), float2(-0.7161348462104797f, -0.03227981925010681f),
    float2(-0.7290928363800049f, -0.040788546204566956f), float2(-0.7375243902206421f, -0.05170588567852974f), float2(-0.7362112402915955f, -0.07268201559782028f), float2(-0.7470834255218506f, -0.12731222808361053f),
    float2(-0.7525503039360046f, -0.1687481701374054f), float2(-0.7481651306152344f, -0.2688625752925873f), float2(-0.7500929832458496f, -0.44548657536506653f), float2(-0.7511632442474365f, -0.4066234827041626f),
    float2(-0.7526909708976746f, -0.3754413425922394f), float2(-0.7516497373580933f, -0.3579557240009308f), float2(-0.7523020505905151f, -0.38968437910079956f), float2(-0.7736164927482605f, -0.4445355534553528f),
    float2(-0.7850940227508545f, -0.4085196256637573f), float2(-0.6999354362487793f, 0.05372316390275955f), float2(-0.7129098773002625f, 0.013577780686318874f), float2(-0.7244424223899841f, -0.01601511798799038f),
    float2(-0.7438706755638123f, -0.03331848606467247f), float2(-0.7818389534950256f, -0.0411834791302681f), float2(-0.8109196424484253f, -0.051529280841350555f), float2(-0.7954590320587158f, -0.0701289176940918f),
    float2(-0.7707838416099548f, -0.10329490154981613f), float2(-0.7613819241523743f, -0.15495705604553223f), float2(-0.7763583064079285f, -0.24592255055904388f), float2(-0.7581019997596741f, -0.3115333914756775f),
    float2(-0.7587770223617554f, -0.5333755612373352f), float2(-0.7465320825576782f, -0.474669486284256f), float2(-0.7522178888320923f, -0.45192211866378784f), float2(-0.7498379349708557f, -0.47883889079093933f),
    float2(-0.7694762945175171f, -0.5640168190002441f), float2(-0.7360524535179138f, -0.4481544494628906f), float2(-0.6663113832473755f, 0.05179712548851967f), float2(-0.6902368664741516f, 0.014299549162387848f),
    float2(-0.7104527950286865f, -0.013183198869228363f), float2(-0.7341136336326599f, -0.030390262603759766f), float2(-0.7681415677070618f, -0.04087844118475914f), float2(-0.802781879901886f, -0.05606160685420036f),
    float2(-0.8103040456771851f, -0.08485980331897736f), float2(-0.8026167750358582f, -0.1232575923204422f), float2(-0.7618167400360107f, -0.14289014041423798f), float2(-0.7549673318862915f, -0.2426474690437317f),
    float2(-0.735967218875885f, -0.2727615237236023f), float2(-0.7448846697807312f, -0.3897258937358856f), float2(-0.7402533888816833f, -0.6162745952606201f), float2(-0.711426317691803f, -0.6540370583534241f),
    float2(-0.734668493270874f, -0.7707341313362122f), float2(-0.7365239262580872f, -0.6918344497680664f), float2(-0.726120114326477f, -0.6344751119613647f), float2(-0.6318493485450745f, 0.057129427790641785f),
    float2(-0.6553823351860046f, 0.021831709891557693f), float2(-0.6772626638412476f, -0.0041033425368368626f), float2(-0.701539933681488f, -0.02078832872211933f), float2(-0.7301350235939026f, -0.03387501463294029f),
    float2(-0.7535611391067505f, -0.05246572569012642f), float2(-0.7614920735359192f, -0.08560848981142044f), float2(-0.7581340670585632f, -0.13075599074363708f), float2(-0.742425799369812f, -0.16841751337051392f),
    float2(-0.7116364240646362f, -0.20903155207633972f), float2(-0.6695379018783569f, -0.24874521791934967f), float2(-0.686923086643219f, -0.39718374609947205f), float2(-0.689471423625946f, -0.5976672172546387f),
    float2(-0.6619471311569214f, -0.47609588503837585f), float2(-0.638424277305603f, -0.35442638397216797f), float2(-0.668655514717102f, -1.0f), float2(-0.6257377862930298f, -0.7529959082603455f),
    float2(-0.6049857139587402f, 0.05851742625236511f), float2(-0.6183130741119385f, 0.02984439581632614f), float2(-0.6334657073020935f, 0.007402968592941761f), float2(-0.6501151919364929f, -0.008612383157014847f),
    float2(-0.6679794788360596f, -0.02305135503411293f), float2(-0.6824265122413635f, -0.042963769286870956f), float2(-0.6913369297981262f, -0.07483381778001785f), float2(-0.6968206763267517f, -0.11956587433815002f),
    float2(-0.6991560459136963f, -0.17665471136569977f), float2(-0.6914947628974915f, -0.2474229484796524f), float2(-0.6712121367454529f, -0.33133623003959656f), float2(-0.6656361222267151f, -0.4241958558559418f),
    float2(-0.6536521315574646f, -0.5058795213699341f), float2(-0.6346155405044556f, -1.0f), float2(-0.6459385752677917f, -0.08711311966180801f), float2(-0.6384760737419128f, 0.49235931038856506f),
    float2(-0.6069173216819763f, -1.0f), float2(-0.5820131301879883f, 0.05566474795341492f), float2(-0.5824530124664307f, 0.035503972321748734f), float2(-0.5848867893218994f, 0.01814388856291771f),
    float2(-0.5890963673591614f, 0.004164595156908035f), float2(-0.5939776301383972f, -0.008762110956013203f), float2(-0.5991497039794922f, -0.025654582306742668f), float2(-0.6063006520271301f, -0.05260865390300751f),
    float2(-0.6169303059577942f, -0.09579680860042572f), float2(-0.6300007104873657f, -0.16231989860534668f), float2(-0.642188549041748f, -0.25812825560569763f), float2(-0.6476377844810486f, -0.37992721796035767f),
    float2(-0.6397524476051331f, -0.5000254511833191f), float2(-0.6218419075012207f, -0.7520113587379456f), float2(-0.6015233397483826f, -1.0f), float2(-0.6239423751831055f, 0.5f),
    float2(-0.5694929957389832f, 0.45922333002090454f), float2(-0.4966098666191101f, -1.0f), float2(-0.5608101487159729f, 0.05099090188741684f), float2(-0.5470650792121887f, 0.03895743191242218f),
    float2(-0.5350285172462463f, 0.02741044946014881f), float2(-0.5256536602973938f, 0.01699947938323021f), float2(-0.5187157392501831f, 0.007211462594568729f), float2(-0.5155242681503296f, -0.0051637329161167145f),
    float2(-0.5192098617553711f, -0.026768680661916733f), float2(-0.5319749712944031f, -0.06741295754909515f), float2(-0.5525249242782593f, -0.13827259838581085f), float2(-0.5762720108032227f, -0.24832750856876373f),
    float2(-0.5927430391311646f, -0.39557361602783203f), float2(-0.586301863193512f, -0.5502798557281494f), float2(-0.5616754293441772f, -0.6443899273872375f), float2(-0.5431103110313416f, -0.4978623688220978f),
    float2(-0.5419046878814697f, -0.13613447546958923f), float2(-0.5080720782279968f, -0.47184938192367554f), float2(-0.3799828588962555f, -1.0f), float2(-1.0064036846160889f, 0.06773525476455688f),
    float2(-0.9212357401847839f, -0.002569753909483552f), float2(-0.965958833694458f, -0.04264356195926666f), float2(-1.0181759595870972f, -0.0907653346657753f), float2(-1.0038748979568481f, -0.08530633896589279f),
    float2(-0.9633685946464539f, 0.04755445197224617f), float2(-0.9008967280387878f, 0.11725501716136932f), float2(-0.8860895037651062f, 0.13606448471546173f), float2(-0.9547630548477173f, 0.175797700881958f),
    float2(-1.0374517440795898f, 0.22824320197105408f), float2(-1.038193702697754f, 0.21945470571517944f), float2(-1.0123590230941772f, 0.18646657466888428f), float2(-1.0039315223693848f, 0.16437163949012756f),
    float2(-0.9701954126358032f, 0.13497908413410187f), float2(-0.9117187261581421f, 0.10804915428161621f), float2(-0.8953995108604431f, 0.09433740377426147f), float2(-0.9168059229850769f, 0.12433978170156479f),
    float2(-0.6442798972129822f, 0.07688869535923004f), float2(-0.6381145715713501f, 0.01835191622376442f), float2(-0.7934333682060242f, -0.01924765110015869f), float2(-0.9374462962150574f, -0.07522648572921753f),
    float2(-0.9590336680412292f, -0.1448165327310562f), float2(-0.9274272322654724f, -0.07858027517795563f), float2(-0.8733800053596497f, 0.008191055618226528f), float2(-0.8138259053230286f, 0.0356329083442688f),
    float2(-0.8130220770835876f, 0.04973295331001282f), float2(-0.8474672436714172f, 0.07771023362874985f), float2(-0.839025616645813f, 0.09597012400627136f), float2(-0.8144860863685608f, 0.08066864311695099f),
    float2(-0.8063492774963379f, 0.04876566678285599f), float2(-0.78757643699646f, 0.02300022728741169f), float2(-0.735018789768219f, 0.006424556951969862f), float2(-0.7357088327407837f, 0.0011915569193661213f),
    float2(-0.8185423016548157f, 0.02158714272081852f), float2(-0.6512299180030823f, 0.08177100121974945f), float2(-0.6008002161979675f, 0.02662784419953823f), float2(-0.6599628329277039f, -0.009655083529651165f),
    float2(-0.8094593286514282f, -0.05655115097761154f), float2(-0.8968928456306458f, -0.13091649115085602f), float2(-0.9338222146034241f, -0.13680079579353333f), float2(-0.9293527007102966f, -0.05222547799348831f),
    float2(-0.8655685782432556f, -0.01634097658097744f), float2(-0.8179450035095215f, -0.013763352297246456f), float2(-0.8072165250778198f, -0.0026190124917775393f), float2(-0.7759922742843628f, 0.013077416457235813f),
    float2(-0.7564873695373535f, 0.016150198876857758f), float2(-0.7493408918380737f, -0.004989650100469589f), float2(-0.7340723872184753f, -0.0255093052983284f), float2(-0.6988621354103088f, -0.036636658012866974f),
    float2(-0.709968090057373f, -0.03873737156391144f), float2(-0.8164102435112f, -0.025451702997088432f), float2(-0.7961767315864563f, 0.08535055816173553f), float2(-0.6435044407844543f, 0.028024477884173393f),
    float2(-0.618205189704895f, -0.006581836845725775f), float2(-0.7006931900978088f, -0.04269227385520935f), float2(-0.7988234162330627f, -0.10628955811262131f), float2(-0.8905453085899353f, -0.16689251363277435f),
    float2(-0.9089155793190002f, -0.12634137272834778f), float2(-0.8618777394294739f, -0.06456451117992401f), float2(-0.8321833610534668f, -0.04240543395280838f), float2(-0.8244931101799011f, -0.03643037751317024f),
    float2(-0.8022144436836243f, -0.031137319281697273f), float2(-0.7934427261352539f, -0.030314726755023003f), float2(-0.77034991979599f, -0.033698972314596176f), float2(-0.7364537119865417f, -0.042737286537885666f),
    float2(-0.7216557264328003f, -0.051877956837415695f), float2(-0.7445316314697266f, -0.05282874405384064f), float2(-0.8306485414505005f, -0.04006978124380112f), float2(-0.9372512698173523f, 0.07745891809463501f),
    float2(-0.7280024886131287f, 0.020196566358208656f), float2(-0.6635608673095703f, -0.009020144119858742f), float2(-0.6827639937400818f, -0.03271093592047691f), float2(-0.7413702011108398f, -0.08250356465578079f),
    float2(-0.8213216662406921f, -0.17086242139339447f), float2(-0.899928629398346f, -0.22073514759540558f), float2(-0.9027838706970215f, -0.14296305179595947f), float2(-0.8777357935905457f, -0.0823492631316185f),
    float2(-0.8590391874313354f, -0.06755010783672333f), float2(-0.8468400239944458f, -0.0641571655869484f), float2(-0.845594048500061f, -0.06738267093896866f), float2(-0.8071078658103943f, -0.06262315809726715f),
    float2(-0.7541109919548035f, -0.060570087283849716f), float2(-0.7325716614723206f, -0.06536264717578888f), float2(-0.7689544558525085f, -0.06603554636240005f), float2(-0.8426134586334229f, -0.051158756017684937f),
    float2(-0.9610621929168701f, 0.05054371803998947f), float2(-0.8203195333480835f, 0.005376750603318214f), float2(-0.761430561542511f, -0.015461302362382412f), float2(-0.7484887838363647f, -0.03254126384854317f),
    float2(-0.7679663896560669f, -0.0703999400138855f), float2(-0.782265841960907f, -0.15042182803153992f), float2(-0.8812086582183838f, -0.2866398096084595f), float2(-0.9456146359443665f, -0.2631349563598633f),
    float2(-0.9369335770606995f, -0.15801648795604706f), float2(-0.9096435904502869f, -0.13572418689727783f), float2(-0.8848245739936829f, -0.12367404997348785f), float2(-0.8688089847564697f, -0.11017416417598724f),
    float2(-0.8251081109046936f, -0.09651406854391098f), float2(-0.779595673084259f, -0.09549770504236221f), float2(-0.7438796758651733f, -0.09723661839962006f), float2(-0.7767040133476257f, -0.09412284940481186f),
    float2(-0.8519620895385742f, -0.07074923068284988f), float2(-0.9047890305519104f, 0.050667405128479004f), float2(-0.8616845607757568f, 0.00033917950349859893f), float2(-0.8757320642471313f, -0.022389249876141548f),
    float2(-0.8526400327682495f, -0.038437943905591965f), float2(-0.7988748550415039f, -0.06089683622121811f), float2(-0.7848078608512878f, -0.1213718131184578f), float2(-0.8087273240089417f, -0.24512778222560883f),
    float2(-0.8781045079231262f, -0.3578759431838989f), float2(-0.9389891028404236f, -0.2753472626209259f), float2(-0.9676356315612793f, -0.24594256281852722f), float2(-0.9420419931411743f, -0.22806981205940247f),
    float2(-0.8771336674690247f, -0.16932417452335358f), float2(-0.8119338154792786f, -0.13261407613754272f), float2(-0.771851658821106f, -0.12970522046089172f), float2(-0.7438529133796692f, -0.13844060897827148f),
    float2(-0.7703750133514404f, -0.13644957542419434f), float2(-0.8690252900123596f, -0.11822795122861862f), float2(-0.7940661907196045f, 0.06650388240814209f), float2(-0.7703657746315002f, 0.011787358671426773f),
    float2(-0.8072355389595032f, -0.022477539256215096f), float2(-0.8804028034210205f, -0.044376615434885025f), float2(-0.8425092101097107f, -0.05943581089377403f), float2(-0.8129216432571411f, -0.09812794625759125f),
    float2(-0.816186785697937f, -0.19465342164039612f), float2(-0.808591902256012f, -0.34910258650779724f), float2(-0.8840643763542175f, -0.45413872599601746f), float2(-0.9203155636787415f, -0.3555014133453369f),
    float2(-0.8938125967979431f, -0.30426186323165894f), float2(-0.8571027517318726f, -0.2523971498012543f), float2(-0.8228256106376648f, -0.21154138445854187f), float2(-0.7750073075294495f, -0.18245874345302582f),
    float2(-0.7424310445785522f, -0.18599340319633484f), float2(-0.7535274624824524f, -0.191423699259758f), float2(-0.8705187439918518f, -0.1903759241104126f), float2(-0.7517567276954651f, 0.0756479874253273f),
    float2(-0.7124055027961731f, 0.023113766685128212f), float2(-0.6933099031448364f, -0.01519694086164236f), float2(-0.759135365486145f, -0.03844307363033295f), float2(-0.8184402585029602f, -0.05675218254327774f),
    float2(-0.8319460153579712f, -0.09049602597951889f), float2(-0.8501167297363281f, -0.15857377648353577f), float2(-0.8016524314880371f, -0.2516683340072632f), float2(-0.827796220779419f, -0.4685957431793213f),
    float2(-0.8888061046600342f, -0.526060938835144f), float2(-0.8913975954055786f, -0.40874814987182617f), float2(-0.9174975156784058f, -0.4705142378807068f), float2(-0.8748868703842163f, -0.3779884874820709f),
    float2(-0.8028863668441772f, -0.27257591485977173f), float2(-0.7711282968521118f, -0.2588522434234619f), float2(-0.7947840690612793f, -0.29155001044273376f), float2(-0.9279810190200806f, -0.3104862868785858f),
    float2(-0.7417041659355164f, 0.07837901264429092f), float2(-0.7131468653678894f, 0.02916409820318222f), float2(-0.6756985783576965f, -0.009020783007144928f), float2(-0.6817709803581238f, -0.03246568888425827f),
    float2(-0.7311159372329712f, -0.0495261624455452f), float2(-0.7623245120048523f, -0.07503458112478256f), float2(-0.8432278633117676f, -0.13063471019268036f), float2(-0.848738431930542f, -0.19230259954929352f),
    float2(-0.8096283078193665f, -0.30431315302848816f), float2(-0.8489093780517578f, -0.5325566530227661f), float2(-0.8480720520019531f, -0.4789487421512604f), float2(-0.8674873113632202f, -0.437666118144989f),
    float2(-0.8647779822349548f, -0.4284932315349579f), float2(-0.8093881011009216f, -0.34853020310401917f), float2(-0.7916563749313354f, -0.3459903299808502f), float2(-0.8269257545471191f, -0.3971523642539978f),
    float2(-0.9342552423477173f, -0.4109545648097992f), float2(-0.7486625909805298f, 0.07495197653770447f), float2(-0.7250781059265137f, 0.029802139848470688f), float2(-0.7029270529747009f, -0.004846114665269852f),
    float2(-0.7033601403236389f, -0.02961355447769165f), float2(-0.7153394222259521f, -0.04728832095861435f), float2(-0.7241928577423096f, -0.061976004391908646f), float2(-0.7671268582344055f, -0.09278775751590729f),
    float2(-0.8260605931282043f, -0.15413877367973328f), float2(-0.8219106793403625f, -0.21313153207302094f), float2(-0.8545212149620056f, -0.39703670144081116f), float2(-0.8857795596122742f, -0.6725665926933289f),
    float2(-0.852411150932312f, -0.5897701382637024f), float2(-0.8299447894096375f, -0.4853591322898865f), float2(-0.8057466745376587f, -0.4495099186897278f), float2(-0.7798881530761719f, -0.42027780413627625f),
    float2(-0.7996717691421509f, -0.46584567427635193f), float2(-0.8679208159446716f, -0.4538285434246063f), float2(-0.7330057621002197f, 0.06934430450201035f), float2(-0.7239195108413696f, 0.02742116153240204f),
    float2(-0.7191654443740845f, -0.004417586140334606f), float2(-0.7307628393173218f, -0.027340006083250046f), float2(-0.7683026790618896f, -0.04448724910616875f), float2(-0.821563720703125f, -0.062331732362508774f),
    float2(-0.8062063455581665f, -0.0751740112900734f), float2(-0.7944474220275879f, -0.12148211151361465f), float2(-0.8113040328025818f, -0.18607547879219055f), float2(-0.8284975290298462f, -0.27300170063972473f),
    float2(-0.8479453325271606f, -0.44518211483955383f), float2(-0.8412486910820007f, -0.6952125430107117f), float2(-0.8339403867721558f, -0.6908922791481018f), float2(-0.8377635478973389f, -0.638970136642456f),
    float2(-0.7879827618598938f, -0.5497991442680359f), float2(-0.7523472309112549f, -0.526850163936615f), float2(-0.8336801528930664f, -0.587097704410553f), float2(-0.6872885823249817f, 0.07102963328361511f),
    float2(-0.7027530670166016f, 0.027387961745262146f), float2(-0.7181465029716492f, -0.004155765753239393f), float2(-0.7408217787742615f, -0.024590568616986275f), float2(-0.7879250049591064f, -0.0409989170730114f),
    float2(-0.8690864443778992f, -0.06743516027927399f), float2(-0.8885889649391174f, -0.09539677202701569f), float2(-0.8283721804618835f, -0.12345189601182938f), float2(-0.8190197944641113f, -0.18430761992931366f),
    float2(-0.8081589341163635f, -0.24848881363868713f), float2(-0.8029547929763794f, -0.3390763998031616f), float2(-0.8158439993858337f, -0.5306348204612732f), float2(-0.7926512360572815f, -0.8232770562171936f),
    float2(-0.7942973971366882f, -0.8775319457054138f), float2(-0.8003687858581543f, -0.8150573968887329f), float2(-0.7362496852874756f, -0.7027928233146667f), float2(-0.7472673654556274f, -0.6892693638801575f),
    float2(-0.6464822888374329f, 0.07937825471162796f), float2(-0.6726536154747009f, 0.03123224526643753f), float2(-0.6957071423530579f, -0.0013344192411750555f), float2(-0.720207691192627f, -0.01964731328189373f),
    float2(-0.7577542066574097f, -0.03538793325424194f), float2(-0.8011639714241028f, -0.06216214597225189f), float2(-0.8101237416267395f, -0.10184678435325623f), float2(-0.795936107635498f, -0.14312559366226196f),
    float2(-0.7564828395843506f, -0.1785714477300644f), float2(-0.7020902633666992f, -0.2265927940607071f), float2(-0.6607363820075989f, -0.2855917811393738f), float2(-0.6851651072502136f, -0.4092510938644409f),
    float2(-0.6979867815971375f, -0.6311426162719727f), float2(-0.6917861104011536f, -0.8374377489089966f), float2(-0.7006494402885437f, -0.8313851952552795f), float2(-0.7008702754974365f, -1.0f),
    float2(-0.6171380281448364f, -0.7011063098907471f), float2(-0.6362786889076233f, 0.0889526754617691f), float2(-0.6421350836753845f, 0.04063965380191803f), float2(-0.6555413007736206f, 0.007851959206163883f),
    float2(-0.6670994162559509f, -0.010732083581387997f), float2(-0.6827207207679749f, -0.02672724425792694f), float2(-0.6955564022064209f, -0.05118421092629433f), float2(-0.6955500841140747f, -0.08836375921964645f),
    float2(-0.701650083065033f, -0.13657653331756592f), float2(-0.6866341829299927f, -0.1862736940383911f), float2(-0.6563695073127747f, -0.2497057467699051f), float2(-0.6274348497390747f, -0.3315057158470154f),
    float2(-0.5980554223060608f, -0.39678284525871277f), float2(-0.5965580344200134f, -0.4188031554222107f), float2(-0.5967000722885132f, -1.0f), float2(-0.6230635643005371f, -1.0f),
    float2(-0.599468469619751f, -0.48352962732315063f), float2(-0.5685963034629822f, -1.0f), float2(-0.6293759942054749f, 0.09052786231040955f), float2(-0.6053295731544495f, 0.05082102119922638f),
    float2(-0.5961061716079712f, 0.02154676988720894f), float2(-0.5954548120498657f, 0.002107259351760149f), float2(-0.5922592878341675f, -0.013554832898080349f), float2(-0.5844529271125793f, -0.03284291923046112f),
    float2(-0.5776407122612f, -0.06196947395801544f), float2(-0.5846728086471558f, -0.10683434456586838f), float2(-0.5945825576782227f, -0.168239563703537f), float2(-0.5995185375213623f, -0.25281327962875366f),
    float2(-0.5996161699295044f, -0.3565904200077057f), float2(-0.5760409832000732f, -0.449940025806427f), float2(-0.5471282005310059f, -0.588121235370636f), float2(-0.5230210423469543f, -1.0f),
    float2(-0.5082942843437195f, -0.7215979099273682f), float2(-0.5427559018135071f, 0.2712213695049286f), float2(-0.5711477398872375f, -0.34693995118141174f), float2(-0.6033825874328613f, 0.08432154357433319f),
    float2(-0.5655607581138611f, 0.05750604346394539f), float2(-0.5370709896087646f, 0.034272730350494385f), float2(-0.5174323916435242f, 0.01631583273410797f), float2(-0.49913299083709717f, 0.002545748371630907f),
    float2(-0.48160457611083984f, -0.011424357071518898f), float2(-0.47290366888046265f, -0.0333595834672451f), float2(-0.48188143968582153f, -0.07279931008815765f), float2(-0.5055119395256042f, -0.13689656555652618f),
    float2(-0.5290727019309998f, -0.22956368327140808f), float2(-0.5404127836227417f, -0.35236719250679016f), float2(-0.5253170728683472f, -0.49477458000183105f), float2(-0.48600926995277405f, -0.6219310164451599f),
    float2(-0.45589548349380493f, -0.6147385835647583f), float2(-0.46936047077178955f, -0.3687137961387634f), float2(-0.5439056158065796f, -0.13616545498371124f), float2(-0.49369603395462036f, -0.9120495915412903f),
    float2(-1.0673657655715942f, 0.09451577067375183f), float2(-1.145715355873108f, -0.00020452204626053572f), float2(-1.1799001693725586f, -0.04210725426673889f), float2(-1.2037544250488281f, -0.09507285058498383f),
    float2(-1.140230655670166f, -0.1429152637720108f), float2(-1.0447269678115845f, -0.08579257130622864f), float2(-1.0189166069030762f, 0.041071660816669464f), float2(-0.9717140197753906f, 0.11880474537611008f),
    float2(-1.033913254737854f, 0.13994447886943817f), float2(-1.101037621498108f, 0.15127991139888763f), float2(-1.1231523752212524f, 0.15752451121807098f), float2(-1.1349526643753052f, 0.15409494936466217f),
    float2(-1.169134497642517f, 0.15982761979103088f), float2(-1.1973448991775513f, 0.16030912101268768f), float2(-1.0944361686706543f, 0.12857137620449066f), float2(-0.9513470530509949f, 0.07808661460876465f),
    float2(-0.8263131976127625f, 0.049753058701753616f), float2(-0.8115249872207642f, 0.08344162255525589f), float2(-0.8341367840766907f, 0.02618495374917984f), float2(-0.9781548976898193f, -0.017010094597935677f),
    float2(-1.1936856508255005f, -0.08806124329566956f), float2(-1.3070025444030762f, -0.19968397915363312f), float2(-1.2289425134658813f, -0.19969308376312256f), float2(-1.0269443988800049f, -0.06800533086061478f),
    float2(-0.8856717944145203f, 0.03206079825758934f), float2(-0.8501052856445312f, 0.05249042063951492f), float2(-0.9705989360809326f, 0.06424248963594437f), float2(-1.0408973693847656f, 0.0812951996922493f),
    float2(-1.0462802648544312f, 0.08462315052747726f), float2(-1.0487607717514038f, 0.0682206079363823f), float2(-1.0277717113494873f, 0.042989861220121384f), float2(-0.9407142400741577f, 0.015688369050621986f),
    float2(-0.8246924877166748f, -0.0030443789437413216f), float2(-0.7518782615661621f, -0.0018637306056916714f), float2(-0.7871792912483215f, 0.08088740706443787f), float2(-0.6937496066093445f, 0.03672255575656891f),
    float2(-0.7678448557853699f, 0.0037209116853773594f), float2(-1.0630992650985718f, -0.05897698178887367f), float2(-1.3031132221221924f, -0.18067878484725952f), float2(-1.312786340713501f, -0.2568588852882385f),
    float2(-1.1149190664291382f, -0.1421569138765335f), float2(-0.9476411938667297f, -0.011418947018682957f), float2(-0.8592906594276428f, 0.014698658138513565f), float2(-0.9445749521255493f, 0.015623246319591999f),
    float2(-1.0022927522659302f, 0.028330562636256218f), float2(-1.0198601484298706f, 0.0384378582239151f), float2(-1.0340020656585693f, 0.023713529109954834f), float2(-0.9867020845413208f, 0.002063192892819643f),
    float2(-0.9067333936691284f, -0.013301530852913857f), float2(-0.7997199892997742f, -0.02182542160153389f), float2(-0.7495505809783936f, -0.017532702535390854f), float2(-0.9162023067474365f, 0.08699764311313629f),
    float2(-0.6944138407707214f, 0.03656638041138649f), float2(-0.650281548500061f, 0.012198753654956818f), float2(-0.7842046022415161f, -0.02075027860701084f), float2(-1.01533043384552f, -0.10459692776203156f),
    float2(-1.1557835340499878f, -0.2269909679889679f), float2(-1.1183058023452759f, -0.20775902271270752f), float2(-0.9649458527565002f, -0.07537107914686203f), float2(-0.8831866383552551f, -0.01176726259291172f),
    float2(-0.9357165694236755f, -0.00896365661174059f), float2(-0.9957637190818787f, -0.0026744536589831114f), float2(-1.0459288358688354f, -0.00036996821290813386f), float2(-1.065355896949768f, -0.0009055964765138924f),
    float2(-0.9867650270462036f, 0.0008864650735631585f), float2(-0.8972699046134949f, -0.011341113597154617f), float2(-0.8043496012687683f, -0.023054108023643494f), float2(-0.7348863482475281f, -0.02103060856461525f),
    float2(-1.0218555927276611f, 0.08097382634878159f), float2(-0.7775759696960449f, 0.03039376437664032f), float2(-0.6842880249023438f, 0.006993870250880718f), float2(-0.6571508049964905f, -0.004028695169836283f),
    float2(-0.747089147567749f, -0.04204144328832626f), float2(-0.9143493175506592f, -0.14128385484218597f), float2(-1.0316271781921387f, -0.23938851058483124f), float2(-1.0182249546051025f, -0.19551792740821838f),
    float2(-0.9286880493164062f, -0.0792926624417305f), float2(-0.8925785422325134f, -0.03519691899418831f), float2(-0.9621959328651428f, -0.0283682718873024f), float2(-1.0635321140289307f, -0.04474486783146858f),
    float2(-1.0813761949539185f, -0.0426178053021431f), float2(-0.9300933480262756f, -0.001225329120643437f), float2(-0.8198034167289734f, 0.004439456854015589f), float2(-0.7815585732460022f, -0.01923668384552002f),
    float2(-0.7414461374282837f, -0.02940632961690426f), float2(-0.9534825086593628f, 0.08172346651554108f), float2(-0.8645502924919128f, 0.024166010320186615f), float2(-0.7850896716117859f, -0.0031500670593231916f),
    float2(-0.7018750905990601f, -0.009923426434397697f), float2(-0.6702057123184204f, -0.018550870940089226f), float2(-0.7106084823608398f, -0.06641862541437149f), float2(-0.9039546847343445f, -0.23816317319869995f),
    float2(-1.139966607093811f, -0.3718084692955017f), float2(-1.0365736484527588f, -0.1934674084186554f), float2(-0.9063636064529419f, -0.09010311961174011f), float2(-0.8739541172981262f, -0.06836625188589096f),
    float2(-1.0077950954437256f, -0.09151064604520798f), float2(-1.0175248384475708f, -0.08098969608545303f), float2(-0.9072542786598206f, -0.04128490388393402f), float2(-0.794773280620575f, -0.019706420600414276f),
    float2(-0.7421884536743164f, -0.0338280089199543f), float2(-0.7401368021965027f, -0.04777786508202553f), float2(-0.9617117643356323f, 0.08661389350891113f), float2(-0.9264172315597534f, 0.022126635536551476f),
    float2(-0.9119429588317871f, -0.011907159350812435f), float2(-0.8560133576393127f, -0.02615276537835598f), float2(-0.7683769464492798f, -0.031712014228105545f), float2(-0.7230139970779419f, -0.05163269490003586f),
    float2(-0.7284737229347229f, -0.13031567633152008f), float2(-0.911870002746582f, -0.31315794587135315f), float2(-1.0387492179870605f, -0.3065291941165924f), float2(-1.0982801914215088f, -0.23705363273620605f),
    float2(-1.059678077697754f, -0.21979384124279022f), float2(-1.0401884317398071f, -0.19467291235923767f), float2(-0.9670858979225159f, -0.13659004867076874f), float2(-0.8874582052230835f, -0.08895717561244965f),
    float2(-0.8068416714668274f, -0.06583796441555023f), float2(-0.7686413526535034f, -0.07481834292411804f), float2(-0.8424271941184998f, -0.0962824895977974f), float2(-0.9220477938652039f, 0.08008620142936707f),
    float2(-0.9055655002593994f, 0.026702377945184708f), float2(-0.9705086946487427f, -0.013409008271992207f), float2(-1.048985481262207f, -0.04288124665617943f), float2(-0.9434849619865417f, -0.05480748042464256f),
    float2(-0.8160058856010437f, -0.06474509090185165f), float2(-0.7754377722740173f, -0.11791221797466278f), float2(-0.8030979037284851f, -0.26072603464126587f), float2(-1.0131001472473145f, -0.48230862617492676f),
    float2(-1.1086382865905762f, -0.3882482647895813f), float2(-1.0796114206314087f, -0.30005353689193726f), float2(-1.0188285112380981f, -0.27042749524116516f), float2(-0.9531034231185913f, -0.211785227060318f),
    float2(-0.8593356609344482f, -0.14132222533226013f), float2(-0.8007464408874512f, -0.10541650652885437f), float2(-0.7630043029785156f, -0.11075381189584732f), float2(-0.7664706707000732f, -0.12340097874403f),
    float2(-0.8860739469528198f, 0.0734868049621582f), float2(-0.8336724638938904f, 0.0338064506649971f), float2(-0.8405020236968994f, -0.0007239127298817039f), float2(-0.9740200042724609f, -0.035209137946367264f),
    float2(-1.0393126010894775f, -0.06722068041563034f), float2(-0.9335183501243591f, -0.08743319660425186f), float2(-0.8859170079231262f, -0.1375594586133957f), float2(-0.8476430773735046f, -0.21216702461242676f),
    float2(-0.9452822208404541f, -0.46026384830474854f), float2(-1.071658968925476f, -0.6483069658279419f), float2(-1.0747367143630981f, -0.4643072485923767f), float2(-0.9798935055732727f, -0.3772437274456024f),
    float2(-0.9488137364387512f, -0.33152636885643005f), float2(-0.9134558439254761f, -0.2699000835418701f), float2(-0.8367618918418884f, -0.19687782227993011f), float2(-0.8014682531356812f, -0.1864999383687973f),
    float2(-0.8218489289283752f, -0.20646680891513824f), float2(-0.84135502576828f, 0.0731838122010231f), float2(-0.7675474882125854f, 0.0380776971578598f), float2(-0.729993462562561f, 0.008425909094512463f),
    float2(-0.800348699092865f, -0.017894823104143143f), float2(-0.8867496252059937f, -0.043362803757190704f), float2(-0.8097547292709351f, -0.06232598423957825f), float2(-0.8821811079978943f, -0.12754668295383453f),
    float2(-0.9442660212516785f, -0.1948419213294983f), float2(-0.8262374401092529f, -0.254040390253067f), float2(-0.9166379570960999f, -0.5739330649375916f), float2(-1.024332880973816f, -0.6398380994796753f),
    float2(-1.0398752689361572f, -0.5205793380737305f), float2(-0.999327540397644f, -0.5324583053588867f), float2(-0.9086946249008179f, -0.41396987438201904f), float2(-0.9120803475379944f, -0.3723152279853821f),
    float2(-0.8805708885192871f, -0.34608253836631775f), float2(-0.8906684517860413f, -0.34003502130508423f), float2(-0.7980936765670776f, 0.07658662647008896f), float2(-0.7279971837997437f, 0.042189352214336395f),
    float2(-0.6871030926704407f, 0.012482878752052784f), float2(-0.7032912373542786f, -0.012060791254043579f), float2(-0.7518932819366455f, -0.03140074387192726f), float2(-0.6880658268928528f, -0.03985798358917236f),
    float2(-0.6977666616439819f, -0.0798548012971878f), float2(-0.9420329332351685f, -0.1868458241224289f), float2(-0.8894984722137451f, -0.22118215262889862f), float2(-0.8476636409759521f, -0.34655022621154785f),
    float2(-0.9036872386932373f, -0.6197913885116577f), float2(-0.8924720287322998f, -0.5541455745697021f), float2(-0.8619642853736877f, -0.43856513500213623f), float2(-0.7450376749038696f, -0.3755258619785309f),
    float2(-0.7682066559791565f, -0.3922349214553833f), float2(-0.8678470253944397f, -0.4698522388935089f), float2(-0.8459456562995911f, -0.4321831166744232f), float2(-0.7710258364677429f, 0.08584965765476227f),
    float2(-0.7141685485839844f, 0.04893007501959801f), float2(-0.6809878349304199f, 0.015369769185781479f), float2(-0.6665983200073242f, -0.01024237833917141f), float2(-0.6689640283584595f, -0.029403967782855034f),
    float2(-0.7335542440414429f, -0.04988853260874748f), float2(-0.6645597219467163f, -0.06071652099490166f), float2(-0.6194924116134644f, -0.11409635096788406f), float2(-0.7698922157287598f, -0.19111448526382446f),
    float2(-0.8363640904426575f, -0.27391543984413147f), float2(-0.9124740958213806f, -0.5161543488502502f), float2(-0.9129053950309753f, -0.7774501442909241f), float2(-0.8541948795318604f, -0.6096183061599731f),
    float2(-0.7789368033409119f, -0.5129299759864807f), float2(-0.620902419090271f, -0.3881854712963104f), float2(-0.6540932059288025f, -0.42578619718551636f), float2(-0.763581395149231f, -0.5293522477149963f),
    float2(-0.7367836236953735f, 0.09481493383646011f), float2(-0.6994827389717102f, 0.0514490120112896f), float2(-0.6907677054405212f, 0.01552712544798851f), float2(-0.6923721432685852f, -0.009810235351324081f),
    float2(-0.6965279579162598f, -0.02931876853108406f), float2(-0.7113813757896423f, -0.0538371242582798f), float2(-0.7667879462242126f, -0.0819309875369072f), float2(-0.5340526103973389f, -0.08133948594331741f),
    float2(-0.5856003761291504f, -0.1498490422964096f), float2(-0.7381735444068909f, -0.24114464223384857f), float2(-0.8041927814483643f, -0.3622227609157562f), float2(-0.8509209156036377f, -0.6057355999946594f),
    float2(-0.8034083247184753f, -0.7954880595207214f), float2(-0.8054344058036804f, -0.7966240048408508f), float2(-0.7422412633895874f, -0.7201185822486877f), float2(-0.5466580986976624f, -0.4920481741428375f),
    float2(-0.7223949432373047f, -0.7009561061859131f), float2(-0.6826443672180176f, 0.10510331392288208f), float2(-0.6779594421386719f, 0.049807772040367126f), float2(-0.6936331391334534f, 0.011564099229872227f),
    float2(-0.7035573124885559f, -0.010006162337958813f), float2(-0.7353330254554749f, -0.030540628358721733f), float2(-0.7731596827507019f, -0.06239347532391548f), float2(-0.7704578638076782f, -0.09992347657680511f),
    float2(-0.7142718434333801f, -0.11815683543682098f), float2(-0.6164636015892029f, -0.1387852281332016f), float2(-0.6608249545097351f, -0.23500537872314453f), float2(-0.6596354246139526f, -0.3096270263195038f),
    float2(-0.7043662071228027f, -0.45249369740486145f), float2(-0.7119560241699219f, -0.678931713104248f), float2(-0.6685025095939636f, -0.9005565047264099f), float2(-0.782390296459198f, -1.0f),
    float2(-0.7541311383247375f, -1.0f), float2(-0.5923650860786438f, -0.7803297638893127f), float2(-0.6840788722038269f, 0.12425560504198074f), float2(-0.6621374487876892f, 0.0561724528670311f),
    float2(-0.6669013500213623f, 0.013159133493900299f), float2(-0.6659550070762634f, -0.007517720106989145f), float2(-0.6708553433418274f, -0.025902273133397102f), float2(-0.6704593896865845f, -0.054557569324970245f),
    float2(-0.6466333270072937f, -0.09286477416753769f), float2(-0.6534699201583862f, -0.1340203881263733f), float2(-0.5921612977981567f, -0.15962772071361542f), float2(-0.522098958492279f, -0.1893964260816574f),
    float2(-0.48702508211135864f, -0.2814415991306305f), float2(-0.45360803604125977f, -0.331916868686676f), float2(-0.47247111797332764f, -0.48020273447036743f), float2(-0.6028124690055847f, -0.7542822957038879f),
    float2(-0.6020504236221313f, -0.7729755640029907f), float2(-0.623355507850647f, -1.0f), float2(-0.4758540987968445f, -0.9599506258964539f), float2(-0.6994897723197937f, 0.1330525130033493f),
    float2(-0.6292444467544556f, 0.06931528449058533f), float2(-0.6006777882575989f, 0.026683053001761436f), float2(-0.5945224165916443f, 0.0017180900322273374f), float2(-0.5812558531761169f, -0.01645531691610813f),
    float2(-0.5523209571838379f, -0.037294548004865646f), float2(-0.5183528661727905f, -0.0657029002904892f), float2(-0.514421284198761f, -0.1051117405295372f), float2(-0.5209337472915649f, -0.15308669209480286f),
    float2(-0.4975152313709259f, -0.20185090601444244f), float2(-0.456640362739563f, -0.25683364272117615f), float2(-0.3840633034706116f, -0.30248749256134033f), float2(-0.2991173267364502f, -0.34597131609916687f),
    float2(-0.2980770468711853f, -0.49598053097724915f), float2(-0.39139753580093384f, -0.9148643612861633f), float2(-0.5207160711288452f, -0.8226882219314575f), float2(-0.4043543040752411f, -0.696993887424469f),
    float2(-0.6514954566955566f, 0.12243278324604034f), float2(-0.5830541849136353f, 0.07757943123579025f), float2(-0.5370400547981262f, 0.0409744568169117f), float2(-0.5077565908432007f, 0.014887670055031776f),
    float2(-0.4776776134967804f, -0.0028299428522586823f), float2(-0.4421241879463196f, -0.018073786050081253f), float2(-0.4162202477455139f, -0.03967183083295822f), float2(-0.41854920983314514f, -0.07575908303260803f),
    float2(-0.4460601210594177f, -0.12806153297424316f), float2(-0.4576919972896576f, -0.18411380052566528f), float2(-0.4473971724510193f, -0.24947994947433472f), float2(-0.4169567823410034f, -0.3497072160243988f),
    float2(-0.3728913366794586f, -0.5152794718742371f), float2(-0.32673487067222595f, -0.7688585519790649f), float2(-0.314776211977005f, -1.0f), float2(-0.4197458326816559f, -0.8171997666358948f),
    float2(-0.5350410342216492f, 0.14080171287059784f),
};
// END youtube-hlg-lut-v1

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

// Mirrors HDRColorMath.youtubeTrim. `linear` is the decoded BT.709 light of
// `signal`: luminance is scaled by exp2(tone x L); then colour moves toward
// or away from neutral at that luminance by exp2(chroma x C), capped so no
// channel goes below 0.
inline float3 youtubeTrim(float3 linear, float3 signal, constant SDRToHDRParameters& p) {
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
    float2 correction = kYouTubeTrimLUTCompiled ? youtubeTrimLUTSample(s) : youtubeTrimSample(base, tx, ts);
    float2 gain = exp2(float2(p.youtubeToneTrim, p.youtubeChromaTrim) * correction);
    float3 toned = linear * gain.x;
    if (!(p.youtubeChromaTrim > 0.0f)) return toned;
    float luminance = dot(toned, kBT709Y);
    if (!(luminance > 0.0f)) return toned;
    float reach = luminance - min(toned.r, min(toned.g, toned.b));
    float scale = min(gain.y, luminance / max(reach, luminance * 1e-6f));
    return max(float3(luminance) + (toned - float3(luminance)) * scale, 0.0f);
}

inline float3 linearizeSignal(float3 signal, constant SDRToHDRParameters& p) {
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
            linear = youtubeTrim(linear, signal, p);
        }
    }
    if (p.inputPrimaries == 1) {
        linear = max(kSMPTECToBT709 * linear, 0.0f);
    } else if (p.inputPrimaries == 2) {
        linear = max(kEBU3213ToBT709 * linear, 0.0f);
    }
    return linear;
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

// Reference path: one edge-clamped read per window texel. Used for BGRA,
// radius 3-4, and when gainGuidanceReferencePath is set (tests).
template <typename Texture>
inline float gainGuidanceRatioReference(Texture texture, uint2 gid, uint layout, int radius,
                                        constant SDRToHDRParameters& p) {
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
    GuidanceAccumulator a = makeGuidanceAccumulator(guidanceLumaSignal(texture, gid, layout, p), p, tolerance);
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
    constexpr sampler gatherSampler(coord::normalized, address::clamp_to_edge, filter::nearest);
    float2 inverseSize = 1.0f / float2(texture.get_width(), texture.get_height());
    GuidanceAccumulator a = makeGuidanceAccumulator(guidanceLumaSignal(texture, gid, layout, p), p);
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
            if (layout == 1u) uv = p010ChromaSignal(uv, p);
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
    if (!(p.highlightAreaAwareness > 0.0f)) return 0.0f;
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

inline float3 transformSignalRGB(float3 signal, constant SDRToHDRParameters& p, float guidanceRatio = 1.0f,
                                 float2 region = float2(1.0f, 0.0f), float area = 0.0f, float broad = 0.0f) {
    float3 linear = linearizeSignal(signal, p);
    float luminance = max(dot(linear, kBT709Luma), 0.0f);
    float gain;
    float expandedLuminance;
    if (guidanceRatio == 1.0f) {
        expandedLuminance = toneExpand(luminance, p);
        // Preserve near-black light; only exact black requires a divide guard.
        gain = luminance > 0.0f ? expandedLuminance / luminance : 0.0f;
    } else {
        // The gain is evaluated at the noise-gated local luminance and applied
        // to the pixel itself: sub-tolerance fluctuations (grain, compression
        // blocks, quantization steps) keep their source log-contrast instead
        // of being stretched by the curve's local slope, while edges above
        // the tolerance fall outside the gate and keep their per-pixel gain.
        float guidedLuminance = luminance * guidanceRatio;
        gain = guidedLuminance > 0.0f ? toneExpand(guidedLuminance, p) / guidedLuminance : 0.0f;
        expandedLuminance = luminance * gain;
    }
    if (p.highlightAreaAwareness > 0.0f && area > 0.0f) {
        // The luminance the curve was evaluated at (the guided one on guided kernels).
        float curveLuminance = guidanceRatio == 1.0f ? luminance : luminance * guidanceRatio;
        float knee = highlightAreaKnee(p);
        if (curveLuminance > knee) {
            // Reduce only the expansion above the knee: continuous at the
            // knee, order-preserving, never below the unexpanded luminance.
            float curveExpanded = curveLuminance * gain;
            float kneeExpanded = toneExpand(knee, p);
            float reduction = p.highlightAreaAwareness * kHighlightAreaMaximumReduction *
                smoothStepSafe(kHighlightAreaBroadLow, kHighlightAreaBroadHigh, area);
            float reduced = kneeExpanded + (curveExpanded - kneeExpanded) * (1.0f - reduction);
            gain = min(curveExpanded, max(reduced, curveLuminance)) / curveLuminance;
            expandedLuminance = luminance * gain;
        }
    }
    // Output level (YouTube decodes): the curve, the area reduction and the
    // saturation compensation work before it, skin protection after it in
    // on-screen units. Mirrors HDRReference.process.
    gain *= p.outputLevel;
    expandedLuminance *= p.outputLevel;
    if (p.skinHighlightProtection > 0.0f && expandedLuminance > p.skinHighlightCeiling) {
        float weight = max(skinHighlightWeight(clamp(signal, 0.0f, 1.0f)) * smoothStepSafe(0.05f, 0.20f, region.x),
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
    expanded = mix(expanded, float3(expandedLuminance), chromaReduction);

    float3 bt2020 = kBT709ToBT2020 * expanded;
    if (p.chromaExpansion > 1.0f) {
        float factor = 1.0f + (p.chromaExpansion - 1.0f) * (1.0f - skinHighlightWeight(clamp(signal, 0.0f, 1.0f)));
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

// Realtime kernels: no gain-guidance code at all, so the unguided path keeps
// its pre-guidance register footprint and speed. Guided variants follow.
kernel void sdrNV12ToHDR(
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
    float y = (yTexture.read(gid).r - p.yOffset) * p.yScale;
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
    float2 uv = p010ChromaSignal(reconstructedChroma(uvTexture, gid, p), p);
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
    constant SDRToHDRParameters& p [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x >= outputTexture.get_width() || gid.y >= outputTexture.get_height()) {
        return;
    }
    float y = (yTexture.read(gid).r - p.yOffset) * p.yScale;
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
    float2 uv = p010ChromaSignal(reconstructedChroma(uvTexture, gid, p), p);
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
    constant SDRToHDRParameters& p [[buffer(0)]],
    device HDRDebugStats* stats [[buffer(1)]],
    device atomic_uint* histograms [[buffer(2)]],
    device atomic_uint* details [[buffer(3)]],
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x >= outputTexture.get_width() || gid.y >= outputTexture.get_height()) {
        return;
    }
    float y = (yTexture.read(gid).r - p.yOffset) * p.yScale;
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
    float3 signalRGB = ycbcrToRGB(y, p010ChromaSignal(reconstructedChroma(uvTexture, gid, p), p), p);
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
    float3 signalRGB = ycbcrToRGB(y, p010ChromaSignal(reconstructedChroma(uvTexture, position, p), p), p);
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
            sum += highlightAreaBrightness(max(dot(linearRGB, kBT709Luma), 0.0f), p);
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
                ycbcrToRGB(y, p010ChromaSignal(reconstructedChroma(uvTexture, position, p), p), p), p);
            sum += highlightAreaBrightness(max(dot(linearRGB, kBT709Luma), 0.0f), p);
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
            sum += highlightAreaBrightness(max(dot(linearRGB, kBT709Luma), 0.0f), p);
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
            sum += broadSurfaceBrightness(ycbcrToRGB(y, p010ChromaSignal(reconstructedChroma(uvTexture, position, p), p), p));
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
