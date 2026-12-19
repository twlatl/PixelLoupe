# PixelLoupe

A Mac photo library and RAW editor modelled on Adobe Lightroom Classic. These are the terms the code and
tickets use. Where Lightroom has a name for something, PixelLoupe uses it.

## Publishing

- **Publish Service**: a configured place that photos are published to and kept up to date: a folder on a
  Hard Drive, or one Flickr account. It has a Description (its name in the sidebar), an account, and
  settings. Two Flickr accounts are two services. In code it's `PublishService`, and its kind is
  `PublishService.Kind`. *Not* a service type: the Publishing Manager's Add button picks the kind.
- **Publishing Manager**: the window where services are added, set up, and removed (Window ▸ Publishing
  Manager…).
- **Publish Settings**: a service's settings: the Export settings every published photo is rendered with,
  plus what only publishing has, such as the title source and Flickr's Privacy & Safety.
- **Published Photo**: a photo's place in one service (`PublishedPhoto`): added, published (where to, and
  when), or waiting to be removed. A photo can be in several services.
- **New / Modified / Published / Deleted**: the four groups a service's photos are shown in. They're
  derived from the Published Photo and the photo (see `docs/adr/0002-publish-tracking.md`):
  - *New*: added but not yet published.
  - *Modified*: the photo's pixels or published metadata changed since it was published.
  - *Published*: up to date.
  - *Deleted*: taken out of the service, or deleted from the catalog, and waiting to be removed from
    the service.
- **Publish**: the one action that sends a service's New and Modified photos and removes its Deleted ones.
  Nothing is published automatically.
- **Re-Publish**: publishing a Modified photo again over its earlier copy. On Flickr, a pixel change
  replaces the photo, and a metadata-only change just updates its title, description and tags, so comments
  and favourites survive.
- **Publisher**: the code that sends photos to one kind of service (`Publisher`; `HardDrivePublisher`, and
  later a Flickr publisher).

## Previews

- **Thumbnail**: the 768 px sRGB JPEG of a photo in the package's `Thumbnails` folder that the grid,
  filmstrip and every small view draw (`ThumbnailStore`). An unedited photo's comes from the file's embedded
  preview, unless it has a Standard Preview; an edited one's is rendered through Develop.
- **Build Previews**: Import ▸ File Handling's choice of how the imported photos' previews are made
  (`ImportPreviewLevel`), with Lightroom's names:
  - *Minimal*: the embedded preview as the thumbnail; nothing else. The default.
  - *Standard*: for camera RAW files, a Standard Preview, and a thumbnail rendered from it, built in the
    background after the import.
- **Standard Preview**: a 2560 px Display P3 rendering of a RAW photo with its Develop settings, in the
  package's `Previews` folder (`StandardPreviewStore`). The loupe, Develop, Compare and Survey show it while
  the full render runs. An edit makes it *stale* (renamed `.stale`, never shown) until it's drawn again about
  two seconds after the last change. *Not* a Smart Preview, which stands in for a missing original. *Not* a
  1:1 preview, which PixelLoupe doesn't have yet.
- **Smart Preview**: a 2560 px Linear DNG stand-in for an original that's offline, so the photo can still be
  edited (`SmartPreviewStore`; see `docs/design/RAW-85-smart-previews.md`).

## Remove

- **Blemish Removal**: Remove's automatic retouching of skin (RAW-306). With **Apply** on, marks on skin are found
  (`BlemishDetector`, cached by `BlemishStore`) and each one removed is filled as a Remove spot. A *candidate* is a
  mark found, with a *blemish* score and a *natural* score. The **Blemishes** and **Natural Marks** sliders choose
  which are removed; a mark the user clicks to put back is *excluded*. Only the switch, the sliders and the excluded ids
  are stored; the marks are *derived* again from the file (ADR 0006). *Not* Spot Removal, whose spots are placed by
  hand. *Not* a spot: generated marks can't be moved, resized or converted to spots.

## Detail

- **Denoise**: AI Denoise (RAW-316), the Develop section under Sharpen. An on-device model takes the noise out of a RAW
  photo once, as the RAW engine decodes it, and Amount blends it in. The denoised pixels are kept in the app's caches
  (`DenoiseStore`, ADR 0005), not the catalog. *Not* an Enhanced DNG: Lightroom's Denoise writes a new file;
  PixelLoupe's doesn't. *Not* Noise Reduction, the RAW engine's own smoothing, which is off while Denoise is on.

## Enhance

- **Enhance**: Photo ▸ Enhance… (RAW-317), as Lightroom's. It offers Super Resolution only: Apple's RAW engine has no
  counterpart of Lightroom's Raw Details.
- **Super Resolution**: a new file with 2× or 4× the pixels (4× is twice the width and height, Lightroom's only size), made by an on-device model
  (`SuperResolutionModel`) and stacked on its original: a Linear DNG for a RAW photo, a JPEG for a JPEG, a 16-bit
  TIFF for a TIFF. The catalog records which photo it came from (`Photo.enhancedSourceID`), and a result can't be enhanced
  again. *Not* AI Denoise, which is an edit on the same photo (`docs/adr/0008-super-resolution-files.md`).

## HDR

- **HDR**: editing a photo with highlights above SDR white (RAW-350): the HDR checkbox in Light, `PhotoAdjustments.HDR`.
  *Not* Photo Merge ▸ HDR, which merges bracketed exposures into one DNG.
- **SDR white**: the brightest an SDR photo gets, 1.0 in linear light. HDR brightness is given in *stops* above it.
- **HDR Limit**: the brightest a photo gets, in stops above SDR white; with none, as bright as it has data for.
- **SDR Rendition**: an HDR photo tone mapped for SDR displays, files and prints, with its own sliders. It's what every
  rendering is unless it asks for HDR (`docs/adr/0009-hdr-editing.md`).
- **Headroom**: how many stops above SDR white a display shows, which changes with its brightness.
