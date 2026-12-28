#ifndef DIARY_SKY_BRIDGE_H
#define DIARY_SKY_BRIDGE_H
#include <stdint.h>

// All surfaces are caller-owned, premultiplied sRGB, RGBA8 in top-to-bottom order.
typedef enum { SkyNebula, SkyGalaxy, SkyFragments } SkyPlate;
typedef enum { SkyStar, SkyNacre, SkyHalo, SkyDayStar } SkyStamp;
typedef enum { SkyCloudEdge, SkyRayEdge, SkyFacetEdge } SkyRim;
typedef enum {
    SkyEclipse, SkySolstice, SkyCluster, SkySunCluster, SkyComet, SkySpiral,
    SkyLeaf, SkyOpal, SkyPrism, SkyGilt, SkySurfaceLight, SkyRefraction, SkyDawn, SkyHorizon
} SkyEmblem;
void sky_emblem(uint8_t *rgba, int side, SkyEmblem figure, uint32_t seed, int variant);
// firstRow is signed and absolute. Every overlapping row is identical, including the bloom.
int sky_paint_strip(uint8_t *rgba, int width, int height, int span, SkyPlate plate,
                    uint64_t seed, int64_t firstRow, int wide, int (^cancelled)(void));
typedef struct { float x, offset; } SkyLanding;
SkyLanding sky_landing(const uint8_t *rgba, int width, int height, int span, SkyPlate plate,
                       int row, float preferredX, float minOffset, float maxOffset);
void sky_wind(float *slopes);
// Metal RG16Float uses the same binary16 channels on Intel and Apple silicon.
// Swift's Float16 is unavailable on Intel Macs.
static inline uint16_t sky_wind_channel(float slope) {
    return __builtin_bit_cast(uint16_t, (__fp16)slope);
}
SkyLanding sky_sunlit_site(const uint8_t *rgba, int w, int h, int span, int row, float x,
                            float low, float high, int firstLight);
void sky_paint_stamp(uint8_t *rgba, int side, SkyStamp stamp, uint32_t seed);
typedef struct { float x, y, angle, weight; uint32_t day; } SkyDustAnchor;
typedef struct {
    float x, y, along, across, birth, launch, arrival, warmth, depth, fire;
    float pace, bend, bias;
    int destination;
} SkyGrain;
void sky_scatter_wisps(SkyGrain *field, int grains, int width, int height,
                       const SkyDustAnchor *anchors, int count, uint32_t seed);
void sky_paint_wisps(uint8_t *rgba, int width, int height, const SkyDustAnchor *anchors, int count,
                     const SkyGrain *field, int grains, float phase, float scale, int sunlit);
int sky_dust_can_light(const SkyDustAnchor *anchors, int count, const SkyGrain *field, int grains, float phase);
void sky_paint_rim(uint8_t *rgba, int side, const uint8_t *source, int width, SkyRim stamp);
void sky_paint_trace(uint8_t *rgba, int side, const uint8_t *field, int width, int height,
                     int span, float x, float y, float angle, uint32_t seed, int cloudEdges);

typedef struct { float x, y, scale; } SkyDayRow;
typedef struct { SkyDayRow current, previous; float transition; } SkyLightRow;
int sky_first_light(uint8_t *rgba, int width, int height, const SkyLightRow *rows,
                    float period, int (^cancelled)(void));
void sky_stellar_dust(uint8_t *rgba, int width, int height, int64_t firstRow);
void sky_daylight_row(uint8_t *rgba, int width, const uint8_t *data, int w, int h,
                      SkyDayRow current, SkyDayRow previous, float transition, int wideCloud);
typedef struct { double row; float x; uint32_t seed; } SkyCloudSite;
int sky_cloud_strip(uint8_t *rgba, int width, int height, const uint8_t *data, int w, int h,
                    const SkyLightRow *rows, const SkyCloudSite *sites, int count,
                    uint32_t seed, int64_t firstRow, int (^cancelled)(void));
void sky_ginkgo_row(uint8_t *rgba, int width, const uint8_t *data, int w, int h,
                    SkyDayRow leaf, float x, float dy);
#endif
