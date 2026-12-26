#include "SkyBridge.h"
#include "SkyBrush.h"
#include <string.h>

// Build the 512 x 512 periodic slope map once.
static double sunlight(uint32_t *s) {
    *s = 1664525u * *s + 1013904223u;
    return (double)*s / 4294967296.0;
}

void sky_wind(float *xy) {
    uint32_t seed = 747193;
    float wave[512];
    for (int j = 0; j < 512; ++j) wave[j] = sin(j * (2.0 * M_PI / 512));
    double ex = 0, ey = 0;
    memset(xy, 0, 512 * 512 * 2 * sizeof(float));
    for (int k = 0; k < 116; ++k) {
        double m = 4.2 + 16.5 * pow(sunlight(&seed), 1.7);
        double radial = sqrt(-2 * log(fmax(1e-9, sunlight(&seed))));
        double dir = .021 + radial * cos(2 * M_PI * sunlight(&seed)) * .55;
        int dx = (int)floor(.5 + m * sin(dir)), dy = (int)floor(.5 + m * cos(dir));
        int shift = (int)(512 * sunlight(&seed));
        double strength = (.45 + .57 * sunlight(&seed)) / (1 + m * .054);
        double ux = strength * dx / m, uy = strength * dy / m;
        ex += ux * ux * .5;
        ey += uy * uy * .5;
        for (int y = 0, p = 0; y < 512; ++y) {
            int i = y * dy + shift;
            for (int x = 0; x < 512; ++x, i += dx, p += 2) {
                float v = wave[i & 511];
                xy[p] += ux * v;
                xy[p + 1] += uy * v;
            }
        }
    }
    double sx = 1 / sqrt(ex), sy = 1 / sqrt(ey);
    for (int p = 0; p < 512 * 512 * 2; p += 2) {
        xy[p] *= sx;
        xy[p + 1] *= sy;
    }
}

// Search inside the visible span, excluding the pullback margins on both sides.
SkyLanding sky_sunlit_site(const uint8_t *rgba, int w, int h, int span, int row, float x,
                            float low, float high, int firstLight) {
    const Pixel *field = (const Pixel *)rgba;
    SkyLanding best = {x, 0};
    if (!rgba || span<64 || w<span || row<0 || row>=h) return best;
    float score = -1e6f;
    for (int j=0; j<9; ++j) for (int i=-9; i<=9; ++i) {
        float dx = i*.019f, dy = mix(low, high, j*.125f);
        float u = limit(x+dx,.18f,.82f);
        int X = (w-span)/2 + (int)(u*span), Y = row + (int)roundf(dy*span*2.0625f);
        float sum=0, squares=0, middle=0;
        for (int a=-3; a<=3; ++a) for (int b=-4; b<=4; ++b) {
            float l = light(field,w,h,X+b*8,Y+a*7);
            sum += l;
            squares += l*l;
            if (a*a+b*b<=5) middle += l;
        }
        float mean=sum/63, detail=sqrtf(fmaxf(0,squares/63-mean*mean));
        // A white point is legible against a quiet midtone. Leave bright
        // cloud crests free and retain the usual light-seeking rule elsewhere.
        float value = firstLight
            ? -.5f*fabsf(mean-190) - .54f*fabsf(middle/21-187) - .46f*detail
              - 53*fabsf(dx) - 173*fabsf(dy)
            : -.62f*fabsf(mean-191) + .58f*detail
              + .45f*(middle/21-mean) - 72*fabsf(dx) - 215*fabsf(dy);
        if (value>score) {
            best = (SkyLanding){u,dy};
            score = value;
        }
    }
    return best;
}

// Fixed source coordinates for a world row. Reflect the thin side margins
// that appear while pinching, and interpolate the material across its ends.
static Pixel daylightSample(const Pixel *p, int w, int h, SkyDayRow r, float x) {
    float u = daylightX(r.x, r.scale, x);
    float fx = limit(u*w-.5f, 0, w-1), fy = r.y*h-.5f;
    int left = (int)fx, top = (int)floorf(fy);
    float a = fx-left, b = fy-top;
    int right = left+1<w ? left+1 : left;
    const Pixel *l = p + (top<0 ? h-1 : top)*w;
    const Pixel *k = p + ((top+1)%h)*w;
    Pixel out = {0,0,0,255};
    for (int c=0;c<3;++c) {
        float m = mix(((const uint8_t *)&l[left])[c],((const uint8_t *)&l[right])[c],a);
        float n = mix(((const uint8_t *)&k[left])[c],((const uint8_t *)&k[right])[c],a);
        ((uint8_t *)&out)[c] = byte(mix(m,n,b));
    }
    return out;
}

void sky_daylight_row(uint8_t *rgba, int width, const uint8_t *data, int w, int h,
                      SkyDayRow current, SkyDayRow previous, float transition) {
    const Pixel *src = (const Pixel *)data;
    Pixel *out = (Pixel *)rgba;
    for (int i=0;i<width;i++) {
        float x = ((i+.5f)/width-.5f)*1.2f;
        Pixel p = daylightSample(src,w,h,current,x);
        if (transition<1) {
            Pixel q = daylightSample(src,w,h,previous,x);
            p = daylightJoin(p, q, x, current.x, transition);
        }
        out[i] = p;
    }
}
