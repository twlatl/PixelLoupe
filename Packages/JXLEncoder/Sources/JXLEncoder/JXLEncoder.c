#include "JXLEncoder.h"

#include <jxl/color_encoding.h>
#include <jxl/encode.h>
#include <jxl/parallel_runner.h>
#include <dispatch/dispatch.h>
#include <stdatomic.h>
#include <stdbool.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

/// Runs the encoder to the end, growing the buffer as it asks for more room. The caller frees `*buffer`, also on failure.
static PixelLoupeJXLStatus collect_output(JxlEncoder *encoder, uint8_t **buffer, size_t *used) {
    size_t capacity = 64 * 1024;
    *used = 0;
    *buffer = malloc(capacity);
    if (!*buffer) return PixelLoupeJXLOutOfMemory;
    for (;;) {
        uint8_t *next = *buffer + *used;
        size_t available = capacity - *used;
        JxlEncoderStatus result = JxlEncoderProcessOutput(encoder, &next, &available);
        *used = (size_t)(next - *buffer);
        if (result == JXL_ENC_SUCCESS) return PixelLoupeJXLSuccess;
        if (result != JXL_ENC_NEED_MORE_OUTPUT) return PixelLoupeJXLEncoderError;
        uint8_t *larger = realloc(*buffer, capacity * 2);
        if (!larger) return PixelLoupeJXLOutOfMemory;
        *buffer = larger;
        capacity *= 2;
    }
}

/// libjxl's parallel runner on Grand Central Dispatch: the library is built without its own thread pool.
static JxlParallelRetCode run_in_parallel(void *opaque, void *jpegxl, JxlParallelRunInit initialize,
                                          JxlParallelRunFunction run, uint32_t start, uint32_t end) {
    if (start >= end) return JXL_PARALLEL_RET_SUCCESS;
    long cores = sysconf(_SC_NPROCESSORS_ONLN);
    size_t workers = cores > 1 ? (size_t)cores : 1;
    if (workers > end - start) workers = end - start;
    JxlParallelRetCode result = initialize(jpegxl, workers);
    if (result != JXL_PARALLEL_RET_SUCCESS) return result;
    __block _Atomic uint32_t next = start;
    dispatch_apply(workers, DISPATCH_APPLY_AUTO, ^(size_t worker) {
        for (;;) {
            uint32_t value = atomic_fetch_add_explicit(&next, 1, memory_order_relaxed);
            if (value >= end) return;
            run(jpegxl, value, worker);
        }
    });
    return JXL_PARALLEL_RET_SUCCESS;
}

PixelLoupeJXLStatus pixelloupe_jxl_encode_rgb16(const uint16_t *samples, uint32_t width, uint32_t height,
                                                float distance, int effort, int decodingSpeed,
                                                uint8_t **output, size_t *outputSize) {
    if (!samples || !output || !outputSize || width == 0 || height == 0 || !(distance >= 0 && distance <= 25)
        || effort < 1 || effort > 10 || decodingSpeed < 0 || decodingSpeed > 4) {
        return PixelLoupeJXLInvalidArgument;
    }
    *output = NULL;
    *outputSize = 0;

    JxlEncoder *encoder = JxlEncoderCreate(NULL);
    if (!encoder) return PixelLoupeJXLOutOfMemory;
    PixelLoupeJXLStatus status = PixelLoupeJXLEncoderError;
    uint8_t *buffer = NULL;
    size_t used = 0;

    // A bare codestream, without the ISO BMFF container: DNG tiles hold just the codestream.
    if (JxlEncoderUseContainer(encoder, JXL_FALSE) != JXL_ENC_SUCCESS) goto done;

    JxlBasicInfo info;
    JxlEncoderInitBasicInfo(&info);
    info.xsize = width;
    info.ysize = height;
    info.bits_per_sample = 16;
    info.exponent_bits_per_sample = 0;
    info.num_color_channels = 3;
    info.alpha_bits = 0;
    // Lossy encoding works in libjxl's perceptual XYB space; lossless keeps the samples as they are.
    info.uses_original_profile = distance == 0 ? JXL_TRUE : JXL_FALSE;
    if (JxlEncoderSetBasicInfo(encoder, &info) != JXL_ENC_SUCCESS) goto done;

    JxlColorEncoding color;
    memset(&color, 0, sizeof color);
    color.color_space = JXL_COLOR_SPACE_RGB;
    color.white_point = JXL_WHITE_POINT_D65;
    color.primaries = JXL_PRIMARIES_2100;
    color.transfer_function = JXL_TRANSFER_FUNCTION_LINEAR;
    color.rendering_intent = JXL_RENDERING_INTENT_PERCEPTUAL;
    if (JxlEncoderSetColorEncoding(encoder, &color) != JXL_ENC_SUCCESS) goto done;

    JxlEncoderFrameSettings *settings = JxlEncoderFrameSettingsCreate(encoder, NULL);
    if (!settings) goto done;
    if (distance == 0) {
        if (JxlEncoderSetFrameLossless(settings, JXL_TRUE) != JXL_ENC_SUCCESS) goto done;
    } else if (JxlEncoderSetFrameDistance(settings, distance) != JXL_ENC_SUCCESS) {
        goto done;
    }
    if (JxlEncoderFrameSettingsSetOption(settings, JXL_ENC_FRAME_SETTING_EFFORT, effort) != JXL_ENC_SUCCESS) goto done;
    if (JxlEncoderFrameSettingsSetOption(settings, JXL_ENC_FRAME_SETTING_DECODING_SPEED, decodingSpeed)
        != JXL_ENC_SUCCESS) {
        goto done;
    }

    JxlPixelFormat format = {3, JXL_TYPE_UINT16, JXL_NATIVE_ENDIAN, 0};
    size_t inputSize = (size_t)width * height * 3 * sizeof(uint16_t);
    if (JxlEncoderAddImageFrame(settings, &format, samples, inputSize) != JXL_ENC_SUCCESS) goto done;
    JxlEncoderCloseInput(encoder);

    status = collect_output(encoder, &buffer, &used);
    if (status != PixelLoupeJXLSuccess) goto done;
    *output = buffer;
    *outputSize = used;
    buffer = NULL;

done:
    free(buffer);
    JxlEncoderDestroy(encoder);
    return status;
}

float pixelloupe_jxl_distance(float quality) {
    return JxlEncoderDistanceFromQuality(quality);
}

PixelLoupeJXLStatus pixelloupe_jxl_encode_image(const uint16_t *samples, uint32_t width, uint32_t height,
                                                float distance, int effort, PixelLoupeJXLColor color,
                                                const uint8_t *icc, size_t iccSize, const uint8_t *exif,
                                                size_t exifSize, const uint8_t *xmp, size_t xmpSize,
                                                uint8_t **output, size_t *outputSize) {
    if (!samples || !output || !outputSize || width == 0 || height == 0 || !(distance >= 0 && distance <= 25)
        || effort < 1 || effort > 10 || (color == PixelLoupeJXLColorICC && (!icc || iccSize == 0))) {
        return PixelLoupeJXLInvalidArgument;
    }
    *output = NULL;
    *outputSize = 0;

    JxlEncoder *encoder = JxlEncoderCreate(NULL);
    if (!encoder) return PixelLoupeJXLOutOfMemory;
    PixelLoupeJXLStatus status = PixelLoupeJXLEncoderError;
    uint8_t *buffer = NULL;
    size_t used = 0;

    if (JxlEncoderSetParallelRunner(encoder, run_in_parallel, NULL) != JXL_ENC_SUCCESS) goto done;
    // The file format's container, which holds the metadata.
    if (JxlEncoderUseContainer(encoder, JXL_TRUE) != JXL_ENC_SUCCESS) goto done;
    if (JxlEncoderUseBoxes(encoder) != JXL_ENC_SUCCESS) goto done;

    JxlBasicInfo info;
    JxlEncoderInitBasicInfo(&info);
    info.xsize = width;
    info.ysize = height;
    info.bits_per_sample = 16;
    info.exponent_bits_per_sample = 0;
    info.num_color_channels = 3;
    info.alpha_bits = 0;
    info.uses_original_profile = distance == 0 ? JXL_TRUE : JXL_FALSE;
    const bool isPQ = color == PixelLoupeJXLColorSRGBPQ || color == PixelLoupeJXLColorDisplayP3PQ || color == PixelLoupeJXLColorRec2020PQ;
    // PQ's values are absolute: its top is 10,000 nits.
    if (isPQ) info.intensity_target = 10000;
    if (JxlEncoderSetBasicInfo(encoder, &info) != JXL_ENC_SUCCESS) goto done;

    if (color == PixelLoupeJXLColorICC) {
        if (JxlEncoderSetICCProfile(encoder, icc, iccSize) != JXL_ENC_SUCCESS) goto done;
    } else {
        JxlColorEncoding encoding;
        memset(&encoding, 0, sizeof encoding);
        encoding.color_space = JXL_COLOR_SPACE_RGB;
        encoding.white_point = JXL_WHITE_POINT_D65;
        encoding.primaries = color == PixelLoupeJXLColorDisplayP3 || color == PixelLoupeJXLColorDisplayP3PQ ? JXL_PRIMARIES_P3
            : color == PixelLoupeJXLColorRec2020PQ ? JXL_PRIMARIES_2100 : JXL_PRIMARIES_SRGB;
        encoding.transfer_function = isPQ ? JXL_TRANSFER_FUNCTION_PQ : JXL_TRANSFER_FUNCTION_SRGB;
        encoding.rendering_intent = JXL_RENDERING_INTENT_RELATIVE;
        if (JxlEncoderSetColorEncoding(encoder, &encoding) != JXL_ENC_SUCCESS) goto done;
    }

    JxlEncoderFrameSettings *settings = JxlEncoderFrameSettingsCreate(encoder, NULL);
    if (!settings) goto done;
    if (distance == 0) {
        if (JxlEncoderSetFrameLossless(settings, JXL_TRUE) != JXL_ENC_SUCCESS) goto done;
    } else if (JxlEncoderSetFrameDistance(settings, distance) != JXL_ENC_SUCCESS) {
        goto done;
    }
    if (JxlEncoderFrameSettingsSetOption(settings, JXL_ENC_FRAME_SETTING_EFFORT, effort) != JXL_ENC_SUCCESS) goto done;

    // Uncompressed, so readers without Brotli find them.
    if (exif && exifSize > 0 && JxlEncoderAddBox(encoder, "Exif", exif, exifSize, JXL_FALSE) != JXL_ENC_SUCCESS) goto done;
    if (xmp && xmpSize > 0 && JxlEncoderAddBox(encoder, "xml ", xmp, xmpSize, JXL_FALSE) != JXL_ENC_SUCCESS) goto done;
    JxlEncoderCloseBoxes(encoder);

    JxlPixelFormat format = {3, JXL_TYPE_UINT16, JXL_NATIVE_ENDIAN, 0};
    size_t inputSize = (size_t)width * height * 3 * sizeof(uint16_t);
    if (JxlEncoderAddImageFrame(settings, &format, samples, inputSize) != JXL_ENC_SUCCESS) goto done;
    JxlEncoderCloseInput(encoder);

    status = collect_output(encoder, &buffer, &used);
    if (status != PixelLoupeJXLSuccess) goto done;
    *output = buffer;
    *outputSize = used;
    buffer = NULL;

done:
    free(buffer);
    JxlEncoderDestroy(encoder);
    return status;
}

void pixelloupe_jxl_free(uint8_t *data) {
    free(data);
}
