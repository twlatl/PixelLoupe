#include "WebPEncoder.h"

#include <stdlib.h>
#include <string.h>
#include <webp/encode.h>
#include <webp/mux.h>

/// Lossy WebP's method (0…6, slower and smaller as it rises), and lossless's preset level (0…9). libwebp's defaults
/// for lossy; lossless at 6 is many times slower than at 4 for a few percent.
static const int lossyMethod = 4;
static const int losslessLevel = 4;

PixelLoupeWebPStatus pixelloupe_webp_encode_image(const uint8_t *rgbx, uint32_t width, uint32_t height,
                                                  size_t bytesPerRow, float quality, int lossless,
                                                  const uint8_t *icc, size_t iccSize, const uint8_t *exif,
                                                  size_t exifSize, const uint8_t *xmp, size_t xmpSize,
                                                  uint8_t **output, size_t *outputSize) {
    if (!rgbx || !output || !outputSize || width == 0 || height == 0 || bytesPerRow < (size_t)width * 4
        || !(quality >= 0 && quality <= 100)) {
        return PixelLoupeWebPInvalidArgument;
    }
    if (width > PIXELLOUPE_WEBP_MAX_DIMENSION || height > PIXELLOUPE_WEBP_MAX_DIMENSION) return PixelLoupeWebPTooLarge;
    *output = NULL;
    *outputSize = 0;

    WebPConfig config;
    if (!WebPConfigPreset(&config, WEBP_PRESET_PHOTO, quality)) return PixelLoupeWebPEncoderError;
    if (lossless) {
        if (!WebPConfigLosslessPreset(&config, losslessLevel)) return PixelLoupeWebPEncoderError;
    } else {
        config.method = lossyMethod;
        // Truer color at sharp edges, where plain 4:2:0 chroma bleeds; it costs some encoding time.
        config.use_sharp_yuv = 1;
    }
    config.thread_level = 1;
    if (!WebPValidateConfig(&config)) return PixelLoupeWebPInvalidArgument;

    WebPPicture picture;
    if (!WebPPictureInit(&picture)) return PixelLoupeWebPEncoderError;
    picture.width = (int)width;
    picture.height = (int)height;
    picture.use_argb = lossless ? 1 : 0;
    WebPMemoryWriter writer;
    WebPMemoryWriterInit(&writer);
    picture.writer = WebPMemoryWrite;
    picture.custom_ptr = &writer;

    PixelLoupeWebPStatus status = PixelLoupeWebPEncoderError;
    WebPMux *mux = NULL;
    WebPData assembled = {NULL, 0};
    WebPData image;
    uint8_t *buffer = NULL;

    if (!WebPPictureImportRGBX(&picture, rgbx, (int)bytesPerRow)) {
        status = PixelLoupeWebPOutOfMemory;
        goto done;
    }
    if (!WebPEncode(&config, &picture)) {
        status = picture.error_code == VP8_ENC_ERROR_OUT_OF_MEMORY ? PixelLoupeWebPOutOfMemory : PixelLoupeWebPEncoderError;
        goto done;
    }

    // The metadata goes in chunks of the extended format (VP8X), which the mux library adds around the bitstream.
    mux = WebPMuxNew();
    if (!mux) {
        status = PixelLoupeWebPOutOfMemory;
        goto done;
    }
    image.bytes = writer.mem;
    image.size = writer.size;
    if (WebPMuxSetImage(mux, &image, 1) != WEBP_MUX_OK) goto done;
    if (icc && iccSize > 0) {
        WebPData chunk = {icc, iccSize};
        if (WebPMuxSetChunk(mux, "ICCP", &chunk, 1) != WEBP_MUX_OK) goto done;
    }
    if (exif && exifSize > 0) {
        WebPData chunk = {exif, exifSize};
        if (WebPMuxSetChunk(mux, "EXIF", &chunk, 1) != WEBP_MUX_OK) goto done;
    }
    if (xmp && xmpSize > 0) {
        WebPData chunk = {xmp, xmpSize};
        if (WebPMuxSetChunk(mux, "XMP ", &chunk, 1) != WEBP_MUX_OK) goto done;
    }
    if (WebPMuxAssemble(mux, &assembled) != WEBP_MUX_OK) goto done;

    // Handed over in memory the caller frees with free(), like the JPEG XL encoder's.
    buffer = malloc(assembled.size);
    if (!buffer) {
        status = PixelLoupeWebPOutOfMemory;
        goto done;
    }
    memcpy(buffer, assembled.bytes, assembled.size);
    *output = buffer;
    *outputSize = assembled.size;
    status = PixelLoupeWebPSuccess;

done:
    WebPDataClear(&assembled);
    WebPMuxDelete(mux);
    WebPMemoryWriterClear(&writer);
    WebPPictureFree(&picture);
    return status;
}

void pixelloupe_webp_free(uint8_t *data) {
    free(data);
}
