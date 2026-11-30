// Core Image kernel for AI Denoise (RAW-316, see DenoiseStageFilter.swift): runs in the RAW engine's linear stage and
// moves each pixel toward the photo's denoised pixels, cached at As Shot white balance and no exposure.

#include <CoreImage/CoreImage.h>

extern "C" {
namespace coreimage {

/// `input` is the stage at the photo's settings, `denoised` the cached denoised stage (scaled by the encoding's
/// `encodingScale`, so 1 is where the model's input clipped), `inputMean` the stage's average (any pixel: it's one
/// color everywhere) and `referenceMean` the average of the stage the model saw. Their ratio per channel carries the
/// denoised pixels from As Shot to the photo's white balance and exposure. Where the model's input clipped, the
/// photo's own pixels are kept.
float4 denoiseBlend(sample_t input, sample_t denoised, sample_t inputMean, float3 referenceMean, float encodingScale, float strength) {
    float3 d = denoised.rgb;
    float top = max(d.r, max(d.g, d.b));
    float keep = clamp((0.95 - top) / 0.2, 0.0, 1.0);
    float3 gain = inputMean.rgb / max(referenceMean, float3(1e-6));
    float3 target = d / encodingScale * gain;
    return float4(mix(input.rgb, target, strength * keep), input.a);
}

}
}
