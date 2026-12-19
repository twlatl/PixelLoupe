#ifndef PIXELLOUPE_JXL_ENCODER_H
#define PIXELLOUPE_JXL_ENCODER_H

#include <stddef.h>
#include <stdint.h>

/// What `pixelloupe_jxl_encode_rgb16` returns.
typedef enum {
    PixelLoupeJXLSuccess = 0,
    /// A size of zero, a missing buffer or a setting out of range.
    PixelLoupeJXLInvalidArgument = 1,
    /// libjxl refused the image or failed while encoding.
    PixelLoupeJXLEncoderError = 2,
    PixelLoupeJXLOutOfMemory = 3,
} PixelLoupeJXLStatus;

/// Encodes one image of interleaved 16-bit RGB samples (`width * height * 3` values, row by row) as a bare JPEG XL
/// codestream, the form a DNG 1.7 tile with compression 52546 holds.
///
/// The samples are linear light with Rec. 2100 (Rec. 2020) primaries and a D65 white, and the codestream says so:
/// Apple's RAW engine reads tile values as the DNG's linear samples, while libjxl uses the color encoding to spend
/// bits where they're visible.
///
/// - `distance`: the Butteraugli distance, 0 (lossless) to 25; Smart Previews use 0.5.
/// - `effort`: 1 (fastest) to 10.
/// - `decodingSpeed`: 0 (smallest) to 4 (fastest to decode).
///
/// On success, `*output` points to the codestream, which the caller frees with `pixelloupe_jxl_free`, and
/// `*outputSize` is its length. Safe to call from several threads at once.
PixelLoupeJXLStatus pixelloupe_jxl_encode_rgb16(const uint16_t *samples, uint32_t width, uint32_t height,
                                                float distance, int effort, int decodingSpeed,
                                                uint8_t **output, size_t *outputSize);

/// The color space of an image's samples.
typedef enum {
    PixelLoupeJXLColorSRGB = 0,
    PixelLoupeJXLColorDisplayP3 = 1,
    /// The ICC profile passed with the image.
    PixelLoupeJXLColorICC = 2,
    /// HDR: these primaries with the PQ transfer function.
    PixelLoupeJXLColorSRGBPQ = 3,
    PixelLoupeJXLColorDisplayP3PQ = 4,
    PixelLoupeJXLColorRec2020PQ = 5,
} PixelLoupeJXLColor;

/// The Butteraugli distance libjxl gives a JPEG-style quality, 0 to 100 (100 is distance 0, lossless).
float pixelloupe_jxl_distance(float quality);

/// Encodes one image of interleaved 16-bit RGB samples, gamma-encoded in `color`, as a JPEG XL file (in its
/// container), using every core.
///
/// - `distance`: the Butteraugli distance, 0 (lossless) to 25.
/// - `effort`: 1 (fastest) to 10.
/// - `icc`: the profile, for `PixelLoupeJXLColorICC`.
/// - `exif`: the Exif box's contents (a 4-byte offset, then the TIFF data), or NULL for none.
/// - `xmp`: an XMP packet, or NULL for none.
///
/// The output is as for `pixelloupe_jxl_encode_rgb16`.
PixelLoupeJXLStatus pixelloupe_jxl_encode_image(const uint16_t *samples, uint32_t width, uint32_t height,
                                                float distance, int effort, PixelLoupeJXLColor color,
                                                const uint8_t *icc, size_t iccSize, const uint8_t *exif,
                                                size_t exifSize, const uint8_t *xmp, size_t xmpSize,
                                                uint8_t **output, size_t *outputSize);

/// Frees the output of `pixelloupe_jxl_encode_rgb16` or `pixelloupe_jxl_encode_image`.
void pixelloupe_jxl_free(uint8_t *data);

#endif
