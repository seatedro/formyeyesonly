#import <CommonCrypto/CommonDigest.h>
#import <ImageIO/ImageIO.h>
#import <Metal/Metal.h>
#import <XCTest/XCTest.h>
#include "photo_store.h"
#include "raw_engine.h"
#include "rawcore.h"

_Static_assert(sizeof(re_develop) == sizeof(rawcore_Develop), "re_develop must match rawcore_Develop");
_Static_assert(offsetof(re_develop, place) == offsetof(rawcore_Develop, place) && offsetof(re_develop, curved) == offsetof(rawcore_Develop, curved), "re_develop must match rawcore_Develop");
_Static_assert(sizeof(re_shot) == sizeof(rawcore_Shot), "re_shot must match rawcore_Shot");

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

static rawcore_Edits no_edits(void) {
    rawcore_Edits e;
    rawcore_no_edits(&e);
    return e;
}

static re_develop solve(rawcore_Edits edits, re_shot shot) {
    re_develop out;
    rawcore_solve(&edits, (const rawcore_Shot *)&shot, 0, (rawcore_Develop *)&out);
    return out;
}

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
        re_image *photo;
        XCTAssertEqual(re_image_open(engine, url.fileSystemRepresentation, 1024, &photo), RE_OK, @"%@", url.lastPathComponent);
        re_shot shot = re_image_shot(photo), read;
        XCTAssertGreaterThan(shot.width * shot.height, 15000000u);
        XCTAssertEqual(re_read_shot(url.fileSystemRepresentation, &read), RE_OK);
        XCTAssertEqual(memcmp(&shot, &read, sizeof shot), 0);
        re_image_close(photo);
    }
}

- (id<MTLTexture>)textureOfFormat:(MTLPixelFormat)format width:(NSUInteger)width height:(NSUInteger)height {
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:format width:width height:height mipmapped:NO];
    d.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
    d.storageMode = MTLStorageModePrivate;
    return [device newTextureWithDescriptor:d];
}

// Commits `commands` and copies the texture's pixels out.
- (NSData *)finish:(id<MTLCommandBuffer>)commands texture:(id<MTLTexture>)target {
    NSUInteger stride = target.width * 4, size = stride * target.height;
    id<MTLBuffer> copy = [device newBufferWithLength:size options:MTLResourceStorageModeShared];
    id<MTLBlitCommandEncoder> blit = [commands blitCommandEncoder];
    [blit copyFromTexture:target sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0) sourceSize:MTLSizeMake(target.width, target.height, 1)
                 toBuffer:copy destinationOffset:0 destinationBytesPerRow:stride destinationBytesPerImage:size];
    [blit endEncoding];
    [commands commit];
    [commands waitUntilCompleted];
    XCTAssertEqual(commands.status, MTLCommandBufferStatusCompleted);
    return [NSData dataWithBytes:copy.contents length:copy.length];
}

// Renders into a texture as a host UI would own it.
- (NSData *)render:(re_image *)photo edits:(rawcore_Edits)edits format:(MTLPixelFormat)format histogram:(re_histogram *)histogram {
    id<MTLTexture> target = [self textureOfFormat:format width:300 height:200];
    id<MTLCommandBuffer> commands = [[device newCommandQueue] commandBuffer];
    re_develop develop = solve(edits, re_image_shot(photo));
    re_frame frame = {.width = 300, .height = 200};
    XCTAssertEqual(re_image_render(photo, &develop, &frame, (__bridge void *)commands, (__bridge void *)target,
                                   histogram ? keep_histogram : NULL, histogram), RE_OK);
    return [self finish:commands texture:target];
}

static void keep_histogram(void *context, const re_histogram *histogram) { *(re_histogram *)context = *histogram; }

static double mean(const uint32_t bins[256]) {
    double sum = 0, n = 0;
    for (int i = 0; i < 256; i++) sum += (double)i * bins[i], n += bins[i];
    return sum / n;
}

- (void)testRenderAndHistogram {
    re_image *photo;
    XCTAssertEqual(re_image_open(engine, [self copySample].fileSystemRepresentation, 1024, &photo), RE_OK);
    re_histogram plain, bright;
    rawcore_Edits brighter = no_edits();
    brighter.exposure = 1;
    NSData *pixels = [self render:photo edits:no_edits() format:MTLPixelFormatBGRA8Unorm histogram:&plain];
    XCTAssertNotEqualObjects(pixels, [self render:photo edits:brighter format:MTLPixelFormatBGRA8Unorm histogram:&bright]);
    XCTAssertEqualObjects(pixels, [self render:photo edits:no_edits() format:MTLPixelFormatBGRA8Unorm_sRGB histogram:NULL]);
    uint32_t total = 0;
    for (int i = 0; i < 256; i++) total += plain.luma[i];
    XCTAssertEqual(total, RE_HISTOGRAM_SAMPLES);
    XCTAssertGreaterThan(mean(bright.luma), mean(plain.luma) + 10);
    re_image_close(photo);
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
    rawcore_Edits cases[6];
    for (int i = 0; i < 6; i++) cases[i] = no_edits();
    cases[1].exposure = 2, cases[1].contrast = 60, cases[1].highlights = -100, cases[1].shadows = 100, cases[1].saturation = 40;
    cases[2].exposure = -3, cases[2].contrast = -80, cases[2].highlights = 100, cases[2].shadows = -100, cases[2].saturation = -70;
    cases[3].exposure = 0.5f, cases[3].temperature = 7800, cases[3].tint = 30, cases[3].custom_white_balance = 1;
    cases[4].exposure = -1, cases[4].temperature = 3000, cases[4].tint = -60, cases[4].custom_white_balance = 1, cases[4].saturation = 100;
    cases[5].curve_count = 4;
    memcpy(cases[5].curve_x, (float[]){0, 0.2f, 0.7f, 1}, 16);
    memcpy(cases[5].curve_y, (float[]){0.1f, 0.12f, 0.9f, 1}, 16);
    const rawcore_Shot shot = {6000, 4000, 5200, 5};
    enum { count = 4096 };
    float worst = 0;
    for (size_t c = 0; c < sizeof cases / sizeof *cases; c++) {
        for (uint32_t output = 0; output < 2; output++) {
            rawcore_Develop develop;
            rawcore_solve(&cases[c], &shot, output, &develop);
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

static NSDictionary *properties(NSURL *url) {
    CGImageSourceRef source = CGImageSourceCreateWithURL((__bridge CFURLRef)url, NULL);
    if (!source) return nil;
    NSDictionary *found = CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(source, 0, NULL));
    CFRelease(source);
    return found;
}

// The mean difference between two pictures at a small size, 0..255.
static double difference(NSData *a, NSData *b) {
    const uint8_t *x = a.bytes, *y = b.bytes;
    double sum = 0;
    for (NSUInteger i = 0; i < a.length; i++) if (i % 4 != 3) sum += abs(x[i] - y[i]);
    return sum / (a.length * 3 / 4);
}

static NSData *small(NSURL *url, NSUInteger width, NSUInteger height) {
    CGImageSourceRef source = CGImageSourceCreateWithURL((__bridge CFURLRef)url, NULL);
    CGImageRef image = CGImageSourceCreateImageAtIndex(source, 0, NULL);
    CFRelease(source);
    NSMutableData *pixels = [NSMutableData dataWithLength:width * height * 4];
    CGColorSpaceRef srgb = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef to = CGBitmapContextCreate(pixels.mutableBytes, width, height, 8, width * 4, srgb, (CGBitmapInfo)kCGImageAlphaNoneSkipLast);
    CGContextSetInterpolationQuality(to, kCGInterpolationHigh);
    CGContextDrawImage(to, CGRectMake(0, 0, width, height), image);
    CGContextRelease(to);
    CGColorSpaceRelease(srgb);
    CGImageRelease(image);
    return pixels;
}

- (void)testExportLeavesThePhotoAlone {
    NSURL *raw = [self copySample];
    NSData *before = digest(raw);
    NSDate *changed = [NSFileManager.defaultManager attributesOfItemAtPath:raw.path error:nil].fileModificationDate;
    re_shot shot;
    XCTAssertEqual(re_read_shot(raw.fileSystemRepresentation, &shot), RE_OK);
    rawcore_Edits edits = no_edits();
    edits.exposure = 1, edits.highlights = -50;
    re_develop develop = solve(edits, shot);

    NSURL *jpeg = [folder URLByAppendingPathComponent:@"out.jpg"];
    XCTAssertEqual(re_export_jpeg(engine, raw.fileSystemRepresentation, &develop, jpeg.fileSystemRepresentation, 0, 0.9f), RE_OK);
    XCTAssertEqualObjects(properties(jpeg)[(id)kCGImagePropertyPixelWidth], @(shot.width));
    XCTAssertEqualObjects(properties(jpeg)[(id)kCGImagePropertyPixelHeight], @(shot.height));

    // Nothing that is already there is ever replaced.
    NSData *first = digest(jpeg);
    XCTAssertEqual(re_export_jpeg(engine, raw.fileSystemRepresentation, &develop, jpeg.fileSystemRepresentation, 0, 0.1f), RE_BAD_DESTINATION);
    XCTAssertEqualObjects(digest(jpeg), first);
    XCTAssertEqual(re_export_jpeg(engine, raw.fileSystemRepresentation, &develop, raw.fileSystemRepresentation, 0, 0.9f), RE_BAD_DESTINATION);
    NSURL *alias = [folder URLByAppendingPathComponent:@"alias.jpg"];
    [NSFileManager.defaultManager createSymbolicLinkAtURL:alias withDestinationURL:raw error:nil];
    XCTAssertEqual(re_export_jpeg(engine, raw.fileSystemRepresentation, &develop, alias.fileSystemRepresentation, 0, 0.9f), RE_BAD_DESTINATION);

    XCTAssertEqualObjects(digest(raw), before);
    XCTAssertEqualObjects([NSFileManager.defaultManager attributesOfItemAtPath:raw.path error:nil].fileModificationDate, changed);
}

// The exported file must show what the screen showed, for every kind of crop.
- (void)testExportsMatchTheScreen {
    NSURL *raw = [self copySample];
    re_image *photo;
    XCTAssertEqual(re_image_open(engine, raw.fileSystemRepresentation, 2560, &photo), RE_OK);
    re_shot shot = re_image_shot(photo);
    rawcore_Edits cases[6];
    for (int i = 0; i < 6; i++) cases[i] = no_edits();
    cases[1].crop_x = 0.35f, cases[1].crop_y = 0.6f, cases[1].crop_width = 0.4f, cases[1].crop_height = 0.5f;
    cases[2].turns = 1;
    cases[3] = cases[1], cases[3].turns = 3, cases[3].angle = 9;
    cases[4].turns = 2, cases[4].crop_width = 0.7f, cases[4].crop_height = 0.7f, cases[4].angle = -20;
    cases[5].angle = 5, cases[5].crop_width = cases[5].crop_height = 0.8f;
    for (int i = 0; i < 6; i++) {
        re_develop develop = solve(cases[i], shot);
        CGSize size = CGSizeMake(hypot(develop.place[0] * shot.width, develop.place[4] * shot.height),
                                 hypot(develop.place[1] * shot.width, develop.place[5] * shot.height));
        NSUInteger width = 240, height = (NSUInteger)round(240 * size.height / size.width);
        for (uint32_t longest = 0; longest <= 1000; longest += 1000) {
            NSURL *jpeg = [folder URLByAppendingPathComponent:[NSString stringWithFormat:@"%d-%u.jpg", i, longest]];
            XCTAssertEqual(re_export_jpeg(engine, raw.fileSystemRepresentation, &develop, jpeg.fileSystemRepresentation, longest, 0.95f), RE_OK);
            double w = [properties(jpeg)[(id)kCGImagePropertyPixelWidth] doubleValue], h = [properties(jpeg)[(id)kCGImagePropertyPixelHeight] doubleValue];
            double scale = longest ? longest / MAX(size.width, size.height) : 1;
            XCTAssertEqualWithAccuracy(w, size.width * scale, 1.01, @"case %d", i);
            XCTAssertEqualWithAccuracy(h, size.height * scale, 1.01, @"case %d", i);

            id<MTLTexture> target = [self textureOfFormat:MTLPixelFormatRGBA8Unorm width:width height:height];
            id<MTLCommandBuffer> commands = [[device newCommandQueue] commandBuffer];
            re_frame frame = {.width = width, .height = height};
            XCTAssertEqual(re_image_render(photo, &develop, &frame, (__bridge void *)commands, (__bridge void *)target, NULL, NULL), RE_OK);
            double off = difference([self finish:commands texture:target], small(jpeg, width, height));
            printf("export case %d at %u: %.2f of 255 from the screen\n", i, longest, off);
            XCTAssertLessThan(off, 4, @"case %d at %u", i, longest);
        }
    }
    re_image_close(photo);
}

- (void)testRubbishIsRefused {
    NSURL *fake = [folder URLByAppendingPathComponent:@"fake.nef"];
    [@"not a photo" writeToURL:fake atomically:YES encoding:NSUTF8StringEncoding error:nil];
    re_image *photo;
    XCTAssertEqual(re_image_open(engine, fake.fileSystemRepresentation, 1024, &photo), RE_UNSUPPORTED_PHOTO);
    XCTAssertEqual(re_image_open(engine, "/nowhere.nef", 1024, &photo), RE_FILE_ERROR);
}

static void signal_change(void *context) { dispatch_semaphore_signal((__bridge dispatch_semaphore_t)context); }

- (re_store *)storeWithCache:(NSURL *)cache signal:(dispatch_semaphore_t)signal {
    re_store_options options = {.cache_folder = cache.fileSystemRepresentation, .cache_bytes = 1 << 28, .preview_edge = 1600, .detail_edge = 100000,
                                .thumbs = 2, .workers = 3, .changed = signal_change, .context = (__bridge void *)signal};
    return re_store_create(engine, &options);
}

- (void)wait:(dispatch_semaphore_t)signal until:(BOOL (^)(void))done {
    NSDate *late = [NSDate dateWithTimeIntervalSinceNow:60];
    while (!done()) {
        XCTAssertLessThan(NSDate.date.timeIntervalSince1970, late.timeIntervalSince1970);
        dispatch_semaphore_wait(signal, dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 4));
    }
}

- (void)testStoreLoadsWhatIsWantedAndDropsTheRest {
    NSArray<NSURL *> *all = samples();
    XCTSkipIf(all.count < 4, @"run scripts/fetch-samples.sh first");
    NSURL *cache = [folder URLByAppendingPathComponent:@"cache"];
    dispatch_semaphore_t signal = dispatch_semaphore_create(0);
    re_store *store = [self storeWithCache:cache signal:signal];
    for (uint32_t i = 0; i < 4; i++) re_store_add(store, i, all[i].fileSystemRepresentation);
    NSURL *fake = [folder URLByAppendingPathComponent:@"fake.nef"];
    [@"no" writeToURL:fake atomically:YES encoding:NSUTF8StringEncoding error:nil];
    re_store_add(store, 9, fake.fileSystemRepresentation);

    re_store_want_thumbs(store, (uint32_t[]){0, 1, 2, 9}, 4);
    [self wait:signal until:^{ return (BOOL)(re_store_ready(store, 0) == RE_READY_THUMB && re_store_ready(store, 1) == RE_READY_THUMB
        && re_store_ready(store, 2) == RE_READY_THUMB && re_store_ready(store, 9) == RE_READY_FAILED); }];
    re_shot shot, read;
    XCTAssertTrue(re_store_shot(store, 1, &shot));
    XCTAssertEqual(re_read_shot(all[1].fileSystemRepresentation, &read), RE_OK);
    XCTAssertEqual(memcmp(&shot, &read, sizeof shot), 0);
    uint32_t changed[16];
    XCTAssertEqual(re_store_take_changes(store, changed, 16), 4u);

    re_store_want_previews(store, (uint32_t[]){3, 2}, 2);
    [self wait:signal until:^{ return (BOOL)(re_store_ready(store, 3) == RE_READY_PREVIEW && re_store_ready(store, 2) == RE_READY_PREVIEW); }];
    re_store_want_detail(store, 3, true);
    [self wait:signal until:^{ return (BOOL)(re_store_ready(store, 3) == RE_READY_DETAIL); }];
    re_store_want_detail(store, 3, false);
    re_store_want_previews(store, (uint32_t[]){2}, 1);
    XCTAssertEqual(re_store_ready(store, 3), RE_READY_NOTHING);

    // A row of thumbnails: the first cell has a picture and the space beside it is background.
    id<MTLTexture> row = [self textureOfFormat:MTLPixelFormatRGBA8Unorm width:200 height:100];
    id<MTLCommandBuffer> commands = [[device newCommandQueue] commandBuffer];
    re_cell cell = {.photo = 2, .width = 100, .height = 100, .develop = solve(no_edits(), shot)};
    float grey[4] = {0.2f, 0.2f, 0.2f, 1};
    XCTAssertEqual(re_store_render_cells(store, &cell, 1, grey, (__bridge void *)commands, (__bridge void *)row), RE_OK);
    const uint8_t *pixels = [self finish:commands texture:row].bytes;
    XCTAssertEqual(pixels[(50 * 200 + 150) * 4], 51);
    int drawn = 0;
    for (int x = 0; x < 100; x++) drawn += pixels[(50 * 200 + x) * 4] != 51 || pixels[(50 * 200 + x) * 4 + 1] != 51;
    XCTAssertGreaterThan(drawn, 90);
    re_store_destroy(store);

    // The next launch finds the thumbnails on disk.
    store = [self storeWithCache:cache signal:signal];
    re_store_add(store, 0, all[0].fileSystemRepresentation);
    re_store_want_thumbs(store, (uint32_t[]){0}, 1);
    NSDate *start = NSDate.date;
    [self wait:signal until:^{ return (BOOL)(re_store_ready(store, 0) != RE_READY_NOTHING); }];
    printf("cached thumbnail in %.0f ms\n", -start.timeIntervalSinceNow * 1000);
    XCTAssertEqual(re_store_ready(store, 0), RE_READY_THUMB);

    rawcore_Edits edits = no_edits();
    re_develop develop = solve(edits, shot);
    NSURL *jpeg = [folder URLByAppendingPathComponent:@"queued.jpg"];
    re_store_export(store, 0, &develop, jpeg.fileSystemRepresentation, 800, 0.8f);
    re_store_export(store, 0, &develop, jpeg.fileSystemRepresentation, 800, 0.8f);
    [self wait:signal until:^{ return (BOOL)(re_store_exports(store).done == 2); }];
    XCTAssertEqual(re_store_exports(store).failed, 1u);
    XCTAssertEqualObjects(properties(jpeg)[(id)kCGImagePropertyPixelWidth], @800);
    re_store_destroy(store);
}
@end
