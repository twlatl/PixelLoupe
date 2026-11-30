// Core Image kernels for Color and Luminance Range masks (RAW-318, see RangeMaskRenderer.swift). They take the photo
// in extended linear sRGB and work in CIELAB (D65), as `RangeMaskRenderer.lab` does on the CPU for sampling.

#include <CoreImage/CoreImage.h>

extern "C" {
namespace coreimage {

float labCurve(float t) {
    return t > 0.008856 ? pow(t, 1.0 / 3.0) : 7.787 * t + 16.0 / 116.0;
}

/// Linear sRGB to CIELAB: L 0…100, a and b about -128…127.
float3 labFromLinear(float3 rgb) {
    rgb = max(rgb, float3(0.0));
    float x = dot(rgb, float3(0.4124564, 0.3575761, 0.1804375)) / 0.95047;
    float y = dot(rgb, float3(0.2126729, 0.7151522, 0.0721750));
    float z = dot(rgb, float3(0.0193339, 0.1191920, 0.9503041)) / 1.08883;
    float fx = labCurve(x), fy = labCurve(y), fz = labCurve(z);
    return float3(116.0 * fy - 16.0, 500.0 * (fx - fy), 200.0 * (fy - fz));
}

/// The photo's luminance as gray, 0…1 (L* / 100): the Luminance Range mask's map.
float4 luminanceMap(sample_t pixel) {
    float level = clamp(labFromLinear(pixel.rgb).x / 100.0, 0.0, 1.0);
    return float4(level, level, level, 1.0);
}

/// How much of `level` (the red channel: luminance or depth, 0…1) a range selects: all of it from `range.y` to
/// `range.z`, falling off smoothly to nothing at `range.x` and `range.w`.
float4 rangeWeight(sample_t map, float4 range) {
    float level = map.r;
    float weight = 1.0;
    if (level < range.y) {
        weight = range.y - range.x <= 1e-6 ? 0.0 : smoothstep(range.x, range.y, level);
    } else if (level > range.z) {
        weight = range.w - range.z <= 1e-6 ? 0.0 : 1.0 - smoothstep(range.z, range.w, level);
    }
    return float4(weight, weight, weight, 1.0);
}

/// How close a color is to one sample (L, a, b, spread): fully selected within its spread plus `reach.x`, nothing
/// past that plus `reach.y`. Lightness counts for half as much as hue and saturation, so a sampled color is found
/// in light and shade.
float sampleWeight(float3 lab, float4 sample, float2 reach) {
    float3 difference = lab - sample.xyz;
    difference.x *= 0.5;
    float distance = length(difference);
    float inner = sample.w + reach.x;
    return 1.0 - smoothstep(inner, inner + reach.y, distance);
}

/// The Color Range mask: the most any of up to five samples selects (`count` of them are used).
float4 colorRange(sample_t pixel, float4 s0, float4 s1, float4 s2, float4 s3, float4 s4, float count, float2 reach) {
    float3 lab = labFromLinear(pixel.rgb);
    float weight = sampleWeight(lab, s0, reach);
    if (count > 1.5) weight = max(weight, sampleWeight(lab, s1, reach));
    if (count > 2.5) weight = max(weight, sampleWeight(lab, s2, reach));
    if (count > 3.5) weight = max(weight, sampleWeight(lab, s3, reach));
    if (count > 4.5) weight = max(weight, sampleWeight(lab, s4, reach));
    return float4(weight, weight, weight, 1.0);
}

}
}
