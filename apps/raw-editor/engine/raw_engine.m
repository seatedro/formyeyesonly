// The Apple half of the engine: Core Image decodes, Metal develops, Image I/O writes the JPEG. The
// numbers it feeds the GPU, and the sidecars, come from the Blood library in core/.
#import <CoreImage/CoreImage.h>
#import <Foundation/Foundation.h>
#import <ImageIO/ImageIO.h>
#import <Metal/Metal.h>
#include <sys/stat.h>

#include "raw_engine.h"
#include "rawcore.h"

_Static_assert(sizeof(re_edits) == sizeof(rawcore_Edits), "re_edits must match rawcore_Edits");

static const char shader_source[] = {
#embed "develop.metal"
    , 0};

// Half floats in linear Rec. 2020 keep colours outside the screen's range and light above white.
static const MTLPixelFormat scene_format = MTLPixelFormatRGBA16Float;
// Exports go through the GPU in tiles, which bounds their memory and stays under every GPU's texture
// limit (the iPhone simulator's is 8192).
static const NSUInteger tile_edge = 4096;

@interface REEngine : NSObject {
  @public
    id<MTLDevice> device;
    id<MTLCommandQueue> queue;
    id<MTLLibrary> library;
    id<MTLComputePipelineState> histogram;
    id<MTLRenderPipelineState> exact;
    NSMutableDictionary<NSNumber *, id<MTLRenderPipelineState>> *fitted;
    CIContext *decoder;
    CGColorSpaceRef working;
}
@end

@implementation REEngine
- (void)dealloc {
    CGColorSpaceRelease(working);
}
@end

@interface REPhoto : NSObject {
  @public
    REEngine *engine;
    NSURL *url;
    id<MTLTexture> preview;
    re_photo_info info;
}
@end

@implementation REPhoto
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
        e->fitted = [NSMutableDictionary new];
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

re_status re_photo_open(re_engine *engine, const char *path, uint32_t preview_edge, re_photo **out) {
    @autoreleasepool {
        *out = NULL;
        REEngine *e = (__bridge REEngine *)engine;
        NSURL *url = [NSURL fileURLWithPath:@(path)];
        if (![NSFileManager.defaultManager isReadableFileAtPath:url.path]) return RE_FILE_ERROR;
        CIRAWFilter *raw = open_raw(url);
        CGRect full = raw.outputImage.extent;
        if (!raw || CGRectIsEmpty(full) || CGRectIsInfinite(full)) return RE_UNSUPPORTED_PHOTO;
        REPhoto *photo = [REPhoto new];
        photo->engine = e;
        photo->url = url;
        photo->info.width = (uint32_t)full.size.width;
        photo->info.height = (uint32_t)full.size.height;
        photo->info.shot_temperature = raw.neutralTemperature;
        photo->info.shot_tint = raw.neutralTint;
        raw.scaleFactor = (float)MIN(1.0, preview_edge / MAX(full.size.width, full.size.height));
        CIImage *image = raw.outputImage;
        CGSize size = image.extent.size;
        size = CGSizeMake(floor(size.width), floor(size.height));
        photo->info.preview_width = (uint32_t)size.width;
        photo->info.preview_height = (uint32_t)size.height;
        photo->preview = make_texture(e, scene_format, (NSUInteger)size.width, (NSUInteger)size.height, YES, MTLStorageModePrivate);
        if (!photo->preview) return RE_GPU_ERROR;
        CGRect area = CGRectMake(0, 0, size.width, size.height);
        if (!decode(e, image, area, photo->preview, YES)) return RE_GPU_ERROR;
        *out = (re_photo *)CFBridgingRetain(photo);
        return RE_OK;
    }
}

void re_photo_close(re_photo *photo) {
    if (photo) CFRelease(photo);
}

re_photo_info re_photo_get_info(const re_photo *photo) {
    return ((__bridge REPhoto *)photo)->info;
}

static rawcore_Develop solve(REPhoto *photo, const re_edits *edits, re_output output) {
    rawcore_Edits e;
    memcpy(&e, edits, sizeof e);
    rawcore_Develop develop;
    rawcore_solve(&e, photo->info.shot_temperature, photo->info.shot_tint, (uint32_t)output, &develop);
    return develop;
}

// The shader writes encoded values, which an sRGB format would encode a second time.
static id<MTLTexture> without_encoding(id<MTLTexture> target) {
    if (target.pixelFormat == MTLPixelFormatBGRA8Unorm_sRGB) return [target newTextureViewWithPixelFormat:MTLPixelFormatBGRA8Unorm];
    if (target.pixelFormat == MTLPixelFormatRGBA8Unorm_sRGB) return [target newTextureViewWithPixelFormat:MTLPixelFormatRGBA8Unorm];
    return target;
}

re_status re_photo_render(re_photo *handle, const re_edits *edits, re_output output,
                          void *mtl_command_buffer, void *mtl_texture,
                          re_histogram_ready histogram_ready, void *context) {
    @autoreleasepool {
        REPhoto *photo = (__bridge REPhoto *)handle;
        REEngine *e = photo->engine;
        id<MTLCommandBuffer> commands = (__bridge id<MTLCommandBuffer>)mtl_command_buffer;
        id<MTLTexture> target = without_encoding((__bridge id<MTLTexture>)mtl_texture);
        if (!target) return RE_GPU_ERROR;
        rawcore_Develop develop = solve(photo, edits, output);

        id<MTLRenderPipelineState> pipeline;
        @synchronized(e->fitted) {
            pipeline = e->fitted[@(target.pixelFormat)];
            if (!pipeline) {
                pipeline = make_pipeline(e, @"develop_fragment", target.pixelFormat);
                if (!pipeline) return RE_GPU_ERROR;
                e->fitted[@(target.pixelFormat)] = pipeline;
            }
        }

        MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor new];
        pass.colorAttachments[0].texture = target;
        pass.colorAttachments[0].loadAction = MTLLoadActionClear;
        pass.colorAttachments[0].storeAction = MTLStoreActionStore;
        pass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 1);
        double scale = MIN((double)target.width / photo->preview.width, (double)target.height / photo->preview.height);
        double width = photo->preview.width * scale, height = photo->preview.height * scale;
        id<MTLRenderCommandEncoder> draw = [commands renderCommandEncoderWithDescriptor:pass];
        [draw setViewport:(MTLViewport){(target.width - width) / 2, (target.height - height) / 2, width, height, 0, 1}];
        [draw setRenderPipelineState:pipeline];
        [draw setFragmentTexture:photo->preview atIndex:0];
        [draw setFragmentBytes:&develop length:sizeof develop atIndex:0];
        [draw drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
        [draw endEncoding];

        if (histogram_ready) {
            id<MTLBuffer> bins = [e->device newBufferWithLength:sizeof(re_histogram) options:MTLResourceStorageModeShared];
            uint32_t level = photo->preview.mipmapLevelCount > 1 ? 1 : 0;
            MTLSize grid = MTLSizeMake(MAX(1, photo->preview.width >> level), MAX(1, photo->preview.height >> level), 1);
            NSUInteger row = e->histogram.threadExecutionWidth;
            id<MTLComputeCommandEncoder> count = [commands computeCommandEncoder];
            [count setComputePipelineState:e->histogram];
            [count setTexture:photo->preview atIndex:0];
            [count setBytes:&develop length:sizeof develop atIndex:0];
            [count setBuffer:bins offset:0 atIndex:1];
            [count setBytes:&level length:sizeof level atIndex:2];
            [count dispatchThreads:grid
                threadsPerThreadgroup:MTLSizeMake(row, e->histogram.maxTotalThreadsPerThreadgroup / row, 1)];
            [count endEncoding];
            [commands addCompletedHandler:^(id<MTLCommandBuffer> _) {
                histogram_ready(context, bins.contents);
            }];
        }
        return RE_OK;
    }
}

static BOOL same_file(const char *a, const char *b) {
    struct stat x, y;
    return stat(a, &x) == 0 && stat(b, &y) == 0 && x.st_dev == y.st_dev && x.st_ino == y.st_ino;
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

re_status re_photo_export_jpeg(re_photo *handle, const re_edits *edits, const char *path, float quality) {
    @autoreleasepool {
        REPhoto *photo = (__bridge REPhoto *)handle;
        REEngine *e = photo->engine;
        NSURL *url = [NSURL fileURLWithPath:@(path)];
        NSString *extension = url.pathExtension.lowercaseString;
        if (![@[ @"jpg", @"jpeg" ] containsObject:extension]) return RE_BAD_DESTINATION;
        if (same_file(path, photo->url.fileSystemRepresentation)) return RE_BAD_DESTINATION;

        rawcore_Develop develop = solve(photo, edits, RE_OUTPUT_SRGB);
        CIImage *image = open_raw(photo->url).outputImage;
        NSUInteger width = photo->info.width, height = photo->info.height, stride = width * 4;
        if (!image) return RE_FILE_ERROR;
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
                [draw setFragmentBytes:&develop length:sizeof develop atIndex:0];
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
            CGImageDestinationAddImage(to, bitmap, (__bridge CFDictionaryRef)jpeg_properties(photo->url, quality));
            wrote = CGImageDestinationFinalize(to);
            CFRelease(to);
        }
        CGImageRelease(bitmap);
        if (wrote) wrote = rename(part.fileSystemRepresentation, url.fileSystemRepresentation) == 0;
        if (!wrote) unlink(part.fileSystemRepresentation);
        return wrote ? RE_OK : RE_FILE_ERROR;
    }
}

uint32_t re_sidecar_path(const char *photo_path, char *out, uint32_t capacity) {
    if (capacity == 0) return 0;
    uint64_t length = rawcore_sidecar_path((const uint8_t *)photo_path, strlen(photo_path), (uint8_t *)out, capacity);
    if (length >= capacity) {
        out[0] = 0;
        return 0;
    }
    out[length] = 0;
    return (uint32_t)length;
}

re_status re_sidecar_load(const char *path, re_edits *edits) {
    rawcore_Edits loaded = {0};
    int32_t status = rawcore_sidecar_load((const uint8_t *)path, strlen(path), &loaded);
    if (blood_last_trap_code() != 0) return RE_FILE_ERROR;
    if (status == 0) memcpy(edits, &loaded, sizeof loaded);
    return (re_status)status;
}

re_status re_sidecar_save(const char *path, const re_edits *edits) {
    rawcore_Edits e;
    memcpy(&e, edits, sizeof e);
    int32_t status = rawcore_sidecar_save((const uint8_t *)path, strlen(path), &e);
    if (blood_last_trap_code() != 0) return RE_FILE_ERROR;
    return (re_status)status;
}
