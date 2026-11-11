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
    float outputPeakRatio = p.outputMode == 0 ? min(p.peakRatio, p.masteringHeadroom) : p.peakRatio;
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

inline float3 transformSignalRGB(float3 signal, constant SDRToHDRParameters& p, float guidanceRatio = 1.0f,
                                 float2 region = float2(1.0f, 0.0f), float area = 0.0f) {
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
    if (p.skinHighlightProtection > 0.0f && expandedLuminance > p.skinHighlightCeiling) {
        float weight = max(skinHighlightWeight(clamp(signal, 0.0f, 1.0f)) * smoothStepSafe(0.05f, 0.20f, region.x),
                           smoothStepSafe(0.25f, 0.50f, region.y)) * p.skinHighlightProtection;
        if (weight > 0.0f) {
            float protectedLuminance = mix(expandedLuminance, skinRolledLuminance(expandedLuminance, p.skinHighlightCeiling), weight);
            gain *= protectedLuminance / expandedLuminance;
            expandedLuminance = protectedLuminance;
        }
    }
    float3 expanded = linear * gain;
    // Use the fixed output-domain peak as the upper edge. Using the sample
    // itself as edge1 made every value >= 1.001 land at t=1, collapsing the
    // entire highlight chroma transition into a 0.1% luminance interval.
    float chromaReduction = clamp(
        p.saturationCompensation * smoothStepSafe(1.0f, max(1.001f, p.peakRatio), expandedLuminance) * 0.35f,
        0.0f,
        1.0f
    );
    expanded = mix(expanded, float3(expandedLuminance), chromaReduction);

    float3 bt2020 = kBT709ToBT2020 * expanded;
    if (p.chromaExpansion > 1.0f) {
        float factor = 1.0f + (p.chromaExpansion - 1.0f) * (1.0f - skinHighlightWeight(clamp(signal, 0.0f, 1.0f)));
        bt2020 = expandChroma(bt2020, factor);
    }
    float outputPeakRatio = p.outputMode == 0 ? min(p.peakRatio, p.masteringHeadroom) : p.peakRatio;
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
    constant SDRToHDRParameters& p [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x >= outputTexture.get_width() || gid.y >= outputTexture.get_height()) {
        return;
    }
    float y = (yTexture.read(gid).r - p.yOffset) * p.yScale;
    float2 uv = reconstructedChroma(uvTexture, gid, p);
    float3 signalRGB = ycbcrToRGB(y, uv, p);
    outputTexture.write(half4(float4(transformSignalRGB(signalRGB, p, 1.0f, skinRegion(yTexture, uvTexture, gid, 0u, signalRGB, p), highlightAreaAt(areaMask, gid, uint2(outputTexture.get_width(), outputTexture.get_height()), p)), 1.0f)), gid);
}

kernel void sdrP010ToHDR(
    texture2d<float, access::read> yTexture [[texture(0)]],
    texture2d<float, access::read> uvTexture [[texture(1)]],
    texture2d<half, access::write> outputTexture [[texture(2)]],
    texture2d<float, access::sample> areaMask [[texture(3)]],
    constant SDRToHDRParameters& p [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x >= outputTexture.get_width() || gid.y >= outputTexture.get_height()) {
        return;
    }
    float y = p010LumaSignal(yTexture.read(gid).r, p);
    float2 uv = p010ChromaSignal(reconstructedChroma(uvTexture, gid, p), p);
    float3 signalRGB = ycbcrToRGB(y, uv, p);
    outputTexture.write(half4(float4(transformSignalRGB(signalRGB, p, 1.0f, skinRegion(yTexture, uvTexture, gid, 1u, signalRGB, p), highlightAreaAt(areaMask, gid, uint2(outputTexture.get_width(), outputTexture.get_height()), p)), 1.0f)), gid);
}

kernel void sdrBGRA8ToHDR(
    texture2d<float, access::read> inputTexture [[texture(0)]],
    texture2d<half, access::write> outputTexture [[texture(1)]],
    texture2d<float, access::sample> areaMask [[texture(2)]],
    constant SDRToHDRParameters& p [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x >= outputTexture.get_width() || gid.y >= outputTexture.get_height()) {
        return;
    }
    float4 input = inputTexture.read(gid);
    outputTexture.write(half4(float4(transformSignalRGB(input.rgb, p, 1.0f, skinRegion(inputTexture, gid, input.rgb, p), highlightAreaAt(areaMask, gid, uint2(outputTexture.get_width(), outputTexture.get_height()), p)), 1.0f)), gid);
}

// Gain-guided variants, selected only when HDRGainGuidance is enabled.
kernel void sdrNV12ToHDRGuided(
    texture2d<float, access::sample> yTexture [[texture(0)]],
    texture2d<float, access::read> uvTexture [[texture(1)]],
    texture2d<half, access::write> outputTexture [[texture(2)]],
    texture2d<float, access::sample> areaMask [[texture(3)]],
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
    outputTexture.write(half4(float4(transformSignalRGB(signalRGB, p, guidance, skinRegion(yTexture, uvTexture, gid, 0u, signalRGB, p), highlightAreaAt(areaMask, gid, uint2(outputTexture.get_width(), outputTexture.get_height()), p)), 1.0f)), gid);
}

kernel void sdrP010ToHDRGuided(
    texture2d<float, access::sample> yTexture [[texture(0)]],
    texture2d<float, access::read> uvTexture [[texture(1)]],
    texture2d<half, access::write> outputTexture [[texture(2)]],
    texture2d<float, access::sample> areaMask [[texture(3)]],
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
    outputTexture.write(half4(float4(transformSignalRGB(signalRGB, p, guidance, skinRegion(yTexture, uvTexture, gid, 1u, signalRGB, p), highlightAreaAt(areaMask, gid, uint2(outputTexture.get_width(), outputTexture.get_height()), p)), 1.0f)), gid);
}

kernel void sdrBGRA8ToHDRGuided(
    texture2d<float, access::read> inputTexture [[texture(0)]],
    texture2d<half, access::write> outputTexture [[texture(1)]],
    texture2d<float, access::sample> areaMask [[texture(2)]],
    constant SDRToHDRParameters& p [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x >= outputTexture.get_width() || gid.y >= outputTexture.get_height()) {
        return;
    }
    float4 input = inputTexture.read(gid);
    float guidance = gainGuidanceRatio(inputTexture, gid, 2u, p);
    outputTexture.write(half4(float4(transformSignalRGB(input.rgb, p, guidance, skinRegion(inputTexture, gid, input.rgb, p), highlightAreaAt(areaMask, gid, uint2(outputTexture.get_width(), outputTexture.get_height()), p)), 1.0f)), gid);
}

kernel void sdrNV12ToHDRDebug(
    texture2d<float, access::sample> yTexture [[texture(0)]],
    texture2d<float, access::read> uvTexture [[texture(1)]],
    texture2d<half, access::write> outputTexture [[texture(2)]],
    texture2d<float, access::sample> areaMask [[texture(3)]],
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
    float3 output = transformSignalRGB(signalRGB, p, gainGuidanceRatio(yTexture, gid, 0u, p), skinRegion(yTexture, uvTexture, gid, 0u, signalRGB, p), highlightAreaAt(areaMask, gid, uint2(outputTexture.get_width(), outputTexture.get_height()), p));
    outputTexture.write(half4(float4(output, 1.0f)), gid);
    accumulateDebug(signalRGB, output, p, stats, histograms, details, gid,
                    outputTexture.get_width(), outputTexture.get_height());
}

kernel void sdrP010ToHDRDebug(
    texture2d<float, access::sample> yTexture [[texture(0)]],
    texture2d<float, access::read> uvTexture [[texture(1)]],
    texture2d<half, access::write> outputTexture [[texture(2)]],
    texture2d<float, access::sample> areaMask [[texture(3)]],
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
    float3 output = transformSignalRGB(signalRGB, p, gainGuidanceRatio(yTexture, gid, 1u, p), skinRegion(yTexture, uvTexture, gid, 1u, signalRGB, p), highlightAreaAt(areaMask, gid, uint2(outputTexture.get_width(), outputTexture.get_height()), p));
    outputTexture.write(half4(float4(output, 1.0f)), gid);
    accumulateDebug(signalRGB, output, p, stats, histograms, details, gid,
                    outputTexture.get_width(), outputTexture.get_height());
}

kernel void sdrBGRA8ToHDRDebug(
    texture2d<float, access::read> inputTexture [[texture(0)]],
    texture2d<half, access::write> outputTexture [[texture(1)]],
    texture2d<float, access::sample> areaMask [[texture(2)]],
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
    float3 output = transformSignalRGB(signalRGB, p, gainGuidanceRatio(inputTexture, gid, 2u, p), skinRegion(inputTexture, gid, signalRGB, p), highlightAreaAt(areaMask, gid, uint2(outputTexture.get_width(), outputTexture.get_height()), p));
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
