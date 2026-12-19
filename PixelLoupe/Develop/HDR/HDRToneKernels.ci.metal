// Core Image kernels for editing in high dynamic range (RAW-350; see HDRTone.swift for the tone axis they share).
// Except where noted, colors arrive and leave as linear Display P3, where SDR white is 1.

#include <CoreImage/CoreImage.h>

extern "C" {
namespace coreimage {

/// The stops above SDR white that add 1 to a tone (HDRTone.stopsPerUnit).
constant float hdrStopsPerUnit = 4.0;

float hdrEncodeSRGB(float v) {
    return v <= 0.0031308 ? v * 12.92 : 1.055 * pow(v, 1.0 / 2.4) - 0.055;
}

float hdrDecodeSRGB(float e) {
    return e <= 0.04045 ? e / 12.92 : pow((e + 0.055) / 1.055, 2.4);
}

/// Linear light to a tone: 0…1 is SDR (sRGB-encoded), and HDR goes on from there by the stop.
float hdrEncodeTone(float v) {
    if (v <= 0.0) return 0.0;
    return v <= 1.0 ? hdrEncodeSRGB(v) : 1.0 + log2(v) / hdrStopsPerUnit;
}

float hdrDecodeTone(float x) {
    return x <= 1.0 ? hdrDecodeSRGB(max(x, 0.0)) : exp2((x - 1.0) * hdrStopsPerUnit);
}

/// Linear light to its place across SDR (one half) and `stops` of HDR (the other), 0…1; and back.
float hdrToFraction(float v, float stops) {
    if (v <= 0.0) return 0.0;
    return v <= 1.0 ? hdrEncodeSRGB(v) * 0.5 : min(0.5 + log2(v) / stops * 0.5, 1.0);
}

float hdrFromFraction(float f, float stops) {
    return f <= 0.5 ? hdrDecodeSRGB(max(f * 2.0, 0.0)) : exp2((f * 2.0 - 1.0) * stops);
}

float hdrPeak(float3 c) { return max(c.r, max(c.g, c.b)); }

/// Each channel's place across SDR and `stops` of HDR, for a histogram. Any linear primaries.
float4 hdrAxisEncode(sample_t s, float stops) {
    float a = max(s.a, 1e-6);
    float3 c = s.rgb / a;
    return float4(float3(hdrToFraction(c.r, stops), hdrToFraction(c.g, stops), hdrToFraction(c.b, stops)) * s.a, s.a);
}

/// Light's tone, Levels and the curves: each channel through its column of a table `n` places long across SDR and
/// `stops` of HDR. Linear sRGB in and out.
float4 hdrToneTable(sampler image, sampler table, float n, float stops, destination dest) {
    float4 s = image.sample(image.transform(dest.coord()));
    float3 c = s.rgb / max(s.a, 1e-6), out;
    for (int channel = 0; channel < 3; channel++) {
        float p = clamp(hdrToFraction(c[channel], stops), 0.0, 1.0) * (n - 1.0);
        float i = min(floor(p), n - 2.0);
        float low = table.sample(table.transform(float2(i + 0.5, 0.5)))[channel];
        float high = table.sample(table.transform(float2(i + 1.5, 0.5)))[channel];
        out[channel] = hdrFromFraction(mix(low, high, p - i), stops);
    }
    return float4(out * s.a, s.a);
}

/// The color table at whole steps `i` of red, green and blue. Its image is `n` wide: red across, green then blue down.
float3 hdrTableAt(sampler table, float3 i, float n) {
    return table.sample(table.transform(float2(i.r + 0.5, n * n - 0.5 - (i.b * n + i.g)))).rgb;
}

/// Color settings: a color table `n` steps a side of sRGB colors, interpolated between the four corners of the
/// tetrahedron each color is in. A color brighter than SDR white is brought down to it, and back up after, so it changes
/// as white would. Linear sRGB in and out.
float4 hdrColorTable(sampler image, sampler table, float n, destination dest) {
    float4 s = image.sample(image.transform(dest.coord()));
    float3 c = max(s.rgb / max(s.a, 1e-6), 0.0);
    float gain = max(hdrPeak(c), 1.0);
    c /= gain;
    float3 p = clamp(float3(hdrEncodeSRGB(c.r), hdrEncodeSRGB(c.g), hdrEncodeSRGB(c.b)), 0.0, 1.0) * (n - 1.0);
    float3 i = min(floor(p), n - 2.0), f = p - i;
    // From the darkest corner to the brightest, by the channel with the farthest to go first.
    float3 first = f.r >= f.g ? (f.r >= f.b ? float3(1, 0, 0) : float3(0, 0, 1)) : (f.g >= f.b ? float3(0, 1, 0) : float3(0, 0, 1));
    float3 last = f.b <= f.g ? (f.b <= f.r ? float3(0, 0, 1) : float3(1, 0, 0)) : (f.g <= f.r ? float3(0, 1, 0) : float3(1, 0, 0));
    float high = max(f.r, max(f.g, f.b)), low = min(f.r, min(f.g, f.b)), middle = f.r + f.g + f.b - high - low;
    float3 x = hdrTableAt(table, i, n) * (1.0 - high) + hdrTableAt(table, i + first, n) * (high - middle)
             + hdrTableAt(table, i + 1.0 - last, n) * (middle - low) + hdrTableAt(table, i + 1.0, n) * low;
    return float4(float3(hdrDecodeSRGB(x.r), hdrDecodeSRGB(x.g), hdrDecodeSRGB(x.b)) * gain * s.a, s.a);
}

/// How far above SDR white the brightest channel is (1 within SDR), in every channel. Any linear primaries.
float4 hdrGain(sample_t s) {
    float g = max(hdrPeak(s.rgb / max(s.a, 1e-6)), 1.0);
    return float4(g, g, g, 1.0);
}

float4 hdrDivide(sample_t s, sample_t gain) { return float4(s.rgb / max(gain.r, 1.0), s.a); }

float4 hdrMultiply(sample_t s, sample_t gain) { return float4(s.rgb * gain.r, s.a); }

/// Rolls the brightest channel off toward `limit` stops over the last stop before it, keeping the color's ratios.
float4 hdrLimit(sample_t s, float limit) {
    float peak = hdrPeak(s.rgb);
    float knee = limit - 1.0;
    if (peak <= exp2(knee)) return s;
    float stops = knee + 1.0 - exp(-(log2(peak) - knee));
    return float4(s.rgb * exp2(stops) / peak, s.a);
}

/// Removes a haze veil from a photo brighter than SDR white: (I − V) / (1 − V).
float4 hdrDehaze(sample_t s, sample_t veil) {
    float3 v = min(veil.rgb, 0.95);
    return float4(max(s.rgb - v * s.a, 0.0) / (1.0 - v), s.a);
}

/// The SDR rendition. light: Brightness, Contrast, Highlights, Shadows (each −1…1). range: Whites, Highlight
/// Saturation (−1…1), and the brightest the photo gets, in stops.
float4 hdrToSDR(sample_t s, float4 light, float4 range) {
    float a = max(s.a, 1e-6);
    float3 c = s.rgb / a;
    float peak = hdrPeak(c);
    if (peak <= 0.0) return float4(max(s.rgb, 0.0), s.a);

    float v = peak * exp2(light.x);
    if (light.y != 0.0) v = 0.18 * pow(v / 0.18, 1.0 + 0.5 * light.y);
    float x = hdrEncodeTone(v);
    if (light.w != 0.0) {
        float dark = 1.0 - min(x, 1.0);
        x = hdrEncodeTone(v * exp2(light.w * 1.5 * dark * dark));
    }
    // The shoulder: as it is up to the knee, then everything up to the limit into what's left below white.
    float knee = 0.75 + 0.2 * light.z;
    float top = max(1.0 + range.z / hdrStopsPerUnit, 1.0);
    top = knee + (top - knee) * exp2(-range.x);
    float rolled = 0.0;
    if (x > knee) {
        rolled = clamp((x - knee) / (top - knee), 0.0, 1.0);
        float slope = max((top - knee) / (1.0 - knee), 1.0);
        x = knee + (1.0 - knee) * slope * rolled / (1.0 + (slope - 1.0) * rolled);
    }
    float out = hdrDecodeSRGB(min(x, 1.0));
    c *= out / peak;
    // Bright colors move toward white as they're brought down, as film and displays do.
    float wash = smoothstep(0.0, 1.0, rolled) * 0.35 * (1.0 - range.y);
    c = mix(c, float3(out), clamp(wash, 0.0, 1.0));
    return float4(clamp(c, 0.0, 1.0) * s.a, s.a);
}

/// What's clipped, on its own (Option-click on the histogram), as Lightroom shows it. mode.x 1: white, less each channel
/// that's clipped to black. mode.x 0: black, plus each channel that's clipped to white; in HDR (mode.y, the display's
/// brightest in linear light, above 0), yellow above SDR white and red past the display's brightest.
float4 hdrClipping(sample_t s, float2 mode) {
    float3 c = s.rgb / max(s.a, 1e-6);
    float3 x = float3(hdrEncodeTone(c.r), hdrEncodeTone(c.g), hdrEncodeTone(c.b));
    float3 shown;
    if (mode.x > 0.5) {
        shown = step(1.0 / 256.0, x);
    } else if (mode.y > 0.0) {
        float peak = hdrPeak(c);
        shown = peak > max(mode.y, 1.0) * 1.001 ? float3(0.85, 0.01, 0.01) : (peak > 1.001 ? float3(1.0, 0.48, 0.0) : float3(0.0));
    } else {
        shown = step(255.0 / 256.0, x);
    }
    return float4(shown * s.a, s.a);
}

/// Visualize HDR: a color for each stop above SDR white, over the photo as it is.
float4 hdrVisualize(sample_t s) {
    float peak = hdrPeak(s.rgb);
    if (peak <= 1.001) return s;
    float stops = log2(peak);
    float3 color = stops < 1.0 ? float3(0.10, 0.45, 0.42)
                 : stops < 2.0 ? float3(0.07, 0.30, 0.95)
                 : stops < 3.0 ? float3(0.30, 0.08, 0.72)
                 : stops < 4.0 ? float3(0.72, 0.08, 0.45)
                 : stops < 5.0 ? float3(0.85, 0.06, 0.05)
                 : stops < 6.0 ? float3(0.95, 0.28, 0.02)
                 : stops < 7.0 ? float3(0.95, 0.70, 0.03)
                               : float3(0.95, 0.95, 0.80);
    return float4(color, s.a);
}

}
}
