// Background loading: a few workers take the most wanted piece of work each time they are free.
#import <Accelerate/Accelerate.h>
#import <ImageIO/ImageIO.h>
#include <compression.h>
#include <sys/stat.h>

#include "engine_private.h"
#include "include/photo_store.h"

static const uint32_t thumb_edge = 512;

typedef NS_ENUM(NSInteger, Work) { WorkNone, WorkCamera, WorkThumb, WorkCache, WorkPreview, WorkDetail };

@interface REItem : NSObject {
  @public
    uint32_t number;
    NSString *path;
    BOOL has_shot, failed, thumb_cached;
    re_shot shot;
    REImage *camera, *thumb, *preview, *detail;
    // Work now running, as bits of 1 << Work.
    NSUInteger running;
    uint64_t used;
}
@end
@implementation REItem
@end

@interface REExport : NSObject {
  @public
    NSString *path, *to;
    re_develop develop;
    uint32_t longest;
    float quality;
}
@end
@implementation REExport
@end

@interface REStore : NSObject {
  @public
    REEngine *engine;
    re_store_options options;
    NSString *cache;
    dispatch_queue_t workers, exporter;
    dispatch_group_t all;
    // Everything below is read and written while holding `lock`.
    NSLock *lock;
    NSMutableDictionary<NSNumber *, REItem *> *items;
    NSArray<NSNumber *> *thumbs, *previews;
    NSNumber *detail;
    NSMutableArray<NSNumber *> *fill;
    NSMutableOrderedSet<NSNumber *> *changes;
    NSMutableArray<REExport *> *exports;
    BOOL exporting, closed;
    re_exports counts;
    uint32_t busy, filling;
    uint64_t clock;
}
@end
@implementation REStore
@end

// Thumbnails on disk: this header, then LZFSE-packed shared-exponent pixels.
typedef struct {
    char mark[4];
    uint32_t version, width, height;
    re_shot shot;
} CacheHeader;
static const CacheHeader cache_mark = {.mark = {'R', 'T', 'H', 'B'}, .version = 1};

static NSString *cache_path(REStore *s, NSString *path) {
    struct stat st;
    if (!s->cache || stat(path.fileSystemRepresentation, &st) != 0) return nil;
    NSString *key = [NSString stringWithFormat:@"%@|%lld|%ld.%ld|%u", path, st.st_size, st.st_mtimespec.tv_sec, st.st_mtimespec.tv_nsec, thumb_edge];
    uint64_t a = 0xcbf29ce484222325, b = 0x84222325cbf29ce4;
    for (const char *c = key.UTF8String; *c; c++) a = (a ^ (uint8_t)*c) * 0x100000001b3, b = (b + (uint8_t)*c) * 0x9e3779b97f4a7c15;
    return [s->cache stringByAppendingPathComponent:[NSString stringWithFormat:@"%016llx%016llx.thumb", a, b]];
}

static id<MTLTexture> upload(REEngine *e, MTLPixelFormat format, uint32_t width, uint32_t height, const void *pixels) {
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:format width:width height:height mipmapped:YES];
    d.usage = MTLTextureUsageShaderRead | MTLTextureUsageRenderTarget;
    id<MTLTexture> texture = [e->device newTextureWithDescriptor:d];
    [texture replaceRegion:MTLRegionMake2D(0, 0, width, height) mipmapLevel:0 withBytes:pixels bytesPerRow:width * 4];
    id<MTLCommandBuffer> commands = [e->queue commandBuffer];
    id<MTLBlitCommandEncoder> blit = [commands blitCommandEncoder];
    [blit generateMipmapsForTexture:texture];
    [blit endEncoding];
    [commands commit];
    [commands waitUntilCompleted];
    return texture && commands.status == MTLCommandBufferStatusCompleted ? texture : nil;
}

// Three 9-bit numbers with one 5-bit exponent, as MTLPixelFormatRGB9E5Float holds them.
static uint32_t pack(const _Float16 *rgb) {
    float v[3], top = 0;
    for (int i = 0; i < 3; i++) v[i] = fminf(fmaxf((float)rgb[i], 0), 65408), top = fmaxf(top, v[i]);
    if (!(top > 0)) return 0;
    int exponent = MAX(-16, ilogbf(top)) + 16;
    float scale = exp2f((float)(24 - exponent));
    if ((uint32_t)(top * scale + 0.5f) == 512) exponent++, scale /= 2;
    return (uint32_t)(v[0] * scale + 0.5f) | (uint32_t)(v[1] * scale + 0.5f) << 9 | (uint32_t)(v[2] * scale + 0.5f) << 18 | (uint32_t)exponent << 27;
}

static REImage *load_cached(REStore *s, NSString *file) {
    NSData *data = file ? [NSData dataWithContentsOfFile:file] : nil;
    CacheHeader h;
    if (data.length <= sizeof h) return nil;
    memcpy(&h, data.bytes, sizeof h);
    if (memcmp(h.mark, cache_mark.mark, 4) || h.version != cache_mark.version || !h.width || !h.height || h.width > 2 * thumb_edge || h.height > 2 * thumb_edge) return nil;
    NSMutableData *pixels = [NSMutableData dataWithLength:(NSUInteger)h.width * h.height * 4];
    size_t got = compression_decode_buffer(pixels.mutableBytes, pixels.length, (const uint8_t *)data.bytes + sizeof h, data.length - sizeof h, NULL, COMPRESSION_LZFSE);
    if (got != pixels.length) return nil;
    id<MTLTexture> texture = upload(s->engine, MTLPixelFormatRGB9E5Float, h.width, h.height, pixels.bytes);
    return texture ? re_make_image(s->engine, texture, h.shot, NO) : nil;
}

static REImage *make_thumb(REStore *s, NSString *path, NSString *file, BOOL draw, re_status *status) {
    REEngine *e = s->engine;
    CacheHeader h = cache_mark;
    CIImage *image = re_scaled_raw(path.fileSystemRepresentation, thumb_edge, &h.shot, status);
    if (!image) return nil;
    CGRect area = CGRectMake(ceil(image.extent.origin.x), ceil(image.extent.origin.y), floor(image.extent.size.width), floor(image.extent.size.height));
    h.width = (uint32_t)area.size.width;
    h.height = (uint32_t)area.size.height;
    size_t count = (size_t)h.width * h.height;
    NSMutableData *half = [NSMutableData dataWithLength:count * 8], *packed = [NSMutableData dataWithLength:count * 4];
    [e->decoder render:image toBitmap:half.mutableBytes rowBytes:h.width * 8 bounds:area format:kCIFormatRGBAh colorSpace:e->working];
    const _Float16 *from = half.bytes;
    uint32_t *to = packed.mutableBytes;
    bool any = false;
    for (size_t i = 0; i < count; i++) any |= (to[i] = pack(from + i * 4)) != 0;
    if (!any) {
        *status = RE_GPU_ERROR;
        return nil;
    }
    if (file) {
        NSMutableData *out = [NSMutableData dataWithLength:sizeof h + packed.length];
        memcpy(out.mutableBytes, &h, sizeof h);
        size_t size = compression_encode_buffer((uint8_t *)out.mutableBytes + sizeof h, packed.length, packed.bytes, packed.length, NULL, COMPRESSION_LZFSE);
        out.length = sizeof h + size;
        if (size) [out writeToFile:file atomically:YES];
    }
    id<MTLTexture> texture = draw ? upload(e, MTLPixelFormatRGB9E5Float, h.width, h.height, packed.bytes) : nil;
    if (draw && !texture) *status = RE_GPU_ERROR;
    return texture ? re_make_image(e, texture, h.shot, NO) : nil;
}

static REImage *load_camera(REStore *s, NSString *path) {
    NSURL *url = [NSURL fileURLWithPath:path];
    CGImageSourceRef source = CGImageSourceCreateWithURL((__bridge CFURLRef)url, (__bridge CFDictionaryRef)@{(id)kCGImageSourceShouldCache : @NO});
    if (!source) return nil;
    CGImageRef small = CGImageSourceCreateThumbnailAtIndex(source, 0, (__bridge CFDictionaryRef)@{
        (id)kCGImageSourceCreateThumbnailFromImageIfAbsent : @NO,
        (id)kCGImageSourceCreateThumbnailWithTransform : @YES,
        (id)kCGImageSourceThumbnailMaxPixelSize : @(thumb_edge),
    });
    CFRelease(source);
    if (!small) return nil;
    uint32_t width = (uint32_t)CGImageGetWidth(small), height = (uint32_t)CGImageGetHeight(small);
    NSMutableData *pixels = [NSMutableData dataWithLength:(NSUInteger)width * height * 4];
    CGColorSpaceRef srgb = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef to = CGBitmapContextCreate(pixels.mutableBytes, width, height, 8, width * 4, srgb, (CGBitmapInfo)kCGImageAlphaNoneSkipLast);
    CGColorSpaceRelease(srgb);
    if (to) CGContextDrawImage(to, CGRectMake(0, 0, width, height), small);
    CGImageRelease(small);
    if (!to) return nil;
    CGContextRelease(to);
    id<MTLTexture> texture = upload(s->engine, MTLPixelFormatRGBA8Unorm, width, height, pixels.bytes);
    // Its shape stands in for the photo's until that has been read.
    return texture ? re_make_image(s->engine, texture, (re_shot){width, height, 5500, 0}, YES) : nil;
}

// Picks the next piece of work. Called with the lock held.
static REItem *next_work(REStore *s, Work *work, uint32_t *edge) {
    if (s->closed) return nil;
    NSUInteger loading = 1u << WorkPreview;
    // The open photo comes before anything else.
    REItem *open = s->previews.count ? s->items[s->previews[0]] : nil;
    if (open && !open->failed && !open->preview && !(open->running & loading)) {
        *work = WorkPreview;
        *edge = s->options.preview_edge;
        return open;
    }
    REItem *zoomed = s->detail ? s->items[s->detail] : nil;
    if (zoomed && !zoomed->failed && zoomed->preview && !zoomed->detail && !(zoomed->running & 1u << WorkDetail)) {
        *work = WorkDetail;
        *edge = s->options.detail_edge;
        return zoomed;
    }
    NSUInteger thumbing = 1u << WorkThumb | 1u << WorkCache | 1u << WorkCamera;
    for (NSNumber *n in s->thumbs) {
        REItem *item = s->items[n];
        if (item && !item->failed && !item->thumb && !item->camera && !(item->running & thumbing)) {
            *work = WorkCamera;
            return item;
        }
    }
    for (NSNumber *n in s->previews) {
        REItem *item = s->items[n];
        if (item && !item->failed && !item->preview && !(item->running & loading)) {
            *work = WorkPreview;
            *edge = s->options.preview_edge;
            return item;
        }
    }
    for (NSNumber *n in s->thumbs) {
        REItem *item = s->items[n];
        if (item && !item->failed && !item->thumb && !(item->running & thumbing)) {
            *work = WorkThumb;
            return item;
        }
    }
    // One worker at most fills the cache, so something is always free for the screen.
    if (s->filling) return nil;
    while (s->fill.count) {
        REItem *item = s->items[s->fill.lastObject];
        [s->fill removeLastObject];
        if (item && !item->failed && !item->thumb_cached && !(item->running & thumbing)) {
            *work = WorkCache;
            return item;
        }
    }
    return nil;
}

static void pump(REStore *s);

static void run(REStore *s, REItem *item, Work work, uint32_t edge) {
    REImage *made = nil;
    re_status status = RE_OK;
    BOOL cached = NO;
    Work got = work;
    @autoreleasepool {
        if (work == WorkPreview || work == WorkDetail) {
            made = re_load_image(s->engine, item->path.fileSystemRepresentation, edge, &status);
        } else {
            NSString *file = cache_path(s, item->path);
            if (work == WorkCache) {
                cached = file && [NSFileManager.defaultManager fileExistsAtPath:file];
                if (!cached) {
                    (void)make_thumb(s, item->path, file, NO, &status);
                    cached = YES;
                }
            } else {
                made = load_cached(s, file);
                got = WorkThumb;
                if (!made && work == WorkCamera) {
                    made = load_camera(s, item->path);
                    got = WorkCamera;
                    // A photo without a small JPEG goes straight to being decoded.
                    if (!made) made = make_thumb(s, item->path, file, YES, &status), got = WorkThumb;
                } else if (!made) {
                    made = make_thumb(s, item->path, file, YES, &status);
                }
                cached = got == WorkThumb && made;
            }
        }
    }
    [s->lock lock];
    item->running &= ~(1u << work);
    s->busy--;
    if (work == WorkCache) s->filling--;
    BOOL current = s->items[@(item->number)] == item;
    if (cached) item->thumb_cached = YES;
    if (made) {
        if (got == WorkCamera) item->camera = made;
        if (got == WorkThumb) item->thumb = made, item->camera = nil;
        if (got == WorkPreview && [s->previews containsObject:@(item->number)]) item->preview = made;
        if (got == WorkDetail && [s->detail isEqual:@(item->number)]) item->detail = made;
        if (got != WorkCamera) item->shot = made->shot, item->has_shot = YES;
        item->used = ++s->clock;
    } else if (status == RE_UNSUPPORTED_PHOTO || status == RE_FILE_ERROR) {
        item->failed = YES;
    } else if (status != RE_OK) {
        // The GPU can be taken away for a moment; the next request tries again.
        NSLog(@"raw engine: could not load %@", item->path.lastPathComponent);
    }
    BOOL tell = current && (made || item->failed);
    if (tell) [s->changes addObject:@(item->number)];
    // Thumbnails that have been off screen the longest go first.
    if (got == WorkThumb && made) {
        NSMutableArray<REItem *> *kept = [NSMutableArray new];
        for (REItem *i in s->items.objectEnumerator) if (i->thumb) [kept addObject:i];
        if (kept.count > s->options.thumbs) {
            NSSet *shown = [NSSet setWithArray:s->thumbs];
            [kept sortUsingComparator:^(REItem *a, REItem *b) { return a->used < b->used ? NSOrderedAscending : NSOrderedDescending; }];
            NSUInteger extra = kept.count - s->options.thumbs;
            for (REItem *i in kept) {
                if (!extra) break;
                if ([shown containsObject:@(i->number)] || [s->previews containsObject:@(i->number)]) continue;
                i->thumb = nil;
                extra--;
            }
        }
    }
    BOOL lost = status == RE_GPU_ERROR;
    [s->lock unlock];
    if (tell && s->options.changed) s->options.changed(s->options.context);
    if (!lost) pump(s);
}

static void pump(REStore *s) {
    for (;;) {
        Work work = WorkNone;
        uint32_t edge = 0;
        [s->lock lock];
        REItem *item = s->busy < MAX(1, s->options.workers) ? next_work(s, &work, &edge) : nil;
        if (item) {
            item->running |= 1u << work;
            s->busy++;
            if (work == WorkCache) s->filling++;
        }
        [s->lock unlock];
        if (!item) return;
        dispatch_group_async(s->all, s->workers, ^{ run(s, item, work, edge); });
    }
}

// Deletes the thumbnails used longest ago until the cache is within its size.
static void prune(NSString *folder, uint64_t most) {
    NSArray *keys = @[ NSURLContentModificationDateKey, NSURLFileSizeKey ];
    NSArray<NSURL *> *files = [NSFileManager.defaultManager contentsOfDirectoryAtURL:[NSURL fileURLWithPath:folder]
                                                          includingPropertiesForKeys:keys options:0 error:nil];
    uint64_t total = 0;
    NSMutableArray<NSArray *> *found = [NSMutableArray new];
    for (NSURL *url in files) {
        if (![url.pathExtension isEqual:@"thumb"]) continue;
        NSDictionary *v = [url resourceValuesForKeys:keys error:nil];
        uint64_t size = [v[NSURLFileSizeKey] unsignedLongLongValue];
        total += size;
        [found addObject:@[ v[NSURLContentModificationDateKey] ?: NSDate.distantPast, url, @(size) ]];
    }
    if (total <= most) return;
    [found sortUsingComparator:^(NSArray *a, NSArray *b) { return [a[0] compare:b[0]]; }];
    for (NSArray *f in found) {
        if (total <= most) return;
        if ([NSFileManager.defaultManager removeItemAtURL:f[1] error:nil]) total -= [f[2] unsignedLongLongValue];
    }
}

re_store *re_store_create(re_engine *engine, const re_store_options *options) {
    @autoreleasepool {
        REStore *s = [REStore new];
        s->engine = (__bridge REEngine *)engine;
        s->options = *options;
        s->lock = [NSLock new];
        s->items = [NSMutableDictionary new];
        s->thumbs = s->previews = @[];
        s->fill = [NSMutableArray new];
        s->changes = [NSMutableOrderedSet new];
        s->exports = [NSMutableArray new];
        s->all = dispatch_group_create();
        dispatch_queue_attr_t attr = dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_CONCURRENT, QOS_CLASS_USER_INITIATED, 0);
        s->workers = dispatch_queue_create("raw-engine.loading", attr);
        s->exporter = dispatch_queue_create("raw-engine.exports", dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_UTILITY, 0));
        if (options->cache_folder) {
            s->cache = @(options->cache_folder);
            s->options.cache_folder = NULL;
            [NSFileManager.defaultManager createDirectoryAtPath:s->cache withIntermediateDirectories:YES attributes:nil error:nil];
            NSString *cache = s->cache;
            uint64_t most = options->cache_bytes;
            dispatch_group_async(s->all, dispatch_get_global_queue(QOS_CLASS_BACKGROUND, 0), ^{ prune(cache, most); });
        }
        return (re_store *)CFBridgingRetain(s);
    }
}

void re_store_destroy(re_store *store) {
    if (!store) return;
    REStore *s = CFBridgingRelease(store);
    [s->lock lock];
    s->closed = YES;
    s->options.changed = NULL;
    [s->exports removeAllObjects];
    [s->lock unlock];
    dispatch_group_wait(s->all, DISPATCH_TIME_FOREVER);
}

void re_store_clear(re_store *store) {
    REStore *s = (__bridge REStore *)store;
    [s->lock lock];
    [s->items removeAllObjects];
    [s->fill removeAllObjects];
    [s->changes removeAllObjects];
    s->thumbs = s->previews = @[];
    s->detail = nil;
    [s->lock unlock];
}

void re_store_add(re_store *store, uint32_t photo, const char *path) {
    REStore *s = (__bridge REStore *)store;
    REItem *item = [REItem new];
    item->number = photo;
    item->path = [NSFileManager.defaultManager stringWithFileSystemRepresentation:path length:strlen(path)];
    [s->lock lock];
    s->items[@(photo)] = item;
    if (s->options.fill_cache) [s->fill insertObject:@(photo) atIndex:0];
    [s->lock unlock];
}

static NSArray<NSNumber *> *numbers(const uint32_t *photos, size_t count) {
    NSMutableArray *out = [NSMutableArray arrayWithCapacity:count];
    for (size_t i = 0; i < count; i++) [out addObject:@(photos[i])];
    return out;
}

void re_store_want_thumbs(re_store *store, const uint32_t *photos, size_t count) {
    REStore *s = (__bridge REStore *)store;
    [s->lock lock];
    s->thumbs = numbers(photos, count);
    for (NSNumber *n in s->thumbs) {
        REItem *item = s->items[n];
        if (item) item->used = ++s->clock;
    }
    [s->lock unlock];
    pump(s);
}

void re_store_want_previews(re_store *store, const uint32_t *photos, size_t count) {
    REStore *s = (__bridge REStore *)store;
    [s->lock lock];
    NSArray *now = numbers(photos, count);
    for (NSNumber *n in s->previews) {
        REItem *item = s->items[n];
        if (item && ![now containsObject:n]) item->preview = nil;
    }
    s->previews = now;
    [s->lock unlock];
    pump(s);
}

void re_store_want_detail(re_store *store, uint32_t photo, bool on) {
    REStore *s = (__bridge REStore *)store;
    [s->lock lock];
    NSNumber *now = on ? @(photo) : nil;
    if (s->detail && ![s->detail isEqual:now]) {
        REItem *old = s->items[s->detail];
        if (old) old->detail = nil;
    }
    s->detail = now;
    [s->lock unlock];
    pump(s);
}

void re_store_trim(re_store *store) {
    REStore *s = (__bridge REStore *)store;
    [s->lock lock];
    NSSet *shown = [NSSet setWithArray:s->thumbs];
    if (s->previews.count > 1) s->previews = @[ s->previews[0] ];
    for (REItem *item in s->items.objectEnumerator) {
        NSNumber *n = @(item->number);
        if (![shown containsObject:n]) item->thumb = item->camera = nil;
        if (![s->previews containsObject:n]) item->preview = nil;
        item->detail = nil;
    }
    s->detail = nil;
    [s->lock unlock];
}

size_t re_store_take_changes(re_store *store, uint32_t *photos, size_t capacity) {
    REStore *s = (__bridge REStore *)store;
    [s->lock lock];
    size_t count = MIN(capacity, s->changes.count);
    for (size_t i = 0; i < count; i++) photos[i] = s->changes[i].unsignedIntValue;
    [s->changes removeObjectsInRange:NSMakeRange(0, count)];
    [s->lock unlock];
    return count;
}

static REImage *best(REItem *item) { return item ? (item->detail ?: item->preview ?: item->thumb ?: item->camera) : nil; }

re_ready re_store_ready(re_store *store, uint32_t photo) {
    REStore *s = (__bridge REStore *)store;
    [s->lock lock];
    REItem *item = s->items[@(photo)];
    re_ready ready = !item ? RE_READY_NOTHING : item->detail ? RE_READY_DETAIL : item->preview ? RE_READY_PREVIEW
        : item->thumb ? RE_READY_THUMB : item->failed ? RE_READY_FAILED : item->camera ? RE_READY_CAMERA : RE_READY_NOTHING;
    [s->lock unlock];
    return ready;
}

bool re_store_shot(re_store *store, uint32_t photo, re_shot *shot) {
    REStore *s = (__bridge REStore *)store;
    [s->lock lock];
    REItem *item = s->items[@(photo)];
    bool known = item && item->has_shot;
    if (known) *shot = item->shot;
    [s->lock unlock];
    return known;
}

re_status re_store_render(re_store *store, uint32_t photo, const re_develop *develop, const re_frame *frame,
                          void *mtl_command_buffer, void *mtl_texture,
                          re_histogram_ready histogram_ready, void *context) {
    @autoreleasepool {
        REStore *s = (__bridge REStore *)store;
        [s->lock lock];
        REImage *image = best(s->items[@(photo)]);
        [s->lock unlock];
        return re_render_image(image, develop, frame, (__bridge id<MTLCommandBuffer>)mtl_command_buffer,
                               (__bridge id<MTLTexture>)mtl_texture, histogram_ready, context);
    }
}

re_status re_store_render_cells(re_store *store, const re_cell *cells, size_t count, const float background[4],
                                void *mtl_command_buffer, void *mtl_texture) {
    @autoreleasepool {
        REStore *s = (__bridge REStore *)store;
        id<MTLTexture> target = (__bridge id<MTLTexture>)mtl_texture;
        if (!target) return RE_GPU_ERROR;
        id<MTLRenderCommandEncoder> draw = re_begin_pass((__bridge id<MTLCommandBuffer>)mtl_command_buffer, &target, background);
        re_status status = RE_OK;
        for (size_t i = 0; i < count; i++) {
            const re_cell *c = &cells[i];
            [s->lock lock];
            REItem *item = s->items[@(c->photo)];
            REImage *image = item ? (item->thumb ?: item->preview ?: item->camera) : nil;
            [s->lock unlock];
            if (!image) continue;
            CGSize size = re_picture_size(&c->develop, image->shot);
            double scale = MIN(c->width / size.width, c->height / size.height);
            re_frame frame = {.width = (float)round(size.width * scale), .height = (float)round(size.height * scale)};
            frame.x = roundf(c->x + (c->width - frame.width) / 2);
            frame.y = roundf(c->y + (c->height - frame.height) / 2);
            memcpy(frame.background, background, sizeof frame.background);
            double left = MIN(MAX(frame.x, 0), target.width), top = MIN(MAX(frame.y, 0), target.height);
            double right = MIN(MAX(frame.x + frame.width, 0), target.width), bottom = MIN(MAX(frame.y + frame.height, 0), target.height);
            if (right <= left || bottom <= top) continue;
            [draw setScissorRect:(MTLScissorRect){(NSUInteger)left, (NSUInteger)top, (NSUInteger)(right - left), (NSUInteger)(bottom - top)}];
            re_status drawn = re_draw_image(image, &c->develop, &frame, draw, target.pixelFormat);
            if (drawn != RE_OK) status = drawn;
        }
        [draw endEncoding];
        return status;
    }
}

static void run_exports(REStore *s) {
    for (;;) {
        [s->lock lock];
        REExport *next = s->exports.firstObject;
        if (next) [s->exports removeObjectAtIndex:0];
        else s->exporting = NO;
        [s->lock unlock];
        if (!next) return;
        re_status status = re_export_jpeg((__bridge re_engine *)s->engine, next->path.fileSystemRepresentation, &next->develop,
                                          next->to.fileSystemRepresentation, next->longest, next->quality);
        [s->lock lock];
        s->counts.done++;
        if (status != RE_OK) s->counts.failed++;
        void (*changed)(void *) = s->options.changed;
        [s->lock unlock];
        if (changed) changed(s->options.context);
    }
}

void re_store_export(re_store *store, uint32_t photo, const re_develop *develop, const char *to, uint32_t longest, float quality) {
    REStore *s = (__bridge REStore *)store;
    [s->lock lock];
    REItem *item = s->items[@(photo)];
    if (item) {
        REExport *e = [REExport new];
        e->path = item->path;
        e->to = [NSFileManager.defaultManager stringWithFileSystemRepresentation:to length:strlen(to)];
        e->develop = *develop;
        e->longest = longest;
        e->quality = quality;
        if (!s->exporting && !s->exports.count) s->counts = (re_exports){0};
        [s->exports addObject:e];
        s->counts.total++;
        if (!s->exporting) {
            s->exporting = YES;
            dispatch_group_async(s->all, s->exporter, ^{ run_exports(s); });
        }
    }
    [s->lock unlock];
}

re_exports re_store_exports(re_store *store) {
    REStore *s = (__bridge REStore *)store;
    [s->lock lock];
    re_exports counts = s->counts;
    [s->lock unlock];
    return counts;
}

void re_store_cancel_exports(re_store *store) {
    REStore *s = (__bridge REStore *)store;
    [s->lock lock];
    s->counts.total -= (uint32_t)s->exports.count;
    [s->exports removeAllObjects];
    [s->lock unlock];
}
