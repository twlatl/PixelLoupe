# Super Resolution writes a new file, rendered as its original

Super Resolution (RAW-317) makes a photo with 2× or 4× the pixels. AI Denoise keeps its result in a cache as an edit on the
same photo (ADR 0005), but a change of pixel size would reach crops, masks, export and the loupe, so Super Resolution
does what Lightroom does: a new file beside the original, stacked on it.

**RAW photos** become Linear DNGs holding the RAW engine's linear decode, upscaled. No exposure, tone or sharpening is
baked in. The engine's sharpening is: applied to the upscaled file it does next to nothing (the model's output then
looked like the original enlarged), and given a sharpened input the model has edges to work with. White balance, AI Denoise and the camera's built-in lens profile are applied in that decode, so they're in the
pixels and reset on the new photo (a Linear DNG can't apply them as the original did).

**The same rendering.** Apple's engine renders a linear DNG with its own defaults, which differ from the camera's. The
DNG records the original's shadow bias and local tone mapping in `DNGPrivateData`
(`SuperResolutionInfo`), and `DevelopSource` applies them. Highlights above white are kept by dividing the pixels by
their peak and adding the stops back in `BaselineExposure`; the engine takes the shadow bias off the stored values, so
the recorded bias is divided by the same peak. Without that, a Canon 5D Mark III photo came out 6–8 levels (of 255)
darker; with it, about 1. Other apps opening the DNG don't know about these settings.

**JPEG and TIFF photos** stay JPEGs (quality 95) and TIFFs (16-bit): in a DNG they would get the engine's tone curve a
second time.

**Size.** The DNG's tiles are 16-bit JPEG XL (DNG 1.7, as Smart Previews are stored) at distance 0.05, libjxl's
gentlest lossy setting. Measured on a 2× result of a 21 MP photo:

| | Size | Difference from uncompressed (of 255): mean, 99th percentile | Pushed 3 stops |
|---|---|---|---|
| Uncompressed 16-bit float | 264 MB | | |
| Lossless | 88 MB | 0.02, 1 | 0.09, 1 |
| **0.05** | **19 MB** | 0.3, 2 | 0.9, 6 |
| 0.1 | 12 MB | 0.5, 2 | 1.4, 8 |
| 0.5 | 3 MB | 1.1, 4 | 2.8, 14 |

**The model** is Real-ESRGAN's 2× network (BSD-3), in 256-pixel tiles, on sRGB-encoded pixels. Each tile's result is
corrected to average back to its input, so color and tone stay the original's. SwinIR's 2× models were softer on the
same crops and slower.

**Sizes.** The model doubles each side (4× the pixels); 2× is its result scaled back down with vImage.

**Limits.** At most 128 megapixels out, so 64 in at 2× and 32 at 4×.

**Costs.** A 24 MP photo takes about 20 s on an M5 Max.
