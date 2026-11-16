#include <metal_stdlib>
using namespace metal;

// HDRWindow: captured window pixels (linear half float, extended linear sRGB,
// SDR white = 1.0 after `whiteScale`) to the 8-bit sRGB codes the engine
// reads; pixels with a channel above `brightThreshold` (HDR already on
// screen) are counted.
// Mirrors CaptureConversion.swift.

struct CaptureConversionParameters {
    float whiteScale;
    float brightThreshold;
};

inline float captureSRGBEncode(float linear) {
    float v = clamp(linear, 0.0f, 1.0f);
    return v <= 0.0031308f ? 12.92f * v : 1.055f * pow(v, 1.0f / 2.4f) - 0.055f;
}

kernel void captureToSDRCodes(
    texture2d<float, access::read> source [[texture(0)]],
    texture2d<float, access::write> output [[texture(1)]],
    constant CaptureConversionParameters& p [[buffer(0)]],
    device atomic_uint* brightCount [[buffer(1)]],
    uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= output.get_width() || gid.y >= output.get_height()) return;
    float3 rgb = source.read(gid).rgb * p.whiteScale;
    if (max(rgb.r, max(rgb.g, rgb.b)) > p.brightThreshold) {
        atomic_fetch_add_explicit(brightCount, 1u, memory_order_relaxed);
    }
    output.write(float4(captureSRGBEncode(rgb.r), captureSRGBEncode(rgb.g), captureSRGBEncode(rgb.b), 1.0f), gid);
}
