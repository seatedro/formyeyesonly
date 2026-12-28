// The RAW engine's C interface, the same on macOS and iOS. Paths are UTF-8 and NUL-terminated.
// `void *` arguments named mtl_* are Metal objects, passed without a change of ownership.
#ifndef RAW_ENGINE_H
#define RAW_ENGINE_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct re_engine re_engine;
typedef struct re_photo re_photo;

// Sliders run -100..100 except exposure (stops, -5..5), temperature (kelvin, 2000..15000) and tint
// (-150..150). temperature and tint count only when custom_white_balance is 1.
typedef struct re_edits {
    float exposure;
    float contrast;
    float highlights;
    float shadows;
    float saturation;
    float temperature;
    float tint;
    uint32_t custom_white_balance;
} re_edits;

typedef struct re_photo_info {
    uint32_t width;
    uint32_t height;
    uint32_t preview_width;
    uint32_t preview_height;
    // The camera's own white balance.
    float shot_temperature;
    float shot_tint;
} re_photo_info;

typedef struct re_histogram {
    uint32_t red[256];
    uint32_t green[256];
    uint32_t blue[256];
    uint32_t luma[256];
} re_histogram;

typedef enum re_status {
    RE_OK = 0,
    RE_SIDECAR_MISSING = 1,
    RE_SIDECAR_MALFORMED = 2,
    RE_SIDECAR_NEWER = 3,
    RE_NOT_A_SIDECAR = 4,
    RE_FILE_ERROR = 5,
    RE_UNSUPPORTED_PHOTO = 6,
    RE_GPU_ERROR = 7,
    RE_BAD_DESTINATION = 8,
} re_status;

typedef enum re_output {
    RE_OUTPUT_SRGB = 0,
    RE_OUTPUT_DISPLAY_P3 = 1,
} re_output;

// Runs on the caller's device, so textures can be shared with its other renderers. NULL if the device
// can't run the engine.
re_engine *re_engine_create(void *mtl_device);
// Close every photo first.
void re_engine_destroy(re_engine *engine);

// Decodes a preview whose long edge is at most preview_edge pixels. Takes a while: call it off the
// main thread. The file is only read.
re_status re_photo_open(re_engine *engine, const char *path, uint32_t preview_edge, re_photo **photo);
void re_photo_close(re_photo *photo);
re_photo_info re_photo_get_info(const re_photo *photo);

typedef void (*re_histogram_ready)(void *context, const re_histogram *histogram);

// Adds the edited photo, fitted to the middle of mtl_texture, to mtl_command_buffer. The caller
// presents and commits. histogram_ready may be NULL; otherwise it runs once the GPU is done, on
// another thread.
//
// mtl_texture needs render target usage and must come from the engine's device. To sample it
// elsewhere, also give it shader read usage and wait for mtl_command_buffer to complete. An sRGB
// format suits a renderer that blends in linear light, as Blood's pkg/ui does, with RE_OUTPUT_SRGB.
re_status re_photo_render(re_photo *photo, const re_edits *edits, re_output output,
                          void *mtl_command_buffer, void *mtl_texture,
                          re_histogram_ready histogram_ready, void *context);

// Writes a full-size sRGB JPEG. path must end in .jpg or .jpeg and not be the photo itself.
// quality runs 0..1. Takes a while: call it off the main thread.
re_status re_photo_export_jpeg(re_photo *photo, const re_edits *edits, const char *path, float quality);

// Writes the path of a photo's sidecar and returns its length, or 0 if it doesn't fit.
uint32_t re_sidecar_path(const char *photo_path, char *out, uint32_t capacity);
re_status re_sidecar_load(const char *sidecar_path, re_edits *edits);
// Leaves a sidecar it can't read, or one from a newer version, as it is and says so.
re_status re_sidecar_save(const char *sidecar_path, const re_edits *edits);

#ifdef __cplusplus
}
#endif

#endif
