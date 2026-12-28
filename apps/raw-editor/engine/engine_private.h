// What raw_engine.m shares with photo_store.m.
#import <CoreImage/CoreImage.h>
#import <Metal/Metal.h>

#include "include/raw_engine.h"

@interface REEngine : NSObject {
  @public
    id<MTLDevice> device;
    id<MTLCommandQueue> queue;
    id<MTLLibrary> library;
    id<MTLComputePipelineState> histogram;
    id<MTLRenderPipelineState> exact;
    NSMutableDictionary<NSNumber *, id<MTLRenderPipelineState>> *pipelines;
    CIContext *decoder;
    CGColorSpaceRef working;
}
@end

@interface REImage : NSObject {
  @public
    REEngine *engine;
    id<MTLTexture> texture;
    re_shot shot;
    // Whether it is the camera's finished JPEG rather than linear light.
    BOOL camera;
}
@end

// The decode of a photo at a long edge of about `edge` pixels, not yet run.
CIImage *re_scaled_raw(const char *path, uint32_t edge, re_shot *shot, re_status *status);
REImage *re_make_image(REEngine *engine, id<MTLTexture> texture, re_shot shot, BOOL camera);
REImage *re_load_image(REEngine *engine, const char *path, uint32_t edge, re_status *status);

// The finished picture's size in the photo's pixels.
CGSize re_picture_size(const re_develop *develop, re_shot shot);

// Clears `target` and leaves in it the texture to draw to.
id<MTLRenderCommandEncoder> re_begin_pass(id<MTLCommandBuffer> commands, id<MTLTexture> *target, const float background[4]);
re_status re_draw_image(REImage *image, const re_develop *develop, const re_frame *frame,
                        id<MTLRenderCommandEncoder> draw, MTLPixelFormat format);
// `image` may be nil, which only paints the background.
re_status re_render_image(REImage *image, const re_develop *develop, const re_frame *frame,
                          id<MTLCommandBuffer> commands, id<MTLTexture> target,
                          re_histogram_ready histogram_ready, void *context);
