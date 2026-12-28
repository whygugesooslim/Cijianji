#include "SkyBridge.h"
#include <dispatch/dispatch.h>
#include <math.h>
#include <stdlib.h>
#include <string.h>

#include "SkyBrush.h"
#include "SkyComposition.h"

typedef struct {
    float *noise;
    float hand, turn, swell, lean, tide, rise, origin;
} Scene;
// span is one phone width. Paint real scenery outside it for a continuous pullback.
typedef struct {
    int w, h, span, length, blend, reused, wide;
    int64_t first, base;
    uint64_t seed;
    Pixel *pixels;
    Scene *scenes;
    SkyPlate plate;
    int (^cancelled)(void);
} Field;
static inline int stopped(const Field *f) { return f->cancelled && f->cancelled(); }

// A point in the sky is addressed by installation, theme and signed world row.
// Fold to a 32-bit PRNG only after mixing both halves of the address.
static inline uint32_t address(uint64_t seed, int64_t index) {
    uint64_t z=seed+UINT64_C(0x9e3779b97f4a7c15)*(uint64_t)index;
    z=(z^(z>>30))*UINT64_C(0xbf58476d1ce4e5b9);
    z=(z^(z>>27))*UINT64_C(0x94d049bb133111eb);
    return (uint32_t)(z^(z>>31));
}

static inline int64_t blockOf(int64_t row, int length) {
    return row/length-(row%length < 0);
}

// Map nonnegative radiance to 8-bit output without hard-clipping bright ridges.
// At 1 / exposure the response reaches ~63% of full scale.
static inline float tone(float c) {
    const float exposure = .0052f;
    return 255 * (1 - expf(-exposure*c));
}

static Pixel nebula(const float *t, float x, float y, float pulse, float grit, int wide) {
    float p = fbm(t, x*2.4f+2, y*2.4f+14, 6,.51f,0);
    float q = fbm(t, x*2.4f-12, y*2.4f-1, 6,.51f,0);
    float u=x+.12f*p, v=y+.12f*q;
    float m=fbm(t,3.45f*u+6,3.45f*v-1.4f,7,.54f,0);
    float n=fbm(t,3.45f*u+24,3.45f*v+8.3f,7,.54f,0);
    u+=.13f*m; v+=.13f*n;
    float a0=fbm(t,5.2f*u+3.4f,5.2f*v+16,6,.56f,0);
    float s=fbm(t,6.4f*u-6.8f,6.4f*v+5.9f,7,.57f,0);
    float a=fbm(t,3.2f*u+.55f*a0,3.2f*v+.58f*s,7,.6f,0);
    float b=fbm(t,8*u-.34f*s+9,8*v+.3f*a0,6,.61f,0);
    float h=fbm(t,13*x-3,13*y+2,6,.59f,0);
    float X=x+.08f*m+.05f*p+.025f*s, Y=y+.08f*n+.05f*q+.025f*a0;
    float cold=0,warm=0,blue=.17f,density=.326f;
    for (size_t i=0; i<sizeof(clouds)/sizeof(Volume); ++i) {
        const Volume *c = &clouds[i];
        // Only the broad colour palette has a phase. Each independent noise
        // field enters it from a different height and direction.
        const float period = stage * aspect;
        float dy = (c->density ? y : Y) - c->y;
        dy = (dy - nearbyintf(dy * (1.f / period)) * period) / c->height;
        if (fabsf(dy)>3.2f) continue;
        float weight=glow(((c->density ? x : X)-c->x)/c->width,dy);
        cold+=weight*c->cool; warm+=weight*c->warm; blue+=weight*c->shade; density+=weight*c->density;
    }
    float light=limit(.5f+.38f*p+.46f*m+.32f*b+.2f*h,0,1.5f);
    float shadow=limit(1.04f-.16f*h+.79f*n-.62f*p+.24f*b+.23f*s+.18f*a,.035f,1.2f);
    float line=fabsf(s+.31f*a0-.21f*n+.14f*h-m*.87f+.25f);
    float fire=expf(-line*3.2f)+.82f*expf(-line*17);
    float ridge=fabsf(a+.24f*n-.51f*a0+.12f*b);
    float flame=expf(-ridge*3.3f)+.53f*expf(-ridge*17);
    float cl=limit(.37f+.4f*a+.47f*s+.37f*a0+.14f*h+.16f*b,.015f,1.7f);
    float c1=cold*(.28f*cl+.52f*cl*cl+(.19f+.87f*light)*flame+.09f*fire);
    float w1=warm*(.15f*cl+.63f*cl*cl+(.34f+.56f*light)*fire+.12f*flame);
    float v1=blue*(.13f+.47f*light*light+.19f*fire+.15f*flame);
    float shine=unit(.52f-.51f*q+.58f*a0+.45f*m+.093f*pulse);
    density*=(.96f-.094f*pulse)*shadow*(.89f+.22f*grit)*limit(.93f+.57f*q+.3f*m+.21f*a0,.12f,1.35f);
    float ice=(c1*(.64f+.30f*shine)+.18f*c1*c1+.51f*v1)*density;
    float heat=(.58f*w1+.22f*w1*w1)*density;
    // Faint backlit vapour in the deepest folds. Follow the fine noise and
    // local colour rather than lifting the black level of the entire field.
    float veil=bell((X+.075f*a-.06f*n)*3.37f)*smooth(.29f,.035f,ice+heat);
    veil*=.017f+.063f*unit(.53f+.34f*b+.23f*m+.19f*h+.23f*flame);
    float warmth=.21f+.58f*w1/(.42f+c1+w1);
    ice+=veil*(1-warmth);
    heat+=veil*warmth;
    if (wide) {
        // Silver light coming through the near bank. The scallops face
        // upstream, while their shadow falls on the distant ink wash.
        float u0=4.6f*x+.65f*y+.18f*p+.11f*m+12, v0=6.1f*y-1.7f*x+.22f*q+.10f*n+13;
        float front=fbm(t,u0,v0,7,.63f,1);
        float west=fbm(t,u0-.24f,v0+.25f,3,.55f,1), east=fbm(t,u0+.32f,v0-.13f,3,.55f,1);
        float lobes=fbm(t,1.86f*u0+.23f*h,1.65f*v0+.19f*a0,5,.53f,1);
        float mass=front+.25f*n+.09f*h+.064f*b-.06f*a-.35f*fabsf(lobes)+.15f;
        float body=smooth(-.115f,.43f,mass), transmission=.096f+.904f*square(1-body);
        float edge=bell((mass-.12f)*6.2f);
        float sky=(ice+heat)*.26f+.285f*(cold+warm)+.088f*blue;
        float key=smooth(-.14f,.42f,front-west), fill=smooth(-.14f,.52f,front-east);
        float soft=unit(.53f+.52f*front-.72f*east+.24f*h-.35f*fabsf(lobes));
        float scatter=sky*(edge*(1.09f+.12f*h)+body*(.042f+.79f*soft*soft))*(.87f+.26f*grit);
        float tint=smooth(-.59f,.70f,.11f+cold-1.08f*warm+.13f*q-.12f*a);
        ice=ice*transmission*.94f+scatter*(.17f+.86f*tint)*(.17f+1.28f*key+.42f*fill);
        heat=heat*transmission*1.23f+scatter*(.94f-.83f*tint)*(.15f+1.26f*fill+.26f*key);
        float halo=unit((ice+heat-.90f)*.44f);
        return (Pixel){byte(1+tone(89*ice+248*heat+82*halo)),byte(2+tone(153*ice+165*heat+96*halo)),
                       byte(5+tone(218*ice+77*heat+106*halo)),255};
    }
    float halo=unit((ice+heat-.84f)*.5f);
    return (Pixel){byte(1+tone(108*ice+236*heat+80*halo)),byte(2+tone(156*ice+157*heat+85*halo)),
                   byte(4+tone(207*ice+87*heat+94*halo)),255};
}

static void cloudRow(const Field *field, const Scene *scene, Pixel *row, int j, uint32_t seed) {
    int w=field->span;
    float y=(float)j/w-1.03125f;
    float pulse=sinf(2*tau*y*w/field->length+scene->tide);
    float shift=.062f*sinf(4.83f*y+scene->turn)+.028f*sinf(2.17f*y+scene->swell);
    float stretch=1+.079f*cosf(y*3.26f+scene->lean);
    y+=.066f*sinf(3.39f*y+scene->turn)+.031f*cosf(2.4f*y+scene->tide);
    y=scene->origin+scene->rise*y;
    for (int i=0;i<field->w;++i) {
        float x=scene->hand*(i-.5f*field->w)/w, grit=random01(&seed);
        row[i]=nebula(scene->noise,x*stretch+shift,y+scene->lean*x,pulse,grit,field->wide);
    }
}

static void galaxyRow(const Field *field, const Scene *scene, Pixel *row, int j, uint32_t seed) {
    const float *f=scene->noise;
    int w=field->w;
    float theta=tau*j/field->length+scene->turn, cs=cosf(theta), sn=sinf(theta);
    float slope=.143f*sinf(3*theta+scene->swell)+.117f*cosf(2*theta-.34f)+.13f*cosf(5*theta+1.04f)+.023f;
    float spread=.31f+.095f*cosf(4*theta+.36f)+.047f*sinf(6*theta+scene->tide);
    float height=.77f+.226f*cosf(4*theta+1.43f)+.13f*sinf(2*theta);
    if (field->wide) {
        spread *= 1.12f;
        height = .40f+.71f*height;
    }
    float roll=.37f*sinf(theta*7), offset=.25f*sinf(theta*4-.68f), mist=.23f*cosf(4*theta+2.1f);
    for (int i=0;i<w;++i) {
        float screen=scene->hand*(i+.5f-.5f*w)/field->span, reach=fabsf(screen)*2;
        float x=screen*(1.095f+.121f*reach*reach), fringe=smooth(.86f,1,reach);
        float bx=(1.07f+.81f*x)*cs, by=(1.07f+.81f*x)*sn;
        float a=fbm(f,2.8f*bx+8,2.8f*by+6,5,.54f,1),b=fbm(f,3.2f*bx,3.2f*by+1,5,.54f,1);
        float X=bx+.102f*a,Y=by+.093f*b;
        float m=fbm(f,5.4f*X,5.4f*Y,6,.57f,1),q=fbm(f,6.6f*X+14,6.6f*Y+8,5,.59f,1);
        float v=X+.045f*m,u=Y+.07f*q;
        float lump=fbm(f,13.4f*v+1,13.4f*u+1,6,.6f,1),detail=fbm(f,41*v,41*u,4,.57f,1);
        float range=reach+.102f*b+.064f*m-.078f*a+.03f*q;
        float rim=smooth(.356f,1,range),focus=limit(1-.60f*rim-.162f*fringe,.165f,1);
        float dense=.34f+.66f*smooth(1.09f,.46f,range);
        float k=(x-slope+.12f*a+.095f*b+.073f*m+.048f*q-.015f*lump)/spread;
        float channel=bell(k), band=bell((k-roll-.4f*m)*1.84f), plume=bell((x+.63f*slope-.19f*b+.08f*m)/.39f);
        float gap=.87f*expf(-fabsf(k-.41f*m-.59f*q+.44f*lump+.08f*detail-offset)*3.7f);
        float dust=limit(.67f+.46f*m+.48f*a-.58f*q+.26f*detail+.18f*lump,.15f,1.5f);
        float cloud=.192f*plume+.42f*channel+.29f*band+.119f*bell(k*.56f)+.17f*plume*bell((a-.2f*b+.38f*m+.08f*x)*3.2f);
        float shape=limit(.69f+.74f*m+.43f*q+.53f*lump+.34f*detail+.17f*b,.07f,1.47f);
        float gas=height*cloud*shape*(1-gap)*(.085f+.915f*focus);
        float haze=limit(.4f*plume+.32f*channel+.20f*band,.03f,1);
        float wisps=unit(.45f+.52f*a-.62f*q+.18f*b+.33f*detail+.24f*lump)*rim*(1-.6f*fringe);
        float veil=gas*gas*109+gas*25+14*haze*(.68f+.32f*focus)+wisps*4.5f;
        // Fine scattered light survives in thin parts of a dust lane. Preserve
        // the cut through its centre and the deep sky outside the plume.
        float scattering=cloud*(.68f+.32f*dust)*dense*(1-.65f*gap)*smooth(.32f,.06f,gas);
        veil+=11.5f*scattering;
        // Relative star density, calibrated against sky_landing's luminance
        // ranges. The base survives outside the band. gas^1.5 concentrates
        // specks in the arms and the lane term fades to zero at a full gap.
        const float floorDensity=.036f, rimDensity=.074f, armDensity=1.014f, laneDensity=.404f;
        const float densityGain=1.06f;
        float mass=(floorDensity+rimDensity*wisps+armDensity*gas*sqrtf(gas)
                    +laneDensity*cloud*dust*(1-gap)*dense)*densityGain;
        mass+=.06f*scattering;
        float tint=unit(.45f+.35f*a+.19f*b+.28f*q-.14f*lump-.16f*k+mist);
        float grain=random01(&seed), p=random01(&seed);
        float stardust=grain<.43f*mass ? (.16f+1.21f*square(p*p))*fminf(1,sqrtf(mass))*179*(.4f+.60f*dense)*(1-.31f*fringe) : 0;
        if (field->wide) {
            // A bright pocket resolves into finer dust along the arm. Keep
            // darkness in the fissures instead of a uniform veil of points.
            float thread=smooth(.02f,.75f,gas+.22f*lump+.11f*detail)*(1-.7f*gap);
            float arm=(.28f+.72f*thread)*(.64f+.36f*dense);
            float tail=(.32f*channel+.55f*plume+.13f*band)*(.24f+.76f*dust)*(1-.91f*gap);
            float wake=smooth(.05f,.78f,.56f+q*.34f-.52f*detail+.35f*b+.21f*lump);
            float cluster=tail*wake;
            stardust*=.76f+.5f*arm;
            stardust+=smooth(.665f,.93f,grain)*square(p)*cluster*204;
            veil=veil*(.87f+.12f*thread)+11*scattering+4*thread+27*cluster;
        }
        float grit=(random01(&seed)-.5f)*(1+gas*13);
        float silver=veil*(1.11f-tint),gold=veil*tint*.85f;
        float spark=unit(tint+.45f*(random01(&seed)-.55f));
        row[i]=(Pixel){byte(3+.41f*silver+1.29f*gold+stardust*(.55f+.83f*spark)+grit),
                       byte(5+.72f*silver+.88f*gold+stardust*(.8f+.2f*spark)+grit),
                       byte(10+1.18f*silver+.42f*gold+stardust*(1.18f-.52f*spark)+grit),255};
    }
}

static inline float fog(const float *t, float x, float y) {
    return noise(t,x,y)*.58f + noise(t,x*2.14f+4.5f,y*2.14f)*.27f + noise(t,x*4.7f,y*4.7f+4)*.11f
        + noise(t,x*10.21f,y*10.21f)*.05f;
}

static void fragmentRow(const Field *field, const Scene *scene, Pixel *row, int j, uint32_t seed) {
    const float *t=scene->noise;
    float y=((j+.5f)/field->length+scene->turn/tau)*stage;
    float phase=tau*y/stage+.45f, sn=sinf(phase),cs=cosf(phase);
    float flow=.065f*cosf(8.21f*y+scene->swell);
    y+=.043f*sinf(5.42f*y+scene->tide);
    for(int i=0;i<field->w;++i) {
        float x=.5f+scene->hand*(i+.5f-.5f*field->w)/field->span+flow,a=(.436f+.81f*x)*cs,b=(.436f+.81f*x)*sn;
        float m=fog(t,a*1.93f+7.7f,b*1.93f-11.3f);
        float n=fog(t,a*1.75f+24.31f,b*1.75f+1.3f);
        float mist=fog(t,4.35f*a+.68f*n,4.35f*b+.95f*m);
        float u=x+.082f*m+.033f*mist,v=y+.036f*n+.021f*mist;
        float red=0,green=0,blue=0;
        for(size_t k=0;k<sizeof(banks)/sizeof(Bank);++k) {
            const Bank *p=&banks[k];
            float delta=v-p->y;
            delta-=roundf(delta/stage)*stage;
            float amount=glow((u-p->x)/p->width,(delta+(u-p->x)*p->slope)/p->height);
            red+=amount*p->r; green+=amount*p->g; blue+=amount*p->b;
        }
        float cool=limit(.78f+.4f*mist+.24f*m+.22f*n,.294f,1.32f);
        float warm=limit(.826f+.417f*mist+.17f*m-.18f*n,.318f,1.25f);
        float transmission=.87f+.12f*mist+.112f*m;
        float silk=fabsf(fbm(t,12*a+2*m,12*b+2*n,6,.55f,1));
        float lace=expf(-silk*8)*(4+8*unit(.44f+m));
        if (field->wide) {
            // Let the amber and blue banks show through each other in the
            // distance, leaving the sharpest edges for the nearby fragments.
            float depth=unit(.53f+.74f*mist+.31f*n);
            transmission*=.69f+.45f*depth;
            float reach = v+.19f*u + .092f*mist + .046f*m;
            float axis = sinf((tau*3/stage)*reach+scene->swell+u*1.56f);
            float veil = fbm(t,11*a+mist,7*b-.7f*n,5,.59f,0);
            float belt = bell((axis+.22f*veil+.21f*n)*2.8f);
            float fold = bell((axis+.35f+.38f*veil-.12f*m)*5.1f);
            float drift = (.54f*belt+.53f*fold)*unit(.49f+.48f*mist+.30f*veil+.22f*n);
            float amber = unit(.54f+.61f*mist-.53f*n-.38f*m);
            float p = random01(&seed);
            float dust = square(square(square(p)))*(8+184*drift);
            float light = drift*(16+22*veil)+dust;
            red += light*(.32f+.88f*amber);
            green += light*(.65f+.26f*amber);
            blue += 5+7*depth+light*(1.09f-.48f*amber);
            lace *= .71f+drift;
        }
        row[i]=(Pixel){byte(4+red*warm*transmission+lace*.66f),
                       byte(6+green*(warm+cool)*.5f*transmission+lace*.82f),
                       byte(10+blue*cool*transmission+lace),255};
    }
}

static inline void add(Pixel *p, float s, float warmth) {
    p->r=byte(p->r+s*mix(.692f,1,warmth));
    p->g=byte(p->g+s*.862f);
    p->b=byte(p->b+s*mix(1,.637f,warmth));
}

// Star brightness must come from the unlit sky. Snapshot just the nine rows
// touched by a bright star, so earlier specks cannot affect a later strip.
static void stardust(Field *f) {
    int w=f->w, h=f->h;
    uint8_t light[9][SkyStripMaxWidth];
    const float perRow=(float)w/(f->wide ? (f->plate==SkyFragments ? 36 : f->plate==SkyGalaxy ? 52 : 84)
                                         : (f->plate==SkyFragments ? 29 : 75));
    for (int y=-8;y<h;++y) {
        if (y+8<h) for (int x=0;x<w;++x) light[(y+8)%9][x]=f->pixels[(y+8)*w+x].g;
        if (y<0) continue;
        if ((y&31)==0 && stopped(f)) return;
        uint32_t seed=address(f->seed^39174u,f->first+y);
        int count=(int)(perRow+random01(&seed));
        for (int i=0;i<count;++i) {
            int x=(int)(random01(&seed)*w)%w;
            float brightness=unit(light[y%9][x]/90.f);
            float edge=smooth(0,.12f,(fminf(x,w-1-x)-(w-f->span)*.5f)/f->span);
            float factor=f->plate==SkyGalaxy ? .28f+.72f*edge : f->plate==SkyFragments ? .46f+.86f*brightness : .23f+.55f*brightness;
            float power=(14+190*powf(random01(&seed),3))*factor;
            float tint=unit(.02f+.93f*random01(&seed));
            float size=powf(random01(&seed),8);
            if (f->wide) {
                power*=f->plate==SkyGalaxy ? .66f+.39f*brightness : .88f;
                size*=f->plate==SkyGalaxy ? .74f : .81f;
            }
            if (f->plate==SkyFragments && random01(&seed)>.15f+.99f*brightness) continue;
            add(&f->pixels[y*w+x],power,tint);
            if (size<.33f || power<42) continue;
            int extent=(int)(size*7)+1;
            for (int dy=-extent;dy<=extent;++dy) for (int dx=-extent;dx<=extent;++dx) {
                if (x+dx<0 || x+dx>=w || y+dy<0 || y+dy>=h) continue;
                float d=(dx*dx+dy*dy)/(size*size);
                float amount=power*(.82f*expf(-d*1.12f)+.202f*expf(-d*.087f));
                add(&f->pixels[(y+dy)*w+(x+dx)],amount,tint);
            }
        }
    }
}

static void paintLine(const Field *f, const Scene *scene, Pixel *out, int j, uint32_t seed) {
    switch (f->plate) {
        case SkyNebula: cloudRow(f,scene,out,j,seed); break;
        case SkyGalaxy: galaxyRow(f,scene,out,j,seed); break;
        case SkyFragments: fragmentRow(f,scene,out,j,seed); break;
    }
}

static void paintRows(void *context, size_t slice) {
    const Field *f=context;
    if (stopped(f)) return;
    Pixel next[SkyStripMaxWidth];
    int first=f->reused+(int)slice*16;
    for (int i=first;i<f->h && i<first+16;++i) {
        int64_t y=f->first+i, block=blockOf(y,f->length);
        int j=(int)(y-block*f->length);
        const Scene *scene=f->scenes+(block-f->base);
        Pixel *row=f->pixels+i*f->w;
        uint32_t seed=address(f->seed,y);
        paintLine(f,scene,row,j,seed);
        int ahead=f->length-j;
        if (ahead>=f->blend) continue;
        paintLine(f,scene+1,next,-ahead,seed);
        // Vary the overlap along the ridges instead of laying a straight edge
        // across the phone. Both scenes extend beyond their nominal limits.
        float t=1-(float)ahead/f->blend;
        for (int x=0;x<f->w;++x) {
            float grain=noise(scene->noise,4.f*x/f->span,1.9f*t);
            float a=curve(t+(.68f*t*(1-t))*grain);
            Pixel l=row[x], r=next[x];
            row[x]=(Pixel){byte(mix(l.r,r.r,a)),byte(mix(l.g,r.g,a)),byte(mix(l.b,r.b,a)),255};
        }
    }
}

// Screen-blend two low-frequency copies for soft bloom.
static int bloom(Field *f, int bin, float strength) {
    // Anchor the filter grid to world rows even for a negative starting row.
    int w=f->w,h=f->h,offset=(int)(f->first-blockOf(f->first,bin)*bin);
    int cols=(w+bin-1)/bin,rows=(h+offset+bin-1)/bin;
    Pixel *small=calloc((size_t)rows*cols,sizeof(Pixel));
    if (!small) return 0;
    int cell=0;
    for (int top=-offset;top<h;top+=bin) for (int left=0;left<w;left+=bin) {
        const int begin=top<0 ? 0 : top;
        const int bottom=top+bin<h ? top+bin : h;
        const int right=left+bin<w ? left+bin : w;
        const int n=(bottom-begin)*(right-left);
        int red=0,green=0,blue=0;
        for(int y=begin;y<bottom;++y) for(int x=left;x<right;++x) {
            Pixel p=f->pixels[y*w+x];
            red+=p.r; green+=p.g; blue+=p.b;
        }
        small[cell++]=(Pixel){red/n,green/n,blue/n,255};
    }
    // The filter grid is complete. Each worker now writes only its own rows.
    dispatch_apply((h+15)/16, DISPATCH_APPLY_AUTO, ^(size_t slice) {
        if (stopped(f)) return;
        int start=(int)slice*16;
        for (int y=start; y<h && y<start+16; ++y) {
            int t=2*(y+offset)+1-bin, base=(int)blockOf(t,2*bin);
            float v=(float)(t-base*2*bin)/(2*bin);
            int a=base<0 ? 0 : base, b=base+1<rows ? base+1 : rows-1;
            for(int x=0;x<w;++x) {
                float fx=limit((x+.5f)/bin-.5f,0,cols-1);
                int l=(int)fx, r=l+1<cols?l+1:l;
                float u=fx-l;
                const uint8_t *aa=(const uint8_t *)&small[a*cols+l], *ab=(const uint8_t *)&small[a*cols+r];
                const uint8_t *ba=(const uint8_t *)&small[b*cols+l], *bb=(const uint8_t *)&small[b*cols+r];
                uint8_t *p=(uint8_t *)&f->pixels[y*w+x];
                for(int k=0;k<3;++k) {
                    float value=mix(mix(aa[k],ab[k],u),mix(ba[k],bb[k],u),v);
                    p[k]=byte(p[k]+(1-p[k]/255.f)*strength*value);
                }
            }
        }
    });
    free(small);
    return !stopped(f);
}

int sky_paint_strip(uint8_t *rgba, int width, int height, int span, SkyPlate plate,
                    uint64_t seed, int64_t firstRow, int wide, int (^cancelled)(void)) {
    if (!rgba || span<64 || width<span || height<1 || width>SkyStripMaxWidth || height>SkyStripMaxHeight ||
        firstRow<INT64_MIN/2 || firstRow>INT64_MAX/2 || plate<SkyNebula || plate>SkyFragments) return 0;
    // The halo covers both blur kernels and the largest star. Keep the temporary
    // working surface bounded while painting a long jump or initial view.
    enum { pad = 68, overlap = 2*pad, batch = 672 };
    size_t rowBytes=(size_t)width*sizeof(Pixel);
    int rows=(height<batch ? height : batch)+overlap;
    int length=(int)roundf(span*aspect*stage), blend=(int)roundf(span*.49f);
    int64_t base=blockOf(firstRow-pad,length);
    int count=(int)(blockOf(firstRow+height+pad+blend,length)-base)+1;
    Field f={.w=width,.span=span,.length=length,.blend=blend,.base=base,.wide=wide,
             .seed=seed^((uint64_t)(plate+1)*UINT64_C(0xd1b54a32d192ed03)),.plate=plate,.cancelled=cancelled};
    if (stopped(&f)) return 0;
    int result=0;
    f.scenes=calloc((size_t)count,sizeof(Scene));
    if (!f.scenes) return 0;
    f.pixels=malloc(rowBytes*(rows+(height>batch ? overlap : 0)));
    if (!f.pixels) goto finish;
    for (int i=0;i<count;++i) {
        uint32_t r=address(f.seed,base+i);
        Scene *scene=f.scenes+i;
        scene->noise=grainTable(scatter(r));
        if (!scene->noise || stopped(&f)) goto finish;
        scene->hand=random01(&r)<.5f ? -1 : 1;
        scene->turn=tau*random01(&r);
        scene->swell=tau*random01(&r);
        scene->tide=tau*random01(&r);
        scene->lean=(random01(&r)-.5f)*.38f;
        scene->rise=random01(&r)<.5f ? -1 : 1;
        scene->origin=random01(&r)*stage*aspect;
    }
    for (int offset=0;offset<height;offset+=batch) {
        if (stopped(&f)) goto finish;
        int amount=height-offset>batch ? batch : height-offset;
        f.first=firstRow+offset-pad;
        f.h=amount+overlap;
        // Adjacent passes share two margins. Save the unfiltered rows before
        // either bloom or stardust changes them. Filter both margins normally.
        Pixel *tail=f.pixels+rows*width;
        f.reused=offset ? overlap : 0;
        if (f.reused) memcpy(f.pixels,tail,overlap*rowBytes);
        dispatch_apply_f((size_t)(f.h-f.reused+15)/16,DISPATCH_APPLY_AUTO,&f,paintRows);
        if (stopped(&f)) goto finish;
        if (offset+amount<height) memcpy(tail,f.pixels+amount*width,overlap*rowBytes);
        if (plate!=SkyFragments && (!bloom(&f,plate==SkyNebula?8:5,plate==SkyNebula?.18f:.245f)
                                   || !bloom(&f,30,plate==SkyNebula?.18f:.26f))) goto finish;
        stardust(&f);
        if (stopped(&f) || (plate==SkyFragments && !bloom(&f,6,.15f))) goto finish;
        memcpy(rgba+offset*rowBytes,f.pixels+pad*width,amount*rowBytes);
    }
    result=!stopped(&f);
finish:
    free(f.pixels);
    for (int i=0;i<count;++i) free(f.scenes[i].noise);
    free(f.scenes);
    return result;
}
