#include <metal_stdlib>
using namespace metal;

struct PresentationUniforms {
    float4 destinationRect;
    uint orientation;
    uint fallbackToSDR;
    uint testPattern;
    uint hasTexture;
    float masteringHeadroom;
    float displayHeadroom;
    float diagnosticROIX;
    float diagnosticROIY;
    float diagnosticROIWidth;
    float diagnosticROIHeight;
    uint diagnosticEnabled;
    /// 1 when sourceTexture is a MetalFX upscale of originalTexture: clamp
    /// each sample to the 2x2 original texels around it (anti-ringing), so
    /// sharpening adds no halo brighter or darker than the source.
    uint antiRingingClamp;
    float perceptualImpact;
    /// 0: the rational/log shoulder. 1: the brighter of that and the BT.2390
    /// EETF on luminance (HDRShoulder.bt2390, mapEDRLuminance).
    uint shoulderMode;
};

struct PresentationDebugStats {
    atomic_uint mappedLuminanceSum;
    atomic_uint mappedLuminanceMax;
    atomic_uint pixelCount;
    atomic_uint roiMappedLuminanceSum;
    atomic_uint roiMappedLuminanceMax;
    atomic_uint roiPixelCount;
};

struct PresentationVertexOut {
    float4 position [[position]];
    float2 uv;
};

constant float3x3 kBT2020ToBT709 = float3x3(
    float3(1.6604910, -0.1245510, -0.0181510),
    float3(-0.5876410, 1.1329000, -0.1005790),
    float3(-0.0728500, -0.0083490, 1.1187300)
);

vertex PresentationVertexOut presentationVertex(
    uint vertexID [[vertex_id]],
    constant PresentationUniforms& uniforms [[buffer(0)]]) {
    constexpr float2 positions[6] = {
        float2(0.0f, 0.0f), float2(1.0f, 0.0f), float2(1.0f, 1.0f),
        float2(0.0f, 0.0f), float2(1.0f, 1.0f), float2(0.0f, 1.0f)
    };
    float2 local = positions[vertexID];
    float2 display = uniforms.destinationRect.xy + local * uniforms.destinationRect.zw;
    PresentationVertexOut output;
    output.position = float4(display * 2.0f - 1.0f, 0.0f, 1.0f);
    output.uv = local;
    return output;
}

inline float2 orientedSourceUV(float2 displayUV, uint orientation) {
    // displayUV is top-left origin; Metal texture coordinates are also treated
    // as top-left for the CVPixelBuffer-derived texture. The vertex UV is
    // bottom-left, so flip Y before applying track orientation.
    float2 topLeftUV = float2(displayUV.x, 1.0f - displayUV.y);
    if ((orientation & 4u) != 0u) topLeftUV.x = 1.0f - topLeftUV.x;
    if ((orientation & 8u) != 0u) topLeftUV.y = 1.0f - topLeftUV.y;
    switch (orientation & 3u) {
        case 1: return float2(topLeftUV.y, 1.0f - topLeftUV.x);
        case 2: return float2(1.0f - topLeftUV.x, 1.0f - topLeftUV.y);
        case 3: return float2(1.0f - topLeftUV.y, topLeftUV.x);
        default: return topLeftUV;
    }
}

// SMPTE ST 2084 on nits (0...10000).
inline float presentationPQ(float nits) {
    float y = powr(clamp(nits / 10000.0f, 0.0f, 1.0f), 0.1593017578125f);
    return powr((0.8359375f + 18.8515625f * y) / (1.0f + 18.6875f * y), 78.84375f);
}

inline float presentationPQInverse(float e) {
    float p = powr(clamp(e, 0.0f, 1.0f), 1.0f / 78.84375f);
    return 10000.0f * powr(max(p - 0.8359375f, 0.0f) / (18.8515625f - 18.6875f * p), 1.0f / 0.1593017578125f);
}

// BT.2390 EETF on luminance, as dataset/analysis/v10_onscreen.py eetf():
// source 0...mastering, target 0...display, both relative to SDR white =
// 203.30556 nits, black 0, PQ domain, knee KS = 1.5 maxLum - 0.5 unclamped
// (on a low headroom the knee falls below SDR white). Must equal
// EDRDisplayMapper.bt2390Luminance.
inline float bt2390Luminance(float y, float mastering, float display) {
    constexpr float kWhiteNits = 203.30556f;
    float bounded = min(y, mastering);
    float sourceMax = presentationPQ(mastering * kWhiteNits);
    float e1 = presentationPQ(bounded * kWhiteNits) / sourceMax;
    float maxLum = presentationPQ(display * kWhiteNits) / sourceMax;
    float ks = 1.5f * maxLum - 0.5f;
    if (e1 < ks) return bounded;
    float t = (e1 - ks) / max(1.0f - ks, 1e-6f);
    float t2 = t * t;
    float t3 = t2 * t;
    float e2 = (2.0f * t3 - 3.0f * t2 + 1.0f) * ks + (t3 - 2.0f * t2 + t) * (1.0f - ks) + (-2.0f * t3 + 3.0f * t2) * maxLum;
    return min(presentationPQInverse(e2 * sourceMax) / kWhiteNits, display);
}

// The rational shoulder blended toward a log knee; the SDR range is unchanged.
inline float standardEDRLuminance(float y, float mastering, float display, float perceptualImpact) {
    if (y <= 1.0f) return y;
    if (display <= 1.0f) return 1.0f;
    float bounded = min(y, mastering);
    if (display >= mastering - 1e-6f) return bounded;
    float sourceRange = mastering - 1.0f;
    float destinationRange = display - 1.0f;
    float x = bounded - 1.0f;
    float curvature = 1.0f / destinationRange - 1.0f / sourceRange;
    float rational = 1.0f + x / max(1.0f + curvature * x, 1e-6f);
    float impact = clamp(perceptualImpact, 0.0f, 1.0f);
    if (impact <= 0.0f) {
        return min(rational, display);
    }
    float k = min(0.85f, 2.0f * (sourceRange - destinationRange) / max(destinationRange * sourceRange, 1e-6f));
    float normalizedLog = (k * sourceRange < 1e-4f)
        ? (x / sourceRange)
        : (log2(1.0f + k * x) / max(log2(1.0f + k * sourceRange), 1e-6f));
    float logMapped = 1.0f + destinationRange * normalizedLog;
    return min(mix(rational, logMapped, impact), display);
}

// shoulderMode 1 takes the brighter of the two curves: BT.2390 alone dims SDR
// white below about 1.8x headroom. Must equal EDRDisplayMapper.mapLuminance.
inline float mapEDRLuminance(float luminance, float masteringHeadroom, float displayHeadroom, float perceptualImpact,
                             uint shoulderMode) {
    float y = max(luminance, 0.0f);
    float mastering = max(masteringHeadroom, 1.0f);
    float display = min(max(displayHeadroom, 1.0f), mastering);
    float standard = standardEDRLuminance(y, mastering, display, perceptualImpact);
    if (shoulderMode != 1u || y <= 1.0f || display <= 1.0f || display >= mastering - 1e-6f) return standard;
    return max(standard, bt2390Luminance(y, mastering, display));
}

inline float3 mapDirectEDR(float3 rgb, float masteringHeadroom, float displayHeadroom, float perceptualImpact,
                           uint shoulderMode) {
    constexpr float3 kBT2020Luma = float3(0.2627f, 0.6780f, 0.0593f);
    float sourceLuminance = max(dot(rgb, kBT2020Luma), 0.0f);
    float mappedLuminance = mapEDRLuminance(sourceLuminance, masteringHeadroom, displayHeadroom, perceptualImpact, shoulderMode);
    // Positive half-float samples below 1e-6 are still representable. Only
    // exact black needs a division guard; an epsilon here crushes those samples.
    float3 mapped = sourceLuminance > 0.0f ? rgb * (mappedLuminance / sourceLuminance) : float3(0.0f);

    // Compress only chroma that would exceed the physical component range.
    // When perceptualImpact > 0, trade a bounded slice of highlight luminance
    // headroom back to chroma so saturated flames/neon/gold stay vivid instead
    // of bleaching to white at the display ceiling.
    float ceiling = min(max(displayHeadroom, 1.0f), max(masteringHeadroom, 1.0f));
    float3 neutral = float3(mappedLuminance);
    float3 chroma = mapped - neutral;
    float positiveChroma = max(chroma.x, max(chroma.y, chroma.z));
    if (positiveChroma > 0.0f && mappedLuminance + positiveChroma > ceiling) {
        float impact = clamp(perceptualImpact, 0.0f, 1.0f);
        if (impact > 0.0f && ceiling > 1.0f) {
            float excessRatio = clamp((mappedLuminance + positiveChroma - ceiling) / max(positiveChroma, 1e-6f), 0.0f, 1.0f);
            float chromaShare = clamp(positiveChroma / max(mappedLuminance + positiveChroma, 1e-6f), 0.0f, 1.0f);
            float backoff = 0.34f * impact * chromaShare * excessRatio;
            float targetLuminance = max(mappedLuminance * (1.0f - backoff), min(mappedLuminance, 1.0f));
            if (mappedLuminance > 0.0f) {
                chroma *= targetLuminance / mappedLuminance;
                positiveChroma = max(chroma.x, max(chroma.y, chroma.z));
            }
            neutral = float3(targetLuminance);
            mappedLuminance = targetLuminance;
        }
        if (positiveChroma > 0.0f && mappedLuminance + positiveChroma > ceiling) {
            float scale = max(ceiling - mappedLuminance, 0.0f) / positiveChroma;
            mapped = neutral + chroma * clamp(scale, 0.0f, 1.0f);
        } else {
            mapped = neutral + chroma;
        }
    }
    return clamp(mapped, 0.0f, ceiling);
}

inline void accumulatePresentationDebug(
    float3 mapped,
    float2 uv,
    constant PresentationUniforms& uniforms,
    device PresentationDebugStats* stats
) {
    float luminance = clamp(dot(mapped, float3(0.2627f, 0.6780f, 0.0593f)), 0.0f, 64.0f);
    uint quantized = uint(luminance * 256.0f + 0.5f);
    atomic_fetch_add_explicit(&stats->mappedLuminanceSum, quantized, memory_order_relaxed);
    atomic_fetch_max_explicit(&stats->mappedLuminanceMax, quantized, memory_order_relaxed);
    atomic_fetch_add_explicit(&stats->pixelCount, 1u, memory_order_relaxed);
    if (uniforms.diagnosticROIWidth > 0.0f && uniforms.diagnosticROIHeight > 0.0f &&
        uv.x >= uniforms.diagnosticROIX && uv.y >= uniforms.diagnosticROIY &&
        uv.x < uniforms.diagnosticROIX + uniforms.diagnosticROIWidth &&
        uv.y < uniforms.diagnosticROIY + uniforms.diagnosticROIHeight) {
        atomic_fetch_add_explicit(&stats->roiMappedLuminanceSum, quantized, memory_order_relaxed);
        atomic_fetch_max_explicit(&stats->roiMappedLuminanceMax, quantized, memory_order_relaxed);
        atomic_fetch_add_explicit(&stats->roiPixelCount, 1u, memory_order_relaxed);
    }
}

fragment float4 presentationFragment(
    PresentationVertexOut in [[stage_in]],
    texture2d<float, access::sample> sourceTexture [[texture(0)]],
    texture2d<float, access::sample> originalTexture [[texture(1)]],
    sampler sourceSampler [[sampler(0)]],
    constant PresentationUniforms& uniforms [[buffer(0)]],
    device PresentationDebugStats* debugStats [[buffer(1)]]) {
    float3 color;
    if (uniforms.testPattern != 0) {
        float x = in.uv.x;
        float value;
        if (x < 1.0f / 7.0f) value = 1.0f;
        else if (x < 2.0f / 7.0f) value = 1.1f;
        else if (x < 3.0f / 7.0f) value = 1.25f;
        else if (x < 4.0f / 7.0f) value = 1.5f;
        else if (x < 5.0f / 7.0f) value = 2.0f;
        else if (x < 6.0f / 7.0f) value = 3.0f;
        else value = 4.0f;
        color = float3(value);
    } else if (uniforms.hasTexture != 0) {
        float2 uv = orientedSourceUV(in.uv, uniforms.orientation);
        color = sourceTexture.sample(sourceSampler, uv).rgb;
        if (uniforms.antiRingingClamp != 0) {
            float2 size = float2(originalTexture.get_width(), originalTexture.get_height());
            float2 texel = 1.0f / size;
            float2 base = (floor(uv * size - 0.5f) + 0.5f) * texel;
            // Exact texel centres: the linear sampler returns the texel itself.
            float3 a = originalTexture.sample(sourceSampler, base).rgb;
            float3 b = originalTexture.sample(sourceSampler, base + float2(texel.x, 0.0f)).rgb;
            float3 c = originalTexture.sample(sourceSampler, base + float2(0.0f, texel.y)).rgb;
            float3 d = originalTexture.sample(sourceSampler, base + texel).rgb;
            color = clamp(color, min(min(a, b), min(c, d)), max(max(a, b), max(c, d)));
        }
    } else {
        color = float3(0.0f);
    }

    if (uniforms.fallbackToSDR != 0) {
        // Only the explicit SDR fallback is allowed to clamp. EDR path keeps
        // values above 1.0 all the way to the RGBA16Float drawable.
        color = clamp(kBT2020ToBT709 * color, 0.0f, 1.0f);
    } else {
        color = mapDirectEDR(color, uniforms.masteringHeadroom, uniforms.displayHeadroom, uniforms.perceptualImpact,
                             uniforms.shoulderMode);
    }
    if (uniforms.diagnosticEnabled != 0) {
        accumulatePresentationDebug(color, in.uv, uniforms, debugStats);
    }
    return float4(color, 1.0f);
}
