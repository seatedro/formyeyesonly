// The Apple half of the engine: Core Image decodes, Metal develops, Image I/O writes the JPEG.
#import <CoreImage/CoreImage.h>
#import <Foundation/Foundation.h>
#import <ImageIO/ImageIO.h>
#import <Metal/Metal.h>
#include <stdio.h>
#include <sys/stat.h>

#include "engine_private.h"

_Static_assert(sizeof(re_develop) == 416, "re_develop must match the shader's Develop");
_Static_assert(sizeof(re_frame) == 40, "re_frame must match the shader's Frame");

static const char shader_source[] = {
#embed "develop.metal"
    , 0};

// Half floats in linear Rec. 2020 keep colours outside the screen's range and light above white.
static const MTLPixelFormat scene_format = MTLPixelFormatRGBA16Float;
// Exports go through the GPU in tiles, which bounds their memory and stays under every GPU's texture
// limit (the iPhone simulator's is 8192).
static const NSUInteger tile_edge = 4096;

@implementation REEngine
- (void)dealloc {
    CGColorSpaceRelease(working);
}
@end

@implementation REImage
@end

static id<MTLRenderPipelineState> make_pipeline(REEngine *e, NSString *fragment, MTLPixelFormat format) {
    MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
    d.vertexFunction = [e->library newFunctionWithName:@"corner_vertex"];
    d.fragmentFunction = [e->library newFunctionWithName:fragment];
    d.colorAttachments[0].pixelFormat = format;
    return [e->device newRenderPipelineStateWithDescriptor:d error:nil];
}

re_engine *re_engine_create(void *mtl_device) {
    @autoreleasepool {
        REEngine *e = [REEngine new];
        e->device = (__bridge id<MTLDevice>)mtl_device;
        e->queue = [e->device newCommandQueue];
        NSError *error = nil;
        e->library = [e->device newLibraryWithSource:@(shader_source) options:nil error:&error];
        if (!e->library) {
            NSLog(@"raw_engine: shader: %@", error);
            return NULL;
        }
        e->histogram = [e->device newComputePipelineStateWithFunction:[e->library newFunctionWithName:@"histogram"] error:nil];
        e->exact = make_pipeline(e, @"develop_exact", MTLPixelFormatRGBA8Unorm);
        e->pipelines = [NSMutableDictionary new];
        e->working = CGColorSpaceCreateWithName(kCGColorSpaceExtendedLinearITUR_2020);
        e->decoder = [CIContext contextWithMTLCommandQueue:e->queue options:@{
            kCIContextWorkingColorSpace : (__bridge id)e->working,
            kCIContextWorkingFormat : @(kCIFormatRGBAh),
            kCIContextCacheIntermediates : @NO,
        }];
        if (!e->queue || !e->histogram || !e->exact || !e->decoder) return NULL;
        return (re_engine *)CFBridgingRetain(e);
    }
}

void re_engine_destroy(re_engine *engine) {
    if (engine) CFRelease(engine);
}

// A decode with the camera's white balance and no tone curve, so its output is linear.
static CIRAWFilter *open_raw(NSURL *url) {
    CIRAWFilter *raw = [CIRAWFilter filterWithImageURL:url];
    raw.boostAmount = 0;
    raw.boostShadowAmount = 0;
    raw.gamutMappingEnabled = NO;
    if (raw.localToneMapSupported) raw.localToneMapAmount = 0;
    return raw;
}

// Decodes `area` of `image`, measured from its top left, into the top left of `texture`.
static BOOL decode(REEngine *e, CIImage *image, CGRect area, id<MTLTexture> texture, BOOL mipmaps) {
    CGRect whole = image.extent;
    CGFloat bottom = CGRectGetMaxY(whole) - CGRectGetMaxY(area);
    CIImage *moved = [image imageByApplyingTransform:CGAffineTransformMakeTranslation(-whole.origin.x - area.origin.x, -bottom)];
    id<MTLCommandBuffer> commands = [e->queue commandBuffer];
    CIRenderDestination *to = [[CIRenderDestination alloc] initWithWidth:(NSUInteger)area.size.width
                                                                 height:(NSUInteger)area.size.height
                                                            pixelFormat:texture.pixelFormat
                                                          commandBuffer:commands
                                                     mtlTextureProvider:^{ return texture; }];
    to.colorSpace = e->working;
    to.flipped = YES;
    to.alphaMode = CIRenderDestinationAlphaNone;
    CGRect target = CGRectMake(0, 0, area.size.width, area.size.height);
    if (![e->decoder startTaskToRender:moved fromRect:target toDestination:to atPoint:CGPointZero error:nil]) return NO;
    if (mipmaps) {
        id<MTLBlitCommandEncoder> blit = [commands blitCommandEncoder];
        [blit generateMipmapsForTexture:texture];
        [blit endEncoding];
    }
    [commands commit];
    [commands waitUntilCompleted];
    return commands.status == MTLCommandBufferStatusCompleted;
}

static id<MTLTexture> make_texture(REEngine *e, MTLPixelFormat format, NSUInteger width, NSUInteger height, BOOL mipmaps, MTLStorageMode storage) {
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:format width:width height:height mipmapped:mipmaps];
    d.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite | MTLTextureUsageRenderTarget;
    d.storageMode = storage;
    return [e->device newTextureWithDescriptor:d];
}

// The shot, and how much of its size the decode must have for a long edge of `edge` pixels.
static re_status read_raw(CIRAWFilter *raw, re_shot *shot) {
    CGRect full = raw.outputImage.extent;
    if (!raw || CGRectIsEmpty(full) || CGRectIsInfinite(full)) return RE_UNSUPPORTED_PHOTO;
    *shot = (re_shot){(uint32_t)full.size.width, (uint32_t)full.size.height, raw.neutralTemperature, raw.neutralTint};
    return RE_OK;
}

static NSURL *readable(const char *path) {
    NSURL *url = [NSURL fileURLWithFileSystemRepresentation:path isDirectory:NO relativeToURL:nil];
    return [NSFileManager.defaultManager isReadableFileAtPath:url.path] ? url : nil;
}

re_status re_read_shot(const char *path, re_shot *shot) {
    @autoreleasepool {
        NSURL *url = readable(path);
        return url ? read_raw(open_raw(url), shot) : RE_FILE_ERROR;
    }
}

CIImage *re_scaled_raw(const char *path, uint32_t edge, re_shot *shot, re_status *status) {
    NSURL *url = readable(path);
    *status = RE_FILE_ERROR;
    if (!url) return nil;
    CIRAWFilter *raw = open_raw(url);
    *status = read_raw(raw, shot);
    if (*status != RE_OK) return nil;
    raw.scaleFactor = (float)MIN(1.0, (double)edge / MAX(shot->width, shot->height));
    return raw.outputImage;
}

REImage *re_make_image(REEngine *e, id<MTLTexture> texture, re_shot shot, BOOL camera) {
    REImage *image = [REImage new];
    image->engine = e;
    image->texture = texture;
    image->shot = shot;
    image->camera = camera;
    return image;
}

// Metal's largest texture, less a little for rounding.
#if TARGET_OS_SIMULATOR
static const uint32_t largest_edge = 8192 - 16;
#else
static const uint32_t largest_edge = 16384 - 16;
#endif

REImage *re_load_image(REEngine *e, const char *path, uint32_t edge, re_status *status) {
    re_shot shot;
    edge = MIN(edge, largest_edge);
    CIImage *image = re_scaled_raw(path, edge, &shot, status);
    if (!image) return nil;
    CGRect area = CGRectMake(0, 0, floor(image.extent.size.width), floor(image.extent.size.height));
    id<MTLTexture> texture = make_texture(e, scene_format, (NSUInteger)area.size.width, (NSUInteger)area.size.height, YES, MTLStorageModePrivate);
    if (!texture || !decode(e, image, area, texture, YES)) {
        *status = RE_GPU_ERROR;
        return nil;
    }
    return re_make_image(e, texture, shot, NO);
}

re_status re_image_open(re_engine *engine, const char *path, uint32_t edge, re_image **out) {
    @autoreleasepool {
        re_status status;
        REImage *image = re_load_image((__bridge REEngine *)engine, path, edge, &status);
        *out = image ? (re_image *)CFBridgingRetain(image) : NULL;
        return status;
    }
}

void re_image_close(re_image *image) {
    if (image) CFRelease(image);
}

re_shot re_image_shot(const re_image *image) {
    return ((__bridge REImage *)image)->shot;
}

// The shader writes encoded values, which an sRGB format would encode a second time.
static id<MTLTexture> without_encoding(id<MTLTexture> target) {
    if (target.pixelFormat == MTLPixelFormatBGRA8Unorm_sRGB) return [target newTextureViewWithPixelFormat:MTLPixelFormatBGRA8Unorm];
    if (target.pixelFormat == MTLPixelFormatRGBA8Unorm_sRGB) return [target newTextureViewWithPixelFormat:MTLPixelFormatRGBA8Unorm];
    return target;
}

static id<MTLRenderPipelineState> pipeline_for(REEngine *e, BOOL camera, MTLPixelFormat format) {
    NSNumber *key = @(format * 2 + (camera ? 1 : 0));
    @synchronized(e->pipelines) {
        id<MTLRenderPipelineState> found = e->pipelines[key];
        if (!found) {
            found = make_pipeline(e, camera ? @"camera_fragment" : @"develop_fragment", format);
            if (found) e->pipelines[key] = found;
        }
        return found;
    }
}

id<MTLRenderCommandEncoder> re_begin_pass(id<MTLCommandBuffer> commands, id<MTLTexture> *target, const float background[4]) {
    *target = without_encoding(*target);
    MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor new];
    pass.colorAttachments[0].texture = *target;
    pass.colorAttachments[0].loadAction = MTLLoadActionClear;
    pass.colorAttachments[0].storeAction = MTLStoreActionStore;
    pass.colorAttachments[0].clearColor = MTLClearColorMake(background[0], background[1], background[2], background[3]);
    return [commands renderCommandEncoderWithDescriptor:pass];
}

re_status re_draw_image(REImage *image, const re_develop *develop, const re_frame *frame,
                        id<MTLRenderCommandEncoder> draw, MTLPixelFormat format) {
    id<MTLRenderPipelineState> pipeline = pipeline_for(image->engine, image->camera, format);
    if (!pipeline) return RE_GPU_ERROR;
    [draw setRenderPipelineState:pipeline];
    [draw setFragmentTexture:image->texture atIndex:0];
    [draw setFragmentBytes:develop length:sizeof *develop atIndex:0];
    [draw setFragmentBytes:frame length:sizeof *frame atIndex:1];
    [draw drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
    return RE_OK;
}

re_status re_render_image(REImage *image, const re_develop *develop, const re_frame *frame,
                          id<MTLCommandBuffer> commands, id<MTLTexture> target,
                          re_histogram_ready histogram_ready, void *context) {
    if (!commands || !target) return RE_GPU_ERROR;
    id<MTLRenderCommandEncoder> draw = re_begin_pass(commands, &target, frame->background);
    re_status status = image ? re_draw_image(image, develop, frame, draw, target.pixelFormat) : RE_OK;
    [draw endEncoding];
    if (status != RE_OK || !histogram_ready || !image || image->camera) return status;

    REEngine *e = image->engine;
    id<MTLBuffer> bins = [e->device newBufferWithLength:sizeof(re_histogram) options:MTLResourceStorageModeShared];
    NSUInteger row = e->histogram.threadExecutionWidth;
    id<MTLComputeCommandEncoder> count = [commands computeCommandEncoder];
    [count setComputePipelineState:e->histogram];
    [count setTexture:image->texture atIndex:0];
    [count setBytes:develop length:sizeof *develop atIndex:0];
    [count setBuffer:bins offset:0 atIndex:1];
    [count dispatchThreads:MTLSizeMake(480, 320, 1)
        threadsPerThreadgroup:MTLSizeMake(row, e->histogram.maxTotalThreadsPerThreadgroup / row, 1)];
    [count endEncoding];
    [commands addCompletedHandler:^(id<MTLCommandBuffer> _) {
        histogram_ready(context, bins.contents);
    }];
    return RE_OK;
}

re_status re_image_render(re_image *image, const re_develop *develop, const re_frame *frame,
                          void *mtl_command_buffer, void *mtl_texture,
                          re_histogram_ready histogram_ready, void *context) {
    @autoreleasepool {
        return re_render_image((__bridge REImage *)image, develop, frame, (__bridge id<MTLCommandBuffer>)mtl_command_buffer,
                               (__bridge id<MTLTexture>)mtl_texture, histogram_ready, context);
    }
}

static NSDictionary *jpeg_properties(NSURL *source, float quality) {
    NSMutableDictionary *out = [@{(id)kCGImageDestinationLossyCompressionQuality : @(MIN(1, MAX(0, quality)))} mutableCopy];
    CGImageSourceRef from = CGImageSourceCreateWithURL((__bridge CFURLRef)source, NULL);
    if (!from) return out;
    NSDictionary *all = CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(from, 0, NULL));
    CFRelease(from);
    for (NSString *key in @[ (id)kCGImagePropertyExifDictionary, (id)kCGImagePropertyGPSDictionary ]) {
        if (all[key]) out[key] = all[key];
    }
    // The pixels are written upright.
    NSMutableDictionary *tiff = [all[(id)kCGImagePropertyTIFFDictionary] mutableCopy] ?: [NSMutableDictionary new];
    tiff[(id)kCGImagePropertyTIFFOrientation] = @1;
    out[(id)kCGImagePropertyTIFFDictionary] = tiff;
    out[(id)kCGImagePropertyOrientation] = @1;
    return out;
}

CGSize re_picture_size(const re_develop *d, re_shot shot) {
    return CGSizeMake(MAX(1, hypot(d->place[0] * shot.width, d->place[4] * shot.height)),
                      MAX(1, hypot(d->place[1] * shot.width, d->place[5] * shot.height)));
}

static double whole(double x) { return fabs(x - round(x)) < 0.002 ? round(x) : x; }

// The part of `image` the picture shows, laid out as the picture: `width` by `height` from the origin.
static CIImage *place(CIImage *image, const re_develop *d, double width, double height) {
    double w = image.extent.size.width, h = image.extent.size.height;
    double a = whole(d->place[0] * w / width), c = whole(d->place[1] * w / height), x = d->place[2] * w;
    double b = whole(d->place[4] * h / width), e = whole(d->place[5] * h / height), y = d->place[6] * h;
    // Without tilt or resizing every pixel is copied, not blended with its neighbours.
    BOOL exact = a == round(a) && b == round(b) && c == round(c) && e == round(e);
    if (exact) x = round(x), y = round(y);
    // Both sides measure from the top left; Core Image measures from the bottom left.
    CGAffineTransform to_photo = CGAffineTransformMake(a, -b, -c, e, c * height + x, h - e * height - y);
    CIImage *moved = [[image imageByApplyingTransform:CGAffineTransformMakeTranslation(-image.extent.origin.x, -image.extent.origin.y)]
        imageByClampingToExtent];
    CGAffineTransform to_picture = CGAffineTransformInvert(to_photo);
    moved = exact ? [[moved imageBySamplingNearest] imageByApplyingTransform:to_picture]
                  : [moved imageByApplyingTransform:to_picture highQualityDownsample:YES];
    return [moved imageByCroppingToRect:CGRectMake(0, 0, width, height)];
}

re_status re_export_jpeg(re_engine *engine, const char *path, const re_develop *develop,
                         const char *to_path, uint32_t longest, float quality) {
    @autoreleasepool {
        REEngine *e = (__bridge REEngine *)engine;
        NSURL *url = [NSURL fileURLWithFileSystemRepresentation:to_path isDirectory:NO relativeToURL:nil];
        if (![@[ @"jpg", @"jpeg" ] containsObject:url.pathExtension.lowercaseString]) return RE_BAD_DESTINATION;
        struct stat there;
        if (lstat(to_path, &there) == 0) return RE_BAD_DESTINATION;

        NSURL *source = readable(path);
        if (!source) return RE_FILE_ERROR;
        CIRAWFilter *raw = open_raw(source);
        re_shot shot;
        re_status status = read_raw(raw, &shot);
        if (status != RE_OK) return status;
        CGSize size = re_picture_size(develop, shot);
        double scale = longest ? MIN(1, longest / MAX(size.width, size.height)) : 1;
        NSUInteger width = MAX(1, (NSUInteger)round(size.width * scale)), height = MAX(1, (NSUInteger)round(size.height * scale));
        if (scale < 1) raw.scaleFactor = (float)scale;
        CIImage *image = raw.outputImage;
        if (!image) return RE_FILE_ERROR;
        image = place(image, develop, width, height);

        NSUInteger stride = width * 4;
        NSMutableData *pixels = [NSMutableData dataWithLength:stride * height];
        NSUInteger columns = MIN(width, tile_edge), rows = MIN(height, tile_edge);
        id<MTLTexture> scene = make_texture(e, scene_format, columns, rows, NO, MTLStorageModePrivate);
        id<MTLTexture> done = make_texture(e, MTLPixelFormatRGBA8Unorm, columns, rows, NO, MTLStorageModeShared);
        if (!pixels || !scene || !done) return RE_GPU_ERROR;
        NSUInteger across = (width + columns - 1) / columns, down = (height + rows - 1) / rows;
        for (NSUInteger tile = 0; tile < across * down; tile++) {
            @autoreleasepool {
                NSUInteger left = tile % across * columns, top = tile / across * rows;
                NSUInteger wide = MIN(columns, width - left), high = MIN(rows, height - top);
                if (!decode(e, image, CGRectMake(left, top, wide, high), scene, NO)) return RE_GPU_ERROR;
                id<MTLCommandBuffer> commands = [e->queue commandBuffer];
                MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor new];
                pass.colorAttachments[0].texture = done;
                pass.colorAttachments[0].loadAction = MTLLoadActionDontCare;
                pass.colorAttachments[0].storeAction = MTLStoreActionStore;
                id<MTLRenderCommandEncoder> draw = [commands renderCommandEncoderWithDescriptor:pass];
                [draw setRenderPipelineState:e->exact];
                [draw setFragmentTexture:scene atIndex:0];
                [draw setFragmentBytes:develop length:sizeof *develop atIndex:0];
                [draw drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
                [draw endEncoding];
                [commands commit];
                [commands waitUntilCompleted];
                if (commands.status != MTLCommandBufferStatusCompleted) return RE_GPU_ERROR;
                [done getBytes:(uint8_t *)pixels.mutableBytes + top * stride + left * 4 bytesPerRow:stride
                    fromRegion:MTLRegionMake2D(0, 0, wide, high) mipmapLevel:0];
            }
        }

        CGColorSpaceRef srgb = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
        CGDataProviderRef provider = CGDataProviderCreateWithCFData((__bridge CFDataRef)pixels);
        CGImageRef bitmap = CGImageCreate(width, height, 8, 32, stride, srgb, (CGBitmapInfo)kCGImageAlphaNoneSkipLast,
                                          provider, NULL, false, kCGRenderingIntentDefault);
        CGDataProviderRelease(provider);
        CGColorSpaceRelease(srgb);
        // Written beside the destination first, so a failed export never leaves half a file there.
        NSString *name = [NSString stringWithFormat:@".%@.%@.part", url.lastPathComponent, NSUUID.UUID.UUIDString];
        NSURL *part = [url.URLByDeletingLastPathComponent URLByAppendingPathComponent:name];
        CGImageDestinationRef to = CGImageDestinationCreateWithURL((__bridge CFURLRef)part, CFSTR("public.jpeg"), 1, NULL);
        BOOL wrote = NO;
        if (to) {
            CGImageDestinationAddImage(to, bitmap, (__bridge CFDictionaryRef)jpeg_properties(source, quality));
            wrote = CGImageDestinationFinalize(to);
            CFRelease(to);
        }
        CGImageRelease(bitmap);
        if (wrote) wrote = renamex_np(part.fileSystemRepresentation, to_path, RENAME_EXCL) == 0;
        if (!wrote) unlink(part.fileSystemRepresentation);
        return wrote ? RE_OK : RE_FILE_ERROR;
    }
}
