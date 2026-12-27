// Stands in for the photo engine: renders into its own Metal textures, on its own queue.
#import <Metal/Metal.h>

enum { Width = 1536, Height = 1024, Ring = 3 };

static NSString *const source = @"#include <metal_stdlib>\n"
    "using namespace metal;\n"
    "struct In { float exposure; uint photo; };\n"
    "static float hash(float2 p) { return fract(sin(dot(p, float2(127.1, 311.7))) * 43758.5453); }\n"
    "static float noise(float2 p) { float2 i = floor(p), f = smoothstep(0.0, 1.0, fract(p));\n"
    "  return mix(mix(hash(i), hash(i + float2(1, 0)), f.x), mix(hash(i + float2(0, 1)), hash(i + 1), f.x), f.y); }\n"
    "kernel void develop(texture2d<float, access::write> out [[texture(0)]], constant In &in [[buffer(0)]], uint2 at [[thread_position_in_grid]]) {\n"
    "  float2 uv = float2(at) / float2(out.get_width(), out.get_height());\n"
    "  float seed = float(in.photo) * 7.3, hue = fract(float(in.photo) * 0.618);\n"
    "  float3 sky = mix(float3(0.9, 0.45, 0.2), float3(0.1, 0.25, 0.6), saturate(uv.y * -1.4 + 1.0 + hue * 0.3));\n"
    "  float3 c = sky;\n"
    "  for (int k = 0; k < 4; k++) {\n"
    "    float f = 2.0 + k * 2.0, ridge = 0.45 + k * 0.13 - 0.18 * noise(float2(uv.x * f + seed + k * 9.0, k)) - 0.03 * noise(float2(uv.x * f * 9.0, seed));\n"
    "    if (uv.y > ridge) c = mix(sky, float3(0.02, 0.05 + 0.03 * hue, 0.05), 0.35 + 0.2 * k) * (0.9 + 0.2 * noise(uv * 300.0));\n"
    "  }\n"
    "  out.write(float4(saturate(c * exp2(in.exposure)), 1.0), at);\n"
    "}\n";

/// Renders photo `photo` at `stops` of exposure and returns its finished `id<MTLTexture>`, or 0. The
/// engine keeps the texture until three more are rendered.
uint64_t gallery_engine_render(uint32_t photo, float stops) {
    static id<MTLCommandQueue> queue;
    static id<MTLComputePipelineState> develop;
    static id<MTLTexture> ring[Ring];
    static uint32_t next;
    if (!develop) {
        id<MTLDevice> device = MTLCreateSystemDefaultDevice();
        NSError *error = nil;
        id<MTLLibrary> library = [device newLibraryWithSource:source options:nil error:&error];
        develop = [device newComputePipelineStateWithFunction:[library newFunctionWithName:@"develop"] error:&error];
        if (!develop) { NSLog(@"gallery engine: %@", error); return 0; }
        queue = [device newCommandQueue];
        MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA16Float width:Width height:Height mipmapped:NO];
        d.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;
        d.storageMode = MTLStorageModePrivate;
        for (int i = 0; i < Ring; i++) ring[i] = [device newTextureWithDescriptor:d];
    }
    @autoreleasepool {
        id<MTLTexture> out = ring[next++ % Ring];
        struct { float exposure; uint32_t photo; } in = { stops, photo };
        id<MTLCommandBuffer> work = [queue commandBuffer];
        id<MTLComputeCommandEncoder> pass = [work computeCommandEncoder];
        [pass setComputePipelineState:develop];
        [pass setTexture:out atIndex:0];
        [pass setBytes:&in length:sizeof in atIndex:0];
        [pass dispatchThreadgroups:MTLSizeMake(Width / 32, Height / 8, 1) threadsPerThreadgroup:MTLSizeMake(32, 8, 1)];
        [pass endEncoding];
        [work commit];
        [work waitUntilCompleted];
        return work.status == MTLCommandBufferStatusCompleted ? (uint64_t)(uintptr_t)(__bridge void *)out : 0;
    }
}
