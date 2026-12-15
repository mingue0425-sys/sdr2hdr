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
    // HDRConfiguration.highlightRecovery; 0 skips the recovery map sample and
    // the recovery step, leaving every value bit-identical. DRAFT.
    float highlightRecovery;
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
    int sdrDeblockGate;
    // 1: the temporal deblock ran; deblockAtlas (texture 5) then holds its deblocked luma in codes (-1 where it did
    // not act) instead of the atlas. Must stay last, matching HDRShaderParameters.
    int sdrDeblockTemporal;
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

// Highlight recovery (HDRConfiguration.highlightRecovery). DRAFT, NOT YET
// COMPILED. Clipped SDR highlights get the colour of the light back from
// nearby unclipped pixels, and fully clipped blobs get a peak inside them,
// from a recovery map built per frame by the highlightRecovery* passes at the
// end of this file (q.rgb: colour of the light, normalised to luma 1; a: peak
// stops inside fully clipped blobs). The recovered scene luminance goes
// through the engine's own curve up to the clip, and what lies above the clip
// is added as stops into the headroom below the output peak, soft-capped.
// Applied after the curve and before area awareness, skin protection, the
// broad-surface hold, saturation compensation and the gamut step.
// Twin of tools/highlight-recovery/hr_core.py (recover); the constants are
// twins of its DEFAULTS. 0 skips the map sample and this whole step, so every
// kernel's arithmetic is unchanged.
constant float kHighlightRecoveryClipLow = 0.93f;
constant float kHighlightRecoveryClipHigh = 0.985f;
constant float kHighlightRecoveryCoreChroma = 0.35f;
constant float kHighlightRecoveryMaxLiftStops = 1.0f;

inline float3 highlightRecoveryClipWeights(float3 clampedSignal) {
    return float3(
        smoothStepSafe(kHighlightRecoveryClipLow, kHighlightRecoveryClipHigh, clampedSignal.x),
        smoothStepSafe(kHighlightRecoveryClipLow, kHighlightRecoveryClipHigh, clampedSignal.y),
        smoothStepSafe(kHighlightRecoveryClipLow, kHighlightRecoveryClipHigh, clampedSignal.z));
}

// Bilinear read with pixel centres aligned, clamped to the edge, as
// hr_core.up_bilinear: source texel (i + 0.5) * from / to - 0.5. Done by hand
// (not a sampler) so that the weights are full float, not the sampler's
// fixed-point fraction.
inline float4 highlightRecoveryBilinear(texture2d<float, access::read> source, uint2 sourceSize, uint2 position,
                                        uint2 targetSize) {
    float2 last = float2(sourceSize) - 1.0f;
    float2 c = clamp((float2(position) + 0.5f) * float2(sourceSize) / float2(targetSize) - 0.5f, float2(0.0f), last);
    uint2 p0 = uint2(floor(c));
    uint2 p1 = min(p0 + uint2(1u), sourceSize - uint2(1u));
    float2 f = c - float2(p0);
    float4 top = source.read(p0) * (1.0f - f.x) + source.read(uint2(p1.x, p0.y)) * f.x;
    float4 bottom = source.read(uint2(p0.x, p1.y)) * (1.0f - f.x) + source.read(p1) * f.x;
    return top * (1.0f - f.y) + bottom * f.y;
}

// The recovery map at frame pixel gid; 0 when the feature is off (the map is
// a 1x1 placeholder then and is not read).
inline float4 highlightRecoveryAt(texture2d<float, access::read> recoveryMap, uint2 gid, uint2 frameSize,
                                  constant SDRToHDRParameters& p) {
    if (!(p.highlightRecovery > 0.0f)) return float4(0.0f);
    return highlightRecoveryBilinear(recoveryMap, uint2(recoveryMap.get_width(), recoveryMap.get_height()), gid,
                                     frameSize);
}

// base * 2^(h (1 - e^(-stops / h))), h = log2(peak / base): `stops` above
// base, saturating smoothly at peak (hr_core.Engine.soft_excess).
inline float highlightRecoverySoftExcess(float base, float stops, float peak) {
    float h = log2(max(peak / max(base, 1e-9f), 1.0f + 1e-6f));
    return base * exp2(h * (1.0f - exp(-max(stops, 0.0f) / h)));
}

// Changes linear (colour; its luminance stays `luminance`), gain and
// expandedLuminance of a pixel with a clipped or nearly clipped channel.
// Nothing for a pixel with no channel above kHighlightRecoveryClipLow.
inline void highlightRecoveryApply(float3 clampedSignal, thread float3& linear, float luminance,
                                   float driverLuminance, bool impactDriver, float4 recovery,
                                   constant SDRToHDRParameters& p, thread float& gain,
                                   thread float& expandedLuminance) {
    float3 c = highlightRecoveryClipWeights(clampedSignal);
    float cAny = max(c.x, max(c.y, c.z));
    float cAll = min(c.x, min(c.y, c.z));
    if (!(cAny > 0.0f) || !(luminance > 0.0f)) return;

    // Colour: the light's colour from the map; fully clipped cores keep only
    // part of it (pulled towards neutral).
    float3 qHat = recovery.rgb / max(dot(recovery.rgb, kBT709Luma), 1e-6f);
    float3 qCore = 1.0f + kHighlightRecoveryCoreChroma * (qHat - 1.0f);
    qCore = qCore / max(dot(qCore, kBT709Luma), 1e-6f);
    float3 qUse = qHat + cAll * (qCore - qHat);

    // Luminance: least squares of the unclipped channels against that
    // colour, at least what the clipped channels imply (every true channel is
    // at least its clipped value), never below the pixel's own, capped.
    float3 u = 1.0f - c;
    float num = dot(u * linear, qUse);
    float den = dot(u * qUse, qUse);
    float yLeastSquares = den > 1e-6f ? num / max(den, 1e-9f) : 0.0f;
    float3 bound = c * linear / max(qUse, float3(1e-3f));
    float yLowerBound = max(bound.x, max(bound.y, bound.z));
    float yRecovered = max(max(yLeastSquares, yLowerBound), luminance);
    yRecovered = min(yRecovered, luminance * exp2(kHighlightRecoveryMaxLiftStops));
    float lift = log2(max(yRecovered, 1e-9f) / max(luminance, 1e-9f)) * cAny;

    // Clipped channels raised to the colour, never lowered.
    float3 raised = max(linear, yRecovered * qUse);
    raised = linear + c * (raised - linear);
    float3 qOut = raised / max(dot(raised, kBT709Luma), 1e-9f);

    // Scene luminance with the peak inside fully clipped blobs.
    float yScene = luminance * exp2(lift + recovery.a * cAll);
    float stops = log2(max(yScene, 1.0f));
    float yCurve = min(yScene, 1.0f);

    // Today's curve at this pixel and the curve at the recovered luminance,
    // both unguided (on guided kernels the factor between them is applied to
    // the guided gain). With perceptual impact the driver is scaled by the
    // same ratio as the luminance.
    float base;
    float recovered;
    if (impactDriver) {
        base = driverLuminance > 0.0f ? luminance * toneExpand(driverLuminance, p) / driverLuminance : 0.0f;
        float driverScene = min(driverLuminance * (yCurve / luminance), 1.0f);
        recovered = driverScene > 0.0f ? yCurve * toneExpand(driverScene, p) / driverScene : 0.0f;
    } else {
        base = toneExpand(luminance, p);
        recovered = toneExpand(yCurve, p);
    }
    if (!(base > 0.0f)) return;
    recovered = max(recovered, base);  // never darker than today
    float outputPeak = p.outputMode == 0 ? min(p.peakRatio, p.masteringHeadroom) : p.peakRatio;
    float result = stops > 0.0f ? highlightRecoverySoftExcess(recovered, stops, outputPeak) : recovered;

    float strength = min(p.highlightRecovery, 1.0f);
    float factor = result / base;
    float3 recoveredLinear = qOut * luminance;
    if (strength < 1.0f) {
        factor = exp2(strength * log2(max(factor, 1e-9f)));
        recoveredLinear = linear + strength * (recoveredLinear - linear);
    }
    gain *= factor;
    expandedLuminance *= factor;
    linear = recoveredLinear;
}

inline float3 transformSignalRGB(float3 signal, constant SDRToHDRParameters& p, float guidanceRatio = 1.0f,
                                 float2 region = float2(1.0f, 0.0f), float area = 0.0f, float broad = 0.0f,
                                 float4 recovery = float4(0.0f)) {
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
    if (p.highlightRecovery > 0.0f) {
        highlightRecoveryApply(clampedSignal, linear, luminance, driverLuminance, impact > 0.0f && !isYouTubeDecode,
                               recovery, p, gain, expandedLuminance);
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

// deblockLevelSample from a tile's 4x4 windows (sdrTemporalSmoothHold): window index 0 is the lowest i0 of the tile
// at this level, atlas entries clamped as in deblockLevelSample, corner entries at q = i0 + 1.
inline float2 deblockLevelSampleTile(threadgroup const float* atlasWindow, threadgroup const float* cornerWindow,
                                     uint2 gid, uint2 origin, uint level) {
    float2 t = (float2(gid) + 0.5f) / float(level) - 0.5f;
    float2 base = floor(t);
    float2 f = t - base;
    int2 i0 = int2(base);
    int2 i0min = int2(floor((float2(origin) + 0.5f) / float(level) - 0.5f));
    uint2 d = uint2(i0 - i0min);
    float m00 = atlasWindow[d.y * 4u + d.x];
    float m10 = atlasWindow[d.y * 4u + d.x + 1u];
    float m01 = atlasWindow[(d.y + 1u) * 4u + d.x];
    float m11 = atlasWindow[(d.y + 1u) * 4u + d.x + 1u];
    float value = mix(mix(m00, m10, f.x), mix(m01, m11, f.x), f.y);
    float c00 = cornerWindow[d.y * 4u + d.x];
    float c10 = cornerWindow[d.y * 4u + d.x + 1u];
    float c01 = cornerWindow[(d.y + 1u) * 4u + d.x];
    float c11 = cornerWindow[(d.y + 1u) * 4u + d.x + 1u];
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

// ---- Temporal deblock (tools/deblock-reference/motion.py, round 4; Swift: SDRTemporalDeblock.swift) ----
// All values in 8-bit code units. The running average A is r32Float. Cell = aligned 8x8, tile = aligned 64x64.

// Per 64-row band b, the column sums over the band's rows: (sum of y codes, sum of (A - y)). The deviation keeps the
// float sum small, so the profile means stay exact to about 1e-6 code.
// Temporal state in 16 bits (docs/PERF_BUDGET.md 4.1 item 2 on perf-budget). The running average A is r16Unorm of
// codes / 255 (1/257 code steps). This frame's S and W and the last frame's held S~ and W are each one r32Uint
// (S x 257 in the low half, W x 65535 in the high half; a W above 0 stays above 0), so the smooth pass can update
// both in place.
inline uint temporalPack(float s, float w) {
    uint hs = uint(rint(clamp(s, 0.0f, 255.0f) * 257.0f));
    uint hw = w > 0.0f ? max(uint(rint(clamp(w, 0.0f, 1.0f) * 65535.0f)), 1u) : 0u;
    return hs | (hw << 16);
}
inline float2 temporalUnpack(uint v) {
    return float2(float(v & 0xffffu) / 257.0f, float(v >> 16) / 65535.0f);
}

// Column and row sums of the frame and the running average over 64x64 tiles, one threadgroup of 64 per tile,
// each texel read once. Thread t walks column t of the tile down in strips of 8 rows, adding to its column sums top
// to bottom as it reads, and puts the strip's codes and A in threadgroup memory; then threads 0-7 sum the strip's
// rows left to right (strips of 4, 8, 16, 32 rows: 1.13, 1.15, 1.18, 1.66 ms at 4K). Order and expressions are those of the former per-column and per-row kernels (bit-identical).
// Column sums are laid out columnSums[band * width + x] per 64-row band, row sums rowSums[b * height + y] per 64-column
// band b.
constant uint kSumsStrip = 8u;
constant uint kSumsStride = 65u;

kernel void sdrTemporalSums(
    texture2d<float, access::read> yTexture [[texture(0)]],
    texture2d<float, access::read> average [[texture(1)]],
    device float2* columnSums [[buffer(0)]],
    device float2* rowSums [[buffer(1)]],
    uint2 tile [[threadgroup_position_in_grid]],
    uint lane [[thread_index_in_threadgroup]]
) {
    threadgroup uchar codes[kSumsStrip * kSumsStride];
    threadgroup float averages[kSumsStrip * kSumsStride];
    uint width = yTexture.get_width();
    uint height = yTexture.get_height();
    uint2 origin = tile * 64u;
    uint w = min(64u, width - origin.x);
    uint h = min(64u, height - origin.y);
    float cy = 0.0f;
    float cd = 0.0f;
    for (uint y0 = 0u; y0 < h; y0 += kSumsStrip) {
        uint rows = min(kSumsStrip, h - y0);
        if (lane < w) {
            for (uint j = 0u; j < rows; ++j) {
                uint2 p = uint2(origin.x + lane, origin.y + y0 + j);
                float code = rint(yTexture.read(p).r * 255.0f);
                float a = average.read(p).r;
                cy += code;
                cd += a * 255.0f - code;
                codes[j * kSumsStride + lane] = uchar(code);
                averages[j * kSumsStride + lane] = a;
            }
        }
        threadgroup_barrier(mem_flags::mem_threadgroup);
        if (lane < rows) {
            float sy = 0.0f;
            float sd = 0.0f;
            for (uint x = 0u; x < w; ++x) {
                float code = float(codes[lane * kSumsStride + x]);
                sy += code;
                sd += averages[lane * kSumsStride + x] * 255.0f - code;
            }
            rowSums[tile.x * height + origin.y + y0 + lane] = float2(sy, sd);
        }
        threadgroup_barrier(mem_flags::mem_threadgroup);
    }
    if (lane < w) {
        columnSums[tile.y * width + origin.x + lane] = float2(cy, cd);
    }
}


// Frame-wide decisions of the temporal deblock (MotionDeblock's per-frame logic), one record per frame in flight,
// written and read on the GPU only; the CPU reads it after the frame's command buffer completes (studies).
struct TemporalFrame {
    int globalDy;
    int globalDx;
    atomic_uint hasTile;
    atomic_uint moved;
    atomic_uint resetCells;
    atomic_uint changed;
    atomic_uint levelCells;
    atomic_uint resetPixels;
    atomic_uint countMaxBits;   // max noise count after the update (float bits, never negative)
    uint restart;               // forced by the caller (first frame, seek, size change)
    uint cut;
    uint restartAll;
    uint grain;
    uint holdActive;
    float fill;                 // median of the cell noise before the update
    float noiseMedian;          // after the update
    float countMax;
    uint cells;
    float holdMean;             // mean of (last S~ - S) where both W > 0 (sdrTemporalHoldFinal; 0 without a hold)
    float holdCount;
};

// dims = (width, height, cellsX, cellsY) and tiles = (tilesX, tilesY) everywhere below.
struct TemporalDims {
    uint width;
    uint height;
    uint cellsX;
    uint cellsY;
    uint tilesX;
    uint tilesY;
    uint restart;
    uint pad;
};

kernel void sdrTemporalBegin(
    device TemporalFrame& f [[buffer(0)]],
    constant TemporalDims& d [[buffer(1)]],
    uint tid [[thread_position_in_grid]]
) {
    if (tid != 0u) {
        return;
    }
    f.globalDy = 0;
    f.globalDx = 0;
    atomic_store_explicit(&f.hasTile, 0u, memory_order_relaxed);
    atomic_store_explicit(&f.moved, 0u, memory_order_relaxed);
    atomic_store_explicit(&f.resetCells, 0u, memory_order_relaxed);
    atomic_store_explicit(&f.changed, 0u, memory_order_relaxed);
    atomic_store_explicit(&f.levelCells, 0u, memory_order_relaxed);
    atomic_store_explicit(&f.resetPixels, 0u, memory_order_relaxed);
    atomic_store_explicit(&f.countMaxBits, 0u, memory_order_relaxed);
    f.restart = d.restart;
    f.cut = 0u;
    f.restartAll = d.restart;
    f.grain = 0u;
    f.holdActive = 0u;
    f.fill = 0.0f;
    f.noiseMedian = 0.0f;
    f.countMax = 0.0f;
    f.cells = d.cellsX * d.cellsY;
    f.holdMean = 0.0f;
    f.holdCount = 0.0f;
}

// Full-frame profiles (motion.global_motion_px): per row the sums over all columns of y and of A - y, then per
// column. profiles[0 ..< height] = rows, profiles[height ..< height + width] = columns; (sum y, sum (A - y)).
// Kept as sums: y sums are exact integers, so neighbour differences lose nothing to cancellation.
kernel void sdrTemporalProfiles(
    device const float2* columnSums [[buffer(0)]],
    device const float2* rowSums [[buffer(1)]],
    device float2* profiles [[buffer(2)]],
    constant TemporalDims& d [[buffer(3)]],
    device const TemporalFrame& f [[buffer(4)]],
    uint i [[thread_position_in_grid]]
) {
    if (i >= d.height + d.width || f.restart != 0u) {
        return;
    }
    float2 sum = float2(0.0f);
    if (i < d.height) {
        for (uint b = 0u; b < d.tilesX; ++b) {
            sum += rowSums[b * d.height + i];
        }
    } else {
        uint x = i - d.height;
        for (uint b = 0u; b < d.tilesY; ++b) {
            sum += columnSums[b * d.width + x];
        }
    }
    profiles[i] = sum;
}

// motion._profile_shift on both axes: threadgroup 0 the rows (dy), 1 the columns (dx); thread t tries shift t - 64.
// The smallest cost wins, ties to the smaller shift; the shift is kept only below (1 - min_gain) of the cost at 0.
kernel void sdrTemporalGlobalShift(
    device const float2* profiles [[buffer(0)]],
    device TemporalFrame& f [[buffer(1)]],
    constant TemporalDims& d [[buffer(2)]],
    uint t [[thread_index_in_threadgroup]],
    uint axis [[threadgroup_position_in_grid]]
) {
    threadgroup float costs[129];
    threadgroup int counts[129];
    if (f.restart != 0u) {
        return;
    }
    int length = int(axis == 0u ? d.height : d.width);
    uint base = axis == 0u ? 0u : d.height;
    int n = length - 1;
    // Totals in profile sums (the 1 / length scale cancels), compared as total / count by cross-multiplying.
    if (t < 129u) {
        int s = int(t) - 64;
        float total = -1.0f;
        int count = 0;
        if (!(n - abs(s) < n / 2)) {
            int aStart = max(s, 0);
            int aEnd = n + min(s, 0);
            int bStart = max(-s, 0);
            total = 0.0f;
            for (int i = 0; i < aEnd - aStart; ++i) {
                float2 p1 = profiles[base + uint(aStart + i + 1)];
                float2 p0 = profiles[base + uint(aStart + i)];
                float2 q1 = profiles[base + uint(bStart + i + 1)];
                float2 q0 = profiles[base + uint(bStart + i)];
                total += abs((p1.x - p0.x) - ((q1.x - q0.x) + (q1.y - q0.y)));
            }
            count = aEnd - aStart;
        }
        costs[t] = total;
        counts[t] = count;
    }
    threadgroup_barrier(mem_flags::mem_threadgroup);
    if (t != 0u) {
        return;
    }
    int best = 0;
    float bestTotal = 0.0f;
    int bestCount = 0;
    for (int k = 0; k < 129; ++k) {
        if (counts[k] > 0 && (bestCount == 0 || costs[k] * float(bestCount) < bestTotal * float(counts[k]))) {
            best = k - 64;
            bestTotal = costs[k];
            bestCount = counts[k];
        }
    }
    int result = (counts[64] > 0 && bestTotal * float(counts[64]) * 5.0f < costs[64] * float(bestCount) * 4.0f) ? best : 0;
    if (axis == 0u) {
        f.globalDy = result;
    } else {
        f.globalDx = result;
    }
}

// motion.tile_motion: one thread per tile and axis (0: dx from the tile's column profile, 1: dy from its row profile),
// motion._match within +-8 against A's profile; positions outside the frame are skipped. tileShifts[tile] = (dy, dx).
kernel void sdrTemporalTileMatch(
    device const float2* columnSums [[buffer(0)]],
    device const float2* rowSums [[buffer(1)]],
    device int* tileShifts [[buffer(2)]],
    device TemporalFrame& f [[buffer(3)]],
    constant TemporalDims& d [[buffer(4)]],
    uint2 gid [[thread_position_in_grid]]
) {
    uint tile = gid.x;
    if (tile >= d.tilesX * d.tilesY || gid.y > 1u || f.restart != 0u) {
        return;
    }
    const int reach = 8;
    uint tx = tile % d.tilesX;
    uint ty = tile / d.tilesX;
    bool columns = gid.y == 0u;
    int start = int((columns ? tx : ty) * 64u);
    int limit = int(columns ? d.width : d.height);
    int end = min(start + 64, limit);
    float across = columns ? float(min(ty * 64u + 64u, d.height) - ty * 64u) : float(min(tx * 64u + 64u, d.width) - tx * 64u);
    device const float2* sums = columns ? columnSums + ty * d.width : rowSums + tx * d.height;
    int n = end - start - 1;
    // Costs compared as total / valid by cross-multiplying, in profile sums (the 1 / across scale cancels): y sums are
    // integers, so equal costs compare equal and a tie with 0.8 x the cost at 0 stays "no motion", as in the reference.
    int best = 0;
    float bestTotal = 0.0f;
    int bestValid = 0;
    float zeroTotal = 0.0f;
    int zeroValid = 0;
    for (int s = -reach; s <= reach; ++s) {
        float total = 0.0f;
        int valid = 0;
        for (int i = 0; i < n; ++i) {
            int q0 = start - s + i;
            if (q0 < 0 || q0 + 1 >= limit) {
                continue;
            }
            float dp = sums[start + i + 1].x - sums[start + i].x;
            float2 a1 = sums[q0 + 1];
            float2 a0 = sums[q0];
            float dq = (a1.x - a0.x) + (a1.y - a0.y);
            total += abs(dp - dq);
            valid += 1;
        }
        if (valid < n * 3 / 4 || valid == 0) {
            continue;
        }
        if (s == 0) {
            zeroTotal = total;
            zeroValid = valid;
        }
        if (bestValid == 0 || total * float(bestValid) < bestTotal * float(valid)) {
            best = s;
            bestTotal = total;
            bestValid = valid;
        }
    }
    (void)across;
    int result = (zeroValid > 0 && bestTotal * float(zeroValid) * 5.0f < zeroTotal * float(bestValid) * 4.0f) ? best : 0;
    tileShifts[tile * 2u + (columns ? 1u : 0u)] = result;
    if (result != 0) {
        atomic_store_explicit(&f.hasTile, 1u, memory_order_relaxed);
    }
}

// The cut test inputs (MotionDeblock._update): per cell reset (change > reset_detail) and level change (|mean d| >
// cut_level), counted frame-wide, with the moved cells and the reset pixels.
kernel void sdrTemporalCutTest(
    device const float4* stats [[buffer(0)]],
    device const int4* choice [[buffer(1)]],
    device TemporalFrame& f [[buffer(2)]],
    constant TemporalDims& d [[buffer(3)]],
    uint2 cell [[thread_position_in_grid]]
) {
    if (cell.x >= d.cellsX || cell.y >= d.cellsY || f.restart != 0u) {
        return;
    }
    uint index = cell.y * d.cellsX + cell.x;
    float4 s = stats[index];
    bool reset = s.y > 0.75f;
    bool level = abs(s.x) > 2.0f;
    if (reset || level) {
        atomic_fetch_add_explicit(&f.changed, 1u, memory_order_relaxed);
    }
    if (reset) {
        atomic_fetch_add_explicit(&f.resetCells, 1u, memory_order_relaxed);
        uint pixels = min(8u, d.width - cell.x * 8u) * min(8u, d.height - cell.y * 8u);
        atomic_fetch_add_explicit(&f.resetPixels, pixels, memory_order_relaxed);
    }
    if (level) {
        atomic_fetch_add_explicit(&f.levelCells, 1u, memory_order_relaxed);
    }
    if (choice[index].x > 0) {
        atomic_fetch_add_explicit(&f.moved, 1u, memory_order_relaxed);
    }
}

// Exact median of the cell noise (np.median: the mean of the two middle values for an even count) by a two-step
// radix select on the float bits (the noise is never negative). hist = 3 x 65536 counters: high 16 bits, then the
// low 16 bits within the bins of the lower and the upper middle value. select = (count, binLo, rankLo, binHi, rankHi).
kernel void sdrTemporalMedianClear(
    device uint* hist [[buffer(0)]],
    device uint* select [[buffer(1)]],
    uint i [[thread_position_in_grid]]
) {
    if (i < 3u * 65536u) {
        hist[i] = 0u;
    }
    if (i < 8u) {
        select[i] = 0u;
    }
}

inline uint temporalNoiseBits(float v) {
    return v == 0.0f ? 0u : as_type<uint>(v);
}

kernel void sdrTemporalMedianHistHigh(
    device const float4* state [[buffer(0)]],
    device atomic_uint* hist [[buffer(1)]],
    device atomic_uint* select [[buffer(2)]],
    constant uint& cells [[buffer(3)]],
    uint i [[thread_position_in_grid]]
) {
    if (i >= cells) {
        return;
    }
    float v = state[i].y;
    if (isnan(v)) {
        return;
    }
    atomic_fetch_add_explicit(&hist[temporalNoiseBits(v) >> 16], 1u, memory_order_relaxed);
    atomic_fetch_add_explicit(&select[0], 1u, memory_order_relaxed);
}

// One threadgroup of 1024: the bin holding rank r of a 65536-bin histogram and the rank inside it.
inline uint2 temporalFindRank(device const uint* hist, threadgroup uint* partial, uint t, uint rank) {
    uint before = 0u;
    uint chunk = 0u;
    for (; chunk < 1024u; ++chunk) {
        if (before + partial[chunk] > rank) {
            break;
        }
        before += partial[chunk];
    }
    chunk = min(chunk, 1023u);
    for (uint b = chunk * 64u; b < chunk * 64u + 64u; ++b) {
        if (before + hist[b] > rank) {
            return uint2(b, rank - before);
        }
        before += hist[b];
    }
    return uint2(chunk * 64u + 63u, 0u);
}

kernel void sdrTemporalMedianFindHigh(
    device const uint* hist [[buffer(0)]],
    device uint* select [[buffer(1)]],
    uint t [[thread_index_in_threadgroup]]
) {
    threadgroup uint partial[1024];
    uint sum = 0u;
    for (uint b = t * 64u; b < t * 64u + 64u; ++b) {
        sum += hist[b];
    }
    partial[t] = sum;
    threadgroup_barrier(mem_flags::mem_threadgroup);
    if (t != 0u) {
        return;
    }
    uint count = select[0];
    if (count == 0u) {
        return;
    }
    uint2 lo = temporalFindRank(hist, partial, t, (count - 1u) / 2u);
    uint2 hi = temporalFindRank(hist, partial, t, count / 2u);
    select[1] = lo.x;
    select[2] = lo.y;
    select[3] = hi.x;
    select[4] = hi.y;
}

kernel void sdrTemporalMedianHistLow(
    device const float4* state [[buffer(0)]],
    device atomic_uint* hist [[buffer(1)]],
    device const uint* select [[buffer(2)]],
    constant uint& cells [[buffer(3)]],
    uint i [[thread_position_in_grid]]
) {
    if (i >= cells) {
        return;
    }
    float v = state[i].y;
    if (isnan(v)) {
        return;
    }
    uint bits = temporalNoiseBits(v);
    if ((bits >> 16) == select[1]) {
        atomic_fetch_add_explicit(&hist[65536u + (bits & 0xffffu)], 1u, memory_order_relaxed);
    }
    if ((bits >> 16) == select[3]) {
        atomic_fetch_add_explicit(&hist[2u * 65536u + (bits & 0xffffu)], 1u, memory_order_relaxed);
    }
}

// slot 0: f.fill (before the update), 1: f.noiseMedian (after).
kernel void sdrTemporalMedianFindLow(
    device const uint* hist [[buffer(0)]],
    device const uint* select [[buffer(1)]],
    device TemporalFrame& f [[buffer(2)]],
    constant uint& slot [[buffer(3)]],
    uint t [[thread_index_in_threadgroup]]
) {
    threadgroup uint partialLo[1024];
    threadgroup uint partialHi[1024];
    uint sumLo = 0u;
    uint sumHi = 0u;
    for (uint b = t * 64u; b < t * 64u + 64u; ++b) {
        sumLo += hist[65536u + b];
        sumHi += hist[2u * 65536u + b];
    }
    partialLo[t] = sumLo;
    partialHi[t] = sumHi;
    threadgroup_barrier(mem_flags::mem_threadgroup);
    if (t != 0u) {
        return;
    }
    float median = 0.0f;
    if (select[0] > 0u) {
        uint2 lo = temporalFindRank(hist + 65536u, partialLo, t, select[2]);
        uint2 hi = temporalFindRank(hist + 2u * 65536u, partialHi, t, select[4]);
        float a = as_type<float>((select[1] << 16) | lo.x);
        float b = as_type<float>((select[3] << 16) | hi.x);
        median = (a + b) * 0.5f;
    }
    if (slot == 0u) {
        f.fill = median;
    } else {
        f.noiseMedian = median;
    }
}

// Per cell (MotionDeblock._update and _restart): the cut decision from the counts, then the state taken from the
// chosen predictor's cell (rint(shift / 8)) and the round 3 update, or the restart. state = (variance, noise, count,
// noise count). Also the per-cell (alpha, dead band, reset) for the average update and the cells gate (allowance,
// slack) and warm-up fade of the grain path.
kernel void sdrTemporalCellState(
    device const float4* stats [[buffer(0)]],
    device const int4* choice [[buffer(1)]],
    device const float4* stateIn [[buffer(2)]],
    device float4* stateOut [[buffer(3)]],
    device float4* cellUpdate [[buffer(4)]],
    device float2* gate [[buffer(5)]],
    device float* confidence [[buffer(6)]],
    device TemporalFrame& f [[buffer(7)]],
    constant TemporalDims& d [[buffer(8)]],
    uint2 cell [[thread_position_in_grid]]
) {
    if (cell.x >= d.cellsX || cell.y >= d.cellsY) {
        return;
    }
    uint cells = d.cellsX * d.cellsY;
    uint index = cell.y * d.cellsX + cell.x;
    bool restart = f.restart != 0u;
    bool cut = !restart && atomic_load_explicit(&f.changed, memory_order_relaxed) * 2u > cells;
    float4 next;
    if (restart) {
        next = float4(1.0f, 0.0f, 1.0f, 0.0f);
        cellUpdate[index] = float4(0.0f, 0.0f, 1.0f, 0.0f);
    } else if (cut) {
        next = float4(1.0f, f.fill, 1.0f, 1.0f);
        cellUpdate[index] = float4(0.0f, 0.0f, 1.0f, 0.0f);
    } else {
        float4 s = stats[index];
        bool reset = s.y > 0.75f;
        int4 c = choice[index];
        int sx = int(cell.x);
        int sy = int(cell.y);
        if (c.x > 0) {
            sy -= int(rint(float(c.y) / 8.0f));
            sx -= int(rint(float(c.z) / 8.0f));
        }
        bool outside = sy < 0 || sy >= int(d.cellsY) || sx < 0 || sx >= int(d.cellsX);
        float4 prior = outside ? float4(1.0f, f.fill, 0.0f, 0.0f) : stateIn[uint(sy) * d.cellsX + uint(sx)];
        float v = prior.x;
        float n = prior.y;
        float k = prior.z;
        float nk = prior.w;
        float a = max(0.125f, 1.0f / (k + 1.0f));
        float band = 0.05f + 3.0f * n / 8.0f;
        cellUpdate[index] = float4(a, band, reset ? 1.0f : 0.0f, 0.0f);
        float sd = sqrt(max(s.z - s.x * s.x, 0.0f));
        float frameNoise = sd / sqrt(1.0f + v);
        float wn = max(0.125f, 1.0f / (floor(nk) + 1.0f));
        next = float4(reset ? 1.0f : (1.0f - a) * (1.0f - a) * v + a * a,
                      sqrt(reset ? n * n : (1.0f - wn) * n * n + wn * frameNoise * frameNoise),
                      reset ? 1.0f : k + 1.0f,
                      reset ? nk : floor(nk) + 1.0f);
    }
    stateOut[index] = next;
    float sdev = sqrt(next.x);
    gate[index] = float2(8.0f * next.y * sdev, 6.0f * (next.y / 8.0f * sdev) + 0.05f + 3.0f * next.y / 8.0f);
    confidence[index] = clamp((next.z - 1.0f) / 8.0f, 0.0f, 1.0f);
    atomic_fetch_max_explicit(&f.countMaxBits, as_type<uint>(max(next.w, 0.0f)), memory_order_relaxed);
    if (index == 0u) {
        f.cut = cut ? 1u : 0u;
        f.restartAll = (restart || cut) ? 1u : 0u;
        f.holdActive = (restart || cut) ? 0u : 1u;
    }
}

// The path (TemporalDeblock: median cell noise below grain_on or no frame-to-frame sample yet: clean) and the
// indirect dispatch arguments of the branch passes. templates[i] = (threadgroups x, y, z, branch: 0 clean, 1 grain,
// 2 hold); args[i] = the threadgroups, or 0 when the branch is off.
kernel void sdrTemporalFlags(
    device TemporalFrame& f [[buffer(0)]],
    device const uint4* templates [[buffer(1)]],
    device uint* args [[buffer(2)]],
    constant uint& count [[buffer(3)]],
    uint tid [[thread_position_in_grid]]
) {
    if (tid != 0u) {
        return;
    }
    float countMax = as_type<float>(atomic_load_explicit(&f.countMaxBits, memory_order_relaxed));
    f.countMax = countMax;
    bool grain = !(f.noiseMedian < 0.05f || countMax == 0.0f);
    f.grain = grain ? 1u : 0u;
    for (uint i = 0u; i < count; ++i) {
        uint4 t = templates[i];
        bool on = t.w == 0u ? !grain : (t.w == 1u ? grain : f.holdActive != 0u);
        args[i * 3u] = on ? t.x : 0u;
        args[i * 3u + 1u] = on ? t.y : 0u;
        args[i * 3u + 2u] = on ? t.z : 0u;
    }
}

// Each candidate predictor (A in place, A moved by the global shift, A moved by the cell's tile shift) against the
// frame, and the choice (MotionDeblock._update), per 8x8 cell. stats = (mean d, mean |d - mean d|, mean d^2,
// mean |d|) of the chosen one; change and score are INFINITY where a pixel of the moved A is outside the frame.
// choice = (candidate index, dy, dx, 0).
// One threadgroup of 128 threads per strip of 16 cells in a cell row. Each thread reads one pixel column of the
// strip (coalesced) and keeps the code and, per candidate, the moved A in threadgroup memory; then one thread per
// (cell, candidate) sums its cell in the row-major order of the reference loop with the reference's expressions
// (code - av, code - av - meanD), so the sums are bit-identical to a serial pass. (A stored d = code - av gave
// different bits for partial edge cells, where meanD is inexact: the 0.75 reset threshold can be hit exactly.)
constant uint kCandidateStrip = 16u;   // cells per threadgroup
constant uint kCandidateStride = 65u;  // floats per cell (and candidate) in threadgroup memory (64 + 1 against bank conflicts)

inline int2 temporalCandidateShift(int k, int2 global, bool hasGlobal, bool hasTile, int2 tile) {
    if (k == 0) {
        return int2(0);
    }
    return (k == 1 && hasGlobal) ? global : tile;
}

kernel void sdrTemporalCandidates(
    texture2d<float, access::read> yTexture [[texture(0)]],
    texture2d<float, access::read> average [[texture(1)]],
    device const TemporalFrame& f [[buffer(0)]],
    device const int2* tileShifts [[buffer(1)]],
    device float4* stats [[buffer(2)]],
    device int4* choice [[buffer(3)]],
    uint2 group [[threadgroup_position_in_grid]],
    uint tid [[thread_index_in_threadgroup]]
) {
    threadgroup uchar codes[kCandidateStrip * kCandidateStride];  // codes are whole numbers 0-255: exact as uchar
    threadgroup float moved[3u * kCandidateStrip * kCandidateStride];
    threadgroup float4 candidateStats[3u * kCandidateStrip];
    if (f.restart != 0u) {
        return;  // the same for the whole grid
    }
    int width = int(yTexture.get_width());
    int height = int(yTexture.get_height());
    uint cellsX = deblockGroups(uint(width), 8u);
    uint tilesX = deblockGroups(uint(width), 64u);
    int2 global = int2(f.globalDy, f.globalDx);
    bool hasGlobal = global.x != 0 || global.y != 0;
    bool hasTile = atomic_load_explicit(&f.hasTile, memory_order_relaxed) != 0u;
    int count = 1 + int(hasGlobal) + int(hasTile);
    int originY = int(group.y) * 8;
    int endY = min(originY + 8, height);
    // Phase 1: thread tid reads column x of the strip.
    {
        uint cellInStrip = tid / 8u;
        int x = int(group.x * kCandidateStrip * 8u + tid);
        if (x < width) {
            int2 tile = tileShifts[uint(originY / 64) * tilesX + uint(x / 64)];
            for (int y = originY; y < endY; ++y) {
                float code = rint(yTexture.read(uint2(uint(x), uint(y))).r * 255.0f);
                uint at = uint(y - originY) * 8u + (tid & 7u);
                codes[cellInStrip * kCandidateStride + at] = uchar(code);
                for (int k = 0; k < count; ++k) {
                    int2 v = temporalCandidateShift(k, global, hasGlobal, hasTile, tile);
                    int2 src = int2(x - v.y, y - v.x);
                    bool outside = src.x < 0 || src.y < 0 || src.x >= width || src.y >= height;
                    float av = outside ? code : average.read(uint2(src)).r * 255.0f;
                    moved[(uint(k) * kCandidateStrip + cellInStrip) * kCandidateStride + at] = av;
                }
            }
        }
    }
    threadgroup_barrier(mem_flags::mem_threadgroup);
    // Phase 2: thread (k, cell) sums its cell in the reference order.
    uint cellInStrip = tid % kCandidateStrip;
    int k = int(tid / kCandidateStrip);
    uint cellX = group.x * kCandidateStrip + cellInStrip;
    if (k < count && cellX < cellsX) {
        int2 origin = int2(int(cellX) * 8, originY);
        int2 end = min(origin + 8, int2(width, height));
        int rows = end.y - origin.y;
        int cols = end.x - origin.x;
        float n = float(rows * cols);
        int2 tile = tileShifts[uint(origin.y / 64) * tilesX + uint(origin.x / 64)];
        int2 v = temporalCandidateShift(k, global, hasGlobal, hasTile, tile);
        // some pixel's source (x - dx, y - dy) is outside the frame
        bool outside = origin.x - v.y < 0 || origin.y - v.x < 0 || end.x - 1 - v.y >= width || end.y - 1 - v.x >= height;
        threadgroup const uchar* cellCodes = codes + cellInStrip * kCandidateStride;
        threadgroup const float* cellMoved = moved + (uint(k) * kCandidateStrip + cellInStrip) * kCandidateStride;
        float sum = 0.0f;
        float sumAbs = 0.0f;
        float sumSq = 0.0f;
        for (int y = 0; y < rows; ++y) {
            for (int x = 0; x < cols; ++x) {
                float code = float(cellCodes[y * 8 + x]);
                float av = cellMoved[y * 8 + x];
                float d = code - av;
                sum += d;
                sumAbs += abs(d);
                sumSq += d * d;
            }
        }
        float meanD = sum / n;
        float sumDev = 0.0f;
        for (int y = 0; y < rows; ++y) {
            for (int x = 0; x < cols; ++x) {
                float code = float(cellCodes[y * 8 + x]);
                float av = cellMoved[y * 8 + x];
                sumDev += abs(code - av - meanD);
            }
        }
        float change = outside ? INFINITY : sumDev / n;
        float score = outside ? INFINITY : sumAbs / n;
        candidateStats[uint(k) * kCandidateStrip + cellInStrip] = float4(meanD, change, sumSq / n, score);
    }
    threadgroup_barrier(mem_flags::mem_threadgroup);
    // Phase 3: one thread per cell chooses.
    if (tid >= kCandidateStrip || cellX >= cellsX) {
        return;
    }
    int2 tile = tileShifts[uint(originY / 64) * tilesX + (cellX * 8u) / 64u];
    float4 best = float4(0.0f);
    float bestScore = INFINITY;
    int4 bestChoice = int4(0);
    for (int c = 0; c < count; ++c) {
        float4 s = candidateStats[uint(c) * kCandidateStrip + cellInStrip];
        if (c == 0 || s.w < 0.9f * bestScore - 0.02f) {
            int2 v = temporalCandidateShift(c, global, hasGlobal, hasTile, tile);
            best = s;
            bestScore = s.w;
            bestChoice = int4(c, v.x, v.y, 0);
        }
    }
    uint index = group.y * cellsX + cellX;
    stats[index] = best;
    choice[index] = bestChoice;
}


// The running average (MotionDeblock._update): per cell (alpha, dead band, reset) from the CPU; A moved by the
// cell's chosen shift; the cell's mean change followed beyond the band, the rest averaged with alpha.
kernel void sdrTemporalUpdateAverage(
    texture2d<float, access::read> yTexture [[texture(0)]],
    texture2d<float, access::read> averageIn [[texture(1)]],
    texture2d<float, access::write> averageOut [[texture(2)]],
    device const TemporalFrame& f [[buffer(0)]],
    device const float4* stats [[buffer(1)]],
    device const int4* choice [[buffer(2)]],
    device const float4* cellUpdate [[buffer(3)]],
    uint2 gid [[thread_position_in_grid]]
) {
    int width = int(yTexture.get_width());
    int height = int(yTexture.get_height());
    if (int(gid.x) >= width || int(gid.y) >= height) {
        return;
    }
    float code = rint(yTexture.read(gid).r * 255.0f);
    uint index = (gid.y / 8u) * deblockGroups(uint(width), 8u) + gid.x / 8u;
    float4 update = cellUpdate[index];
    if (f.restartAll != 0u || update.z > 0.5f) {
        averageOut.write(float4(code / 255.0f), gid);
        return;
    }
    int4 c = choice[index];
    int2 src = int2(gid) - int2(c.z, c.y);
    float av = (src.x < 0 || src.y < 0 || src.x >= width || src.y >= height) ? code : averageIn.read(uint2(src)).r * 255.0f;
    float meanD = stats[index].x;
    float d = code - av;
    float inside = clamp(meanD, -update.y, update.y);
    averageOut.write(float4((av + (meanD - inside) + update.x * (inside + (d - meanD))) / 255.0f), gid);
}

// Level-8 statistics of A for the 'cells' gate, and the least-squares plane of each cell (deblock_reference.cell_plane).
// atlas = (mean, min, max, count), atlas2 = (cell mean min, cell mean max, range - allowance, slack),
// plane = (c0, bx, by, 0) with plane(u, v) = c0 + bx u + by v, u and v the pixel's offsets in the cell.
kernel void sdrTemporalCellStats(
    texture2d<float, access::read> average [[texture(0)]],
    texture2d<float, access::write> atlas [[texture(1)]],
    texture2d<float, access::write> atlas2 [[texture(2)]],
    texture2d<float, access::write> plane [[texture(3)]],
    device const float2* gate [[buffer(0)]],
    uint2 cell [[thread_position_in_grid]],
    uint2 block [[threadgroup_position_in_grid]],
    uint tid [[thread_index_in_threadgroup]]
) {
    // The threadgroup's 64x64 block of A, read once: cell c of the block (row-major, c = tid) at blockA[c * 65 + v * 8 + u].
    threadgroup float blockA[64 * 65];
    uint width = average.get_width();
    uint height = average.get_height();
    uint2 blockOrigin = block * 64u;
    // Thread t reads column t of the block, 16 rows at a time with every read issued before the stores (reads past the
    // frame edge are clamped and not stored): one read at a time left the pass waiting on memory.
    uint2 last = uint2(width - 1u, height - 1u);
    uint px = blockOrigin.x + tid;
    threadgroup float* columnA = blockA + (tid >> 3u) * 65u + (tid & 7u);
    for (uint k0 = 0u; k0 < 64u; k0 += 16u) {
        float v[16];
        #pragma unroll
        for (uint k = 0u; k < 16u; ++k) {
            v[k] = average.read(min(uint2(px, blockOrigin.y + k0 + k), last)).r;
        }
        #pragma unroll
        for (uint k = 0u; k < 16u; ++k) {
            uint row = k0 + k;
            if (px < width && blockOrigin.y + row < height) {
                columnA[(row >> 3u) * 8u * 65u + (row & 7u) * 8u] = v[k];
            }
        }
    }
    threadgroup_barrier(mem_flags::mem_threadgroup);
    uint cellsX = deblockGroups(width, 8u);
    if (cell.x >= cellsX || cell.y >= deblockGroups(height, 8u)) {
        return;
    }
    threadgroup const float* cellA = blockA + tid * 65u;
    uint2 origin = cell * 8u;
    uint2 end = min(origin + 8u, uint2(width, height));
    float sum = 0.0f;
    float lo = 1.0e9f;
    float hi = -1.0e9f;
    float su = 0.0f;
    float sv = 0.0f;
    for (uint y = origin.y; y < end.y; ++y) {
        for (uint x = origin.x; x < end.x; ++x) {
            float a = cellA[(y - origin.y) * 8u + (x - origin.x)] * 255.0f;
            sum += a;
            lo = min(lo, a);
            hi = max(hi, a);
            su += float(x - origin.x);
            sv += float(y - origin.y);
        }
    }
    float n = float((end.x - origin.x) * (end.y - origin.y));
    float mean = sum / n;
    float mu = su / n;
    float mv = sv / n;
    float suu = 0.0f, svv = 0.0f, suv = 0.0f, suy = 0.0f, svy = 0.0f;
    for (uint y = origin.y; y < end.y; ++y) {
        for (uint x = origin.x; x < end.x; ++x) {
            float uc = float(x - origin.x) - mu;
            float vc = float(y - origin.y) - mv;
            float a = cellA[(y - origin.y) * 8u + (x - origin.x)] * 255.0f - mean;
            suu += uc * uc;
            svv += vc * vc;
            suv += uc * vc;
            suy += uc * a;
            svy += vc * a;
        }
    }
    float det = suu * svv - suv * suv;
    float bx = det > 1.0e-9f ? (svv * suy - suv * svy) / det : 0.0f;
    float by = det > 1.0e-9f ? (suu * svy - suv * suy) / det : 0.0f;
    float2 g = gate[cell.y * cellsX + cell.x];
    atlas.write(float4(mean, lo, hi, n), cell);
    atlas2.write(float4(mean, mean, (hi - lo) - g.x, g.y), cell);
    plane.write(float4(mean - bx * mu - by * mv, bx, by, 0.0f), cell);
}

// sdrDeblockReduce for both atlases: atlas2 takes the min of the cell-mean minima, the max of the maxima, of the
// excess and of the slack.
kernel void sdrTemporalReduce(
    texture2d<float, access::read_write> atlas [[texture(0)]],
    texture2d<float, access::read_write> atlas2 [[texture(1)]],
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
    float4 t = float4(1.0e9f, -1.0e9f, -1.0e9f, 0.0f);
    for (uint dy = 0u; dy < 2u; ++dy) {
        for (uint dx = 0u; dx < 2u; ++dx) {
            uint2 child = group * 2u + uint2(dx, dy);
            if (child.x >= fromGroups.x || child.y >= fromGroups.y) {
                continue;
            }
            float4 s = atlas.read(uint2(child.x, fromRow + child.y));
            float4 c = atlas2.read(uint2(child.x, fromRow + child.y));
            weighted += s.x * s.w;
            count += s.w;
            lo = min(lo, s.y);
            hi = max(hi, s.z);
            t = float4(min(t.x, c.x), max(t.y, c.y), max(t.z, c.z), max(t.w, c.w));
        }
    }
    atlas.write(float4(weighted / count, lo, hi, count), uint2(group.x, toRow + group.y));
    atlas2.write(t, uint2(group.x, toRow + group.y));
}

// Corner weights with the 'cells' gate (deblock_reference.level_value_and_weight, gate 'cells'): every cell in the
// quad's groups spans at most rangeCodes beyond its allowance, and the cell means and neighbouring group means span
// at most rangeCodes + the quad's largest slack. params as sdrDeblockCorners; gate.x = rangeCodes.
kernel void sdrTemporalCorners(
    texture2d<float, access::read> atlas [[texture(0)]],
    texture2d<float, access::write> corners [[texture(1)]],
    texture2d<float, access::read> atlas2 [[texture(2)]],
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
    float range = gate.x;
    int2 k = int2(corner);
    float weight = 1.0f;
    for (int i = 0; i < 4 && weight > 0.0f; ++i) {
        int2 quad = clamp(k - 1 + int2(i & 1, (i >> 1) & 1), int2(0), groups);
        if (level > 8u && (quad.x <= 0 || quad.y <= 0 || quad.x >= groups.x || quad.y >= groups.y)) {
            weight = 0.0f;
            break;
        }
        int2 g0 = clamp(quad - 1, int2(0), groups - 1);
        int2 g1 = clamp(quad, int2(0), groups - 1);
        float4 s[4];
        float4 c[4];
        for (int j = 0; j < 4; ++j) {
            int2 g = int2((j & 1) ? g1.x : g0.x, (j & 2) ? g1.y : g0.y);
            s[j] = atlas.read(uint2(uint(g.x), levelRow + uint(g.y)));
            c[j] = atlas2.read(uint2(uint(g.x), levelRow + uint(g.y)));
        }
        float excess = max(max(c[0].z, c[1].z), max(c[2].z, c[3].z));
        float crange = max(max(c[0].y - c[0].x, c[1].y - c[1].x), max(c[2].y - c[2].x, c[3].y - c[3].x));
        float slack = max(max(c[0].w, c[1].w), max(c[2].w, c[3].w));
        float step = max(max(abs(s[0].x - s[1].x), abs(s[2].x - s[3].x)),
                         max(abs(s[0].x - s[2].x), abs(s[1].x - s[3].x)));
        if (!(excess <= range && crange <= range + slack && step <= range + slack)) {
            weight = 0.0f;
        }
    }
    corners.write(float4(weight), uint2(corner.x, deblockCornerRow(level, params.y) + corner.y));
}

constant float temporalHoldK = 0.875f;     // MotionDeblock hold k, band, soft
constant float temporalHoldBand = 0.6f;
constant float temporalHoldSoft = 0.75f;

// MotionDeblock._hold for one pixel: S~ from the frame's S and W, the previous frame's held (S~, W) and the frame's
// hold mean. S itself when the frame has no hold (first frame, restart, cut).
inline float temporalHeldValue(float s, float w, float2 last, device const TemporalFrame& f) {
    if (f.holdActive == 0u) {
        return s;
    }
    bool ok = w > 0.0f && last.y > 0.0f;
    float diff = (ok ? last.x - s : 0.0f) - f.holdMean;
    float lo = (1.0f - temporalHoldSoft) * temporalHoldBand;
    float weight = clamp((temporalHoldBand - abs(diff)) / (temporalHoldBand - lo), 0.0f, 1.0f) * temporalHoldK * (ok ? last.y : 0.0f);
    return s + weight * diff;
}

// The deblocked luma in codes, -1 where W = 0 (then nv12LumaSignal runs dequantize). Clean path:
// clip(y + W (S~ - y), +-clamp). Grain path: y + clip(W (S~ - base(A)) fade, +-clamp), base = plane + q (rint(A) - plane).
// held holds the last frame's (S~, W) once this frame's smooth pass ran. Used by the main kernel (nv12LumaSignal)
// and by sdrTemporalOutput (probe and study only).
inline float temporalDeblockedCode(float code, uint2 gid, texture2d<uint, access::read> smooth,
                                   texture2d<uint, access::read> held, texture2d<float, access::read> average,
                                   texture2d<float, access::read> plane, device const float* confidence,
                                   device const TemporalFrame& f, float clampCodes) {
    float2 sw = temporalUnpack(smooth.read(gid).r);
    float w = sw.y;
    if (!(w > 0.0f)) {
        return -1.0f;
    }
    float sHeld = temporalHeldValue(sw.x, w, f.holdActive != 0u ? temporalUnpack(held.read(gid).r) : float2(0.0f), f);
    if (f.grain == 0u) {
        return clamp(code + w * (sHeld - code), code - clampCodes, code + clampCodes);
    }
    uint2 cells = uint2(deblockGroups(average.get_width(), 8u), deblockGroups(average.get_height(), 8u));
    float a = average.read(gid).r * 255.0f;
    uint2 cell = gid / 8u;
    float4 pl = plane.read(cell);
    float planeValue = pl.x + pl.y * float(gid.x - cell.x * 8u) + pl.z * float(gid.y - cell.y * 8u);
    float r = rint(a);
    float q = clamp((0.35f - abs(a - r)) / (0.35f - 0.2f), 0.0f, 1.0f);
    float base = planeValue + q * (r - planeValue);
    float2 t = clamp((float2(gid) + 0.5f) / 8.0f - 0.5f, float2(0.0f), float2(cells) - 1.0f);
    uint2 c0 = uint2(floor(t));
    uint2 c1 = min(c0 + 1u, cells - 1u);
    float2 ft = t - float2(c0);
    float k00 = confidence[c0.y * cells.x + c0.x];
    float k10 = confidence[c0.y * cells.x + c1.x];
    float k01 = confidence[c1.y * cells.x + c0.x];
    float k11 = confidence[c1.y * cells.x + c1.x];
    float fade = (k00 * (1.0f - ft.x) + k10 * ft.x) * (1.0f - ft.y) + (k01 * (1.0f - ft.x) + k11 * ft.x) * ft.y;
    return code + clamp(w * (sHeld - base) * fade, -clampCodes, clampCodes);
}

// The filter's smooth value S and weight W = 1 - prod(1 - w_L) (motion.smooth_parts) from atlas and corners, and,
// when this frame holds, the hold mean's first stage, in one pass of 16x16 threadgroups. S is the centre where W = 0:
// the 8-bit y on the clean path, A on the grain path. modes.x = maxLevel (64 or 128).
// First, when this frame holds, the last frame's held S~ (its S and W still in smooth) goes into held: the hold of
// frame n - 1 is finished here, one frame late, so the main kernel only reads. Then per threadgroup the sum and
// count of (held S~ - S) where both W > 0, from the packed values (sdrTemporalHoldFinal adds them up).
kernel void sdrTemporalSmoothHold(
    texture2d<float, access::read> centreTexture [[texture(0)]],
    texture2d<uint, access::read_write> smooth [[texture(1)]],
    texture2d<float, access::read> averageTexture [[texture(2)]],
    texture2d<uint, access::read_write> held [[texture(3)]],
    device const TemporalFrame& f [[buffer(1)]],
    device const TemporalFrame& last [[buffer(2)]],
    device float2* partials [[buffer(3)]],
    texture2d<float, access::read> atlas [[texture(5)]],
    texture2d<float, access::read> corners [[texture(6)]],
    constant int2& modes [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]],
    uint tid [[thread_index_in_threadgroup]],
    uint2 tg [[threadgroup_position_in_grid]],
    uint2 tgCount [[threadgroups_per_grid]]
) {
    threadgroup float2 shared[256];
    // Per level, the 4x4 atlas values and 4x4 corner values this 16x16 tile can read, loaded once by the first
    // 32 threads per level (slot s = level maxLevel >> s), so each pixel reads threadgroup memory instead of 8
    // texture reads per level. Same values and the same arithmetic as deblockLevelSample: bit-identical.
    threadgroup float levelAtlas[5 * 16];
    threadgroup float levelCorners[5 * 16];
    uint2 frameSize = uint2(centreTexture.get_width(), centreTexture.get_height());
    bool holds = f.holdActive != 0u;
    uint cellRows = deblockGroups(frameSize.y, 8u);
    uint2 origin = tg * 16u;
    {
        uint slot = tid >> 5;
        uint level = uint(modes.x) >> slot;
        if (slot < 5u && level >= 8u) {
            uint a = tid & 3u;
            uint b = (tid >> 2) & 3u;
            int2 groups = int2(int(deblockGroups(frameSize.x, level)), int(deblockGroups(frameSize.y, level)));
            int2 i0min = int2(floor((float2(origin) + 0.5f) / float(level) - 0.5f));
            if (((tid >> 4) & 1u) == 0u) {
                int2 g = clamp(i0min + int2(int(a), int(b)), int2(0), groups - 1);
                levelAtlas[slot * 16u + b * 4u + a] = atlas.read(uint2(uint(g.x), deblockLevelRow(level, cellRows) + uint(g.y))).x;
            } else {
                int2 q = i0min + 1 + int2(int(a), int(b));  // corners exist for q in [0, groups + 1]
                bool inside = q.x >= 0 && q.y >= 0 && q.x <= groups.x + 1 && q.y <= groups.y + 1;
                levelCorners[slot * 16u + b * 4u + a] =
                    inside ? corners.read(uint2(uint(q.x), deblockCornerRow(level, cellRows) + uint(q.y))).x : 0.0f;
            }
        }
    }
    threadgroup_barrier(mem_flags::mem_threadgroup);
    float2 value = float2(0.0f);
    if (gid.x < frameSize.x && gid.y < frameSize.y) {
        uint heldBits = 0u;
        if (holds) {
            float2 lastSW = temporalUnpack(smooth.read(gid).r);
            float sHeld = temporalHeldValue(lastSW.x, lastSW.y, temporalUnpack(held.read(gid).r), last);
            heldBits = temporalPack(lastSW.y > 0.0f ? sHeld : 0.0f, lastSW.y);
            held.write(uint4(heldBits), gid);
        }
        float centre = f.grain == 0u ? rint(centreTexture.read(gid).r * 255.0f) : averageTexture.read(gid).r * 255.0f;
        float sum = 0.0f;
        float remaining = 1.0f;
        uint slot = 0u;
        for (uint level = uint(modes.x); level >= 8u && remaining > 0.0f; level /= 2u, ++slot) {
            float2 vw = deblockLevelSampleTile(levelAtlas + slot * 16u, levelCorners + slot * 16u, gid, origin, level);
            sum += remaining * vw.y * vw.x;
            remaining *= 1.0f - vw.y;
        }
        float w = 1.0f - remaining;
        uint smoothBits = temporalPack(w > 0.0f ? sum / w : centre, w);
        smooth.write(uint4(smoothBits), gid);
        if (holds) {
            float2 sw = temporalUnpack(smoothBits);
            float2 h = temporalUnpack(heldBits);
            if (sw.y > 0.0f && h.y > 0.0f) {
                value = float2(h.x - sw.x, 1.0f);
            }
        }
    }
    if (!holds) {
        return;  // the same for the whole grid
    }
    shared[tid] = value;
    threadgroup_barrier(mem_flags::mem_threadgroup);
    for (uint s = 128u; s > 0u; s >>= 1u) {
        if (tid < s) {
            shared[tid] += shared[tid + s];
        }
        threadgroup_barrier(mem_flags::mem_threadgroup);
    }
    if (tid == 0u) {
        partials[tg.y * tgCount.x + tg.x] = shared[0];
    }
}

// Hold mean, stage 2: one threadgroup of 256 sums the partials; result = (mean, count).
kernel void sdrTemporalHoldFinal(
    device const float2* partials [[buffer(0)]],
    constant uint& count [[buffer(1)]],
    device TemporalFrame& f [[buffer(2)]],
    uint tid [[thread_index_in_threadgroup]]
) {
    threadgroup float2 shared[256];
    float2 value = float2(0.0f);
    for (uint i = tid; i < count; i += 256u) {
        value += partials[i];
    }
    shared[tid] = value;
    threadgroup_barrier(mem_flags::mem_threadgroup);
    for (uint s = 128u; s > 0u; s >>= 1u) {
        if (tid < s) {
            shared[tid] += shared[tid + s];
        }
        threadgroup_barrier(mem_flags::mem_threadgroup);
    }
    if (tid == 0u) {
        f.holdMean = shared[0].y > 0.0f ? shared[0].x / shared[0].y : 0.0f;
        f.holdCount = shared[0].y;
    }
}

// The deblocked luma alone (temporalDeblockedCode) for the probe and the source study; playback reads it in the main
// kernel instead. Reads only.
kernel void sdrTemporalOutput(
    texture2d<float, access::read> yTexture [[texture(0)]],
    texture2d<float, access::read> average [[texture(1)]],
    texture2d<uint, access::read> smooth [[texture(2)]],
    texture2d<uint, access::read> held [[texture(3)]],
    texture2d<float, access::read> plane [[texture(5)]],
    texture2d<float, access::write> output [[texture(6)]],
    constant float& clampCodes [[buffer(0)]],
    device const float* confidence [[buffer(2)]],
    device const TemporalFrame& f [[buffer(3)]],
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x >= yTexture.get_width() || gid.y >= yTexture.get_height()) {
        return;
    }
    float code = rint(yTexture.read(gid).r * 255.0f);
    output.write(float4(temporalDeblockedCode(code, gid, smooth, held, average, plane, confidence, f, clampCodes)), gid);
}

// Realtime kernels: no gain-guidance code at all, so the unguided path keeps
// its pre-guidance register footprint and speed. Guided variants follow.
// 8-bit dequantisation before expansion (HDRConfiguration.sdrDequantizeStrength).
// The inverse tone curve spreads the top of an 8-bit signal over hundreds of
// nits, so one stored code becomes a visible band. A range-gated 5x5 mean
// recovers sub-code precision in areas that differ only by quantisation:
// neighbours more than about 1.5 codes away (edges, texture) get no weight,
// and the result never leaves the centre code's quantisation interval.
// The temporal deblock's state the main kernel reads (textures 8 and 9, buffers 4 and 5; placeholders otherwise).
struct TemporalDeblockInputs {
    texture2d<uint, access::read> smooth;
    texture2d<uint, access::read> held;
    device const TemporalFrame* frame;
    device const float* confidence;
};

template <typename YTexture>
inline float nv12LumaSignal(YTexture yTexture, texture2d<float, access::read> deblockAtlas,
                            texture2d<float, access::read> deblockCorners, TemporalDeblockInputs temporal, uint2 gid,
                            constant SDRToHDRParameters& p) {
    float centre = yTexture.read(gid).r;
    // The deblock runs first; with strength 0 this is the previous code exactly (the textures are not read).
    // Temporal: deblockAtlas is the running average A, deblockCorners the cell planes.
    if (p.sdrDeblockStrength > 0.0f && p.sdrDeblockTemporal != 0) {
        float codes = temporalDeblockedCode(rint(centre * 255.0f), gid, temporal.smooth, temporal.held, deblockAtlas,
                                            deblockCorners, temporal.confidence, *temporal.frame, p.sdrDeblockClampCodes);
        if (codes >= 0.0f) {
            float deblocked = mix(rint(centre * 255.0f), codes, min(p.sdrDeblockStrength, 1.0f)) / 255.0f;
            return (deblocked - p.yOffset) * p.yScale;
        }
    } else if (p.sdrDeblockStrength > 0.0f) {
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
    texture2d<uint, access::read> temporalSmooth [[texture(8)]],
    texture2d<uint, access::read> temporalHeld [[texture(9)]],
    device const TemporalFrame* temporalFrame [[buffer(4)]],
    device const float* temporalConfidence [[buffer(5)]],
    texture2d<float, access::read> recoveryMap [[texture(7)]],
    constant SDRToHDRParameters& p [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x >= outputTexture.get_width() || gid.y >= outputTexture.get_height()) {
        return;
    }
    float y = nv12LumaSignal(yTexture, deblockAtlas, deblockCorners, TemporalDeblockInputs{temporalSmooth, temporalHeld, temporalFrame, temporalConfidence}, gid, p);
    float2 uv = reconstructedChroma(uvTexture, gid, p);
    float3 signalRGB = ycbcrToRGB(y, uv, p);
    outputTexture.write(half4(float4(transformSignalRGB(signalRGB, p, 1.0f, skinRegion(yTexture, uvTexture, gid, 0u, signalRGB, p), highlightAreaAt(areaMask, gid, uint2(outputTexture.get_width(), outputTexture.get_height()), p), broadSurfaceAt(broadMask, gid, uint2(outputTexture.get_width(), outputTexture.get_height()), p), highlightRecoveryAt(recoveryMap, gid, uint2(outputTexture.get_width(), outputTexture.get_height()), p)), 1.0f)), gid);
}

kernel void sdrP010ToHDR(
    texture2d<float, access::read> yTexture [[texture(0)]],
    texture2d<float, access::read> uvTexture [[texture(1)]],
    texture2d<half, access::write> outputTexture [[texture(2)]],
    texture2d<float, access::sample> areaMask [[texture(3)]],
    texture2d<float, access::sample> broadMask [[texture(4)]],
    texture2d<float, access::read> recoveryMap [[texture(7)]],
    constant SDRToHDRParameters& p [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x >= outputTexture.get_width() || gid.y >= outputTexture.get_height()) {
        return;
    }
    float y = p010LumaSignal(yTexture.read(gid).r, p);
    float2 uv = p010ChromaSignalInterpolated(reconstructedChroma(uvTexture, gid, p), p);
    float3 signalRGB = ycbcrToRGB(y, uv, p);
    outputTexture.write(half4(float4(transformSignalRGB(signalRGB, p, 1.0f, skinRegion(yTexture, uvTexture, gid, 1u, signalRGB, p), highlightAreaAt(areaMask, gid, uint2(outputTexture.get_width(), outputTexture.get_height()), p), broadSurfaceAt(broadMask, gid, uint2(outputTexture.get_width(), outputTexture.get_height()), p), highlightRecoveryAt(recoveryMap, gid, uint2(outputTexture.get_width(), outputTexture.get_height()), p)), 1.0f)), gid);
}

kernel void sdrBGRA8ToHDR(
    texture2d<float, access::read> inputTexture [[texture(0)]],
    texture2d<half, access::write> outputTexture [[texture(1)]],
    texture2d<float, access::sample> areaMask [[texture(2)]],
    texture2d<float, access::sample> broadMask [[texture(3)]],
    texture2d<float, access::read> recoveryMap [[texture(4)]],
    constant SDRToHDRParameters& p [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x >= outputTexture.get_width() || gid.y >= outputTexture.get_height()) {
        return;
    }
    float4 input = inputTexture.read(gid);
    outputTexture.write(half4(float4(transformSignalRGB(input.rgb, p, 1.0f, skinRegion(inputTexture, gid, input.rgb, p), highlightAreaAt(areaMask, gid, uint2(outputTexture.get_width(), outputTexture.get_height()), p), broadSurfaceAt(broadMask, gid, uint2(outputTexture.get_width(), outputTexture.get_height()), p), highlightRecoveryAt(recoveryMap, gid, uint2(outputTexture.get_width(), outputTexture.get_height()), p)), 1.0f)), gid);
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
    texture2d<uint, access::read> temporalSmooth [[texture(8)]],
    texture2d<uint, access::read> temporalHeld [[texture(9)]],
    device const TemporalFrame* temporalFrame [[buffer(4)]],
    device const float* temporalConfidence [[buffer(5)]],
    texture2d<float, access::read> recoveryMap [[texture(7)]],
    constant SDRToHDRParameters& p [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x >= outputTexture.get_width() || gid.y >= outputTexture.get_height()) {
        return;
    }
    float y = nv12LumaSignal(yTexture, deblockAtlas, deblockCorners, TemporalDeblockInputs{temporalSmooth, temporalHeld, temporalFrame, temporalConfidence}, gid, p);
    float2 uv = reconstructedChroma(uvTexture, gid, p);
    float3 signalRGB = ycbcrToRGB(y, uv, p);
    float guidance = gainGuidanceRatio(yTexture, gid, 0u, p);
    outputTexture.write(half4(float4(transformSignalRGB(signalRGB, p, guidance, skinRegion(yTexture, uvTexture, gid, 0u, signalRGB, p), highlightAreaAt(areaMask, gid, uint2(outputTexture.get_width(), outputTexture.get_height()), p), broadSurfaceAt(broadMask, gid, uint2(outputTexture.get_width(), outputTexture.get_height()), p), highlightRecoveryAt(recoveryMap, gid, uint2(outputTexture.get_width(), outputTexture.get_height()), p)), 1.0f)), gid);
}

kernel void sdrP010ToHDRGuided(
    texture2d<float, access::sample> yTexture [[texture(0)]],
    texture2d<float, access::read> uvTexture [[texture(1)]],
    texture2d<half, access::write> outputTexture [[texture(2)]],
    texture2d<float, access::sample> areaMask [[texture(3)]],
    texture2d<float, access::sample> broadMask [[texture(4)]],
    texture2d<float, access::read> recoveryMap [[texture(7)]],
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
    outputTexture.write(half4(float4(transformSignalRGB(signalRGB, p, guidance, skinRegion(yTexture, uvTexture, gid, 1u, signalRGB, p), highlightAreaAt(areaMask, gid, uint2(outputTexture.get_width(), outputTexture.get_height()), p), broadSurfaceAt(broadMask, gid, uint2(outputTexture.get_width(), outputTexture.get_height()), p), highlightRecoveryAt(recoveryMap, gid, uint2(outputTexture.get_width(), outputTexture.get_height()), p)), 1.0f)), gid);
}

kernel void sdrBGRA8ToHDRGuided(
    texture2d<float, access::read> inputTexture [[texture(0)]],
    texture2d<half, access::write> outputTexture [[texture(1)]],
    texture2d<float, access::sample> areaMask [[texture(2)]],
    texture2d<float, access::sample> broadMask [[texture(3)]],
    texture2d<float, access::read> recoveryMap [[texture(4)]],
    constant SDRToHDRParameters& p [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x >= outputTexture.get_width() || gid.y >= outputTexture.get_height()) {
        return;
    }
    float4 input = inputTexture.read(gid);
    float guidance = gainGuidanceRatio(inputTexture, gid, 2u, p);
    outputTexture.write(half4(float4(transformSignalRGB(input.rgb, p, guidance, skinRegion(inputTexture, gid, input.rgb, p), highlightAreaAt(areaMask, gid, uint2(outputTexture.get_width(), outputTexture.get_height()), p), broadSurfaceAt(broadMask, gid, uint2(outputTexture.get_width(), outputTexture.get_height()), p), highlightRecoveryAt(recoveryMap, gid, uint2(outputTexture.get_width(), outputTexture.get_height()), p)), 1.0f)), gid);
}

kernel void sdrNV12ToHDRDebug(
    texture2d<float, access::sample> yTexture [[texture(0)]],
    texture2d<float, access::read> uvTexture [[texture(1)]],
    texture2d<half, access::write> outputTexture [[texture(2)]],
    texture2d<float, access::sample> areaMask [[texture(3)]],
    texture2d<float, access::sample> broadMask [[texture(4)]],
    texture2d<float, access::read> deblockAtlas [[texture(5)]],
    texture2d<float, access::read> deblockCorners [[texture(6)]],
    texture2d<uint, access::read> temporalSmooth [[texture(8)]],
    texture2d<uint, access::read> temporalHeld [[texture(9)]],
    device const TemporalFrame* temporalFrame [[buffer(4)]],
    device const float* temporalConfidence [[buffer(5)]],
    texture2d<float, access::read> recoveryMap [[texture(7)]],
    constant SDRToHDRParameters& p [[buffer(0)]],
    device HDRDebugStats* stats [[buffer(1)]],
    device atomic_uint* histograms [[buffer(2)]],
    device atomic_uint* details [[buffer(3)]],
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x >= outputTexture.get_width() || gid.y >= outputTexture.get_height()) {
        return;
    }
    float y = nv12LumaSignal(yTexture, deblockAtlas, deblockCorners, TemporalDeblockInputs{temporalSmooth, temporalHeld, temporalFrame, temporalConfidence}, gid, p);
    float3 signalRGB = ycbcrToRGB(y, reconstructedChroma(uvTexture, gid, p), p);
    float3 output = transformSignalRGB(signalRGB, p, gainGuidanceRatio(yTexture, gid, 0u, p), skinRegion(yTexture, uvTexture, gid, 0u, signalRGB, p), highlightAreaAt(areaMask, gid, uint2(outputTexture.get_width(), outputTexture.get_height()), p), broadSurfaceAt(broadMask, gid, uint2(outputTexture.get_width(), outputTexture.get_height()), p), highlightRecoveryAt(recoveryMap, gid, uint2(outputTexture.get_width(), outputTexture.get_height()), p));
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
    texture2d<float, access::read> recoveryMap [[texture(7)]],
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
    float3 output = transformSignalRGB(signalRGB, p, gainGuidanceRatio(yTexture, gid, 1u, p), skinRegion(yTexture, uvTexture, gid, 1u, signalRGB, p), highlightAreaAt(areaMask, gid, uint2(outputTexture.get_width(), outputTexture.get_height()), p), broadSurfaceAt(broadMask, gid, uint2(outputTexture.get_width(), outputTexture.get_height()), p), highlightRecoveryAt(recoveryMap, gid, uint2(outputTexture.get_width(), outputTexture.get_height()), p));
    outputTexture.write(half4(float4(output, 1.0f)), gid);
    accumulateDebug(signalRGB, output, p, stats, histograms, details, gid,
                    outputTexture.get_width(), outputTexture.get_height());
}

kernel void sdrBGRA8ToHDRDebug(
    texture2d<float, access::read> inputTexture [[texture(0)]],
    texture2d<half, access::write> outputTexture [[texture(1)]],
    texture2d<float, access::sample> areaMask [[texture(2)]],
    texture2d<float, access::sample> broadMask [[texture(3)]],
    texture2d<float, access::read> recoveryMap [[texture(4)]],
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
    float3 output = transformSignalRGB(signalRGB, p, gainGuidanceRatio(inputTexture, gid, 2u, p), skinRegion(inputTexture, gid, signalRGB, p), highlightAreaAt(areaMask, gid, uint2(outputTexture.get_width(), outputTexture.get_height()), p), broadSurfaceAt(broadMask, gid, uint2(outputTexture.get_width(), outputTexture.get_height()), p), highlightRecoveryAt(recoveryMap, gid, uint2(outputTexture.get_width(), outputTexture.get_height()), p));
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
    texture2d<uint, access::read> temporalSmooth [[texture(8)]],
    texture2d<uint, access::read> temporalHeld [[texture(9)]],
    device const TemporalFrame* temporalFrame [[buffer(4)]],
    device const float* temporalConfidence [[buffer(5)]],
    texture2d<float, access::read> recoveryMap [[texture(7)]],
    constant SDRToHDRParameters& p [[buffer(0)]],
    uint2 cell [[thread_position_in_grid]]
) {
    uint2 grid = uint2(outputTexture.get_width(), outputTexture.get_height());
    if (cell.x >= grid.x || cell.y >= grid.y) {
        return;
    }
    uint2 size = uint2(yTexture.get_width(), yTexture.get_height());
    uint2 gid = sampledSourcePosition(cell, grid, size);
    float y = nv12LumaSignal(yTexture, deblockAtlas, deblockCorners, TemporalDeblockInputs{temporalSmooth, temporalHeld, temporalFrame, temporalConfidence}, gid, p);
    float2 uv = reconstructedChroma(uvTexture, gid, p);
    float3 signalRGB = ycbcrToRGB(y, uv, p);
    outputTexture.write(half4(float4(transformSignalRGB(signalRGB, p, 1.0f, skinRegion(yTexture, uvTexture, gid, 0u, signalRGB, p), highlightAreaAt(areaMask, gid, size, p), broadSurfaceAt(broadMask, gid, size, p), highlightRecoveryAt(recoveryMap, gid, size, p)), 1.0f)), cell);
}

kernel void sdrP010ToHDRSampled(
    texture2d<float, access::read> yTexture [[texture(0)]],
    texture2d<float, access::read> uvTexture [[texture(1)]],
    texture2d<half, access::write> outputTexture [[texture(2)]],
    texture2d<float, access::sample> areaMask [[texture(3)]],
    texture2d<float, access::sample> broadMask [[texture(4)]],
    texture2d<float, access::read> recoveryMap [[texture(7)]],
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
    outputTexture.write(half4(float4(transformSignalRGB(signalRGB, p, 1.0f, skinRegion(yTexture, uvTexture, gid, 1u, signalRGB, p), highlightAreaAt(areaMask, gid, size, p), broadSurfaceAt(broadMask, gid, size, p), highlightRecoveryAt(recoveryMap, gid, size, p)), 1.0f)), cell);
}

kernel void sdrBGRA8ToHDRSampled(
    texture2d<float, access::read> inputTexture [[texture(0)]],
    texture2d<half, access::write> outputTexture [[texture(1)]],
    texture2d<float, access::sample> areaMask [[texture(2)]],
    texture2d<float, access::sample> broadMask [[texture(3)]],
    texture2d<float, access::read> recoveryMap [[texture(4)]],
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
    outputTexture.write(half4(float4(transformSignalRGB(input.rgb, p, 1.0f, skinRegion(inputTexture, gid, input.rgb, p), highlightAreaAt(areaMask, gid, size, p), broadSurfaceAt(broadMask, gid, size, p), highlightRecoveryAt(recoveryMap, gid, size, p)), 1.0f)), cell);
}

kernel void sdrNV12ToHDRGuidedSampled(
    texture2d<float, access::sample> yTexture [[texture(0)]],
    texture2d<float, access::read> uvTexture [[texture(1)]],
    texture2d<half, access::write> outputTexture [[texture(2)]],
    texture2d<float, access::sample> areaMask [[texture(3)]],
    texture2d<float, access::sample> broadMask [[texture(4)]],
    texture2d<float, access::read> deblockAtlas [[texture(5)]],
    texture2d<float, access::read> deblockCorners [[texture(6)]],
    texture2d<uint, access::read> temporalSmooth [[texture(8)]],
    texture2d<uint, access::read> temporalHeld [[texture(9)]],
    device const TemporalFrame* temporalFrame [[buffer(4)]],
    device const float* temporalConfidence [[buffer(5)]],
    texture2d<float, access::read> recoveryMap [[texture(7)]],
    constant SDRToHDRParameters& p [[buffer(0)]],
    uint2 cell [[thread_position_in_grid]]
) {
    uint2 grid = uint2(outputTexture.get_width(), outputTexture.get_height());
    if (cell.x >= grid.x || cell.y >= grid.y) {
        return;
    }
    uint2 size = uint2(yTexture.get_width(), yTexture.get_height());
    uint2 gid = sampledSourcePosition(cell, grid, size);
    float y = nv12LumaSignal(yTexture, deblockAtlas, deblockCorners, TemporalDeblockInputs{temporalSmooth, temporalHeld, temporalFrame, temporalConfidence}, gid, p);
    float2 uv = reconstructedChroma(uvTexture, gid, p);
    float3 signalRGB = ycbcrToRGB(y, uv, p);
    float guidance = gainGuidanceRatio(yTexture, gid, 0u, p);
    outputTexture.write(half4(float4(transformSignalRGB(signalRGB, p, guidance, skinRegion(yTexture, uvTexture, gid, 0u, signalRGB, p), highlightAreaAt(areaMask, gid, size, p), broadSurfaceAt(broadMask, gid, size, p), highlightRecoveryAt(recoveryMap, gid, size, p)), 1.0f)), cell);
}

kernel void sdrP010ToHDRGuidedSampled(
    texture2d<float, access::sample> yTexture [[texture(0)]],
    texture2d<float, access::read> uvTexture [[texture(1)]],
    texture2d<half, access::write> outputTexture [[texture(2)]],
    texture2d<float, access::sample> areaMask [[texture(3)]],
    texture2d<float, access::sample> broadMask [[texture(4)]],
    texture2d<float, access::read> recoveryMap [[texture(7)]],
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
    outputTexture.write(half4(float4(transformSignalRGB(signalRGB, p, guidance, skinRegion(yTexture, uvTexture, gid, 1u, signalRGB, p), highlightAreaAt(areaMask, gid, size, p), broadSurfaceAt(broadMask, gid, size, p), highlightRecoveryAt(recoveryMap, gid, size, p)), 1.0f)), cell);
}

kernel void sdrBGRA8ToHDRGuidedSampled(
    texture2d<float, access::read> inputTexture [[texture(0)]],
    texture2d<half, access::write> outputTexture [[texture(1)]],
    texture2d<float, access::sample> areaMask [[texture(2)]],
    texture2d<float, access::sample> broadMask [[texture(3)]],
    texture2d<float, access::read> recoveryMap [[texture(4)]],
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
    outputTexture.write(half4(float4(transformSignalRGB(input.rgb, p, guidance, skinRegion(inputTexture, gid, input.rgb, p), highlightAreaAt(areaMask, gid, size, p), broadSurfaceAt(broadMask, gid, size, p), highlightRecoveryAt(recoveryMap, gid, size, p)), 1.0f)), cell);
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

// MARK: Highlight recovery map (HDRConfiguration.highlightRecovery)
//
// DRAFT, NOT YET COMPILED. Builds the recovery map that transformSignalRGB
// samples (highlightRecoveryAt). Pass by pass twin of
// tools/highlight-recovery/hr_core.py (recover, maps part); the CPU port
// tools/highlight-recovery/metal_port.py follows this code line by line.
// Encoded by HighlightRecoveryEncoder.swift, in this order:
//   1. coverage{NV12,P010,BGRA}: mean linear RGB, c_any, c_all per map cell
//      (mapScale x mapScale source pixels).
//   2. prepare: level 0 of the colour pyramid, jump-flood seeds.
//   3. jumpFlood x log2 passes: nearest outside pixel for inside pixels and
//      nearest inside pixel for outside pixels, in one RGBA int texture.
//   4. distance: d (depth inside fully clipped blobs), od (distance outside).
//   5. maxDown x levels: max pyramid of d.
//   6. ringGlow: level 0 of the slope/glow pyramid.
//   7. pushDown x levels and pullUp x levels for both pyramids
//      (normalised convolution, hr_core.push_pull).
//   8. finalMap: q.rgb and peak stops.
// The tunables are twins of hr_core.DEFAULTS.

constant float kHighlightRecoveryColourLow = 0.15f;
constant float kHighlightRecoveryColourHigh = 0.50f;
constant float kHighlightRecoveryColourConfidence = 0.05f;
constant float kHighlightRecoveryRingPixels = 3.0f;
constant float kHighlightRecoveryGlowIn = 1.5f;
constant float kHighlightRecoveryGlowOut = 4.5f;
constant float kHighlightRecoverySlopeCap = 0.6f;
constant float kHighlightRecoverySizeLow = 0.03f;
constant float kHighlightRecoverySizeHigh = 0.12f;
constant float kHighlightRecoveryHardLow = 0.10f;
constant float kHighlightRecoveryHardHigh = 0.30f;
constant float kHighlightRecoveryDomeGain = 1.0f;
constant float kHighlightRecoveryPullSaturate = 0.5f;
// Levels of the max pyramid the final pass can read (array size below and
// HighlightRecoveryEncoder.maxLevels): a map up to 4096 cells wide.

// Twin of HighlightRecoveryDispatchParameters (HighlightRecoveryEncoder.swift).
struct HighlightRecoveryDispatchParameters {
    uint2 mapSize;            // level 0 of every map: frame / mapScale, floored
    uint mapScale;            // source pixels per map cell, each axis
    int jumpStep;             // jumpFlood: this pass's step
    uint2 sourceSize;         // pushDown/maxDown: level read; pullUp: coarse level read
    uint2 targetSize;         // pushDown/maxDown/pullUp: level written
    uint pullMode;            // pullUp: 0 colour (rgb by a), 1 two pairs (x by y, z by w)
    uint radiusLevels;        // levels of the max pyramid local_max_radius may use
    uint maxWithinLevel;      // level of the max pyramid read by the size guard
    uint maxLevels;           // levels of the max pyramid that exist
    uint2 levelSizes[13];     // size of every max-pyramid level (finalMap)
    uint insideMaxPool;       // coverage: 1 = also store each cell's max c_all (see highlightRecoveryInside)
};

// --- 1. coverage ----------------------------------------------------------

struct HighlightRecoveryCell {
    float3 linearSum;
    float anySum;
    float allSum;
    float allMax;
};

inline void highlightRecoveryAccumulate(thread HighlightRecoveryCell& cell, float3 signal,
                                        constant SDRToHDRParameters& p) {
    float3 linearRGB = linearizeSignal(signal, p);
    float3 c = highlightRecoveryClipWeights(clamp(signal, 0.0f, 1.0f));
    cell.linearSum += linearRGB;
    cell.anySum += max(c.x, max(c.y, c.z));
    float clippedAll = min(c.x, min(c.y, c.z));
    cell.allSum += clippedAll;
    cell.allMax = max(cell.allMax, clippedAll);
}

// cellsB (RG32Float): x mean c_all, y max c_all when the max-pool inside test
// is on, else 0 (then the inside test is the mean test alone).
inline void highlightRecoveryWriteCell(thread const HighlightRecoveryCell& cell, uint scale, uint insideMaxPool,
                                       texture2d<float, access::write> cellsA,
                                       texture2d<float, access::write> cellsB, uint2 gid) {
    float n = float(scale * scale);
    cellsA.write(float4(cell.linearSum / n, cell.anySum / n), gid);
    cellsB.write(float4(cell.allSum / n, insideMaxPool != 0u ? cell.allMax : 0.0f, 0.0f, 0.0f), gid);
}

kernel void highlightRecoveryCoverageNV12(
    texture2d<float, access::read> yTexture [[texture(0)]],
    texture2d<float, access::read> uvTexture [[texture(1)]],
    texture2d<float, access::write> cellsA [[texture(2)]],
    texture2d<float, access::write> cellsB [[texture(3)]],
    constant SDRToHDRParameters& p [[buffer(0)]],
    constant HighlightRecoveryDispatchParameters& r [[buffer(1)]],
    uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= r.mapSize.x || gid.y >= r.mapSize.y) return;
    HighlightRecoveryCell cell = { float3(0.0f), 0.0f, 0.0f, 0.0f };
    for (uint j = 0u; j < r.mapScale; ++j) {
        for (uint i = 0u; i < r.mapScale; ++i) {
            uint2 position = gid * r.mapScale + uint2(i, j);
            float y = (yTexture.read(position).r - p.yOffset) * p.yScale;
            highlightRecoveryAccumulate(cell, ycbcrToRGB(y, reconstructedChroma(uvTexture, position, p), p), p);
        }
    }
    highlightRecoveryWriteCell(cell, r.mapScale, r.insideMaxPool, cellsA, cellsB, gid);
}

kernel void highlightRecoveryCoverageP010(
    texture2d<float, access::read> yTexture [[texture(0)]],
    texture2d<float, access::read> uvTexture [[texture(1)]],
    texture2d<float, access::write> cellsA [[texture(2)]],
    texture2d<float, access::write> cellsB [[texture(3)]],
    constant SDRToHDRParameters& p [[buffer(0)]],
    constant HighlightRecoveryDispatchParameters& r [[buffer(1)]],
    uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= r.mapSize.x || gid.y >= r.mapSize.y) return;
    HighlightRecoveryCell cell = { float3(0.0f), 0.0f, 0.0f, 0.0f };
    for (uint j = 0u; j < r.mapScale; ++j) {
        for (uint i = 0u; i < r.mapScale; ++i) {
            uint2 position = gid * r.mapScale + uint2(i, j);
            float y = p010LumaSignal(yTexture.read(position).r, p);
            float2 uv = p010ChromaSignalInterpolated(reconstructedChroma(uvTexture, position, p), p);
            highlightRecoveryAccumulate(cell, ycbcrToRGB(y, uv, p), p);
        }
    }
    highlightRecoveryWriteCell(cell, r.mapScale, r.insideMaxPool, cellsA, cellsB, gid);
}

kernel void highlightRecoveryCoverageBGRA(
    texture2d<float, access::read> inputTexture [[texture(0)]],
    texture2d<float, access::write> cellsA [[texture(1)]],
    texture2d<float, access::write> cellsB [[texture(2)]],
    constant SDRToHDRParameters& p [[buffer(0)]],
    constant HighlightRecoveryDispatchParameters& r [[buffer(1)]],
    uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= r.mapSize.x || gid.y >= r.mapSize.y) return;
    HighlightRecoveryCell cell = { float3(0.0f), 0.0f, 0.0f, 0.0f };
    for (uint j = 0u; j < r.mapScale; ++j) {
        for (uint i = 0u; i < r.mapScale; ++i) {
            highlightRecoveryAccumulate(cell, inputTexture.read(gid * r.mapScale + uint2(i, j)).rgb, p);
        }
    }
    highlightRecoveryWriteCell(cell, r.mapScale, r.insideMaxPool, cellsA, cellsB, gid);
}

// --- 2. prepare -------------------------------------------------------------

// A cell is inside a fully clipped blob when its mean c_all is above 0.5,
// or (max pool, maps smaller than the frame) when any of its pixels is fully
// clipped: a specular smaller than a cell then stays in the map as it crosses
// the cell grid instead of dropping in and out (tools/highlight-recovery/
// TEMPORAL_RESULTS.md, finding 4). With one pixel per cell max = mean, so the
// test is the mean test alone.
inline bool highlightRecoveryInside(texture2d<float, access::read> cellsB, uint2 position) {
    float2 b = cellsB.read(position).xy;
    return b.x > 0.5f || b.y > 0.99f;
}

kernel void highlightRecoveryPrepare(
    texture2d<float, access::read> cellsA [[texture(0)]],
    texture2d<float, access::read> cellsB [[texture(1)]],
    texture2d<float, access::write> colourLevel0 [[texture(2)]],
    texture2d<int, access::write> seeds [[texture(3)]],
    constant HighlightRecoveryDispatchParameters& r [[buffer(1)]],
    uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= r.mapSize.x || gid.y >= r.mapSize.y) return;
    float4 a = cellsA.read(gid);
    float3 linearRGB = a.xyz;
    float y = dot(linearRGB, kBT709Luma);
    float3 q = linearRGB / max(y, 1e-6f);
    float maxChannel = max(linearRGB.x, max(linearRGB.y, linearRGB.z));
    // The colour of bright unclipped pixels is the light's colour; dark
    // surroundings say little about it.
    float w = (1.0f - a.w) * (1.0f - a.w) * smoothStepSafe(kHighlightRecoveryColourLow, kHighlightRecoveryColourHigh, maxChannel);
    colourLevel0.write(float4(q * w, w), gid);
    // xy: seed for inside cells (nearest outside cell); zw: seed for outside
    // cells (nearest inside cell). -1 means no seed yet.
    int2 self = int2(gid);
    bool inside = highlightRecoveryInside(cellsB, gid);
    seeds.write(int4(inside ? int2(-1) : self, inside ? self : int2(-1)), gid);
}

// --- 3. jump flooding -------------------------------------------------------

inline int highlightRecoverySquaredDistance(int2 seed, int2 position) {
    int2 d = seed - position;
    return d.x * d.x + d.y * d.y;
}

// One pass at r.jumpStep, 9 taps, for both seed sets. Taps are visited in the
// order of hr_core.jump_flood_distance (dy, then dx, each -step, 0, +step) and
// a candidate wins only if strictly nearer, so ties resolve the same way.
kernel void highlightRecoveryJumpFlood(
    texture2d<int, access::read> source [[texture(0)]],
    texture2d<int, access::write> destination [[texture(1)]],
    constant HighlightRecoveryDispatchParameters& r [[buffer(1)]],
    uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= r.mapSize.x || gid.y >= r.mapSize.y) return;
    int2 position = int2(gid);
    int2 last = int2(r.mapSize) - 1;
    int4 best = source.read(gid);
    int bestInside = best.x >= 0 ? highlightRecoverySquaredDistance(best.xy, position) : numeric_limits<int>::max();
    int bestOutside = best.z >= 0 ? highlightRecoverySquaredDistance(best.zw, position) : numeric_limits<int>::max();
    int step = r.jumpStep;
    for (int dy = -1; dy <= 1; ++dy) {
        for (int dx = -1; dx <= 1; ++dx) {
            if (dx == 0 && dy == 0) continue;
            int4 candidate = source.read(uint2(clamp(position + int2(dx, dy) * step, int2(0), last)));
            if (candidate.x >= 0) {
                int d = highlightRecoverySquaredDistance(candidate.xy, position);
                if (d < bestInside) { bestInside = d; best.xy = candidate.xy; }
            }
            if (candidate.z >= 0) {
                int d = highlightRecoverySquaredDistance(candidate.zw, position);
                if (d < bestOutside) { bestOutside = d; best.zw = candidate.zw; }
            }
        }
    }
    destination.write(best, gid);
}

// --- 4. distances -----------------------------------------------------------

// x: d, depth of an inside cell (distance to the nearest outside cell), 0
// outside; y: od, distance of an outside cell to the nearest inside cell, 0
// inside. With no seed at all, max(map width, height) (as hr_core).
kernel void highlightRecoveryDistance(
    texture2d<int, access::read> seeds [[texture(0)]],
    texture2d<float, access::read> cellsB [[texture(1)]],
    texture2d<float, access::write> distances [[texture(2)]],
    texture2d<float, access::write> maxLevel0 [[texture(3)]],
    constant HighlightRecoveryDispatchParameters& r [[buffer(1)]],
    uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= r.mapSize.x || gid.y >= r.mapSize.y) return;
    int4 seed = seeds.read(gid);
    int2 position = int2(gid);
    float far = float(max(r.mapSize.x, r.mapSize.y));
    bool inside = highlightRecoveryInside(cellsB, gid);
    float d = 0.0f, od = 0.0f;
    if (inside) {
        d = seed.x >= 0 ? min(sqrt(float(highlightRecoverySquaredDistance(seed.xy, position))), far) : far;
    } else {
        od = seed.z >= 0 ? min(sqrt(float(highlightRecoverySquaredDistance(seed.zw, position))), far) : far;
    }
    distances.write(float4(d, od, 0.0f, 0.0f), gid);
    maxLevel0.write(float4(d), gid);
}

// --- 5. max pyramid of d ------------------------------------------------------

// 2x2 maximum; texels past an odd edge count as 0 (hr_core.down2_max).
kernel void highlightRecoveryMaxDown(
    texture2d<float, access::read> source [[texture(0)]],
    texture2d<float, access::write> destination [[texture(1)]],
    constant HighlightRecoveryDispatchParameters& r [[buffer(1)]],
    uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= r.targetSize.x || gid.y >= r.targetSize.y) return;
    float value = 0.0f;
    for (uint j = 0u; j < 2u; ++j) {
        for (uint i = 0u; i < 2u; ++i) {
            uint2 q = gid * 2u + uint2(i, j);
            if (q.x < r.sourceSize.x && q.y < r.sourceSize.y) value = max(value, source.read(q).x);
        }
    }
    destination.write(float4(value), gid);
}

// --- 6. rim slope and glow ------------------------------------------------------

inline float highlightRecoveryLogLuminance(texture2d<float, access::read> cellsA, int2 position, int2 last) {
    float3 linearRGB = cellsA.read(uint2(clamp(position, int2(0), last))).xyz;
    return log2(max(dot(linearRGB, kBT709Luma), 1e-4f));
}

// Level 0 of the slope/glow pyramid: x = k * ring weight, y = ring weight,
// z = glow * glow weight, w = glow weight. k is |grad log2 Y| (central
// differences, edge clamped) on a ring 0-3 cells outside a blob; the glow is
// the largest linear channel 1.5-4.5 cells outside it.
kernel void highlightRecoveryRingGlow(
    texture2d<float, access::read> cellsA [[texture(0)]],
    texture2d<float, access::read> cellsB [[texture(1)]],
    texture2d<float, access::read> distances [[texture(2)]],
    texture2d<float, access::write> slopeLevel0 [[texture(3)]],
    constant HighlightRecoveryDispatchParameters& r [[buffer(1)]],
    uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= r.mapSize.x || gid.y >= r.mapSize.y) return;
    int2 position = int2(gid);
    int2 last = int2(r.mapSize) - 1;
    float gx = (highlightRecoveryLogLuminance(cellsA, position + int2(1, 0), last) -
                highlightRecoveryLogLuminance(cellsA, position - int2(1, 0), last)) / 2.0f;
    float gy = (highlightRecoveryLogLuminance(cellsA, position + int2(0, 1), last) -
                highlightRecoveryLogLuminance(cellsA, position - int2(0, 1), last)) / 2.0f;
    float k = sqrt(gx * gx + gy * gy);
    float4 a = cellsA.read(gid);
    float maxChannel = max(a.x, max(a.y, a.z));
    bool inside = highlightRecoveryInside(cellsB, gid);
    float od = distances.read(gid).y;
    float ring = (!inside && od > 0.0f && od <= kHighlightRecoveryRingPixels && a.w < 0.5f) ? 1.0f : 0.0f;
    float glow = (!inside && od > kHighlightRecoveryGlowIn && od <= kHighlightRecoveryGlowOut) ? 1.0f : 0.0f;
    slopeLevel0.write(float4(k * ring, ring, maxChannel * glow, glow), gid);
}

// --- 7. push-pull -----------------------------------------------------------------

// Push: 2x2 sum / 4 of weighted values and weights; texels past an odd edge
// count as 0 (hr_core.down2_sum). Shared by both pyramids.
kernel void highlightRecoveryPushDown(
    texture2d<float, access::read> source [[texture(0)]],
    texture2d<float, access::write> destination [[texture(1)]],
    constant HighlightRecoveryDispatchParameters& r [[buffer(1)]],
    uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= r.targetSize.x || gid.y >= r.targetSize.y) return;
    float4 sum = float4(0.0f);
    for (uint j = 0u; j < 2u; ++j) {
        for (uint i = 0u; i < 2u; ++i) {
            uint2 q = gid * 2u + uint2(i, j);
            if (q.x < r.sourceSize.x && q.y < r.sourceSize.y) sum += source.read(q);
        }
    }
    destination.write(sum / 4.0f, gid);
}

// Pull: where this level's own weight is low, fill from the coarser (already
// pulled) level, bilinearly: a = own + (1 - keep) * coarse, keep =
// clamp(own weight / 0.5, 0, 1). The coarser level and the destination are
// level-0-sized ping-pong textures; only their top-left sourceSize /
// targetSize texels are used.
kernel void highlightRecoveryPullUp(
    texture2d<float, access::read> own [[texture(0)]],
    texture2d<float, access::read> coarse [[texture(1)]],
    texture2d<float, access::write> destination [[texture(2)]],
    constant HighlightRecoveryDispatchParameters& r [[buffer(1)]],
    uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= r.targetSize.x || gid.y >= r.targetSize.y) return;
    float4 level = own.read(gid);
    float4 up = highlightRecoveryBilinear(coarse, r.sourceSize, gid, r.targetSize);
    float4 result;
    if (r.pullMode == 0u) {
        float keep = clamp(level.w / kHighlightRecoveryPullSaturate, 0.0f, 1.0f);
        result = level + (1.0f - keep) * up;
    } else {
        float keepA = clamp(level.y / kHighlightRecoveryPullSaturate, 0.0f, 1.0f);
        float keepB = clamp(level.w / kHighlightRecoveryPullSaturate, 0.0f, 1.0f);
        result = float4(level.xy + (1.0f - keepA) * up.xy, level.zw + (1.0f - keepB) * up.zw);
    }
    destination.write(result, gid);
}

// --- 8. the recovery map ------------------------------------------------------------

inline float highlightRecoveryLevelMax3x3(array<texture2d<float, access::read>, 13> levels,
                                          constant HighlightRecoveryDispatchParameters& r, uint level, uint2 cell) {
    uint2 size = r.levelSizes[level];
    int2 last = int2(size) - 1;
    int2 centre = min(int2(cell), last);
    float value = 0.0f;
    for (int dy = -1; dy <= 1; ++dy) {
        for (int dx = -1; dx <= 1; ++dx) {
            value = max(value, levels[level].read(uint2(clamp(centre + int2(dx, dy), int2(0), last))).x);
        }
    }
    return value;
}

kernel void highlightRecoveryFinalMap(
    texture2d<float, access::read> colourPulled [[texture(0)]],
    texture2d<float, access::read> slopePulled [[texture(1)]],
    texture2d<float, access::read> distances [[texture(2)]],
    texture2d<float, access::write> recoveryMap [[texture(3)]],
    array<texture2d<float, access::read>, 13> maxLevels [[texture(4)]],
    constant HighlightRecoveryDispatchParameters& r [[buffer(1)]],
    uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= r.mapSize.x || gid.y >= r.mapSize.y) return;
    // Colour of the light; neutral where no bright colour is near.
    float4 colour = colourPulled.read(gid);
    float3 q = colour.xyz / max(colour.w, 1e-9f);
    float confidence = clamp(colour.w / kHighlightRecoveryColourConfidence, 0.0f, 1.0f);
    q = 1.0f + confidence * (q - 1.0f);
    q = q / max(dot(q, kBT709Luma), 1e-6f);

    // Peak inside fully clipped blobs.
    float4 slope = slopePulled.read(gid);
    float k = slope.x / max(slope.y, 1e-9f);
    float slopeWeight = slope.y;
    float glow = slope.z / max(slope.w, 1e-9f);
    float d = distances.read(gid).x;
    float dome = 0.0f;
    if (d > 0.0f && slopeWeight > 1e-6f) {
        // Blob radius: max of d within about 2d (hr_core.local_max_radius).
        uint level = uint(clamp(ceil(log2(max(2.0f * d, 1.0f))), 0.0f, float(r.radiusLevels - 1u)));
        float rc = d;
        if (level > 0u) rc = max(rc, highlightRecoveryLevelMax3x3(maxLevels, r, level, gid >> level));
        // Size guard: deep interior within reach means a broad surface
        // (hr_core.max_within at size_hi x map height).
        uint sizeLevel = min(r.maxWithinLevel, r.maxLevels - 1u);
        float rcSize = max(d, highlightRecoveryLevelMax3x3(maxLevels, r, sizeLevel, gid >> r.maxWithinLevel));
        float sizeWeight = 1.0f - smoothStepSafe(kHighlightRecoverySizeLow, kHighlightRecoverySizeHigh,
                                                 rcSize / float(r.mapSize.y));
        // Glow guard: a hard edge (graphics, text) has no light just outside.
        float hardWeight = smoothStepSafe(kHighlightRecoveryHardLow, kHighlightRecoveryHardHigh, glow);
        float kEffective = min(k, kHighlightRecoverySlopeCap);
        dome = kEffective * d * (1.0f - d / (2.0f * max(rc, 1e-6f))) * sizeWeight * hardWeight *
            kHighlightRecoveryDomeGain;
    }
    recoveryMap.write(float4(q, dome), gid);
}
