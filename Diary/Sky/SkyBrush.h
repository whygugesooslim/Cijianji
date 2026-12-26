#ifndef DIARY_SKY_BRUSH_H
#define DIARY_SKY_BRUSH_H
#include <stdint.h>
#include <stdlib.h>
#include <math.h>

// Both strip painters and the landing sampler must agree with scratch storage.
// Width includes the offscreen margins, including the large-screen sky.
enum { SkyStripMaxWidth = 2048, SkyStripMaxHeight = 12000 };
typedef struct { uint8_t r, g, b, a; } Pixel;
static const float tau = 6.28318530718f;

static inline int light(const Pixel *pixels,int w,int h,int x,int y) {
    int row=y<0 ? 0 : y>=h ? h-1 : y;
    return pixels[row*w + (x<0 ? 0 : x>=w ? w-1 : x)].g;
}

static inline float limit(float a, float low, float high) { return fmaxf(low, fminf(high, a)); }
static inline float unit(float a) { return limit(a, 0, 1); }
static inline uint8_t byte(float v) { return (uint8_t)limit(v + .5f, 0, 255); }
static inline float mix(float x, float y, float t) { return x + (y-x)*t; }
static inline float curve(float t) { return t*t*(3-2*t); }
static inline float smooth(float a, float b, float u) { return curve(unit((u-a)/(b-a))); }
static inline float square(float x) { return x*x; }
static inline float bell(float x) { return expf(-x*x); }
// Both sampled and procedural skies fold back at the margins. The wavy
// join between banks stays in world coordinates while the view scrolls.
static inline float daylightX(float center, float scale, float x) {
    return 1 - fabsf(1 - fabsf(center + scale*x));
}
static inline Pixel daylightJoin(Pixel p, Pixel q, float x, float center, float t) {
    float a = curve(t+.6f*t*(1-t)*sinf(x*9+center*29+t*.7f));
    return (Pixel){byte(mix(q.r,p.r,a)),byte(mix(q.g,p.g,a)),byte(mix(q.b,p.b,a)),255};
}
static inline float glow(float x, float y) { return expf(-x*x-y*y); }
static inline float random01(uint32_t *seed) {
    *seed = 1664525u * *seed + 1013904223u;
    return (float)*seed * (1.f/4294967296.f);
}
static inline uint32_t scatter(uint32_t x) {
    x = (x ^ (x >> 16)) * 0x7feb352du;
    x = (x ^ (x >> 15)) * 0x846ca68bu;
    return x ^ (x >> 16);
}

static inline float *grainTable(uint32_t seed) {
    float *values = malloc(65536 * sizeof(float));
    if (values) for (int i = 0; i < 65536; ++i) values[i] = 2*random01(&seed)-1;
    return values;
}

static inline float noise(const float *t, float x, float y) {
    float i = floorf(x), j = floorf(y);
    uint32_t k = (uint32_t)((int)i + 256*(int)j);
    float a = curve(x-i), b = curve(y-j);
    return mix(mix(t[k&65535], t[(k+1)&65535], a), mix(t[(k+256)&65535], t[(k+257)&65535], a), b);
}

// Rotate and roughly double the frequency per octave. Decay in (0, 1)
// controls detail contrast. The two palettes have independent grain transforms.
static inline float fbm(const float *t, float x, float y, int count, float decay, int blue) {
    float z = 0, amp = blue ? .64f : .76f;
    for (int i=0; i<count; ++i) {
        z += amp * noise(t, x, y);
        float next = blue ? 1.62f*x-1.26f*y+23.59f : 1.64f*x-1.21f*y+38.3f;
        y = blue ? 1.26f*x+1.62f*y+55.97f : 1.21f*x+1.64f*y+17.5f;
        x = next;
        amp *= decay;
    }
    return z;
}

static inline Pixel translucent(float r,float g,float b,float a) {
    a=unit(a);
    return (Pixel){byte(unit(r)*a*255),byte(unit(g)*a*255),byte(unit(b)*a*255),byte(a*255)};
}

#endif
