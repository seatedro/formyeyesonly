// Loads the photos of a folder in the background and keeps the ones on screen, or soon to be, ready to
// draw. Photos are known by a number the caller chooses. Call it from one thread; only `changed` runs
// on others.
#ifndef PHOTO_STORE_H
#define PHOTO_STORE_H

#include <stddef.h>

#include "raw_engine.h"

#ifdef __cplusplus
extern "C" {
#endif

typedef struct re_store re_store;

typedef struct re_store_options {
    // Where thumbnails are kept between launches. Deleting it is harmless.
    const char *cache_folder;
    uint64_t cache_bytes;
    // Long edges in pixels: of the version for a window, and of the one for zooming in.
    uint32_t preview_edge;
    uint32_t detail_edge;
    // How many thumbnails stay in memory.
    uint32_t thumbs;
    uint32_t workers;
    // Whether to make thumbnails for the whole folder when there is nothing else to do.
    bool fill_cache;
    // Called on any thread when something new can be drawn or an export has moved on.
    void (*changed)(void *context);
    void *context;
} re_store_options;

re_store *re_store_create(re_engine *engine, const re_store_options *options);
// Waits for the work already running.
void re_store_destroy(re_store *store);

// Forgets every photo, for another folder.
void re_store_clear(re_store *store);
void re_store_add(re_store *store, uint32_t photo, const char *path);

// The thumbnails on screen, most wanted first. Replaces the last list.
void re_store_want_thumbs(re_store *store, const uint32_t *photos, size_t count);
// The photos to keep ready for a window, most wanted first. Others are dropped.
void re_store_want_previews(re_store *store, const uint32_t *photos, size_t count);
// The photo to keep at its zoomed size, if `on`.
void re_store_want_detail(re_store *store, uint32_t photo, bool on);
// Drops everything that isn't on screen.
void re_store_trim(re_store *store);

// Writes the photos that have something new to draw since the last call, and returns how many.
size_t re_store_take_changes(re_store *store, uint32_t *photos, size_t capacity);

typedef enum re_ready {
    RE_READY_NOTHING = 0,
    // The camera's own small JPEG. Edits don't show on it, apart from the crop.
    RE_READY_CAMERA = 1,
    RE_READY_THUMB = 2,
    RE_READY_PREVIEW = 3,
    RE_READY_DETAIL = 4,
    RE_READY_FAILED = 5,
} re_ready;

// The best version of a photo that can be drawn now.
re_ready re_store_ready(re_store *store, uint32_t photo);
// False until the photo has been read.
bool re_store_shot(re_store *store, uint32_t photo, re_shot *shot);

// Like re_image_render, with the best version there is; only paints the background when there is none.
re_status re_store_render(re_store *store, uint32_t photo, const re_develop *develop, const re_frame *frame,
                          void *mtl_command_buffer, void *mtl_texture,
                          re_histogram_ready histogram_ready, void *context);

typedef struct re_cell {
    uint32_t photo;
    // The box in the texture the picture is fitted into, in pixels.
    float x;
    float y;
    float width;
    float height;
    re_develop develop;
} re_cell;

// Draws thumbnails side by side. The whole texture is painted.
re_status re_store_render_cells(re_store *store, const re_cell *cells, size_t count, const float background[4],
                                void *mtl_command_buffer, void *mtl_texture);

// Queues a JPEG; see re_export_jpeg. Exports run one at a time, in order.
void re_store_export(re_store *store, uint32_t photo, const re_develop *develop, const char *to,
                     uint32_t longest, float quality);
// Counts since the queue was last empty.
typedef struct re_exports {
    uint32_t total;
    uint32_t done;
    uint32_t failed;
} re_exports;
re_exports re_store_exports(re_store *store);
// Drops exports that haven't started.
void re_store_cancel_exports(re_store *store);

#ifdef __cplusplus
}
#endif

#endif
