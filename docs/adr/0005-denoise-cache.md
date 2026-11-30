# Denoise each RAW photo once, in the engine's linear stage, and keep the result in a disk cache

AI Denoise (RAW-316) runs a Core ML model (NAFNet-SIDD, width 32, MIT) over a RAW photo. At full size that takes a few
seconds on Apple silicon (about 6 s for a 61 MP ISO 10000 Sony ARW on an M5 Max), far too slow for every render, and
its output is a full-size image. Lightroom Classic writes it to a new Enhanced DNG next to the original. PixelLoupe
keeps edits non-destructive and in one photo, so `DenoiseStore` denoises a photo once and keeps the result:

- on disk in the app's caches (`~/Library/Caches/<bundle id>/Denoised`), as a 10-bit HEIF of the model's output (about
  8 MB for 61 MP) and a small JSON file, trimmed to 4 GB, least recently used first;
- in memory for the last three photos, with a 2048-pixel copy for renders that small.

**What the model sees.** The RAW engine's linear stage (`CIRAWFilter.linearSpaceFilter`'s input) at full size, As Shot
white balance, no exposure and no engine noise reduction, before the engine's tone curve and the camera's orientation.
The model was trained on sRGB photos, so the stage is scaled until all but its brightest 0.1% fits in 0…1 and is
sRGB-encoded, then denoised in 512-pixel tiles that overlap by 64 and are blended with linear ramps.

**How it's used.** The stage filter (`DenoiseStageFilter`) replaces the stage with the denoised one, blended by Amount.
White balance and exposure are applied before the stage (measured: +1 EV doubles it, a warmer white balance scales
its channels), so the denoised stage is carried to the photo's settings by the ratio of the two stages' averages,
per channel, measured on the GPU as part of the render. Everything after the stage (the engine's tone curve,
sharpening, Lens Corrections, the whole Develop pipeline) is applied as usual. The key is the file, whether it's the
Smart Preview, whether the camera's lens profile is applied, and the model, so no edit denoises again.

## Why

- **Edits stay live.** White balance, exposure and Amount change the photo instantly; only a new file or a new model
  denoises again.
- **The catalog stays small.** A denoised 61 MP photo is megabytes; only `{isEnabled, amount}` is stored.
- **It can always be made again.** Losing the cache only costs the time to denoise again.

## Considered

- **An Enhanced DNG, as Lightroom does.** A second photo in the catalog, stacked with the original, with its own
  edits. More to manage, and the original's edits don't follow.
- **Denoising the rendered photo** (after tone): every edit would denoise again.
- **Keying on white balance and exposure**: exact, but dragging either slider would denoise again.

## Costs

- **The white balance carry is per channel.** The engine's white balance is a 3 × 3 matrix in the working space, so a
  white balance far from As Shot can shift the denoised photo's colors slightly against the noisy one's.
- **The model moves the average color a little** (it works on clipped, encoded pixels). The stored reference average
  is corrected by the ratio of the noisy and denoised stages' averages where neither clipped, so the photo keeps its
  color and brightness overall.
- **Where the model's input clipped** (the brightest 0.1%), the photo's own noisy pixels are kept.
- **The preview shows the noisy photo for a few seconds** the first time; exports and thumbnails wait.
- **Until the model has downloaded, Denoise does nothing**, and renders made meanwhile (a thumbnail, an export) don't
  have it.
- **Engine noise reduction is off while Denoise is on**, because it comes before the stage and the denoised stage was
  made without it.
