// What the Mac app asks of the engine and of AppKit, in types Blood can pass. Paths are UTF-8 with a length.
// Everything here is called on the main thread unless it says otherwise.
#import <AppKit/AppKit.h>
#import <Metal/Metal.h>
#include <os/lock.h>
#include "../engine/include/photo_store.h"

extern void quark_wake(void);

enum { Ring = 3, Bins = 65, DevelopFloats = 101, NoPhoto = UINT32_MAX };
_Static_assert(offsetof(re_develop, curved) == DevelopFloats * sizeof(float), "develop_from copies the floats before curved");

static re_engine *engine;
static re_store *store;
static id<MTLCommandQueue> queue;
static id<MTLTexture> ring[Ring];
static uint32_t next;

static os_unfair_lock lock = OS_UNFAIR_LOCK_INIT;
static float bars[4][Bins];
static uint64_t bars_stamp;
// Shots read ahead of the store, by photo. A new folder raises the generation.
static NSMutableDictionary<NSNumber *, NSData *> *shots;
static _Atomic uint32_t generation;
static dispatch_queue_t reader;

static NSString *string_of(const uint8_t *bytes, size_t length) {
    return [[NSString alloc] initWithBytes:bytes length:length encoding:NSUTF8StringEncoding];
}

static size_t copy_out(NSString *text, uint8_t *out, size_t capacity) {
    NSData *bytes = [text dataUsingEncoding:NSUTF8StringEncoding];
    if (!bytes.length || bytes.length > capacity) return 0;
    memcpy(out, bytes.bytes, bytes.length);
    return bytes.length;
}

static void changed(void *context) { (void)context, quark_wake(); }

uint32_t editor_start(const uint8_t *cache, size_t length) {
    if (store) return 1;
    id<MTLDevice> device = MTLCreateSystemDefaultDevice();
    if (!device || !(engine = re_engine_create((__bridge void *)device))) return 0;
    queue = [device newCommandQueue];
    shots = [NSMutableDictionary new];
    reader = dispatch_queue_create("shots", dispatch_queue_attr_make_with_qos_class(NULL, QOS_CLASS_UTILITY, 0));
    NSString *folder = string_of(cache, length);
    re_store_options options = {
        .cache_folder = folder.fileSystemRepresentation, .cache_bytes = 2ull << 30, .preview_edge = 2880, .detail_edge = 100000,
        .thumbs = 400, .workers = 3, .fill_cache = true, .changed = changed,
    };
    store = re_store_create(engine, &options);
    return store != NULL;
}

void editor_stop(void) {
    generation++;
    if (store) re_store_destroy(store);
    if (engine) re_engine_destroy(engine);
    store = NULL, engine = NULL;
}

void editor_clear(void) {
    generation++;
    re_store_clear(store);
    os_unfair_lock_lock(&lock);
    [shots removeAllObjects];
    os_unfair_lock_unlock(&lock);
}

static bool read_shot(uint32_t photo, NSString *path) {
    re_shot shot;
    if (re_read_shot(path.fileSystemRepresentation, &shot) != RE_OK) return false;
    os_unfair_lock_lock(&lock);
    shots[@(photo)] = [NSData dataWithBytes:&shot length:sizeof shot];
    os_unfair_lock_unlock(&lock);
    return true;
}

void editor_add(uint32_t photo, const uint8_t *path, size_t length) {
    NSString *name = string_of(path, length);
    re_store_add(store, photo, name.fileSystemRepresentation);
    uint32_t now = generation;
    dispatch_async(reader, ^{
        if (now == generation) @autoreleasepool { read_shot(photo, name); }
    });
}

// Reads the photo's shot now if nobody has yet.
uint32_t editor_shot(uint32_t photo, const uint8_t *path, size_t length, re_shot *out) {
    if (re_store_shot(store, photo, out)) return 1;
    for (int attempt = 0; attempt < 2; attempt++) {
        os_unfair_lock_lock(&lock);
        NSData *known = shots[@(photo)];
        os_unfair_lock_unlock(&lock);
        if (known) return memcpy(out, known.bytes, sizeof *out), 1;
        if (!length || !read_shot(photo, string_of(path, length))) return 0;
    }
    return 0;
}

void editor_want(const uint32_t *thumbs, size_t thumb_count, const uint32_t *previews, size_t preview_count, uint32_t detail) {
    static uint32_t zoomed = NoPhoto;
    re_store_want_previews(store, previews, preview_count);
    re_store_want_thumbs(store, thumbs, thumb_count);
    if (zoomed != NoPhoto && zoomed != detail) re_store_want_detail(store, zoomed, false);
    if (detail != NoPhoto) re_store_want_detail(store, detail, true);
    zoomed = detail;
}

size_t editor_take_changes(uint32_t *photos, size_t capacity) { return re_store_take_changes(store, photos, capacity); }
uint32_t editor_ready(uint32_t photo) { return re_store_ready(store, photo); }

// Runs on Metal's thread.
static void histogram_ready(void *context, const re_histogram *h) {
    const uint32_t *channels[4] = {h->luma, h->red, h->green, h->blue};
    float made[4][Bins], most = 1;
    for (int c = 0; c < 4; c++) {
        for (int b = 0; b < Bins; b++) {
            float sum = 0;
            int from = b * 4 - 2, to = from + 4, n = 0;
            for (int i = MAX(from, 0); i < MIN(to, 256); i++) sum += channels[c][i], n++;
            made[c][b] = sum / MAX(n, 1);
            // Clipped ends would flatten everything between them.
            if (b > 0 && b < Bins - 1) most = MAX(most, made[c][b]);
        }
    }
    os_unfair_lock_lock(&lock);
    for (int c = 0; c < 4; c++) for (int b = 0; b < Bins; b++) bars[c][b] = MIN(sqrtf(made[c][b] / most), 1);
    bars_stamp++;
    os_unfair_lock_unlock(&lock);
    quark_wake();
}

// Fills `out` with 65 heights from 0 to 1 each for brightness, red, green and blue, and returns a number that
// changes with them.
uint64_t editor_histogram(float *out, size_t length) {
    os_unfair_lock_lock(&lock);
    memcpy(out, bars, MIN(length * sizeof(float), sizeof bars));
    uint64_t stamp = bars_stamp;
    os_unfair_lock_unlock(&lock);
    return stamp;
}

static re_develop develop_from(const float *p) {
    re_develop d = {0};
    memcpy(&d, p, DevelopFloats * sizeof(float));
    d.curved = p[DevelopFloats] != 0;
    return d;
}

// Draws what `stage_of` in stage.blood asked for and returns the finished texture.
uint64_t editor_render(const float *p, size_t length) {
    if (!store || length < 6) return 0;
    @autoreleasepool {
        NSUInteger width = MAX(p[0], 1), height = MAX(p[1], 1);
        float ground[4] = {p[2], p[2], p[2], 1};
        uint32_t slot = next++ % Ring;
        if (ring[slot].width != width || ring[slot].height != height) {
            MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm_sRGB width:width height:height mipmapped:NO];
            d.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
            d.storageMode = MTLStorageModePrivate;
            ring[slot] = [queue.device newTextureWithDescriptor:d];
        }
        id<MTLCommandBuffer> work = [queue commandBuffer];
        void *commands = (__bridge void *)work, *target = (__bridge void *)ring[slot];
        re_status status;
        const float *at = p + 6;
        if (p[4] != 0) {
            re_develop d = develop_from(at + 7);
            re_frame frame = {at[1], at[2], at[3], at[4], {ground[0], ground[1], ground[2], 1}, at[5], at[6]};
            status = re_store_render(store, at[0], &d, &frame, commands, target, histogram_ready, NULL);
        } else {
            size_t count = p[5];
            re_cell *cells = calloc(MAX(count, 1), sizeof *cells);
            for (size_t i = 0; i < count; i++, at += 5 + DevelopFloats + 1) {
                cells[i] = (re_cell){at[0], at[1], at[2], at[3], at[4], develop_from(at + 5)};
            }
            status = re_store_render_cells(store, cells, count, ground, commands, target);
            free(cells);
        }
        if (status != RE_OK) return 0;
        [work commit];
        [work waitUntilCompleted];
        return work.status == MTLCommandBufferStatusCompleted ? (uint64_t)(uintptr_t)target : 0;
    }
}

void editor_export(uint32_t photo, const float *develop, size_t length, const uint8_t *to, size_t to_length, uint32_t longest, float quality) {
    if (length <= DevelopFloats) return;
    re_develop d = develop_from(develop);
    re_store_export(store, photo, &d, string_of(to, to_length).fileSystemRepresentation, longest, quality);
}

void editor_exports(uint32_t *out, size_t length) {
    re_exports e = re_store_exports(store);
    if (length >= 3) out[0] = e.total, out[1] = e.done, out[2] = e.failed;
}

void editor_cancel_exports(void) { re_store_cancel_exports(store); }

// Asks for a folder and returns its path's length, or 0. Never opens a panel without a running app, as in tests.
size_t editor_choose_folder(const uint8_t *button, size_t length, uint8_t *out, size_t capacity) {
    if (!NSApp) return 0;
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    panel.canChooseFiles = NO;
    panel.canChooseDirectories = YES;
    panel.canCreateDirectories = YES;
    panel.prompt = string_of(button, length);
    return [panel runModal] == NSModalResponseOK ? copy_out(panel.URL.path, out, capacity) : 0;
}

void editor_reveal(const uint8_t *path, size_t length) {
    if (NSApp) [NSWorkspace.sharedWorkspace activateFileViewerSelectingURLs:@[[NSURL fileURLWithPath:string_of(path, length)]]];
}

// The app's own folder: for settings and presets, or for what can be thrown away.
size_t editor_folder(uint32_t disposable, uint8_t *out, size_t capacity) {
    NSSearchPathDirectory kind = disposable ? NSCachesDirectory : NSApplicationSupportDirectory;
    NSString *base = NSSearchPathForDirectoriesInDomains(kind, NSUserDomainMask, YES).firstObject;
    return copy_out([base stringByAppendingPathComponent:@"dev.local.raweditor"], out, capacity);
}
