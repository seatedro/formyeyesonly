#import <CommonCrypto/CommonDigest.h>
#import <ImageIO/ImageIO.h>
#import <Metal/Metal.h>
#import <XCTest/XCTest.h>
#include "raw_engine.h"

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
