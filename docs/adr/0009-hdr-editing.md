# HDR is a switch on each photo, and everything else gets its SDR rendition

Editing in HDR (RAW-350) lets a photo's highlights go above SDR white, by as many stops as it has data for. Most of the app can't show or
store that: thumbnails, Standard Previews, slideshows, web galleries, contact sheets and most exports are SDR. And every
photo edited before it has to look exactly as it did.

**A photo is edited in HDR only when its HDR checkbox is on** (`PhotoAdjustments.HDR.isEnabled`). With it off, nothing in
the pipeline changes: the same filters, the same color table, the same 8-bit canvas.

**SDR is the default rendering.** `DevelopSource.image(with:scale:)` gives an HDR photo's SDR rendition, tone mapped with
its SDR Rendition settings. Callers that can show or write HDR ask for it (`dynamicRange: .high`): the Develop preview,
Library's loupe, Compare and Survey, and HDR exports. Code that doesn't know about HDR gets pixels it can use, rather than
highlights clipped at white.

**The range is the photo's.** `DevelopSource.hdrStops(for:)` measures the brightest pixel once and follows what Exposure,
Light, Levels, the curves and masks do to it, in whole stops, from 4 (so there's room to push a photo with little above
white) to 16 (more than any photo holds). The histogram, the curves and the tone table each give SDR one half and those
stops the other. Two iPhone ProRAW photos tested cover 8 stops; an old Nikon NEF, 4.

**Stored tones don't depend on it** (`HDRTone`): 0…1 is SDR, sRGB-encoded as before, and each stop above white adds a
quarter. A curve point made while a photo covers 8 stops means the same at 5. Curves keep points above 1 when HDR is
switched off, where they have no effect on tones.

**Nothing may clip on the way.** Measured on macOS 27, Core Image's color cubes and its subtract, divide, overlay and
screen blends clip at 1, and `CIHighlightShadowAdjust` with a highlight amount makes values above 1 brighter (4 became
19.7). So in HDR:

- the color table is split into stages (`ColorLUT.Key.stages`): color settings before the tone ones, the tone ones, and
  color settings after. Tone treats each channel by itself, so it's a table of 1,025 values across SDR and the photo's
  stops. The color stages run on colors brought down to SDR white, so they're tables of the SDR size. One table of 65
  steps a side over everything took 135 ms to make in a Debug build for each step of a slider drag; these take a few, and
  a drag makes only the one it changes;
- our own kernels read the tables. `CIColorCube` keeps 8 bits of each value, which put highlights 0.03 stops off;
- negative Highlights and Brilliance's highlight part are done in that table;
- Dehaze has its own kernel;
- effects made of clipping blends (Portrait Lighting, Rim Light, the older grain) and Adobe profiles' cubes run on the
  photo brought down to white, pixel by pixel, and the brightness is put back after (`HDRRenderer.withinSDR`). Color
  settings in the table do the same, so a highlight's color changes as white's would.

**The RAW engine** clips at SDR white unless asked (`CIRAWFilter.extendedDynamicRangeAmount`). It's set to 2, its most. On iPhone
ProRAW that darkens the midtones, by 0.2 to 0.7 stops, so the same measurement compares them with SDR's and makes up the
difference with exposure. At 1 the midtones were closer, but a ProRAW with 8 stops of highlights lost two or more.

**Files.** HDR exports use PQ in sRGB, P3 or Rec. 2020 primaries, at 10 bits (HEIF, AVIF) or 16. A JPEG is the SDR
rendition with an ISO gain map, so it looks right with or without HDR. PQ ends
at 10,000 nits, 5.6 stops above SDR white, so a photo with more rolls off toward that in a file.

Not known: how Lightroom stores curve points above SDR white. Presets and exported settings get the curve up to
white under Lightroom's names, and the whole curve under PixelLoupe's own (`HDRCurvesPreset`).

macOS posts `didChangeScreenParametersNotification` whenever a display's headroom changes, many times a second while HDR is
on screen. Anything that listens for changed displays has to check that they did.
