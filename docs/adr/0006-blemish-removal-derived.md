# Blemish removal is derived, not stored

Blemish Removal (RAW-306) finds blemishes on skin and fills them the way Remove fills a spot. A portrait can have
dozens of them, each with its own outline, and the user tunes how many go with two sliders. The question is what a
photo's settings hold: the marks themselves, or only what the user chose.

They hold only what the user chose: `PhotoAdjustments.BlemishRemoval` is

- `isEnabled` (the Apply switch),
- `blemishes` and `naturalMarks` (the sliders, 0…1),
- `excluded`, the ids of the marks the user put back by clicking their outlines.

The marks are found again from the file whenever they're needed, and cached:

- **Detection** (`BlemishDetector`, called by `BlemishStore`) runs on the photo as decoded, with only its geometry
  applied (lens corrections, orientation, transform). Vision finds faces, and each face is looked at about 700 px across,
  leaving out the eyes, brows, lips and nostrils; with no face the whole frame is looked at as skin. Each mark gets two
  scores from its features: a *blemish* score (red, dark, soft-edged, of a blemish's size) and a *natural* score (brown,
  round, sharp-edged, even, near others like it). Every weight is in one table, `BlemishDetector.Scoring`.
- **The cache** works like the subject mattes' (ADR 0003): in memory and on disk in the app's caches
  (`~/Library/Caches/<bundle id>/Blemishes`), keyed by the file, whether it's the Smart Preview, the geometry and
  `BlemishDetector.version`. Moving a slider, or any other edit, never detects again. When the original is offline,
  marks are found on the Smart Preview under its own key.
- **Selection** is a pure function of the scores and the setting. A mark is removed when its blemish score is at least
  1 − Blemishes, it doesn't look natural (natural < 0.5) or Natural Marks has reached its natural score, and it isn't in
  `excluded`.
- **Fills** use Remove's seeded patch fill, never the generative model (ADR 0004). Each removed mark becomes a
  synthetic Remove spot whose seed comes from the mark's id, so it fills the same every time, and each fill is cached on
  its own in `RemoveFillStore`. A mark's fill depends only on the hand-made spots that overlap it.
- **Renders** go through the shared pipeline (`AdjustmentPipeline`). Renders off the main thread (exports, thumbnails,
  Compare, Standard previews) wait for detection and the fills. The Develop preview draws without them and redraws as
  they arrive.

Copy Settings, Sync and presets carry `isEnabled`, `blemishes` and `naturalMarks`, never `excluded`. A mark's id is only
meaningful on its own photo, so a pasted setting is detected again on the target, which keeps its own exclusions.
Nothing is written to Lightroom (XMP or crs settings), which has no equivalent, and a Lightroom catalog never turns it
on.

## Why

- **Settings stay small and copyable.** A setting is four values and a short list of ids, whatever the photo holds.
  Pasting it on another portrait does the right thing there, which a list of marks from the first photo couldn't.
- **The sliders are free.** The scores are cached with the marks, so a slider drag only filters a list and draws
  outlines. Fills for newly included marks are made in the background, and marks already filled stay cached.
- **It improves with the app.** A better detector helps every photo that has Blemish Removal on, without the user
  doing anything.
- **It can always be made again.** Losing the cache only costs the time to detect and fill again.

## Considered

- **A Core ML model** (a segmentation model trained on skin blemishes). It might find marks better, but it would need
  a model with a license PixelLoupe can ship, tens of megabytes and a download (as the generative fill has), and it would
  be harder to tune by eye than a table of weights. RAW-311 chose heuristics to start with. A model can replace them
  later without changing what's stored, since only the detector and its version would change.
- **Baking the marks into `spots`.** Turning Apply on would add a Remove spot per mark. That's exact and needs no
  detector at render time, but the sliders couldn't work without remembering every candidate. Copying to another photo
  would carry marks in the wrong places, and the photo would be cluttered with dozens of pins. RAW-313 also decided
  generated marks aren't moved or resized like spots.
- **Pinning detector versions** (storing the version a photo was edited with and keeping old detectors). This keeps old
  photos exactly as they were, at the cost of carrying every detector the app ever shipped. There's no process version
  for it either: Blemish Removal has no Lightroom counterpart to match.

## Costs

- **A detector change may alter old photos slightly.** Bumping `BlemishDetector.version` (as RAW-312 did, from 2 to 3)
  re-detects every photo with it on. Marks can come and go, and an excluded id that no longer matches a mark is ignored.
  **The release notes must say so** whenever the version changes.
- **The Smart Preview can find slightly different marks** than the original: its pixels are smaller and processed
  differently. Ids that don't match are ignored, so a mark put back on the original might be removed again while
  editing from the Smart Preview, and the reverse.
- **The first render is slow.** In Debug, finding marks takes about 2 s per face; optimized, the detector alone takes
  about 0.03 s. The Develop preview shows the photo without the fills meanwhile, and exports and thumbnails wait.
- **The weights are tuned by eye.** They were set on sample portraits and synthetic skin, not trained, so unusual skin
  tones or lighting may need another look. Changing them means bumping the version (see the first cost).
