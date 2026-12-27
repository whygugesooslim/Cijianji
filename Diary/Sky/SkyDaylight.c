#include "SkyBridge.h"
#include "SkyBrush.h"
#include <dispatch/dispatch.h>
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

// An isolated dark speck in the pale cloud spans several points in a wide
// window. Sample the surrounding vapour only when all four directions are
// lighter. A shadow that continues along a fold keeps its full depth.
static Pixel cloudSample(Pixel color, const Pixel *p, int w) {
    if (color.r < color.b || color.g < 150) return color;
    Pixel l = p[-5], r = p[5], u = p[-5*w], d = p[5*w];
    float floor = fminf(fminf(l.g, r.g), fminf(u.g, d.g));
    float blend = smooth(4, 16, floor-color.g);
    if (blend == 0) return color;
    return (Pixel){byte(mix(color.r,(l.r+r.r+u.r+d.r)*.25f,blend)),
                   byte(mix(color.g,(l.g+r.g+u.g+d.g)*.25f,blend)),
                   byte(mix(color.b,(l.b+r.b+u.b+d.b)*.25f,blend)),255};
}

// Fixed source coordinates for a world row. Reflect the thin side margins
// that appear while pinching, and interpolate the material across its ends.
static Pixel daylightSample(const Pixel *p, int w, int h, SkyDayRow r, float x, int wideCloud) {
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
    if (wideCloud && left>=5 && left<w-5 && top>=5 && top<h-5) {
        return cloudSample(out,l+left,w);
    }
    return out;
}

void sky_daylight_row(uint8_t *rgba, int width, const uint8_t *data, int w, int h,
                      SkyDayRow current, SkyDayRow previous, float transition, int wideCloud) {
    const Pixel *src = (const Pixel *)data;
    Pixel *out = (Pixel *)rgba;
    for (int i=0;i<width;i++) {
        float x = ((i+.5f)/width-.5f)*1.2f;
        Pixel p = daylightSample(src,w,h,current,x,wideCloud);
        if (transition<1) {
            Pixel q = daylightSample(src,w,h,previous,x,wideCloud);
            p = daylightJoin(p, q, x, current.x, transition);
        }
        out[i] = p;
    }
}

// A bank sits just below a painted opening. The projected lobes overlap
// in depth and are lit from the upper right. The last wash carries the ink.
enum { lobes = 9 };
typedef struct { float x,y,rx,ry,z; } Cap;
typedef struct {
    float x, width, height, yaw, offset, clarity;
    float anchor, tilt, bend;
    Cap cap[lobes];
} CloudBank;

static CloudBank placeCloud(SkyCloudSite site) {
    uint32_t r=site.seed;
    float near=smooth(.025f,.965f,random01(&r));
    float spread=random01(&r);
    float side=site.x<.36f ? -1:site.x>.64f ? 1:(site.seed&8192) ? 1:-1;
    CloudBank b;
    b.x=site.x+side*(.028f+.154f*random01(&r));
    b.width=.325f+.15f*spread+.205f*near;
    b.height=.073f+.145f*near+.061f*random01(&r);
    b.yaw=(random01(&r)-.5f)*.46f;
    b.offset=3+42*random01(&r);
    b.clarity=near;
    float drift=.69f*(random01(&r)-.5f);
    for (int i=0;i<lobes;++i) {
        float u=(i-4)*.226f+.104f*(random01(&r)-.5f);
        float a=.12f+.86f*unit(1-square((u-drift)*1.07f));
        float w=(.21f+.25f*random01(&r))*(.57f+.43f*a);
        float h=a*(.32f+.76f*random01(&r));
        float y=.64f-.61f*h+.28f*(random01(&r)-.5f);
        b.cap[i]=(Cap){u,y,1/w,1/h,random01(&r)};
    }
    b.anchor=site.x;
    b.tilt=b.yaw+.33f*(random01(&r)-.5f);
    b.bend=4.2f*(random01(&r)-.5f);
    return b;
}

// A fold is part of the unlit painting. Its two faces share the bank's
// wind and pigment. Its distance field occupies the unused byte of RGBX.
typedef struct { float depth, cover, ink, mist; } CloudFold;

static float cloudEdge(const CloudFold *fold, float c[3]) {
    if (fold->cover==0) return 0;
    float d=fold->depth, w=fold->ink;
    float body=smooth(-.0045f,.005f,d);
    float sun=.57f*bell((d-.014f)*28)*fold->cover*body;
    float shade=.48f*bell((d+.009f)*28)*fold->cover*(1-body);
    c[0]=mix(mix(c[0],146+w,shade),237+w,sun);
    c[1]=mix(mix(c[1],178+w,shade),236+w,sun);
    c[2]=mix(mix(c[2],216+w,shade),235+w,sun);
    return fold->cover*unit(1-(fabsf(d)+.0028f*fold->mist)/.052f);
}

static void cumulus(const float *t, const CloudBank *b, float x, float y, float ink,
                    float c[3], CloudFold *fold) {
    float along=x-b->anchor, level=y;
    x-=b->x;
    y+=b->yaw*x;
    float u=x/b->width, v=y/b->height;
    // Fade out before culling. A partial paint must never show a cut edge.
    float reach=fmaxf(fabsf(u),fmaxf(v*1.14f,-v+.45f*u*u));
    // Adjacent sites are more than .17 widths apart vertically. Only
    // one fold can reach a pixel, even where several cloud banks overlap.
    int close=fabsf(along)<.17f && fabsf(level)<.08f;
    if (reach>=1.51f && !close) return;
    float a=u*2.61f+b->offset,d=v*1.62f;
    float wind=fbm(t,a,d,5,.57f,1), vapour=fbm(t,a+5.13f,d+4.1f,5,.55f,0);
    a+=.19f*vapour; d+=.22f*wind;
    float curl=fbm(t,a*3.7f,d*3.7f,5,.58f,1);
    float fine=fbm(t,a*13.f+.93f*wind,d*13.f+.65f*curl,4,.53f,0);
    if (close) {
        float drift=fbm(t,17*along+b->offset,3.7f+5*level,3,.49f,0);
        float roll=along*(b->tilt+b->bend*along)+.011f*drift+.015f*wind+.012f*vapour+.008f*curl+.0028f*fine;
        fold->depth=(level+roll)*(b->bend<0 ? 1:-1);
        fold->cover=smooth(.17f,.069f,fabsf(along))*smooth(.08f,.046f,fabsf(level));
        fold->ink=wind*17+curl*19+fine*12+drift*9;
        fold->mist=unit(.29f-.18f*vapour+.52f*curl+.35f*fine);
    }
    u+=.11f*wind+.063f*vapour+.04f*curl+.02f*fine;
    v+=.15f*vapour+.07f*wind+.076f*curl+.032f*fine;
    // Blend normals along the seam where a nearer lobe crosses a distant one.
    float best=-5,light=0,edge=-5;
    for (int i=0;i<lobes;i++) {
        Cap q=b->cap[i];
        float dx=(u-q.x)*q.rx,dy=(v-q.y)*q.ry;
        float section=1-dx*dx-dy*dy;
        float front=section+.49f*q.z;
        if (front>best-.28f) {
            float amount=smooth(-.28f,.28f,front-best);
            light=mix(light,.48f*dx-.90f*dy+.21f*q.z,amount);
            best=fmaxf(best,front);
        }
        edge=fmaxf(edge,section);
    }
    edge+=.33f*curl+.15f*fine+.16f*wind;
    float root=unit(1.16f-u*u);
    edge=fmaxf(edge,1.1f*root-7.2f*square(v-.6f)-.4f+.36f*curl);
    float alpha=smooth(-.41f,.26f,edge)*smooth(1.50f,1.17f,fabsf(u))*smooth(1.39f,.84f,v);
    if (alpha==0) return;
    float peak=smooth(.81f,-.30f,v);
    float key=smooth(-.34f,.85f,light+.27f*curl+.22f*wind+.15f*fine);
    float rim=bell((edge-.067f)*3.8f)*(.31f+.7f*key);
    float lit=unit(.035f+.32f*key+.49f*peak+.46f*rim+.17f*wind+.121f*curl+.109f*fine);
    float face=alpha*smooth(1.51f,1.27f,reach)*(.63f+.36f*b->clarity);
    float fog=(1-b->clarity)*14+ink*17;
    float honey=bell((lit-.74f)*4)*peak;
    c[0]=mix(c[0],143+129*lit+fog+10*honey,face);
    c[1]=mix(c[1],164+93*lit+fog*.71f+4*honey,face);
    c[2]=mix(c[2],201+37*lit+fog*.56f-3*honey,face);
}

int sky_cloud_strip(uint8_t *rgba, int width, int height, const uint8_t *data, int w, int h,
                    const SkyLightRow *rows, const SkyCloudSite *sites, int count,
                    uint32_t seed, int64_t firstRow, int (^cancelled)(void)) {
    if (!rgba || !rows || !data || !sites || count<1 || width<=0 || width>SkyStripMaxWidth ||
        height<=0 || height>SkyStripMaxHeight || w<=0 || h<=0) return 0;
    float *t = grainTable(seed);
    CloudBank *cloud=calloc(count,sizeof(CloudBank));
    if (!t || !cloud) { free(t); free(cloud); return 0; }
    for (int i=0;i<count;i++) cloud[i]=placeCloud(sites[i]);
    dispatch_apply((height+15)/16, DISPATCH_APPLY_AUTO, ^(size_t slice) {
        if (cancelled && cancelled()) return;
        int start=(int)slice*16;
        for (int j=start; j<height && j<start+16; j++) {
            Pixel *row=(Pixel *)rgba+(size_t)j*width;
            SkyLightRow line=rows[j];
            sky_daylight_row((uint8_t *)row,width,data,w,h,line.current,line.previous,line.transition,1);
            double y=(double)firstRow+j+.5;
            float horizon=.5f+.5f*sin(y*6/width);
            // The visible width is 1 / 1.2 of a strip. Subtract the two
            // absolute rows before converting to float, even many years in.
            int lo=0,hi=count;
            while (lo<hi && y-sites[lo].row>.61*width) ++lo;
            while (hi>lo && sites[hi-1].row-y>.61*width) --hi;
            for (int i=0;i<width;i++) {
                Pixel p=row[i];
                float x=.5f+((i+.5f)/width-.5f)*1.2f;
                float wash=unit((p.r-157)/94.f);
                float ray=unit(.076f+.38f*wash+.49f*x+.22f*horizon);
                float streak=smooth(.70f,1.16f,wash);
                float c[3]={65+124*ray+37*streak,144+68*ray+27*streak,206+23*ray+11*streak};
                CloudFold fold={0};
                for (int k=lo;k<hi;k++) {
                    float dy=(float)((y-sites[k].row)*1.2/width);
                    cumulus(t,cloud+k,x,dy,wash-.5f,c,&fold);
                }
                float ridge=cloudEdge(&fold,c);
                row[i]=(Pixel){byte(mix(c[0],p.r,.136f)),byte(mix(c[1],p.g,.136f)),
                               byte(mix(c[2],p.b,.136f)),byte(255*ridge)};
            }
        }
    });
    free(t);
    free(cloud);
    return !cancelled || !cancelled();
}

// At river scale the thinnest veins in the painting disappear between
// samples. Trace a translucent fan through its pigment, leaving water and
// highlights visible even in the folds. One turn per leaf, not per frame.
void sky_ginkgo_row(uint8_t *rgba, int width, const uint8_t *data, int w, int h,
                    SkyDayRow leaf, float x, float dy) {
    const Pixel *src = (const Pixel *)data;
    Pixel *out = (Pixel *)rgba;
    float radius = .30f/fabsf(leaf.scale);
    float angle = leaf.y*tau + .41f*leaf.scale;
    float c = cosf(angle), s = sinf(angle);
    leaf.y -= dy*w/h;
    int left = (int)((.5f+(x-radius)/1.2f)*width);
    int right = (int)ceilf((.5f+(x+radius)/1.2f)*width);
    for (int i=left<0 ? 0 : left;i<right && i<width;i++) {
        float dx = ((i+.5f)/width-.5f)*1.2f-x;
        float u = dx*leaf.scale, v = u*s+dy*c+.091f, z = u*c-dy*s;
        float a = atan2f(z,v), r = sqrtf(z*z+v*v);
        float frill = .005f*sinf(28*a)+.003f*cosf(51*a);
        float edge = .217f-.031f*a*a-.034f*bell((a+.04f)*12)+frill;
        float blade = (1-smooth(1.14f,1.25f,fabsf(a)))*(1-smooth(edge-.01f,edge+.009f,r));
        float stalk = bell((z+.6f*v*v)*225)*smooth(-.16f,-.09f,v)*(1-smooth(0,.02f,v));
        if (blade+stalk<.001f) continue;
        Pixel gold = daylightSample(src,w,h,leaf,dx,0);
        float dust = smooth(-5,40,(float)gold.r-gold.b);
        float vein = square(cosf(25*a+sinf(6*a)+7*r));
        float alpha = blade*(.16f+.19f*dust+.21f*vein)+.44f*stalk;
        Pixel p = out[i];
        out[i] = (Pixel){byte(mix(p.r,250+13*dust,alpha)),byte(mix(p.g,204+20*vein,alpha)),
                         byte(mix(p.b,126+25*vein,alpha)),255};
    }
}
