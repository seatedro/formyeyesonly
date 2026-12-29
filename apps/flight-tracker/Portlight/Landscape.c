#include "Landscape.h"
#include <math.h>

typedef float RGB __attribute__((ext_vector_type(3)));
typedef struct { int zenith, horizon, light, shade; } Palette;
static const Palette colors[] = {
    {0x69848b,0xe2e3cc,0xe2e8d9,0x243c48},
    {0x083989,0x83d5ff,0xfffff4,0x427ac0},
    {0x076177,0xfff8d3,0xfffbe6,0x124358},
    {0x802041,0xffbc43,0xffd67a,0x841638},
    {0x06091e,0x20406c,0x43608a,0x070f26},
    {0x482969,0xff9b81,0xffdfab,0x502b59},
    {0x095887,0xfff1c7,0xf0fff8,0x32759a},
    {0x679cc9,0xffedc6,0xffeecb,0x29405d}
};

static RGB rgb(int hex) {
    return (RGB){hex >> 16, hex >> 8 & 255, hex & 255};
}

static float clip(float x) { return fminf(1, fmaxf(0, x)); }
static float smooth(float x) { x = clip(x); return x*x*(3-2*x); }
static RGB mix(RGB a, RGB b, float t) { return a+(b-a)*clip(t); }

static float grain(int x, int y) {
    uint32_t n = (uint32_t)x * 371761U + (uint32_t)y * 914459U;
    n = (n ^ (n >> 13)) * 1274126177U;
    return (n ^ (n >> 16)) / 4294967296.f;
}

static float noise(float x, float y) {
    int i = floorf(x), j = floorf(y);
    float u = smooth(x-i), v = smooth(y-j);
    return (grain(i,j)*(1-u) + grain(i+1,j)*u)*(1-v)
         + (grain(i,j+1)*(1-u) + grain(i+1,j+1)*u)*v;
}

static float turbulence(float x, float y) {
    float t = 0, weight = .51f;
    for (int k = 0; k < 7; k++) {
        t += weight * noise(x, y);
        float a = 1.73f*x + 1.21f*y;
        y = 1.73f*y - 1.21f*x;
        x = a;
        weight *= .51f;
    }
    return t;
}

static RGB sky(float x, float y, int s, Palette p) {
    float haze = turbulence(4*x+s, 32*y);
    RGB c = mix(rgb(p.zenith), rgb(p.horizon), 2.1f*y + (haze-.5f)*.4f);
    if (s == 4) {
        if (grain(x*990,y*1160) > .998f) c += 135.f;
        for (int k = 0; k < 3; k++) {
            float a = x*6 + k*13;
            float d = .34f + .14f*(noise(a,7)-.5f) + .035f*noise(a*4,9) - .07f*k - y;
            float band = smooth(d*115) * expf(-fabsf(d)*17);
            float streak = .15f + .93f*turbulence(a*8,y*2);
            c += mix(rgb(0x39ffac),rgb(0xae50ec),d*9 + k*.23f)*band*streak;
        }
    }
    if (s == 3 || s == 5 || s == 7) {
        float d = hypotf(x-(s == 3 ? .29f : .68f), (y-.364f)*1.32f);
        c += (RGB){164,106,42}*expf(-d*8);
        c = mix(c, rgb(0xffffdd), smooth((.049f-d)*450));
    }
    return c;
}

static RGB ground(float x, float y, int s, Palette p, RGB skyColor) {
    float z = y-.557f;
    if (z < 0) {
        float u = x*25;
        float height = .014f + .031f*grain(u,2);
        if (-z > height) return mix(skyColor,rgb(p.horizon),smooth((y-.49f)*19)*.68f);
        return mix(rgb(p.shade),rgb(p.light),.39f+.4f*grain(x*195,y*230));
    }
    RGB c = rgb(p.shade)*(.78f+.35f*noise(x*20,y*310));
    if (fabsf(z-.027f) < .003f || fabsf(z-.194f-.025f*x) < .008f) c += 89.f;
    float light = fabsf(remainderf(x,.113f));
    if (light < .005f && z < .012f) c = rgb(0xffefb1);
    if (s == 0) c += (RGB){104,105,84}*expf(-light*130-z*14);
    return c;
}

static RGB landscape(float x, float y, int s, Palette p) {
    RGB c = sky(x,y,s,p);
    if (s == 2 || s >= 6) {
        for (int k = 0; k < 5; k++) {
            float center = s == 2 ? .19f+.147f*k : .32f;
            float slope = fabsf(x-center);
            float ridge = .316f + slope*.52f + .085f*k;
            float rock = turbulence(13*x + 11*k, 5*y-6*slope);
            ridge += (turbulence(13*x + 11*k, 3)-.5f)*(s == 2 ? .29f : .042f);
            if (y > ridge) {
                float snow = smooth(13*(rock+.19f-(y-ridge)*2.4f+(x<center ? .11f : -.17f)-.46f));
                RGB face = mix(rgb(p.shade)*(.5f+rock),rgb(p.light),snow);
                c = mix(face,rgb(p.horizon),.42f-.075f*k);
            }
        }
    }
    if (s == 0 || s == 7) return y > .49f ? ground(x,y,s,p,c) : c;
    float base = s == 2 ? .83f : s == 6 ? .59f : .45f;
    if (y < base-.16f) return c;
    float field = turbulence(x*5+s,y*12);
    float depth = y-base+.35f*(field-.47f);
    float billow = turbulence(x*11+field,y*24+field);
    float light = smooth((field-.29f)*2 + .86f*(billow-.5f));
    RGB cloud = mix(rgb(p.shade),rgb(p.light),light);
    cloud += rgb(p.light)*.36f*expf(-fabsf(depth)*27);
    if (s == 4) {
        float city = turbulence(x*9,y*16) + .15f*noise(x*143,y*170);
        cloud += rgb(0xffad4e)*smooth((city-.72f)*10)*(.3f+grain(x*500,y*500)*1.8f);
    }
    return mix(c,cloud,smooth(depth*21));
}

void paintLandscape(uint8_t *pixels, int width, int height, int scene) {
    for (int j = 0; j < height; j++) {
        for (int i = 0; i < width; i++) {
            float x = (float)i/width, y = (float)j/height;
            RGB c = landscape(x,y,scene,colors[scene]);
            c += (grain(i,j)-.5f)*15;
            for (int k = 0; k < 3; k++) *pixels++ = clip(c[k]/255.f)*255;
            *pixels++ = 255;
        }
    }
}
