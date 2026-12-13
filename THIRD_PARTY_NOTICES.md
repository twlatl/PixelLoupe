# Third-party notices

PixelLoupe's own code is released under the [MIT License](LICENSE). It includes, or works with, the following
material from others.

## Bundled with the app

### LensFun lens database

- **What:** the camera and lens calibration data in the app's `Resources/LensFun/*.xml`, used by Develop's Lens
  Corrections.
- **From:** the [LensFun project](https://github.com/lensfun/lensfun) (`data/db`), © the LensFun contributors.
- **License:** [Creative Commons Attribution-ShareAlike 3.0 Unported](https://creativecommons.org/licenses/by-sa/3.0/).
  The full text ships next to the data, as `LensFun-LICENSE.txt`.
- **Changes:** none. The XML files are LensFun's own, unmodified, so they're distributed as part of a collection rather
  than as an adaptation. If they're ever edited, the edited files must stay under CC BY-SA 3.0 and say what changed.
- **Not used:** LensFun's code (LGPL). PixelLoupe reads the database itself and implements the published lens models
  (distortion, chromatic aberration, vignetting) in its own code.

### Sparkle

- **What:** `Sparkle.framework`, which checks for, downloads and installs new versions of PixelLoupe (PixelLoupe ▸ Check
  for Updates…).
- **From:** the [Sparkle project](https://sparkle-project.org) ([source](https://github.com/sparkle-project/Sparkle)), a
  Swift package pinned in `Package.resolved`. © Andy Matuschak, Elgato Systems, Kornel Lesiński, Mayur Pawashe and the
  other Sparkle contributors.
- **License:** the MIT License, with bundled components under BSD (bsdiff), MIT (sais), zlib (ed25519) and similar
  permissive licenses. The full text ships in the app as `Sparkle-LICENSE.txt`.
- **Changes:** none to Sparkle itself. Release builds leave out its XPC services, which only sandboxed apps use, and
  re-sign its helpers with PixelLoupe's Developer ID (`Scripts/release.sh`).

### libjxl (JPEG XL encoder)

- **What:** the JPEG XL encoder linked into the app, which compresses the tiles of Smart Previews (RAW-85) and
  writes JPEG XL exports (RAW-315). Only encoding is used; macOS decodes JPEG XL itself.
- **From:** the [JPEG XL reference implementation](https://github.com/libjxl/libjxl), © the JPEG XL Project Authors,
  built from a pinned release by `Scripts/build-libjxl.sh` into `Packages/JXLEncoder/libjxl.xcframework`. It includes:
  - [Highway](https://github.com/google/highway), © the Highway Project Authors;
  - [Brotli](https://github.com/google/brotli), © the Brotli Authors;
  - [skcms](https://skia.googlesource.com/skcms), © Google.
- **License:** the BSD 3-Clause License, with Google's patent grant for JPEG XL. Highway is under Apache-2.0 or
  BSD-3-Clause, and PixelLoupe takes BSD-3-Clause; Brotli is under the MIT License; skcms is under the BSD 3-Clause
  License. The full texts ship in the app as `libjxl-LICENSE.txt`, which the build script writes from the same source.
- **Changes:** none to the source. The build leaves out libjxl's tools, plugins, jpegli and thread pool.

### libwebp (WebP encoder)

- **What:** the WebP encoder linked into the app, which writes WebP exports (GH-209). Only encoding is used; macOS
  decodes WebP itself.
- **From:** [libwebp](https://github.com/webmproject/libwebp), © Google, built from a pinned release by
  `Scripts/build-libwebp.sh` into `Packages/WebPEncoder/libwebp.xcframework`, with its SharpYUV and mux libraries.
- **License:** the BSD 3-Clause License, with Google's patent grant for WebP. The full texts ship in the app as
  `libwebp-LICENSE.txt`, which the build script writes from the same source.
- **Changes:** none to the source. The build leaves out libwebp's tools, extras and demux library.

### Rim Light (from Compositor, by way of Pixegen)

- **What:** Develop's Rim Light (RAW-203): the lighting model, its Metal kernels and the guided filter that refines the
  subject, in `PixelLoupe/Develop/RimLight/` (`RimLightRenderer.swift`, `RimLightKernel.swift`, `GuidedMatte.swift`).
- **From:** [Compositor](https://github.com/robbietilton/Compositor) by Robbie Tilton
  ([@robbietilton](https://github.com/robbietilton)), © 2026 Wonder Assembly LLC, by way of Pixegen, its fork
  (© 2026 Ted Lee).
- **License:** the MIT License. The full text, with both copyright notices, ships in the app as
  `Compositor-LICENSE.txt`.
- **Changes:** ported into PixelLoupe's pipeline as a non-destructive adjustment. It lights the subject PixelLoupe already
  finds, works in sRGB values inside the linear pipeline, and keeps highlights above white instead of clipping them.

## Downloaded by the app

### LaMa inpainting model

- **What:** the model Develop's Remove fills with when Use generative AI is on (RAW-260). It isn't in the app: it's
  downloaded the first time Use generative AI is turned on, from the `models-lama-800-v1` release of this repository
  (`Inpainting-LaMa-800-v1.zip`, checked against the SHA-256 in `Config/Info.plist`), and kept in Application Support.
- **From:** [LaMa](https://github.com/advimman/lama) (Big LaMa), "Resolution-robust Large Mask Inpainting with Fourier
  Convolutions", © Samsung AI Center and the LaMa authors; converted to Core ML by
  [john-rocky](https://github.com/john-rocky/CoreML-Models), published as
  [mlboydaisuke/LaMa-CoreML](https://huggingface.co/mlboydaisuke/LaMa-CoreML) (revision `5ed76e37`).
- **License:** [Apache License 2.0](https://github.com/advimman/lama/blob/main/LICENSE).
- **Changes:** none to the model; the `.mlpackage` is re-zipped as published.

### DETR semantic segmentation model

- **What:** the model Sky masks start from (RAW-318): it labels the sky in a 448 × 448 copy of the photo, and PixelLoupe
  finds the sky's edge itself. It isn't in the app: it's downloaded the first time a Sky mask is added, from the
  `models-detr-sky-v1` release of this repository (`Sky-DETR-ResNet50-v1.zip`, checked against the SHA-256 in
  `Config/Info.plist`), and kept in Application Support. `Scripts/package-sky-model.sh` makes the zip.
- **From:** [DETR](https://github.com/facebookresearch/detr) (DETR-ResNet50, panoptic), "End-to-End Object Detection
  with Transformers", © Facebook, Inc. and its affiliates; converted to Core ML by Apple, published as
  [apple/coreml-detr-semantic-segmentation](https://huggingface.co/apple/coreml-detr-semantic-segmentation)
  (`DETRResnet50SemanticSegmentationF16.mlpackage`, revision `7c771f88`).
- **License:** [Apache License 2.0](https://github.com/facebookresearch/detr/blob/main/LICENSE).
- **Changes:** none to the model; the `.mlpackage` is zipped as published, with DETR's license.

### NAFNet denoising model

- **What:** the model Develop's Denoise runs (RAW-316). It isn't in the app: it's downloaded the first time Denoise is
  used, from the `models-nafnet-sidd-32-v1` release of this repository (`Denoise-NAFNet-SIDD-32-v1.zip`, checked against
  the SHA-256 in `Config/Info.plist`), and kept in Application Support.
- **From:** [NAFNet](https://github.com/megvii-research/NAFNet), "Simple Baselines for Image Restoration", © 2022
  megvii-model; the NAFNet-SIDD-width32 weights published in its README (trained on the
  [SIDD](https://abdokamel.github.io/sidd/) smartphone denoising dataset).
- **License:** [MIT License](https://github.com/megvii-research/NAFNet/blob/main/LICENSE), included in the zip.
- **Changes:** converted to Core ML by `Scripts/convert-denoise-model.py` (16-bit floats, fixed 512 × 512 input); the
  network's padding and LayerNorm are rewritten as plain operations so it converts, with the same results.

### Real-ESRGAN upscaling model

- **What:** the model Enhance's Super Resolution runs (RAW-317). It isn't in the app: it's downloaded the first time a
  photo is enhanced, from the `models-realesrgan-x2-v1` release of this repository
  (`SuperResolution-RealESRGAN-x2-v1.zip`, checked against the SHA-256 in `Config/Info.plist`), and kept in Application
  Support.
- **From:** [Real-ESRGAN](https://github.com/xinntao/Real-ESRGAN), "Real-ESRGAN: Training Real-World Blind
  Super-Resolution with Pure Synthetic Data", © 2021 Xintao Wang; the RealESRGAN_x2plus weights from its v0.2.1
  release.
- **License:** [BSD 3-Clause License](https://github.com/xinntao/Real-ESRGAN/blob/master/LICENSE), included in the zip.
- **Changes:** converted to Core ML by `Scripts/convert-superresolution-model.py` (16-bit floats, fixed 256 × 256
  input); the weights are unchanged.

## Used but not bundled

- **Adobe camera profiles and presets:** PixelLoupe reads profiles and Lightroom / Camera Raw presets that the user
  imports from their own Adobe installation. None of Adobe's files ship with PixelLoupe. "Adobe", "Lightroom" and
  "Camera Raw" are trademarks of Adobe Inc.; PixelLoupe isn't affiliated with or endorsed by Adobe.
- **DNG camera profiles (`.dcp`):** PixelLoupe reads camera profiles that the user imports, in the format of Adobe's
  public DNG specification. None ship with PixelLoupe. The README points to two sets of Fujifilm-style looks as an
  example of what can be imported:
  - [abpy/FujifilmCameraProfiles](https://github.com/abpy/FujifilmCameraProfiles), whose look tables and tone curves
    are licensed [CC BY-NC-SA 4.0](https://creativecommons.org/licenses/by-nc-sa/4.0/) (non-commercial, share-alike,
    with attribution);
  - [TingfengLuo/Fujifilm-Camera-Profile-for-Sony-a7c2](https://github.com/TingfengLuo/Fujifilm-Camera-Profile-for-Sony-a7c2),
    profiles for the Sony α7C II built from those tables. The repository states no license of its own; abpy's terms
    apply to the tables in it.

  Those terms are between the user and the profiles' authors, and are why PixelLoupe (MIT) doesn't bundle them.
  "Fujifilm", "Provia", "Velvia", "Astia" and "Eterna" are trademarks of FUJIFILM Corporation, and "Sony" and "α" of
  Sony Group Corporation, used here only to identify the profiles and cameras; PixelLoupe isn't affiliated with or
  endorsed by either.
- **Apple frameworks and SF Symbols:** used from the system under Apple's terms; nothing of Apple's is bundled.

## Keeping this file up to date

Add an entry here (and to `Resources/Credits.html`, which the About window shows) whenever a dependency,
dataset or asset from someone else is added, such as a Swift package. Its license must be compatible with
distributing PixelLoupe under the MIT License.
