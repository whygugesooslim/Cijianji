#include "SkyBridge.h"
#include "SkyBrush.h"
#include <dispatch/dispatch.h>

static float nextLight(uint32_t *seed) {
    uint32_t n = *seed;
    n ^= n << 13;
    n ^= n >> 17;
    n ^= n << 5;
    *seed = n;
    return (float)n * (1.f/4294967296.f);
}

static float vapour(const float *table, float x, float y, int count, float decay) {
    float sum = 0, gain = .69f;
    for (int i = 0; i < count; ++i) {
        sum += gain * noise(table,x,y);
        float u = x;
        x = 1.655f*u - 1.195f*y + 8.52f;
        y = 1.195f*u + 1.655f*y + 32.71f;
        gain *= decay;
    }
    return sum;
}

static float shoulder(float value) {
    return value < 236 ? value : 255 - 19*expf((236-value)/19);
}

// 天光初霁. R and G store the column densities of gold and silver-blue
// dust. B stores neutral light. Project and join these quantities before
// resolving individual grains, so a gap in the dust stays clear at any scale.
static Pixel starlight(const float *field, float x, float y) {
    float p = vapour(field,2.13f*x-4,2.04f*y+11,5,.51f);
    float q = vapour(field,2.6f*x+4,2.2f*y+1,5,.51f);
    float u = x+.133f*p, v = y+.145f*q;
    float m = vapour(field,4.4f*u-7,4.7f*v+1,6,.54f);
    float a = vapour(field,6.2f*u-1,6.4f*v+3,6,.57f);
    float b = vapour(field,10.6f*u-.73f*m,11.7f*v+.28f*a,6,.59f);
    float silk = vapour(field,22*u+.88f*b,26*v+.47f*a,5,.59f);
    float grain = vapour(field,43*x,47*y+1,4,.61f);
    float distance = fabsf(x-.5f+.14f*q-.16f*m+.081f*b);
    float edge = .23f+.77f*smooth(.58f,.2f,distance);
    float cloud = unit(.56f+.48f*m+.59f*b-.23f*p+.38f*q+.24f*silk+.13f*grain);
    float ridge = a+.14f*silk-.24f*m+.13f*grain;
    float seam = b-.61f*grain+.2f*a+.17f*q;
    float dust = expf(-fabsf(ridge)*6.1f);
    float cut = expf(-fabsf(seam)*4);
    float light = edge*(.36f+.43f*cloud+.64f*unit(.42f+q-.38f*a+.34f*b+.39f*p));
    float haze = light*(.23f+.46f*cloud+.2f*dust+.08f*cut+.13f*silk);
    float warmth = unit(.52f+.33f*m+.44f*q+.38f*a-.54f*p+.17f*silk);
    float shade = unit(.53f-.53f*m-.34f*p+.27f*a-.49f*b+.15f*grain);
    float gas = 37*haze + light*(13*silk + 9*dust - 12*cut);

    // Preserve the original 183694 sky, its light and its folds. Split its
    // warm/cool balance at the neutral point instead of colouring the mist.
    float ambient = 158+38*unit(.49f+.6f*p+.46f*b)-13*shade;
    // Illuminate the fine folds in the same warped coordinates. Narrow
    // highlights borrow light from their shoulders, leaving the mass intact.
    float fold = vapour(field,76*u+3.3f*b+.72f*silk,105*v+2.5f*a+.29f*grain,5,.57f);
    float thread = vapour(field,245*u+10*b+2.2f*silk,286*v+6*a+.73f*grain,3,.5f);
    float glint = bell(25*ridge)-.23f*bell(6*ridge);
    float seamLight = bell(25*seam)-.22f*bell(6*seam);
    float rays = 9.8f*fold+3.3f*thread+9*glint-5*seamLight;
    float fan = bell(8*(fold+.06f*thread-.18f*silk))-.255f*bell(2*fold);
    float lightness = ambient+.94f*gas+9*warmth+17 + (.75f+.46f*light)*rays+5*silk + fan*(3+6*dust);
    float mass = warmth+.0028f*gas-.334f;
    float gold = unit(mass/.78f);
    float blue = unit(-mass/.40f);
    return (Pixel){byte(255*gold),byte(255*blue),byte((lightness-128)*1.5f),255};
}

// Sample at the final pixel centre instead of enlarging a second bitmap.
// Only the last half-width overlaps the beginning of the periodic material.
static Pixel sampleLight(const float *field, SkyDayRow row, float offset, float period) {
    float x = daylightX(row.x, row.scale, offset);
    float y = row.y * period, tail = y - period;
    Pixel p = starlight(field,x,y);
    if (tail <= -.51f) return p;
    float phase = 1 + tail/.51f;
    float weight = .18f*sinf(phase*tau*.5f);
    float fade = curve(unit(phase+weight*sinf(6*x+3*y)));
    Pixel q = starlight(field,x,tail);
    return (Pixel){byte(mix(p.r,q.r,fade)),byte(mix(p.g,q.g,fade)),byte(mix(p.b,q.b,fade)),255};
}

int sky_first_light(uint8_t *rgba, int width, int height, const SkyLightRow *rows,
                    float period, int (^cancelled)(void)) {
    if (!rgba || !rows || width <= 0 || width > SkyStripMaxWidth || height <= 0 ||
        height > SkyStripMaxHeight || !(period >= 1 && period <= 8)) return 0;
    float *field = malloc(65536 * sizeof(float));
    if (!field) return 0;
    uint32_t seed = 183694;
    for (int i = 0; i < 65536; ++i) field[i] = 2*nextLight(&seed)-1;
    dispatch_apply((height + 15)/16, DISPATCH_APPLY_AUTO, ^(size_t batch) {
        if (cancelled && cancelled()) return;
        int start = (int)batch*16;
        for (int j = start; j < height && j < start+16; ++j) {
            Pixel *row = (Pixel *)rgba + (size_t)j*width;
            SkyLightRow line = rows[j];
            for (int i = 0; i < width; ++i) {
                float x = ((i+.5f)/width-.5f)*1.2f;
                Pixel p = sampleLight(field,line.current,x,period);
                if (line.transition < 1) {
                    Pixel q = sampleLight(field,line.previous,x,period);
                    p = daylightJoin(p,q,x,line.current.x,line.transition);
                }
                row[i] = p;
            }
        }
    });
    free(field);
    return !cancelled || !cancelled();
}

// Absolute signed rows make partial repaints agree, including negative rows.
// Each fine grain reflects a fraction of the light of its wider dust knot.
void sky_stellar_dust(uint8_t *rgba, int width, int height, int64_t firstRow) {
    if (!rgba || width <= 0 || width > SkyStripMaxWidth || height <= 0 || height > SkyStripMaxHeight) return;
    float *knots = grainTable(0xea7a128f);
    dispatch_apply((height + 31)/32, DISPATCH_APPLY_AUTO, ^(size_t batch) {
        int start = (int)batch*32;
        for (int j = start; j < height && j < start+32; ++j) {
            Pixel *row = (Pixel *)rgba + (size_t)j*width;
            uint32_t y = (uint32_t)firstRow + (uint32_t)j;
            uint32_t base = 982634u + y*51177236u;
            for (int i = 0; i < width; ++i) {
                float gold = row[i].r/255.f, blue = row[i].g/255.f;
                float lightness = 128 + row[i].b/1.5f;
                float column = gold+blue;
                float beam = unit((lightness-182)/74);
                uint32_t seed = scatter(base + i*0xf357u);
                float coarse = knots ? noise(knots,i*.46f,(y&65535)*.453125f) : 0;
                float odds = column*(.52f+.16f*coarse+.21f*column);
                float hit = random01(&seed)<odds;
                float face = random01(&seed);
                float flare = smooth(.31f,.94f,coarse);
                float spread = unit(.87f*column+.47f*beam*beam);

                // The same grains carry colour and reflect light. With no dust
                // neither the seeded sample nor the knot changes a pixel.
                float grains = 1 + column*(.27f*(hit-odds)+.34f*coarse);
                float value = lightness + 6*square(beam) + column*((4+12*face)*hit-6*odds+7*coarse)
                    + column*(.25f+.97f*beam)*spread*(square(flare)*56+hit*square(square(face))*61);
                row[i] = (Pixel){byte(shoulder(value+(31*gold-15*blue)*grains)),
                                 byte(shoulder(value)),
                                 byte(shoulder(value+(-31*gold+19*blue)*grains)),255};
            }
        }
    });
    free(knots);
}
