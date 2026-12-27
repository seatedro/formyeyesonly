#import <CommonCrypto/CommonDigest.h>
#import <ImageIO/ImageIO.h>
#import <Metal/Metal.h>
#import <XCTest/XCTest.h>
#include "raw_engine.h"
#include "rawcore.h"

@interface EngineTests : XCTestCase
@end

@implementation EngineTests {
    id<MTLDevice> device;
    re_engine *engine;
    NSURL *folder;
}

- (void)setUp {
    self.continueAfterFailure = NO;
    device = MTLCreateSystemDefaultDevice();
    engine = re_engine_create((__bridge void *)device);
    XCTAssert(engine != NULL);
    folder = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString]];
    [NSFileManager.defaultManager createDirectoryAtURL:folder withIntermediateDirectories:YES attributes:nil error:nil];
}

- (void)tearDown {
    re_engine_destroy(engine);
    [NSFileManager.defaultManager removeItemAtURL:folder error:nil];
}

static NSArray<NSURL *> *samples(void) {
    NSArray *all = [NSFileManager.defaultManager contentsOfDirectoryAtURL:[NSURL fileURLWithPath:@SAMPLES]
                                               includingPropertiesForKeys:nil options:NSDirectoryEnumerationSkipsHiddenFiles error:nil];
    return [all filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"NOT pathExtension IN {'part', 'json', 'jpg'}"]];
}

static void keep_histogram(void *context, const re_histogram *histogram);

static NSData *digest(NSURL *url) {
    NSData *bytes = [NSData dataWithContentsOfURL:url options:NSDataReadingMappedIfSafe error:nil];
    NSMutableData *out = [NSMutableData dataWithLength:CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(bytes.bytes, (CC_LONG)bytes.length, out.mutableBytes);
    return out;
}

- (NSURL *)copySample {
    XCTSkipIf(samples().count == 0, @"run scripts/fetch-samples.sh first");
    NSURL *from = samples().firstObject;
    NSURL *to = [folder URLByAppendingPathComponent:from.lastPathComponent];
    XCTAssert([NSFileManager.defaultManager copyItemAtURL:from toURL:to error:nil]);
    return to;
}

- (void)testEverySampleOpens {
    XCTSkipIf(samples().count == 0, @"run scripts/fetch-samples.sh first");
    for (NSURL *url in samples()) {
        re_photo *photo;
        XCTAssertEqual(re_photo_open(engine, url.fileSystemRepresentation, 1024, &photo), RE_OK, @"%@", url.lastPathComponent);
        re_photo_info info = re_photo_get_info(photo);
        XCTAssertGreaterThan(info.width * info.height, 15000000u);
        XCTAssertLessThanOrEqual(MAX(info.preview_width, info.preview_height), 1025u);
        re_photo_close(photo);
    }
}

// Renders into a texture as a host UI would own it, and copies the pixels out.
- (NSData *)render:(re_photo *)photo edits:(re_edits)edits format:(MTLPixelFormat)format histogram:(re_histogram *)histogram {
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:format width:300 height:200 mipmapped:NO];
    d.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
    d.storageMode = MTLStorageModePrivate;
    id<MTLTexture> target = [device newTextureWithDescriptor:d];
    id<MTLBuffer> copy = [device newBufferWithLength:300 * 200 * 4 options:MTLResourceStorageModeShared];
    id<MTLCommandBuffer> commands = [[device newCommandQueue] commandBuffer];
    XCTAssertEqual(re_photo_render(photo, &edits, RE_OUTPUT_SRGB, (__bridge void *)commands, (__bridge void *)target,
                                   histogram ? keep_histogram : NULL, histogram), RE_OK);
    id<MTLBlitCommandEncoder> blit = [commands blitCommandEncoder];
    [blit copyFromTexture:target sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0) sourceSize:MTLSizeMake(300, 200, 1)
                 toBuffer:copy destinationOffset:0 destinationBytesPerRow:1200 destinationBytesPerImage:240000];
    [blit endEncoding];
    [commands commit];
    [commands waitUntilCompleted];
    XCTAssertEqual(commands.status, MTLCommandBufferStatusCompleted);
    return [NSData dataWithBytes:copy.contents length:copy.length];
}

static void keep_histogram(void *context, const re_histogram *histogram) { *(re_histogram *)context = *histogram; }

static double mean(const uint32_t bins[256]) {
    double sum = 0, n = 0;
    for (int i = 0; i < 256; i++) sum += (double)i * bins[i], n += bins[i];
    return sum / n;
}

- (void)testRenderAndHistogram {
    re_photo *photo;
    XCTAssertEqual(re_photo_open(engine, [self copySample].fileSystemRepresentation, 1024, &photo), RE_OK);
    re_photo_info info = re_photo_get_info(photo);
    re_histogram plain, bright;
    NSData *pixels = [self render:photo edits:(re_edits){0} format:MTLPixelFormatBGRA8Unorm histogram:&plain];
    XCTAssertNotEqualObjects(pixels, [self render:photo edits:(re_edits){.exposure = 1} format:MTLPixelFormatBGRA8Unorm histogram:&bright]);
    XCTAssertEqualObjects(pixels, [self render:photo edits:(re_edits){0} format:MTLPixelFormatBGRA8Unorm_sRGB histogram:NULL]);
    uint32_t total = 0;
    for (int i = 0; i < 256; i++) total += plain.luma[i];
    XCTAssertEqual(total, (info.preview_width / 2) * (info.preview_height / 2));
    XCTAssertGreaterThan(mean(bright.luma), mean(plain.luma) + 10);
    re_photo_close(photo);
}

- (void)testShaderMatchesBlood {
    NSString *path = [@SAMPLES stringByAppendingPathComponent:@"../engine/develop.metal"];
    NSString *source = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil];
    XCTAssertNotNil(source);
    source = [source stringByAppendingString:@"kernel void probe(device packed_float3 *v [[buffer(0)]], constant Develop &d [[buffer(1)]],"
                                              " uint i [[thread_position_in_grid]]) { v[i] = develop(d, float3(v[i])); }"];
    NSError *error;
    id<MTLLibrary> library = [device newLibraryWithSource:source options:nil error:&error];
    XCTAssertNotNil(library, @"%@", error);
    id<MTLComputePipelineState> probe = [device newComputePipelineStateWithFunction:[library newFunctionWithName:@"probe"] error:nil];
    id<MTLCommandQueue> queue = [device newCommandQueue];
    const rawcore_Edits cases[] = {
        {0},
        {.exposure = 2, .contrast = 60, .highlights = -100, .shadows = 100, .saturation = 40},
        {.exposure = -3, .contrast = -80, .highlights = 100, .shadows = -100, .saturation = -70},
        {.exposure = 0.5f, .temperature = 7800, .tint = 30, .custom_white_balance = 1},
        {.exposure = -1, .temperature = 3000, .tint = -60, .custom_white_balance = 1, .saturation = 100},
    };
    enum { count = 4096 };
    float worst = 0;
    for (size_t c = 0; c < sizeof cases / sizeof *cases; c++) {
        for (uint32_t output = 0; output < 2; output++) {
            rawcore_Develop develop;
            rawcore_solve(&cases[c], 5200, 5, output, &develop);
            id<MTLBuffer> pixels = [device newBufferWithLength:count * 12 options:MTLResourceStorageModeShared];
            float *gpu = pixels.contents;
            static float cpu[count * 3];
            srand48(7);
            // Brightness from far below black to 32 times white, with some out-of-range colours.
            for (int i = 0; i < count; i++) {
                float level = exp2f((float)drand48() * 17 - 12);
                for (int k = 0; k < 3; k++) cpu[i * 3 + k] = gpu[i * 3 + k] = level * ((float)drand48() * 1.1f - 0.1f);
                rawcore_develop_pixel(&develop, &cpu[i * 3], 3);
            }
            id<MTLCommandBuffer> commands = [queue commandBuffer];
            id<MTLComputeCommandEncoder> run = [commands computeCommandEncoder];
            [run setComputePipelineState:probe];
            [run setBuffer:pixels offset:0 atIndex:0];
            [run setBytes:&develop length:sizeof develop atIndex:1];
            [run dispatchThreads:MTLSizeMake(count, 1, 1) threadsPerThreadgroup:MTLSizeMake(32, 1, 1)];
            [run endEncoding];
            [commands commit];
            [commands waitUntilCompleted];
            XCTAssertEqual(commands.status, MTLCommandBufferStatusCompleted);
            for (int i = 0; i < count * 3; i++) {
                XCTAssert(isfinite(gpu[i]) && isfinite(cpu[i]));
                worst = fmaxf(worst, fabsf(gpu[i] - cpu[i]));
            }
        }
    }
    printf("largest GPU/Blood difference: %.6f\n", worst);
    XCTAssertLessThan(worst, 0.5f / 255);
}

- (void)testExportAndSidecarLeaveThePhotoAlone {
    NSURL *raw = [self copySample];
    NSData *before = digest(raw);
    NSDate *changed = [NSFileManager.defaultManager attributesOfItemAtPath:raw.path error:nil].fileModificationDate;
    re_photo *photo;
    XCTAssertEqual(re_photo_open(engine, raw.fileSystemRepresentation, 1024, &photo), RE_OK);
    re_photo_info info = re_photo_get_info(photo);
    re_edits edits = {.exposure = 1, .highlights = -50, .temperature = 6000, .tint = 4, .custom_white_balance = 1};

    char sidecar[1024];
    XCTAssertGreaterThan(re_sidecar_path(raw.fileSystemRepresentation, sidecar, sizeof sidecar), 0u);
    re_edits loaded;
    XCTAssertEqual(re_sidecar_load(sidecar, &loaded), RE_SIDECAR_MISSING);
    XCTAssertEqual(re_sidecar_save(sidecar, &edits), RE_OK);
    XCTAssertEqual(re_sidecar_load(sidecar, &loaded), RE_OK);
    XCTAssertEqual(memcmp(&edits, &loaded, sizeof edits), 0);
    XCTAssertEqual(re_sidecar_save(raw.fileSystemRepresentation, &edits), RE_NOT_A_SIDECAR);

    NSURL *jpeg = [folder URLByAppendingPathComponent:@"out.jpg"];
    XCTAssertEqual(re_photo_export_jpeg(photo, &edits, jpeg.fileSystemRepresentation, 0.9f), RE_OK);
    CGImageSourceRef source = CGImageSourceCreateWithURL((__bridge CFURLRef)jpeg, NULL);
    NSDictionary *properties = CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(source, 0, NULL));
    CFRelease(source);
    XCTAssertEqualObjects(properties[(id)kCGImagePropertyPixelWidth], @(info.width));
    XCTAssertEqualObjects(properties[(id)kCGImagePropertyPixelHeight], @(info.height));

    XCTAssertEqual(re_photo_export_jpeg(photo, &edits, raw.fileSystemRepresentation, 0.9f), RE_BAD_DESTINATION);
    NSURL *alias = [folder URLByAppendingPathComponent:@"alias.jpg"];
    [NSFileManager.defaultManager createSymbolicLinkAtURL:alias withDestinationURL:raw error:nil];
    XCTAssertEqual(re_photo_export_jpeg(photo, &edits, alias.fileSystemRepresentation, 0.9f), RE_BAD_DESTINATION);
    re_photo_close(photo);

    XCTAssertEqualObjects(digest(raw), before);
    XCTAssertEqualObjects([NSFileManager.defaultManager attributesOfItemAtPath:raw.path error:nil].fileModificationDate, changed);
}

- (void)testRubbishIsRefused {
    NSURL *fake = [folder URLByAppendingPathComponent:@"fake.nef"];
    [@"not a photo" writeToURL:fake atomically:YES encoding:NSUTF8StringEncoding error:nil];
    re_photo *photo;
    XCTAssertEqual(re_photo_open(engine, fake.fileSystemRepresentation, 1024, &photo), RE_UNSUPPORTED_PHOTO);
    XCTAssertEqual(re_photo_open(engine, "/nowhere.nef", 1024, &photo), RE_FILE_ERROR);
}
@end
