#ifndef PIXELLOUPE_WEBP_ENCODER_H
#define PIXELLOUPE_WEBP_ENCODER_H

#include <stddef.h>
#include <stdint.h>

/// What `pixelloupe_webp_encode_image` returns.
typedef enum {
    PixelLoupeWebPSuccess = 0,
    /// A size of zero, a missing buffer or a setting out of range.
    PixelLoupeWebPInvalidArgument = 1,
    /// Wider or taller than WebP allows (16,383 pixels).
    PixelLoupeWebPTooLarge = 2,
    /// libwebp refused the image or failed while encoding or adding the metadata.
    PixelLoupeWebPEncoderError = 3,
    PixelLoupeWebPOutOfMemory = 4,
} PixelLoupeWebPStatus;

/// The largest width or height a WebP image can have.
#define PIXELLOUPE_WEBP_MAX_DIMENSION 16383

/// Encodes one image of 8-bit RGBX pixels (four bytes a pixel, the fourth unused; `bytesPerRow` apart) as a WebP file.
///
/// - `quality`: 0 to 100, as for JPEG; ignored when `lossless` is nonzero.
/// - `lossless`: nonzero for lossless WebP.
/// - `icc`: the samples' ICC profile, or NULL for none (viewers then assume sRGB).
/// - `exif`: Exif as TIFF data (starting "II" or "MM"), or NULL for none.
/// - `xmp`: an XMP packet, or NULL for none.
///
/// On success, `*output` points to the file, which the caller frees with `pixelloupe_webp_free`, and `*outputSize` is
/// its length. Safe to call from several threads at once.
PixelLoupeWebPStatus pixelloupe_webp_encode_image(const uint8_t *rgbx, uint32_t width, uint32_t height,
                                                  size_t bytesPerRow, float quality, int lossless,
                                                  const uint8_t *icc, size_t iccSize, const uint8_t *exif,
                                                  size_t exifSize, const uint8_t *xmp, size_t xmpSize,
                                                  uint8_t **output, size_t *outputSize);

/// Frees the output of `pixelloupe_webp_encode_image`.
void pixelloupe_webp_free(uint8_t *data);

#endif
