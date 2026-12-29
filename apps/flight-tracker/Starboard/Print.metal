#include <metal_stdlib>
#include <SwiftUI/SwiftUI_Metal.h>
using namespace metal;

constant uint inks[8][7] = {
    {0x0c2431, 0x1e3843, 0x3b5762, 0x617d82, 0x90aba7, 0xc5d5c8, 0xfff1cc},
    {0x071942, 0x0b3180, 0x205db4, 0x4e98e2, 0x98d5fa, 0xdaf3ff, 0xfffdeb},
    {0x05283e, 0x0c4456, 0x267084, 0x59a1a6, 0x95d2c9, 0xd9f0dc, 0xfff9e6},
    {0x300b2b, 0x791739, 0xc73534, 0xf36f29, 0xffad4c, 0xffda81, 0xffefb1},
    {0x060b24, 0x0e1e42, 0x1c3966, 0x375785, 0x5685ad, 0x8cb3d3, 0xffedb3},
    {0x182039, 0x382047, 0x8e3959, 0xd75c69, 0xff9377, 0xffbb8b, 0xffedb6},
    {0x05233f, 0x11395a, 0x216782, 0x439eb1, 0x8ed8db, 0xc1ebe1, 0xfff9df},
    {0x0d2443, 0x273e5d, 0x557592, 0x8bafc4, 0xb7d6df, 0xf8deb2, 0xfff4d8}
};

static half3 ink(uint c) {
    return half3(c >> 16, (c >> 8) & 255, c & 255) / 255.h;
}

static float speckle(uint2 p) {
    uint n = p.x * 4271u + p.y * 29009u;
    n = (n ^ (n >> 11)) * 1099279u;
    return float((n ^ (n >> 8)) & 65535u) / 65535.f;
}

static half3 separate(half3 c, int scene, float screen) {
    float luma = dot(float3(c), float3(0.24, 0.62, 0.14));
    float level = 7.3 * luma - 0.55;
    if (scene == 0) level = 6.6 * luma - 0.39;
    if (scene == 3) level = 6.7 * luma - 0.76;
    if (scene == 4) {
        if (c.r > c.b * 1.27h && c.g > 0.24h && c.r > 0.4h) {
            return ink(luma + screen * 0.26 > 0.72 ? 0xffedb5 : 0xffa438);
        }
        if (c.g > c.b * 0.95h && c.g > 0.22h) {
            float glow = luma + screen * 0.21;
            return ink(glow > 0.76 ? 0xbfffc5 : glow > 0.53 ? 0x3de59c : glow > 0.32 ? 0x179f86 : 0x135371);
        }
        if (c.r > c.g * 1.09h && c.b > c.r && c.r > 0.09h) {
            return ink(luma + screen * 0.15 > 0.24 ? 0x754692 : 0x38245c);
        }
        level = 9.2 * luma - 0.31;
    }
    if (scene != 3 && scene != 5 && c.r > 1.55h * c.g && c.r > 1.3h * c.b && c.r > 0.3h) {
        return ink(c.r + screen * 0.3 > 0.72 ? 0xe33226 : 0x981327);
    }
    int tone = clamp(int(floor(level + 0.5 + screen * 0.76)), 0, 6);
    return ink(inks[scene][tone]);
}

static float printScreen(uint2 cell) {
    float phase = ((cell.x + cell.y) & 1u) ? 0.27 : -0.27;
    return phase + (speckle(cell) - 0.5) * 0.46 + (speckle(cell / 3u) - 0.5) * 0.23;
}

[[ stitchable ]] half4 newsprint(float2 position, SwiftUI::Layer layer, float index, float next, float blend) {
    constexpr float pitch = 1.5;
    uint2 cell = uint2(floor(max(position, float2(0)) / pitch));
    float2 center = (float2(cell) + 0.5) * pitch;
    half3 c = (layer.sample(center - float2(0.36)) + layer.sample(center + float2(0.36))).rgb * 0.5h;
    float screen = printScreen(cell);
    half3 result = separate(c, int(index), screen);
    if (blend > 0) result = mix(result, separate(c, int(next), screen), half(blend));
    return half4(result, 1);
}

[[ stitchable ]] half4 cabinPrint(float2 position, half4 source, float4 bounds,
                                  half4 wall, half4 type, float index, float next, float blend, float stock) {
    if (source.a < 0.001h) return source;
    uint2 cell = uint2(floor(max(position, float2(0)) / 1.5));
    float screen = printScreen(cell);
    half3 shadow = mix(ink(inks[int(index)][1]), ink(inks[int(next)][1]), half(blend));
    half3 paper = mix(ink(inks[int(index)][6]), ink(inks[int(next)][6]), half(blend));
    if (stock > 0.5) {
        float2 uv = (position - bounds.xy) / max(bounds.zw, float2(1));
        float relief = 0.16 - 0.35 * uv.y - 0.18 * abs(uv.x - 0.5);
        float grain = relief + screen + (speckle(cell / 7u) - 0.5) * 0.16;
        half highlight = min(0.24h, 0.19h / max(distance(wall.rgb, paper), 0.01h));
        half3 tint = grain < -0.39 ? mix(wall.rgb, shadow, 0.18h) :
                     grain > 0.37 ? mix(wall.rgb, paper, highlight) : wall.rgb;
        return half4(tint, 1);
    }
    half3 base = source.rgb / source.a;
    half coverage = source.a;
    if (distance(base, type.rgb) < 0.12h) {
        base = screen > 0.18 ? mix(type.rgb, wall.rgb, 0.23h) : type.rgb;
        coverage = coverage < 0.12h ? coverage * (screen > 0.16 ? 2.4h : 0.9h) :
                   mix(coverage, step(0.5h, coverage + half(screen * 0.62)), 0.38h);
    } else {
        half density = clamp(round(coverage * 5.h + half(screen)), 0.h, 5.h) / 5.h;
        coverage = mix(coverage, density, 0.88h);
        base = mix(base, screen > 0 ? paper : shadow, 0.12h);
    }
    return half4(base * coverage, coverage);
}
