// Times the engine on the photos named on the command line:
//   bench [-o DIR] PHOTO...
// With -o it also writes each photo before and after a fixed set of edits.
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#include "raw_engine.h"
#include "rawcore.h"

static re_develop solve(rawcore_Edits edits, re_shot shot) {
    re_develop out;
    rawcore_solve(&edits, (const rawcore_Shot *)&shot, 0, (rawcore_Develop *)&out);
    return out;
}

static double now_ms(void) { return clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1e6; }

static int by_value(const void *a, const void *b) {
    double x = *(const double *)a, y = *(const double *)b;
    return (x > y) - (x < y);
}

static void ignore(void *context, const re_histogram *histogram) { (void)context, (void)histogram; }

int main(int argc, char **argv) {
    @autoreleasepool {
        id<MTLDevice> device = MTLCreateSystemDefaultDevice();
        double start = now_ms();
        re_engine *engine = re_engine_create((__bridge void *)device);
        if (!engine) return 1;
        printf("engine start %.0f ms on %s\n", now_ms() - start, device.name.UTF8String);
        printf("%-22s %6s %10s %12s %12s %10s\n", "file", "MP", "open ms", "frame p50", "frame p95", "export ms");
        id<MTLCommandQueue> queue = [device newCommandQueue];
        MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:2560 height:1600 mipmapped:NO];
        d.usage = MTLTextureUsageRenderTarget;
        d.storageMode = MTLStorageModePrivate;
        id<MTLTexture> screen = [device newTextureWithDescriptor:d];
        const char *folder = NULL;
        int failures = 0;
        for (int i = 1; i < argc; i++) {
            if (!strcmp(argv[i], "-o") && i + 1 < argc) {
                folder = argv[++i];
                continue;
            }
            NSString *name = @(argv[i]).lastPathComponent;
            re_image *photo;
            start = now_ms();
            re_status status = re_image_open(engine, argv[i], 2560, &photo);
            double open = now_ms() - start;
            if (status != RE_OK) {
                printf("%-22s failed: %d\n", name.UTF8String, status);
                failures++;
                continue;
            }
            re_shot info = re_image_shot(photo);
            rawcore_Edits none, some;
            rawcore_no_edits(&none);
            some = none;
            double frames[200];
            for (int f = 0; f < 200; f++) {
                @autoreleasepool {
                    rawcore_Edits edits = none;
                    edits.exposure = f / 100.0f, edits.contrast = f % 100, edits.highlights = -f / 2, edits.shadows = f / 4;
                    edits.temperature = 4000 + f * 10, edits.custom_white_balance = 1;
                    re_frame frame = {.width = 2400, .height = 1600};
                    start = now_ms();
                    re_develop develop = solve(edits, info);
                    id<MTLCommandBuffer> commands = [queue commandBuffer];
                    re_image_render(photo, &develop, &frame, (__bridge void *)commands, (__bridge void *)screen, ignore, NULL);
                    [commands commit];
                    [commands waitUntilCompleted];
                    frames[f] = now_ms() - start;
                }
            }
            qsort(frames, 200, sizeof *frames, by_value);
            NSString *base = folder ? @(folder) : NSTemporaryDirectory();
            NSString *stem = [base stringByAppendingPathComponent:name.stringByDeletingPathExtension];
            some.exposure = 0.7f, some.contrast = 20, some.highlights = -60, some.shadows = 40, some.saturation = 15;
            some.temperature = info.temperature + 600, some.tint = info.tint, some.custom_white_balance = 1;
            re_develop before = solve(none, info), after = solve(some, info);
            NSString *before_path = [stem stringByAppendingString:@"-before.jpg"], *after_path = [stem stringByAppendingString:@"-after.jpg"];
            unlink(before_path.UTF8String);
            unlink(after_path.UTF8String);
            start = now_ms();
            status = re_export_jpeg(engine, argv[i], &after, after_path.UTF8String, 0, 0.9f);
            double export = now_ms() - start;
            if (status == RE_OK && folder) status = re_export_jpeg(engine, argv[i], &before, before_path.UTF8String, 0, 0.9f);
            if (status != RE_OK) failures++;
            printf("%-22s %6.1f %10.0f %12.2f %12.2f %10.0f%s\n", name.UTF8String, info.width * (double)info.height / 1e6,
                   open, frames[100], frames[190], export, status ? " EXPORT FAILED" : "");
            re_image_close(photo);
        }
        re_engine_destroy(engine);
        return failures ? 1 : 0;
    }
}
