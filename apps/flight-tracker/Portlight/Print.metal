#include <metal_stdlib>
using namespace metal;

[[ stitchable ]] half4 newsprint(float2 position, half4 color) {
    constexpr int bayer[16] = {
         0,  8,  2, 10,
        12,  4, 14,  6,
         3, 11,  1,  9,
        15,  7, 13,  5
    };
    uint2 cell = uint2(floor(max(position, float2(0)))) % 4;
    half threshold = (half(bayer[cell.y * 4 + cell.x]) + 0.5h) / 16.0h;
    half3 ink = floor(color.rgb * 8.0h + threshold) / 8.0h;
    return half4(mix(color.rgb, ink, 0.86h), color.a);
}
