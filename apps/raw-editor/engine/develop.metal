#include <metal_stdlib>
using namespace metal;

// Laid out as rawcore_Develop. `develop` must match rawcore's develop_pixel step for step.
struct Develop {
    float4 balance[3];
    float4 output[3];
    float contrast;
    float highlights;
    float shadows;
    float saturation;
};

static float roll_off(float x) {
    return x <= 0.6f ? max(x, 0.0f) : 1.0f - 0.4f * exp((0.6f - x) / 0.4f);
}

static float encode(float x) {
    return x <= 0.0031308f ? x * 12.92f : 1.055f * pow(x, 1.0f / 2.4f) - 0.055f;
}

static float3 rows(constant float4 *m, float3 v) {
    return float3(dot(m[0].xyz, v), dot(m[1].xyz, v), dot(m[2].xyz, v));
}

static float3 develop(constant Develop &d, float3 scene) {
    float3 rgb = rows(d.balance, scene);
    float luma = dot(float3(0.2627002f, 0.6779981f, 0.0593017f), rgb);
    float stops = log2(max(luma, 0.000001f) / 0.18f);
    float high = smoothstep(-0.5f, 3.5f, stops);
    float low = 1.0f - smoothstep(-4.5f, -0.5f, stops);
    float toned = (stops + d.highlights * high + d.shadows * low) * d.contrast;
    float gain = exp2(toned - stops);
    float y = luma * gain;
    float3 out = rows(d.output, y + (rgb * gain - y) * d.saturation);
    return float3(encode(roll_off(out.x)), encode(roll_off(out.y)), encode(roll_off(out.z)));
}

struct Corner {
    float4 position [[position]];
    float2 uv;
};

vertex Corner corner_vertex(uint id [[vertex_id]]) {
    float2 uv = float2((id << 1) & 2, id & 2);
    return { float4(uv.x * 2.0f - 1.0f, 1.0f - uv.y * 2.0f, 0.0f, 1.0f), uv };
}

fragment float4 develop_fragment(Corner in [[stage_in]], texture2d<float> scene [[texture(0)]],
                                 constant Develop &d [[buffer(0)]]) {
    constexpr sampler smooth(filter::linear, mip_filter::linear, address::clamp_to_edge);
    return float4(develop(d, scene.sample(smooth, in.uv).rgb), 1.0f);
}

// One pixel in, one pixel out, for exports.
fragment float4 develop_exact(Corner in [[stage_in]], texture2d<float> scene [[texture(0)]],
                              constant Develop &d [[buffer(0)]]) {
    return float4(develop(d, scene.read(uint2(in.position.xy)).rgb), 1.0f);
}

// 256 bins each of red, green, blue and brightness.
kernel void histogram(texture2d<float> scene [[texture(0)]], constant Develop &d [[buffer(0)]],
                      device atomic_uint *bins [[buffer(1)]], constant uint &level [[buffer(2)]],
                      uint2 at [[thread_position_in_grid]]) {
    float3 rgb = develop(d, scene.read(at, level).rgb);
    uint3 bin = uint3(saturate(rgb) * 255.0f + 0.5f);
    uint luma = uint(saturate(dot(rgb, float3(0.2126f, 0.7152f, 0.0722f))) * 255.0f + 0.5f);
    atomic_fetch_add_explicit(&bins[bin.r], 1, memory_order_relaxed);
    atomic_fetch_add_explicit(&bins[256 + bin.g], 1, memory_order_relaxed);
    atomic_fetch_add_explicit(&bins[512 + bin.b], 1, memory_order_relaxed);
    atomic_fetch_add_explicit(&bins[768 + luma], 1, memory_order_relaxed);
}
