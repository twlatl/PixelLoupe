# Keep the subject Vision finds in a disk cache, keyed by file and geometry, not in the catalog

Subject and Background masks (RAW-192) need the photo's subject, which Vision's
`VNGenerateForegroundInstanceMaskRequest` finds in about a third of a second on a 1536-pixel image. That's too slow
to do on every render, so `SubjectMatteStore` finds it once and keeps the matte (8-bit gray, 1536 px on the long
edge):

- in memory, for the last couple of dozen photos, and
- on disk in the app's caches (`~/Library/Caches/<bundle id>/SubjectMattes`), compressed (LZFSE), one file per key.

The key is a SHA-256 of the decoded file's path, whether it's the Smart Preview, and the settings that move pixels
around the frame masks are placed on: Lens Corrections, Rotate/Flip and Transform. Nothing else is in the key, so
tone and color edits never find the subject again. A photo's mask only ever stores its own Feather and Edge.

Rendering off the main thread (thumbnails, exports, the Navigator, Compare) waits for the subject, finding it then
if it must, so what's written always has the mask. Develop's preview draws on the main thread, so it doesn't wait:
it draws without the mask, the subject is found in the background, and `SubjectMatteStore.didFind` makes it draw
again (and the Masking panel says "Finding the subject…" meanwhile, or "No subject found").

## Why

- **The catalog stays small and portable.** A matte is about as big as a thumbnail. Stored in `adjustmentsData`
  it would make every photo with a subject mask a megabyte bigger, travel with copied settings and presets to
  photos it doesn't belong to, and go stale when the geometry changed.
- **It can always be found again.** The matte follows from the file and the geometry, so losing the cache (it's
  in Caches, which macOS may clear) only costs the time to find it again. Pasting settings onto another photo
  finds that photo's subject without anything to invalidate.
- **Found on the frame masks use, before tone.** Masks are placed on the frame after Lens Corrections and
  Transform and before the crop, so that's what Vision looks at; a brighter or warmer edit doesn't change what
  the subject is.

## Costs

- A photo whose original is offline finds its subject again from its Smart Preview (a different key), and the
  two mattes can differ slightly.
- An export of a photo whose subject hasn't been found yet waits about a third of a second per photo for it.
- The matte is found at 1536 px and scaled, so a full-resolution export's subject edge is a little soft; Feather's
  default softens it more anyway.
- The `version` in the key has to change if the way the subject is found changes, or old mattes would be kept.

## People (RAW-213)

Portrait Lighting needs the people in a photo, not every foreground subject (a dog or a chair would stay lit on a
black Stage). `SubjectMatteStore` finds them the same way, as a second kind of matte: Vision's
`VNGeneratePersonSegmentationRequest` at `.accurate`, scaled to the 1536-pixel detection image, refined onto the
photo's edges like Rim Light's subject, and kept in the same memory and disk caches. The kind is part of the key
only for people, so subject mattes kept before people were found are still used. A mask with less than 0.1% of the
frame in it counts as no person.

## Faces (RAW-215)

Studio and Contour need each face's place, tilt and turn. `FaceStore` finds them with Vision's
`VNDetectFaceLandmarksRequest` on the same 1536-pixel detection image and keeps them the same way: in memory, and on
disk as small JSON files in `~/Library/Caches/<bundle id>/Faces`, under the subject's key plus `-faces`. They're found
only when Studio or Contour renders, never on import, and nothing goes in the catalog (Assisted Culling's faces are
stored only as scores). Turn and tilt come from the landmarks (where the nose sits across the face, the line through
the eyes) rather than Vision's yaw and roll, so their direction in the frame is unambiguous.

## Sky and depth (RAW-318)

Sky masks need the sky, and Depth Range masks a depth map. Both are kept by `SubjectMatteStore` like the subject, as
more kinds of matte on the same 1536-pixel detection frame, in the same memory and disk caches; nothing goes in the
catalog. Their kinds (with the finder's version, so changing how they're found finds them again) are part of the key.

- **The sky** (`SkyFinder`): Vision has no sky segmentation. Its image classifier says whether there's sky at all (a
  photo it scores under 0.1 has none: a pale wall or a canopy along the top isn't sky). The open sky is then the
  smooth, fairly bright color reaching down from the top, grown while the color changes gradually; that gives the
  sky's color row by row. Smooth pixels of that color (or clear blue) a little below it count wherever they are (sky
  between fronds, wires, strings of flags), as do bright neutral clouds joined to it, and never the photo's subject
  (found first, so a blown-out white dome against white clouds stays out). That's at 640 px; the matte itself is made
  pixel by pixel at the detection size, near that sky: each pixel is sky as far as its color is the sky's in its row (or
  clear blue, or a smooth cloud), so gaps between palm fronds count and wires don't, with a hard edge (new Sky masks
  start at Feather 0, as Lightroom's do). Less than 2% of the frame counts as no sky. The sky's key changes with
  `SkyFinder.version`.
- **The sky model** (`SkyModel`, once downloaded): Apple's Core ML conversion of DETR-ResNet50 semantic segmentation
  labels the sky in a 448 × 448 copy of the photo. When it's there it decides whether there's sky at all (instead of
  the classifier) and where (its sky is added to what's found above, so clouds with crisp edges count and a dome
  doesn't); the edge is still found pixel by pixel, with the sky's colors learned only from the open sky found from the
  top (the model's coarse sky takes in fronds and can run on into hazy mountains). It's downloaded the first time a Sky
  mask is added; until then, or without a network, the sky is found without it. Its identifier is in the sky's key, so
  skies found before it arrived are found again with it.
- **The estimated depth** (`DepthMap.estimate`): with no depth model available, it's built from the sky (farthest), a
  ground plane receding from the bottom of the frame to the horizon where the sky ends, and each subject Vision finds
  standing as far as the ground at its foot, then pulled onto the photo's edges. It's found after the sky, which it uses.
- **The device depth** (`DepthMap.deviceDepth`): the depth or disparity map the camera saved in the file (iPhone
  Portrait photos), read with Core Image, placed on the frame with Rotate/Flip and Transform (not Lens Corrections'
  distortion, a pixel or two at this size), and spread over the depths in the photo, nearest black and farthest white.

Color and Luminance Range masks need no cache: they're computed from the photo's pixels where masks apply, on the GPU,
every render.
