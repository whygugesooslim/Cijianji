#include "SkyBridge.h"
#include <dispatch/dispatch.h>
#include <math.h>
#include <stdlib.h>
#include <string.h>

#include "SkyBrush.h"

typedef struct {
    float *noise;
    float hand, turn, swell, lean, tide, rise, origin;
} Scene;
// span is one phone width. Paint real scenery outside it for a continuous pullback.
typedef struct {
    int w, h, span, length, blend;
    int64_t first, base;
    uint64_t seed;
    Pixel *pixels;
    Scene *scenes;
    SkyPlate plate;
    int (^cancelled)(void);
} Field;
static inline int stopped(const Field *f) { return f->cancelled && f->cancelled(); }
static const float stage = 2.555f;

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

// Sculpt the cloud's large warm and cool volumes independently of the fine ridges.
typedef struct { float x, y, width, height, cool, warm, shade, density; } Volume;
static const Volume clouds[] = {
    {-.1,-.94,.29,.29,.638,0,0,0}, {.267,-.897,.27,.195,0,.65,0,0},
    {-.237,.994,.31,.392,.21,.81,0,0}, {.23,1.205,.269,.35,1.05,.37,0,0},
    {.013,1.754,.285,.229,.424,.865,0,0}, {.254,2.014,.36,.344,0,.776,0,0},
    {-.194,2.452,.29,.32,.91,.142,0,0}, {-.07,2.906,.45,.36,.736,.53,0,0},
    {.229,3.432,.27,.266,.87,0,0,0}, {-.166,3.531,.213,.28,0,1.159,0,0},
    {.238,-.352,.246,.301,1.27,0,0,0}, {-.254,.24,.19,.189,1.23,0,0,0},
    {.083,.519,.238,.278,.975,0,0,0}, {-.049,.635,.266,.24,.56,0,0,0},
    {.137,3.749,.26,.24,.71,0,0,0},
    {-.218,-.234,.262,.296,0,1.16,0,0}, {.236,.24,.244,.256,0,1.24,0,0},
    {-.20,.54,.216,.19,0,.534,0,0}, {-.09,-.737,.219,.229,0,.59,0,0},
    {-.054,3.95,.201,.235,0,.623,0,0}, {-.05,.39,.338,.17,0,0,.41,0},
    {.02,-.713,.32,.257,0,0,.32,0}, {-.074,2.865,.38,.325,0,0,.345,0},
    {-.035,.05,.46,.25,0,0,.84,0}, {-.12,-.559,.345,.296,0,0,.74,0},
    {.06,.584,.383,.175,0,0,.96,0}, {-.031,.92,.532,.564,0,0,.56,0},
    {.082,1.475,.324,.319,0,0,.76,0}, {-.15,2.25,.355,.346,0,0,.92,0},
    {.021,2.956,.402,.264,0,0,.8,0}, {-.07,3.971,.31,.368,0,0,.93,0},
    {-.06,-.307,.43,.429,0,0,0,.645}, {.25,.27,.23,.197,0,0,0,.195},
    {.01,.358,.365,.37,0,0,0,.277}, {-.196,1.03,.41,.375,0,0,0,.32},
    {.079,1.912,.4,.388,0,0,0,.299}, {-.13,2.634,.435,.529,0,0,0,.296},
    {.049,3.495,.37,.46,0,0,0,.301}, {-.034,4.256,.381,.434,0,0,0,.417},
    {-.065,.585,.232,.197,0,0,0,.416}, {.03,3.835,.347,.292,0,0,0,.226}
};

static inline float tone(float c) { return 255 * (1 - expf(-.0052f*c)); }

static Pixel nebula(const float *t, float x, float y, float pulse, float grit) {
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
        const float period = stage * 2.0625f;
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
        row[i]=nebula(scene->noise,x*stretch+shift,y+scene->lean*x,pulse,grit);
    }
}

static void galaxyRow(const Field *field, const Scene *scene, Pixel *row, int j, uint32_t seed) {
    const float *f=scene->noise;
    int w=field->w;
    float theta=tau*j/field->length+scene->turn, cs=cosf(theta), sn=sinf(theta);
    float slope=.143f*sinf(3*theta+scene->swell)+.117f*cosf(2*theta-.34f)+.13f*cosf(5*theta+1.04f)+.023f;
    float spread=.31f+.095f*cosf(4*theta+.36f)+.047f*sinf(6*theta+scene->tide);
    float height=.77f+.226f*cosf(4*theta+1.43f)+.13f*sinf(2*theta);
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
        float mass=(.036f+.074f*wisps+1.014f*gas*sqrtf(gas)+.404f*cloud*dust*(1-gap)*dense)*1.06f;
        mass+=.06f*scattering;
        float tint=unit(.45f+.35f*a+.19f*b+.28f*q-.14f*lump-.16f*k+mist);
        float grain=random01(&seed), p=random01(&seed);
        float stardust=grain<.43f*mass ? (.16f+1.21f*square(p*p))*fminf(1,sqrtf(mass))*179*(.4f+.60f*dense)*(1-.31f*fringe) : 0;
        float grit=(random01(&seed)-.5f)*(1+gas*13);
        float silver=veil*(1.11f-tint),gold=veil*tint*.85f;
        float spark=unit(tint+.45f*(random01(&seed)-.55f));
        row[i]=(Pixel){byte(3+.41f*silver+1.29f*gold+stardust*(.55f+.83f*spark)+grit),
                       byte(5+.72f*silver+.88f*gold+stardust*(.8f+.2f*spark)+grit),
                       byte(10+1.18f*silver+.42f*gold+stardust*(1.18f-.52f*spark)+grit),255};
    }
}

typedef struct { float x,y,width,height,slope,r,g,b; } Bank;
static const Bank banks[] = {
    {.568,.413,.374,.139,-.16,103,70,43}, {.136,.439,.507,.251,.09,12,40,81},
    {.754,.813,.325,.169,-.078,29,39,64}, {.328,1.176,.393,.165,.054,67,41,16},
    {.188,1.327,.364,.211,.185,19,39,67}, {.727,1.497,.326,.203,.137,38,49,77},
    {.394,1.716,.303,.153,.127,48,32,18}, {.47,1.924,.391,.188,-.17,81,59,37},
    {.131,2.062,.335,.222,.04,10,35,72}, {.693,2.235,.29,.145,-.1,39,51,68},
    {.428,2.458,.377,.188,.177,45,32,21}, {.597,.093,.326,.142,-.177,49,41,30},
    {.196,.121,.256,.14,-.037,8,17,33}
};
static inline float fog(const float *t, float x, float y) {
    return noise(t,x,y)*.58f + noise(t,x*2.14f+4.5f,y*2.14f)*.27f + noise(t,x*4.7f,y*4.7f+4)*.11f
        + noise(t,x*10.21f,y*10.21f)*.05f;
}

static void fragmentRow(const Field *field, const Scene *scene, Pixel *row, int j) {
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
    uint8_t light[9][2048];
    const float perRow=(float)w/(f->plate==SkyFragments ? 29 : 75);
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
        case SkyFragments: fragmentRow(f,scene,out,j); break;
    }
}

static void paintRows(void *context, size_t slice) {
    const Field *f=context;
    if (stopped(f)) return;
    Pixel next[2048];
    for (int i=(int)slice*16;i<f->h && i<((int)slice+1)*16;++i) {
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
    for(int y=0;y<h;++y) {
        if ((y&31)==0 && stopped(f)) { free(small); return 0; }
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
    free(small);
    return 1;
}

int sky_paint_strip(uint8_t *rgba, int width, int height, int span, SkyPlate plate,
                    uint64_t seed, int64_t firstRow, int (^cancelled)(void)) {
    if (!rgba || span<64 || width<span || height<1 || width>2048 || height>12000 ||
        firstRow<INT64_MIN/2 || firstRow>INT64_MAX/2 || plate<SkyNebula || plate>SkyFragments) return 0;
    // The halo covers both blur kernels and the largest star. Keep the temporary
    // working surface bounded while painting a long jump or initial view.
    enum { pad = 68, batch = 672 };
    int length=(int)roundf(span*2.0625f*stage), blend=(int)roundf(span*.49f);
    int64_t base=blockOf(firstRow-pad,length);
    int count=(int)(blockOf(firstRow+height+pad+blend,length)-base)+1;
    Field f={.w=width,.span=span,.length=length,.blend=blend,.base=base,
             .seed=seed^((uint64_t)(plate+1)*UINT64_C(0xd1b54a32d192ed03)),.plate=plate,.cancelled=cancelled};
    if (stopped(&f)) return 0;
    int result=0;
    f.scenes=calloc((size_t)count,sizeof(Scene));
    if (!f.scenes) return 0;
    f.pixels=malloc((size_t)width*(batch+2*pad)*sizeof(Pixel));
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
        scene->origin=random01(&r)*stage*2.0625f;
    }
    for (int offset=0;offset<height;offset+=batch) {
        if (stopped(&f)) goto finish;
        int amount=height-offset>batch ? batch : height-offset;
        f.first=firstRow+offset-pad;
        f.h=amount+2*pad;
        dispatch_apply_f((size_t)(f.h+15)/16,DISPATCH_APPLY_AUTO,&f,paintRows);
        if (stopped(&f)) goto finish;
        if (plate!=SkyFragments && (!bloom(&f,plate==SkyNebula?8:5,plate==SkyNebula?.18f:.245f)
                                   || !bloom(&f,30,plate==SkyNebula?.18f:.26f))) goto finish;
        stardust(&f);
        if (stopped(&f) || (plate==SkyFragments && !bloom(&f,6,.15f))) goto finish;
        memcpy(rgba+(size_t)offset*width*4,f.pixels+pad*width,(size_t)amount*width*4);
    }
    result=!stopped(&f);
finish:
    free(f.pixels);
    for (int i=0;i<count;++i) free(f.scenes[i].noise);
    free(f.scenes);
    return result;
}

static Pixel star(float x, float y, uint32_t seed) {
    float r2=x*x+y*y,edge=smooth(1,.36f,r2);
    float core=expf(-r2*1800)+.6f*expf(-r2*218);
    float glow=.35f*expf(-r2*44)+.13f*expf(-r2*6);
    float rays=.83f*expf(-fabsf(x)*119-11*fabsf(y))+.92f*expf(-fabsf(y)*123-9*fabsf(x));
    float white=unit(core+rays);
    float warm=seed%2;
    return translucent(mix(.62f+.38f*warm,1,white),mix(.791f+.027f*warm,1,white),mix(1-.41f*warm,1,white),
                       (glow+core+rays)*edge);
}

// The pearly centre has a fine opaque grain. The irregular edge and faint halo are independent.
static Pixel nacre(const float *t,float x,float y,float phase,float aspect,float bend,float random) {
    x*=1.45f; y=y*1.45f/aspect;
    y-=bend*(x*x-.32f);
    float wave=noise(t,x*2+phase,y*1.5f+8);
    float detail=noise(t,x*19,y*13);
    float crack=noise(t,x*53+11,y*42);
    float bevel=fabsf(x*.47f+y*.86f+.12f*sinf(phase));
    float dist=.46f*(fabsf(x)+.94f*fabsf(y))+.56f*sqrtf(x*x+y*y)+.17f*bevel;
    float edge=dist-(.93f+.22f*wave+.104f*noise(t,x*5.9f,y*5.9f)+.036f*detail+.017f*crack);
    if(edge>.03f) return translucent(.95f,.85f,.72f,.132f*expf(-edge*7));
    float grain=random-.5f,tilt=x*cosf(phase)+y*sinf(phase);
    float warp=wave*.135f+noise(t,x*5.9f,y*5.9f)*.025f+detail*.008f+grain*.005f;
    float depth=.62f*y+.74f*bend*square(x+.2f)+.34f*tilt+warp+.08f*sinf(3*x+phase);
    float ang=depth*6.7f+phase+.83f*sinf(x*4+y*3)+noise(t,x*6,y*5)*.71f;
    float surf=.5f+.5f*cosf(ang*.72f+1.1f*tilt);
    float shin=powf(.5f+.5f*cosf(ang*.78f+.6f),13)*.85f+powf(.5f+.5f*cosf(ang*2.6f-.18f),38)*.28f;
    float rib=cosf(depth*241+sinf(20*depth)*2+sinf(x*6))*.5f+cosf(depth*84)*.5f;
    float shell=.57f*noise(t,x*4.5f+phase,y*5.9f+3.4f)+.36f*noise(t,14*x+4*warp,19*y+2*tilt)
        +.18f*noise(t,36*x,50*y+warp)+.071f*noise(t,x*66,y*116);
    float slip=depth+.069f*shell+.051f*sinf(phase+x*6.2f);
    float vein=.72f*powf(.5f+.5f*cosf(slip*9+phase),18)+.37f*powf(.5f+.5f*sinf(slip*26.3f+1.2f*tilt),39);
    float milk=69+surf*78+shin*62+rib*10+grain*43+shell*21+vein*23+
        powf(.5f+.5f*noise(t,23*x+19*warp,15*y),5)*85+bell(edge*65)*95;
    float warmth=unit(.46f+.433f*sinf(ang*.68f+tilt*.28f+.64f*shell)-grain*.046f+.089f*warp);
    return translucent((milk*.91f+warmth*67+shin*19+vein*9+3)/255,(milk*.985f+28*warmth+14)/255,
                       (milk*1.015f+40-56*warmth)/255,.09f+.91f*smooth(.019f,-.006f,edge));
}

// A cool pearl within a broader gold haze. Store the full gradient and
// attenuate on the layer so the faint outskirts retain their tonal steps.
static Pixel halo(float x,float y) {
    float r2=x*x+y*y;
    float pearl=.55f*expf(-15*r2), gold=.45f*expf(-3.8f*r2);
    float cool=smooth(.32f,0,r2);
    return translucent(1-.12f*cool,.88f+.05f*cool,.75f+.25f*cool,
                       (pearl+gold)*smooth(1,.52f,r2));
}

void sky_paint_stamp(uint8_t *rgba, int side, SkyStamp stamp, uint32_t seed) {
    if (!rgba || side<1 || side>1024) return;
    Pixel *out=(Pixel *)rgba;
    uint32_t r=71154+1583*seed;
    float *t=grainTable(r);
    if (!t) return;
    float phase=tau*random01(&r), aspect=.37f+.316f*random01(&r), bend=(random01(&r)-.5f)*1.44f;
    for (int j=0;j<side;++j) for (int i=0;i<side;++i) {
        float x=(i+.5f)*2/side-1, y=(j+.5f)*2/side-1;
        switch(stamp) {
            case SkyStar: *out++=star(x,y,seed); break;
            case SkyNacre: *out++=nacre(t,x,y,phase,aspect,bend,random01(&r)); break;
            case SkyHalo: *out++=halo(x,y); break;
        }
    }
    free(t);
}

static inline int light(const Pixel *pixels,int w,int h,int x,int y) {
    int row=y<0 ? 0 : y>=h ? h-1 : y;
    return pixels[row*w + (x<0 ? 0 : x>=w ? w-1 : x)].g;
}

// Search a narrow band around a diary's chronological position. Score coherent
// luminous material at two scales. A single white speck cannot win a dark patch.
SkyLanding sky_landing(const uint8_t *rgba, int width, int height, int span, SkyPlate plate,
                       int row, float preferredX, float minOffset, float maxOffset) {
    SkyLanding best={preferredX,0};
    if (!rgba || plate==SkyFragments || span<64 || width<span || width>2048 ||
        height<1 || height>12000 || row<0 || row>=height) return best;
    const Pixel *src=(const Pixel *)rgba;
    const int cloud=plate==SkyNebula;
    int step=(int)roundf(span*.012f);
    int above=(int)roundf(limit(-minOffset,0,.08f)*span*2.0625f);
    int below=(int)roundf(limit(maxOffset,0,.08f)*span*2.0625f);
    float score=-100;
    for (int j=-4;j<=4;++j) {
        int dy=(int)roundf(j*(j<0?above:below)*.25f);
        for (int i=0;i<=48;++i) {
            float x=.185f+.63f*i/48.f;
            int cx=(int)roundf((width-span)*.5f+x*span), cy=row+dy;
            int sum=0, squares=0, inner=0, lit=0, connected=0;
            for (int b=-4;b<=4;++b) for (int a=-4;a<=4;++a) {
                int px=cx+a*step, py=cy+b*step;
                int g=light(src,width,height,px,py);
                if (!cloud) {
                    // Suppress isolated sparks. Use the underlying star density,
                    // including the weaker side of a narrow dust lane.
                    int d=step/2;
                    int atlas=light(src,width,height,px+d,py)+light(src,width,height,px,py-d)
                             +light(src,width,height,px-d,py)+light(src,width,height,px,py+d);
                    g=(g+atlas)/5;
                }
                sum+=g; squares+=g*g;
                lit+=g>(cloud?36:25);
                if (abs(a)<=1 && abs(b)<=1) inner+=g;
                if (abs(a)<=2 && abs(b)<=2 && g>(cloud?40:30)) ++connected;
            }
            float mean=sum/81.f, core=inner/9.f;
            float structure=sqrtf(fmaxf(0,squares/81.f-mean*mean));
            float diffuse=smooth(cloud?18:12,cloud?87:61,mean);
            float ridge=smooth(cloud?26:14,cloud?126:74,core);
            float detail=smooth(3,cloud?33:21,structure);
            float blown=smooth(cloud?143:98,cloud?217:190,core);
            float value=.42f*diffuse+.27f*ridge+.18f*detail+.17f*lit/81.f-.37f*blown;
            float litArea=.82f*mean+.18f*core;
            value+=.48f*smooth(8,38,litArea);
            value+=.23f*smooth(7,19,connected);
            if (!cloud) value+=.24f*smooth(19,43,.78f*core+.22f*mean);
            value+=smooth(12,54,litArea)*.235f*bell((x-preferredX)/.215f);
            value-=.068f*square(j*.25f)+.045f*square((x-.5f)/.315f);
            if (value>score) {
                best=(SkyLanding){x,dy/(span*2.0625f)};
                score=value;
            }
        }
    }
    return best;
}

// Extract an alpha mask from the actual cloud ridges. A moving linear gradient passes
// through this mask on the GPU; the cloud itself never deforms or grows a star cluster.
void sky_paint_trace(uint8_t *rgba,int side,const uint8_t *field,int w,int h,
                     int span,float x,float y,float angle,uint32_t seed) {
    if (!rgba || !field || span<64 || w<span || h<128 || side<1 || side>1024) return;
    const Pixel *src=(const Pixel *)field;
    Pixel *out=(Pixel *)rgba;
    float ca=cosf(angle), sa=sinf(angle);
    float midX=(w-span)*.5f+x*span,midY=y;
    float mean=0;
    for(int j=-8;j<=8;j++) for(int i=-8;i<=8;i++)
        mean+=light(src,w,h,midX+i*4,midY+j*4);
    float balance=limit(118/(17+mean/289),.70f,2.46f);
    for(int j=0;j<side;++j) for(int i=0;i<side;++i) {
        float dx=((i+.5f)/side-.5f)*.52f,dy=((j+.5f)/side-.5f)*.52f;
        float u=(ca*dx+sa*dy)/.164f,v=(ca*dy-sa*dx)/.086f;
        float r2=u*u+v*v;
        if (r2>3.36f) { *out++=(Pixel){0}; continue; }
        int sx=midX+span*dx,sy=midY+span*dy;
        float value=light(src,w,h,sx,sy);
        float near=.25f*(light(src,w,h,sx-3,sy)+light(src,w,h,sx+3,sy)+light(src,w,h,sx,sy-3)+light(src,w,h,sx,sy+3));
        float far=.25f*(light(src,w,h,sx-13,sy-6)+light(src,w,h,sx+6,sy-13)+light(src,w,h,sx+13,sy+6)+light(src,w,h,sx-6,sy+13));
        float q=square(u)+square(v+.255f*sinf(2.85f*u+seed*3.69f)+.091f*sinf(16*dx+29*dy));
        float shine=limit((value+near+far)*balance/322,.024f,1.38f);
        float spine=unit(.37f+(value-near)*.028f+(value-far)*.013f);
        float veins=limit(.31f+.72f*shine,.14f,1.23f);
        float core=expf(-q*1.59f)*veins*(31+192*spine*spine+49*shine);
        float halo=expf(-q*.96f)*(19+45*shine);
        uint8_t a=byte((core+halo)*smooth(3.36f,1.53f,r2));
        *out++=(Pixel){a,a,a,a};
    }
}

// Trace alpha changes in the actual sprite. Thin glassy peaks sit in a soft
// penumbra outside the silhouette. There is no circular selection graphic.
void sky_paint_rim(uint8_t *rgba,int side,const uint8_t *source,int width,SkyRim stamp) {
    if (!rgba || !source || side<1 || width<side || width>1024) return;
    const Pixel *in=(const Pixel *)source;
    Pixel *out=(Pixel *)rgba;
    int step=stamp==SkyFacetEdge ? 4 : 3;
    for (int j=0;j<side;j++) for (int i=0;i<side;i++) {
        int x=(i+.5f)*width/side, y=(j+.5f)*width/side;
        const Pixel *p=in+y*width+x;
        if (x<step || y<step || x>=width-step || y>=width-step) { *out++=(Pixel){0}; continue; }
        float a=p->a/255.f;
        if (stamp==SkyRayEdge) {
            float r2=square((i+.5f)*2/side-1)+square((j+.5f)*2/side-1);
            float edge=(.69f*expf(-r2*13)+.27f*expf(-r2*4))*(1-a);
            *out++=translucent(1,.89f,.72f,edge);
        } else {
            float edge=0;
            for (int k=1;k<=step;++k) {
                float near=fmaxf(fmaxf(p[-k].a,p[k].a),fmaxf(p[-k*width].a,p[k*width].a))/255.f;
                edge=fmaxf(edge,(near-a)*(1.2f-.82f*k/step));
            }
            if (stamp==SkyFacetEdge) edge+=.32f*bell((a-.56f)*3)*smooth(0,.16f,a);
            *out++=translucent(1,.946f,.818f,edge);
        }
    }
}

// Deposit a soft point in premultiplied sRGB. Subpixel coverage keeps the
// finest grains moving continuously. Only the brightest grains have a bloom.
static void dustPoint(Pixel *out,int width,int height,float x,float y,
                      float radius,float energy,float warmth) {
    int reach=(int)ceilf(radius);
    if (x < -reach || x > width+reach || y < -reach || y > height+reach) return;
    float scale=1/(radius*radius);
    float red=.82f+.18f*warmth, green=.928f-.07f*warmth, blue=1-.36f*warmth;
    int left=(int)x-reach, top=(int)y-reach;
    for (int j=top;j<=top+2*reach;++j) {
        if (j<0 || j>=height) continue;
        float dy=square(j+.5f-y)*scale;
        if (dy>=1) continue;
        for (int i=left;i<=left+2*reach;++i) {
            if (i<0 || i>=width) continue;
            float q=1-dy-square(i+.5f-x)*scale;
            if (q<=0) continue;
            Pixel *p=out+j*width+i;
            float a=unit(energy*q*q), remain=1-a, ink=255*a;
            *p=(Pixel){byte(p->r*remain+red*ink),byte(p->g*remain+green*ink),
                       byte(p->b*remain+blue*ink),byte(p->a*remain+ink)};
        }
    }
}

// Sow the screen once. The same cloud exists whether one or seven days are
// visible. A grain picks a destination only after it has a place in the sky.
void sky_scatter_dust(SkyGrain *field,int grains,int w,int h,
                      const SkyDustAnchor *anchors,int count,uint32_t seed) {
    if (!field || grains<1 || w<1 || h<1 || !anchors || count<1 || count>7) return;
    for (int i=0;i<grains;++i) {
        uint32_t s=scatter(seed+0x9e3779b9u*(uint32_t)(i+1));
        SkyGrain g;
        g.x=random01(&s);
        g.y=random01(&s);
        // Overlapping catchments avoid hard boundaries. A few grains cross
        // the whole sky and give even a small, distant entry its share.
        float cumulative[7], total=0;
        for (int k=0;k<count;++k) {
            float d2=square(g.x-anchors[k].x/w)+square((g.y*h-anchors[k].y)/w);
            total+=(.42f+.58f*anchors[k].weight)/square(.155f+d2);
            cumulative[k]=total;
        }
        float pick=random01(&s)*total;
        int n=0;
        while (n+1<count && cumulative[n]<pick) ++n;
        g.destination=(i%5==0) ? (i/5)%count : n;
        g.along=.105f*(random01(&s)+random01(&s)-1);
        g.across=.046f*(random01(&s)+random01(&s)-1);
        g.warmth=random01(&s);
        g.depth=random01(&s);
        g.fire=square(square(random01(&s)));
        g.birth=.213f*random01(&s);
        g.launch=g.birth+.013f+.164f*random01(&s);
        g.arrival=.61f+.21f*random01(&s)+.094f*(1-g.depth)+.33f*g.birth;
        // Long trips gather speed sooner. The arc and its apex are fixed for
        // each grain, with equal chances of bending to either side.
        const SkyDustAnchor a=anchors[g.destination];
        float distance=hypotf(a.x-g.x*w,a.y-g.y*h)/w;
        g.pace=limit((.30f+1.82f*square(random01(&s)))/(.56f+1.6f*distance),.20f,2.f);
        g.bend=(2*random01(&s)-1)*.32f/(.82f+.27f*distance);
        g.bias=random01(&s)-.32f;
        field[i]=g;
    }
}

// Each grain eases along its own cubic arc. Both velocity endpoints are
// zero and the projection onto the chord always advances toward the day.
void sky_paint_dust(uint8_t *rgba,int w,int h,const SkyDustAnchor *anchors,
                    int count,const SkyGrain *field,int grains,float phase) {
    if (!rgba || w<1 || h<1 || !anchors || count<1 || count>7 || !field || phase<=0 || phase>=1) return;
    Pixel *out=(Pixel *)rgba;
    const float pixel=w/768.f;
    float ca[7],sa[7];
    for (int k=0;k<count;++k) { ca[k]=cosf(anchors[k].angle); sa[k]=sinf(anchors[k].angle); }
    for (int i=0;i<grains;++i) {
        const SkyGrain g=field[i];
        const int k=g.destination;
        if (phase<=g.birth || phase>=g.arrival || k<0 || k>=count) continue;
        const SkyDustAnchor a=anchors[k];
        const float t=unit((phase-g.launch)/(g.arrival-g.launch));
        const float ease=curve(t);
        const float travel=ease/(ease+(1-ease)*g.pace);
        const float dx=a.x+w*(ca[k]*g.along-sa[k]*g.across)-g.x*w;
        const float dy=a.y+w*(sa[k]*g.along+ca[k]*g.across)-g.y*h;
        const float span=travel*(1-travel);
        const float slope=1+g.bias*(2*travel-1);
        const float side=4*g.bend*span*slope;
        const float x=g.x*w+travel*dx-side*dy, y=g.y*h+travel*dy+side*dx;
        float fade=smooth(0,.122f,phase-g.birth)*smooth(1,.63f,t);
        float light=.77f+.23f*bell((t-.18f-.38f*g.depth)*6);
        float power=a.weight*fade*light*(.42f+1.02f*g.fire)*(.72f+.43f*g.depth);
        float radius=pixel*(1.04f+g.depth*.48f+g.fire*.66f);
        if (g.fire>.12f) {
            float tangent=4*g.bend*((1-2*travel)*slope+2*g.bias*span);
            float trail=.016f*span;
            dustPoint(out,w,h,x,y,radius*3.74f,power*.15f,g.warmth);
            dustPoint(out,w,h,x-trail*(dx-tangent*dy),y-trail*(dy+tangent*dx),
                      radius*1.11f,power*.37f,g.warmth);
        }
        dustPoint(out,w,h,x,y,radius,power,g.warmth);
    }
}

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
                            float low, float high) {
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
        float value = -.62f*fabsf(mean-191) + .58f*detail
                      + .45f*(middle/21-mean) - 72*fabsf(dx) - 215*fabsf(dy);
        if (value>score) {
            best = (SkyLanding){u,dy};
            score = value;
        }
    }
    return best;
}

// Screen white light over a sunlit field. R=G=B=alpha is premultiplied
// white, so even the edge of a grain can only brighten what lies below.
void sky_white_dust(uint8_t *rgba, int count) {
    Pixel *pixels = (Pixel *)rgba;
    for (int i=0; i<count; i++) {
        unsigned a = pixels[i].a;
        if (!a) continue;
        uint8_t energy = (uint8_t)(255 - ((255-a)*(255-a)*(255-a)+32512)/65025);
        pixels[i] = (Pixel){energy,energy,energy,energy};
    }
}

// Fixed source coordinates for a world row. Reflect the thin side margins
// that appear while pinching, and interpolate the material across its ends.
static Pixel daylightSample(const Pixel *p, int w, int h, SkyDayRow r, float x) {
    float u = 1 - fabsf(1 - fabsf(r.x + r.scale*x));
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
            float t = transition;
            float a = curve(t+.6f*t*(1-t)*sinf(x*9+current.x*29+t*.7f));
            p = (Pixel){byte(mix(q.r,p.r,a)),byte(mix(q.g,p.g,a)),byte(mix(q.b,p.b,a)),255};
        }
        out[i] = p;
    }
}
