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
    float4 place[2];
    float curve[65];
    uint curved;
    uint unused[2];
};

// Laid out as re_frame.
struct Frame {
    packed_float2 origin;
    packed_float2 size;
    packed_float4 background;
    float around;
    float guides;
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

static float curve_at(constant Develop &d, float x) {
    float at = clamp(x, 0.0f, 1.0f) * 64.0f;
    uint i = min(uint(at), 63u);
    return d.curve[i] + (d.curve[i + 1] - d.curve[i]) * (at - float(i));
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
    out = float3(encode(roll_off(out.x)), encode(roll_off(out.y)), encode(roll_off(out.z)));
    return d.curved ? float3(curve_at(d, out.x), curve_at(d, out.y), curve_at(d, out.z)) : out;
}

// From a place on the finished picture to one on the photo.
static float2 placed(constant Develop &d, float2 uv) {
    return float2(dot(d.place[0].xyz, float3(uv, 1.0f)), dot(d.place[1].xyz, float3(uv, 1.0f)));
}

static bool within(float2 p) { return all(p >= 0.0f) && all(p <= 1.0f); }

struct Corner {
    float4 position [[position]];
};

vertex Corner corner_vertex(uint id [[vertex_id]]) {
    float2 uv = float2((id << 1) & 2, id & 2);
    return { float4(uv.x * 2.0f - 1.0f, 1.0f - uv.y * 2.0f, 0.0f, 1.0f) };
}

static float4 framed(float3 colour, float2 uv, float2 at, constant Frame &f) {
    float4 background = float4(f.background);
    if (!within(uv)) {
        if (!within(at)) return background;
        return float4(mix(background.rgb, colour, f.around), 1.0f);
    }
    if (f.guides > 0.0f) {
        float2 from_edge = min(uv, 1.0f - uv) * float2(f.size);
        float2 from_third = min(abs(uv - 1.0f / 3.0f), abs(uv - 2.0f / 3.0f)) * float2(f.size);
        if (any(from_edge < f.guides)) return float4(1.0f);
        if (any(from_third < f.guides * 0.5f)) colour = mix(colour, float3(1.0f), 0.45f);
    }
    return float4(colour, 1.0f);
}

constexpr sampler smooth_sampler(filter::linear, mip_filter::linear, address::clamp_to_edge);

fragment float4 develop_fragment(Corner in [[stage_in]], texture2d<float> scene [[texture(0)]],
                                 constant Develop &d [[buffer(0)]], constant Frame &f [[buffer(1)]]) {
    float2 uv = (in.position.xy - float2(f.origin)) / float2(f.size);
    float2 at = placed(d, uv);
    return framed(develop(d, scene.sample(smooth_sampler, at).rgb), uv, at, f);
}

// The camera's own JPEG, which is already developed.
fragment float4 camera_fragment(Corner in [[stage_in]], texture2d<float> picture [[texture(0)]],
                                constant Develop &d [[buffer(0)]], constant Frame &f [[buffer(1)]]) {
    float2 uv = (in.position.xy - float2(f.origin)) / float2(f.size);
    float2 at = placed(d, uv);
    return framed(picture.sample(smooth_sampler, at).rgb, uv, at, f);
}

// One pixel in, one pixel out, for exports.
fragment float4 develop_exact(Corner in [[stage_in]], texture2d<float> scene [[texture(0)]],
                              constant Develop &d [[buffer(0)]]) {
    return float4(develop(d, scene.read(uint2(in.position.xy)).rgb), 1.0f);
}

// 256 bins each of red, green, blue and brightness, from an even grid over the finished picture.
kernel void histogram(texture2d<float> scene [[texture(0)]], constant Develop &d [[buffer(0)]],
                      device atomic_uint *bins [[buffer(1)]],
                      uint2 at [[thread_position_in_grid]], uint2 grid [[threads_per_grid]]) {
    float2 step = 1.0f / float2(grid);
    float2 photo = float2(scene.get_width(), scene.get_height());
    float2 across = float2(d.place[0].x, d.place[1].x) * step.x * photo;
    float2 down = float2(d.place[0].y, d.place[1].y) * step.y * photo;
    float lod = log2(max(max(length(across), length(down)), 1.0f));
    float3 rgb = develop(d, scene.sample(smooth_sampler, placed(d, (float2(at) + 0.5f) * step), level(lod)).rgb);
    uint3 bin = uint3(saturate(rgb) * 255.0f + 0.5f);
    uint luma = uint(saturate(dot(rgb, float3(0.2126f, 0.7152f, 0.0722f))) * 255.0f + 0.5f);
    atomic_fetch_add_explicit(&bins[bin.r], 1, memory_order_relaxed);
    atomic_fetch_add_explicit(&bins[256 + bin.g], 1, memory_order_relaxed);
    atomic_fetch_add_explicit(&bins[512 + bin.b], 1, memory_order_relaxed);
    atomic_fetch_add_explicit(&bins[768 + luma], 1, memory_order_relaxed);
}
