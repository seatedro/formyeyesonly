// The RAW engine's C interface, the same on macOS and iOS. Paths are UTF-8 and NUL-terminated.
// `void *` arguments named mtl_* are Metal objects, passed without a change of ownership.
//
// The engine knows nothing about sliders. The Blood library in core/ turns edits into the numbers in
// re_develop; every call here takes those.
#ifndef RAW_ENGINE_H
#define RAW_ENGINE_H

#include <stdbool.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct re_engine re_engine;
typedef struct re_image re_image;

// The upright photo's size and the camera's own white balance. Laid out as rawcore_Shot.
typedef struct re_shot {
    uint32_t width;
    uint32_t height;
    float temperature;
    float tint;
} re_shot;

// Laid out as rawcore_Develop, which describes the fields.
typedef struct re_develop {
    float balance[12];
    float output[12];
    float contrast;
    float highlights;
    float shadows;
    float saturation;
    float place[8];
    float curve[65];
    uint32_t curved;
    uint32_t unused[2];
} re_develop;

// Where a picture goes in a texture, in the texture's pixels. It may reach past the edges.
typedef struct re_frame {
    float x;
    float y;
    float width;
    float height;
    // The colour around the picture, as written to the texture.
    float background[4];
    // How strongly the parts of the photo outside the picture show, 0..1.
    float around;
    // How wide the lines over the picture are that divide it in thirds; 0 for none.
    float guides;
} re_frame;

typedef struct re_histogram {
    uint32_t red[256];
    uint32_t green[256];
    uint32_t blue[256];
    uint32_t luma[256];
} re_histogram;

// How many samples each channel of a histogram counts.
#define RE_HISTOGRAM_SAMPLES (480u * 320u)

typedef enum re_status {
    RE_OK = 0,
    RE_FILE_ERROR = 5,
    RE_UNSUPPORTED_PHOTO = 6,
    RE_GPU_ERROR = 7,
    RE_BAD_DESTINATION = 8,
} re_status;

// Runs on the caller's device, so textures can be shared with its other renderers. NULL if the device
// can't run the engine.
re_engine *re_engine_create(void *mtl_device);
// Close every image and store first.
void re_engine_destroy(re_engine *engine);

// Reads what the camera recorded without decoding the photo.
re_status re_read_shot(const char *path, re_shot *shot);

// Decodes a photo with its long edge at most `edge` pixels. Takes a while: call it off the main
// thread. The file is only read.
re_status re_image_open(re_engine *engine, const char *path, uint32_t edge, re_image **image);
void re_image_close(re_image *image);
re_shot re_image_shot(const re_image *image);

typedef void (*re_histogram_ready)(void *context, const re_histogram *histogram);

// Adds the developed photo to mtl_command_buffer; the caller commits. The whole texture is painted.
// histogram_ready may be NULL; otherwise it runs once the GPU is done, on another thread.
//
// mtl_texture needs render target usage and must come from the engine's device. To sample it
// elsewhere, also give it shader read usage and wait for mtl_command_buffer to complete. An sRGB
// format suits a renderer that blends in linear light, as Blood's pkg/ui does.
re_status re_image_render(re_image *image, const re_develop *develop, const re_frame *frame,
                          void *mtl_command_buffer, void *mtl_texture,
                          re_histogram_ready histogram_ready, void *context);

// Writes an sRGB JPEG of the photo at `path`. `develop` must be solved for sRGB. `to` must end in .jpg
// or .jpeg, and nothing may be there yet. `longest` is the picture's longest side in pixels, or 0
// for all of them; it never enlarges. quality runs 0..1. Call it off the main thread.
re_status re_export_jpeg(re_engine *engine, const char *path, const re_develop *develop,
                         const char *to, uint32_t longest, float quality);

#ifdef __cplusplus
}
#endif

#endif
