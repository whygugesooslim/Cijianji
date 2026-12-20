#include "SkyBridge.h"
#include "SkyBrush.h"

// Small premultiplied pieces of the calendar. Coordinates run from -1 to +1.
// The light sky has its own pearlescent material, including inside the motifs.
typedef float RGB __attribute__((ext_vector_type(3)));
static const RGB moon = {.52f,.79f,1}, sun = {1,.73f,.37f}, milk = {1,.989f,.925f};
static inline RGB blend(RGB a, RGB b, float u) { return a + (b-a)*unit(u); }
static inline Pixel ink(RGB c,float a) { return translucent(c.r,c.g,c.b,a); }

typedef struct { Pixel *out; int side; const float *t; float phase; int variant; } Lens;
static inline float pos(int i,int side) { return (2*i+1.f)/side-1; }

static inline void over(Pixel *p,RGB c,float a) {
    if (a < .002f) return;
    a=unit(a);
    *p=(Pixel){byte(mix(p->r,255*unit(c.r),a)),byte(mix(p->g,255*unit(c.g),a)),
               byte(mix(p->b,255*unit(c.b),a)),byte(mix(p->a,255,a))};
}

// Sunlight grazes the near and far surfaces at unequal angles. The two folds
// meet at the limb. No stroked outline, polar seam, or moving displacement.
static Pixel sphere(Lens l,float x,float y,int white) {
    // Project the front hemisphere. Keep the rim inside the radius so the
    // cloud perturbation can cross the limb without clipping the outer glow.
    const float radius=.493f, rim=.49f;
    float r=hypotf(x,y), z=sqrtf(unit(1-square(r/radius)));
    float k=l.phase, u=x+.17f*z, v=y-.21f*z;
    float a=fbm(l.t,4*u+k,3*v-9,5,.53f,1);
    float b=fbm(l.t,5*u+6+.43f*a,5*v+k-.38f*a,5,.56f,1);
    float n=fbm(l.t,11*u+3+1.14f*a,12*v+1.36f*b,4,.55f,1);
    float cloud=.53f*a+.44f*b+.23f*n;
    float edge=r-rim+.032f*cloud+.009f*n;
    float light=unit(.50f+.76f*cosf(k+2*x-3*y)+.44f*b);
    float band=.24f+.42f*light+.27f*unit(cloud+.76f);
    float side=unit(.5f+1.05f*(y*sinf(k)+x*cosf(k))+.21f*n);
    float silk=bell(34*(edge+.086f+.063f*a))*.6f+bell(33*(edge+.225f+.139f*b))*.41f;
    float w=smooth(.03f,.42f,r);
    float flow=.46f*x+.82f*y+.21f*z+.19f*a+.07f*b+.017f*n;
    float arc=bell(38*edge)+.58f*bell(114*(edge+.022f*b));
    float coil=bell(39*(flow-.19f))+.67f*bell(67*(flow+.16f))+.36f*bell(72*(flow-.16f));
    float gauze=bell(4.8f*edge)*(.44f+.26f*b+.53f*bell(9*cloud));
    float storm=expf(-fabsf(edge+.13f*a+.04f*n)*61)*.66f;
    float value=w*band*(arc*(.085f+.42f*side)+.71f*gauze+storm+coil*smooth(.67f,.46f,r));
    value+=(.32f+.36f*side)*silk*smooth(.085f,.34f,r);
    // Let the denser, far-side filaments show through the illuminated face.
    float fold=fbm(l.t,6*u+1.47f*a,8*v+.86f*b+z,4,.58f,0);
    float back=z*(.49f+.23f*a+.23f*n+.19f*fold);
    float ripples=bell(9*(b+.57f*fold))+.52f*bell(27*(a-.32f*fold+.38f*b));
    value+=z*(.23f*ripples+.38f*unit(fold+.54f))*(.31f+.69f*w);
    value+=.48f*glow((x+.19f)*5,(y+.252f)*5.8f)*(.86f+.32f*b);
    float hue=.44f+(.46f*x+.85f*y)*1.28f+.47f*a+.37f*(l.variant-1);
    RGB tint=blend(white?(RGB){.60f,.86f,1}:moon,white?(RGB){1,.85f,.60f}:sun,hue);
    RGB color;
    if(white) {
        RGB base=blend((RGB){.455f,.682f,.86f},(RGB){.906f,.687f,.427f},hue);
        float frost=unit(.038f+.43f*cloud+.185f*n+.092f*side+.17f*back+.13f*fold);
        float threads=unit(value*.90f+.069f*silk+.08f*fabsf(b));
        color=blend(base,milk,frost+(1-frost)*threads)+.037f*threads;
    } else {
        RGB deep=(RGB){.015f,.043f,.102f};
        color=deep+tint*(.092f+.21f*cloud+w*.13f+value*.72f+.47f*back+.17f*z*side);
    }
    float ray=bell(9*edge)*(.46f+.24f*light);
    float haze=unit(.11f+.23f*ray+.28f*cloud+value+.09f*bell(5*edge));
    float body=smooth(.059f,-.12f,edge)*(.70f+.22f*z);
    color=blend(color,tint+.17f,unit(6*edge));
    color=blend(color,milk,.76f*unit(value-.35f));
    float plume=glow(2.3f*(x+.19f),4.8f*(y+.27f+.18f*a+.032f*n));
    float screen=bell(6.1f*(edge+.031f*b))*(.5f+.73f*side+.47f*b);
    return ink(color,unit(haze*screen+body+.32f*value+.31f*plume)*smooth(.91f,.64f,r));
}

// Continuous light is built under the point sources so it survives downsampling.
static Pixel starlight(Lens l,float x,float y,SkyEmblem kind) {
    int spiral=kind==SkySpiral, comet=kind==SkyComet;
    float dx=x+.084f, dy=y+.018f;
    float r=hypotf(dx,dy*(spiral?1.78f:1.22f));
    float p=fbm(l.t,5*x,6*y,4,.5f,0);
    float q=fbm(l.t,7*x+.32f*p,12*y-.34f*p,5,.54f,0);
    float arm=cosf(3*atan2f(dy*1.78f,dx)+15*r+l.phase+p*1.4f+q);
    float heat=.53f+.89f*y+.34f*p+.29f*(l.variant-1);
    float lane=bell(9*(y+.08f*sinf(6*x+l.phase)-.09f*p));
    float shade=expf(-5*r*r);
    float power=shade*(.4f+.34f*p+.32f*q+.35f*lane);
    if(spiral) power+=.80f*bell((arm-.86f)*2)*expf(-4.7f*r*r);
    if(comet) power+=.58f*bell(33*(y+.24f-.39f*square(x+.23f)+.014f*q))*bell(1.86f*x);
    RGB tint=blend(moon,sun,heat);
    float recess=glow(x*4.45f,y*6.5f);
    float edge=smooth(.97f,.59f,hypotf(x,y));
    if(kind==SkySunCluster) {
        // Overlapping bright filaments leave a pale window between the stars.
        float n=fbm(l.t,12*x-.79f*q,16*y+.51f*p,3,.64f,1);
        float bank=glow(1.86f*(x+.14f*p),2.32f*(y+.174f*q+.113f*sinf(4*x+l.phase)));
        float furrow=bell(8*(q+.51f*p+.13f*n));
        float mass=bank*(.42f+.39f*p+.28f*q+.18f*n+.56f*furrow)+.48f*power;
        RGB sky=blend((RGB){.40f,.644f,.866f},(RGB){.907f,.624f,.30f},heat);
        RGB light=blend(sky,milk,unit(.34f+.47f*n+.66f*q+.17f*furrow));
        float weight=mass*1.22f*(1-.42f*recess)+.33f*recess;
        return ink(blend(light,sky,recess*.82f),edge*weight);
    }
    return ink(blend(tint+.24f*power,(RGB){.042f,.082f,.143f},recess),
               edge*(.7f*power*(1-recess)+.7f*recess+.085f*shade));
}

static void sparkle(Lens l,float x,float y,float radius,float brightness,RGB tint,int flare) {
    float px=(1+x)*.5f*l.side-.5f, py=(1+y)*.5f*l.side-.5f;
    float w=fmaxf(.48f,radius*l.side), reach=(flare?13:3.8f)*w;
    int right=(int)fminf(l.side-1,px+reach), bottom=(int)fminf(l.side-1,py+reach);
    for(int j=(int)fmaxf(0,py-reach);j<=bottom;j++) for(int i=(int)fmaxf(0,px-reach);i<=right;i++) {
        float dx=(i-px)/w, dy=(j-py)/w, r2=dx*dx+dy*dy;
        float glow=.26f*expf(-.25f*r2)+expf(-r2);
        if(flare) glow+=.23f*expf(-.033f*r2)+.72f*expf(-1.55f*fminf(fabsf(dx),fabsf(dy))-.23f*sqrtf(r2));
        over(l.out+j*l.side+i,blend(tint,milk,.67f*glow),glow*brightness);
    }
}

static void scatterLight(Lens l,uint32_t seed,SkyEmblem kind) {
    int spiral=kind==SkySpiral, cluster=kind==SkyCluster || kind==SkySunCluster;
    int sphere=kind==SkyEclipse || kind==SkySolstice;
    int comet=kind==SkyComet;
    int count=spiral?1330:cluster?800:sphere?212:comet?305:48;
    for(int i=0;i<count;++i) {
        float w=random01(&seed), size=random01(&seed), p=random01(&seed)*tau;
        float r=.09f+.73f*w*w;
        if(sphere) r=.42f+(.72f*w-.32f)*(.32f+.68f*random01(&seed));
        if(spiral) p=(i%3)*tau/3-5*r-l.phase/3+.87f*(random01(&seed)-.5f);
        float x=r*cosf(p), y=r*sinf(p)*(sphere?1:spiral?.56f:.73f);
        if(cluster) {
            x+=.15f*cosf(l.phase+2*(i%3));
            y+=.124f*sinf(l.phase+2*(i%3))+.08f*sinf(7*x);
        }
        if(comet) y=.36f*y-.24f+.39f*square(x+.23f);
        float opacity=smooth(.95f,.69f,hypotf(x,y))*smooth(.106f,.26f,hypotf(x,y*1.45f));
        if (opacity<.012f) continue;
        float hot=.37f*random01(&seed)+.31f*(l.variant-1)+.36f+.58f*y;
        RGB tint=blend(moon,sun,hot);
        if(kind==SkySunCluster) {
            RGB deep=blend((RGB){.473f,.706f,.874f},(RGB){.88f,.661f,.356f},hot);
            tint=i%3==0 ? deep : blend(tint,milk,.87f);
            opacity*=1.25f;
            size*=1.08f;
        }
        float intensity=.25f+.7f*random01(&seed);
        int gleam=i%89==1;
        float width=.0016f+.0045f*size*size*size;
        if(kind==SkySunCluster && gleam) width*=2.25f;
        sparkle(l,x,y,width,intensity*opacity,tint,gleam);
    }
    if(comet) {
        sparkle(l,-.23f,-.24f,.021f,1.65f,milk,1);
        sparkle(l,.38f,-.091f,.008f,1.24f,moon,1);
    }
    if(sphere) {
        float a=l.phase*2;
        sparkle(l,.484f*cosf(a),.484f*sinf(a),.0093f,1.2f,milk,1);
    }
}

// A piece of nacre is cut by irregular planes. Its base, striations, laminae
// and bevels all use the same local coordinates, even inside a crystal spray.
static void splinter(Lens l,float cx,float cy,float length,float width,float tilt,
                     int finish,float depth,float alpha,uint32_t key) {
    const float *t=l.t;
    float co=cosf(tilt), si=sinf(tilt);
    const int riverDate=finish!=0 && length>.5f;
    const float range=length+width*.46f, n=0.5f*l.side;
    int right=(int)fminf(l.side-1,n*(1+cx+range)), bottom=(int)fminf(l.side-1,n*(1+cy+range));
    int left=(int)fmaxf(0,n*(1+cx-range)), top=(int)fmaxf(0,n*(1+cy-range));
    float start=random01(&key)*6, s=random01(&key)-.5f;
    float softness=finish==1?.050f :.021f;
    float edgeWidth=fminf(.12f,1.10f/(width*l.side));
    for(int j=top;j<=bottom;++j) for(int i=left;i<=right;++i) {
        float dx=pos(i,l.side)-cx,dy=pos(j,l.side)-cy;
        float u=(dx*co+dy*si)/length,v=(dy*co-dx*si)/width;
        if (fabsf(v)>1.48f||fabsf(u)>1.27f) continue;
        float a=noise(t,u*2+start,v*1.6f), b=noise(t,u*9+start,v*7);
        float grit=noise(t,43*u,38*v);
        v+=.14f*a*(finish!=2)+s*(u*u-.39f)*.76f;
        float h=fmaxf(v-.1f*u,-v+.08f*u);
        float edge=fmaxf(fmaxf(.89f*u+.65f*h,-.87f*u+.51f*h),
                          fmaxf(.93f*h+.16f*u,.7f*fabsf(u)+.51f*fabsf(v+.3f*u)));
        float rough=.102f*a+.062f*b+.045f*grit;
        if(riverDate) {
            // Chip the lip locally. The silhouette, body and clear centre stay put.
            float chip=noise(t,14*u+start,9*v+.27f*b);
            float cut=.062f*chip+.022f*grit+.047f*b+.052f*a;
            float nick=.081f*bell(4*(chip+.34f*b))*unit(.6f+grit);
            edge+=limit(finish==2 ? .57f*cut+.67f*nick : .84f*rough+.31f*cut+.72f*nick,-.13f,.15f);
        } else edge+=rough*(finish==2?.17f:1);
        if(edge>1.3f) continue;
        float base=v+.27f*u+.44f*s;
        float bevel=bell((edge-.983f)/(edgeWidth+softness));
        float fold=base+.2f*a+.082f*b+.026f*grit;
        float seam=bell(7.7f*(fold-.18f))+.44f*bell(22*(fold-.42f));
        float rib=cosf(118*fold+5*u)*.058f+cosf(45*fold+6*b)*.062f;
        float face=fmaxf(-u+.51f*v,.52f*u+.59f*fabsf(v));
        float f=fold+.55f*sinf(2.7f*u+start);
        float glint=powf(unit(.5f+.5f*cosf(4.6f*f)),12);
        float plane=unit(.30f+face*.64f+.25f*a+.07f*b);
        if(finish==2) {
            int shard=(u-.32f*v>.27f)+2*(v+.38f*u>0)+4*(u+.6f*v<-.53f);
            f+=.79f*shard;
            rib*=.35f;
            plane=.18f+.8f*unit(.31f*plane+.62f*random01(&(uint32_t){scatter(key+shard)}));
            seam=.74f*bell(22*(v+.38f*u))+.46f*bell(30*(u-.32f*v-.27f));
        }
        float warm=unit(.42f+.41f*sinf(2.75f*f+1.2f)+.12f*grit+.21f*(l.variant-1));
        RGB tint=blend(finish==0?moon:(RGB){.44f,.78f,.99f},(RGB){1,.78f,.42f},warm);
        if(finish==1) tint=blend(tint,(RGB){.75f,.98f,1},.48f);
        RGB c=tint*(.28f+.68f*plane+rib+.056f*grit+.13f*b)+milk*(seam*.32f+glint*.27f);
        float contour=unit(.23f+.57f*bevel+.3f*a-.28f*u+.18f*b);
        float seal=glow((dx+cx)*4.8f,(dy+cy)*6.2f);
        if(finish==0) {
            c=blend(c,(RGB){.040f,.110f,.201f},.63f*seal);
        } else {
            // Pale nacre and a little reflected sky, even on the back face.
            RGB ice=blend((RGB){.448f,.703f,.876f},(RGB){.949f,.715f,.438f},warm);
            float frost=unit(.03f+plane*.43f+rib+.049f*grit+.13f*b+.43f*seam+.56f*glint);
            c=blend(ice,milk,frost*(1-.49f*seal));
        }
        if(riverDate) {
            float lip=bell(22*(edge-.91f+.034f*b+.018f*grit));
            float flash=unit(.44f+.6f*a+.31f*b+.39f*grit-.23f*u);
            RGB reflection=blend((RGB){.52f,.78f,.97f},(RGB){1,.761f,.376f},unit(warm+.28f*a));
            c=blend(c,reflection,lip*(.28f+.51f*flash));
            c+=milk*(.28f*lip+.31f*bevel)*flash;
            contour*=.34f+.81f*flash;
        }
        c=blend(c*.78f+c*.22f*depth,milk,bevel*contour+smooth(.72f,1.05f,edge)*(.23f+.18f*b));
        float solid=smooth(1+edgeWidth,1-edgeWidth,edge);
        float opacity=solid*(.73f+.25f*contour)+.15f*bell(7*(edge-1));
        over(l.out+j*l.side+i,c,(.86f+.12f*depth)*alpha*opacity*smooth(.976f,.78f,hypotf(dx+cx,dy+cy)));
    }
}


// The illuminated flecks widen and break up in the near water. A second,
// more distant reflection crosses the first one, leaving open water for ink.
static Pixel waterlight(Lens l,float x,float y,SkyEmblem kind) {
    const float *t=l.t;
    float u=x-.086f*l.phase, v=y+.174f*l.phase;
    float p=fbm(t,2.2f*u,6.4f*v,4,.55f,1);
    float q=fbm(t,4.8f*u+.71f*p,10.5f*v+.46f*p,4,.50f,1);
    float layer=.65f*noise(t,12*u+2*q,23*v+1.28f*p)+.35f*noise(t,24*u,68*v);
    float w=y+.185f*sinf(4*x+l.phase)+.111f*p;
    float lean=.29f*cosf(5*l.phase);
    float east=sinf(l.phase);
    float distance=glow(1.84f*(x-lean),4.63f*w)+.8f*glow(3.5f*(x+lean*1.18f),2.85f*(y+.19f*east));
    float glare=.51f+.28f*p+.23f*q;
    float ridge=.44f*bell(5*q+2*p)+.4f*bell(6*layer+2*p);
    float fire=unit(glare+ridge*.96f+.35f*layer-.46f);
    float focus=.21f+.79f*smooth(.12f,.42f,hypotf(x,y*1.44f));
    float amber=unit(.44f+.42f*(l.variant-1)+.43f*noise(t,2.6f*x,2.7f*y)+.34f*y);
    RGB tint=blend((RGB){.49f,.849f,1},(RGB){1,.798f,.444f},amber);
    float caustic=.61f*ridge+.39f*fire;
    float mist=.57f*glow(x*2.01f,y*2.65f);
    if(kind==SkyRefraction) {
        float d=8.3f*(x+.07f*p),e=7.7f*(y+.094f*q);
        float f=cosf(d)+.82f*sinf(e)+.61f*cosf(e+d-.13f);
        caustic+=.52f*bell(f*5.6f)*unit(.67f+p);
    }
    float gloss=unit((caustic+(.19f*layer)-.36f)*1.64f);
    RGB c=tint*(.51f+.52f*caustic+.6f*gloss)+milk*(.38f*gloss);
    float power=distance*(.21f*glare+.36f*caustic+.66f*gloss)+mist*.29f;
    RGB center=(RGB){.018f,.107f,.173f};
    if(kind!=SkyGilt) {
        // In daylight a thin cool trough reveals the glints of the next wave.
        float trough=unit(.78f-1.82f*gloss-.48f*fire+.41f*q);
        RGB bed=blend((RGB){.373f,.629f,.821f},(RGB){.92f,.642f,.316f},amber);
        c=blend(bed,milk,unit(.08f+.48f*caustic+.81f*gloss-.38f*trough+.14f*layer));
        power+=.68f*trough*distance;
        center=blend(bed,milk,.16f);
    }
    return ink(blend(center,c,focus+.16f*fire),
               (power*focus+.36f*(1-focus))*smooth(.972f,.58f,hypotf(x,y)));
}

// Broken reflections, never enclosed medallions. Shavings, sun glints and
// small refracting planes share a loose wake, with a quiet gap for the date.
static void drift(Lens l,SkyEmblem kind,uint32_t key) {
    int cut=kind==SkyRefraction, gilded=kind==SkyGilt;
    int pieces=cut?40:gilded?89:137;
    for(int i=0;i<pieces;i++) {
        float u=random01(&key), h=random01(&key), s=random01(&key);
        float t=tau*random01(&key);
        float r=.14f+.71f*u;
        float x=r*cosf(t),y=r*sinf(t)*(.38f+.17f*sinf(l.phase))-.169f*cosf(4*x+l.phase);
        float depth=unit(.69f+.48f*cosf(t+l.phase+.9f)+.16f*h);
        float size=.014f+(.044f+.08f*s)*h*h*h;
        float fade=smooth(.092f,.313f,hypotf(x,1.46f*y))*smooth(.907f,.51f,r);
        if(fade<.03f) continue;
        float twist=.16f*sinf(l.phase+3*x)+.43f*(s-.5f);
        RGB c=blend(moon,sun,unit(.52f+.52f*(l.variant-1)+.84f*y+.21f*s));
        if(gilded || cut) {
            float a=twist+(cut?1.36f:.31f)*cosf(t);
            float length=size*(cut?1.49f:1.21f);
            splinter(l,x,y,length,length*(cut?.576f:.27f),a,cut?2:0,depth,fade*(.16f+.72f*depth),key);
        } else {
            // The horizontal sheen is irregular in length, hue and direction.
            float dx=cosf(twist)*size*1.06f, dy=sinf(twist)*size*.88f;
            for(int j=-5;j<=5;j++) {
                float k=j*.19f;
                sparkle(l,x+dx*k,y+dy*k+.0027f*cosf(j),.001f+.006f*h*h,
                        .61f*(1-k*k)*fade*depth,blend(c,milk,.38f),0);
            }
        }
        if(i%4==0) sparkle(l,x,y,.003f+.006f*s,fade*depth,c, i%12==0);
    }
}

static void flake(Lens l,SkyEmblem kind,uint32_t key) {
    int finish=kind==SkyLeaf?0:kind==SkyOpal?1:2;
    float k=l.variant-1;
    splinter(l,0,0,.61f-.052f*k,.31f+.067f*sinf(l.phase),-.07f+.11f*k,finish,1,.94f,key);
    for(int i=0;i<9;i++) {
        float a=l.phase+i*2.40f, x=.63f*cosf(a), y=.38f*sinf(a)-x*.17f;
        float sz=.019f+random01(&key)*.072f;
        splinter(l,x,y,sz,.41f*sz,-.36f-.77f*sinf(a),finish,.91f,.72f,key);
    }
}
// Daily slivers echo the warm or cool opening on the home sky.
static Pixel skyline(Lens l,float x,float y,int month) {
    const float *t=l.t;
    float u=fbm(t,2.2f*x+8,3.5f*y+15,4,.56f,1), v=fbm(t,2.4f*x-1,3*y+4,4,.58f,1);
    float X=x+.151f*u,Y=y+.22f*v;
    float a=fbm(t,3.4f*X+.2f*v+8,5.1f*Y+.3f*u,5,.54f,1);
    float b=fbm(t,6*X-1+.52f*a,7*Y+3-.4f*u,5,.6f,1);
    float dust=fbm(t,14*X+1.5f*a,16*Y+.9f*b,4,.54f,1);
    float z=y+.128f*v+.086f*a+.033f*b+.011f*dust+.069f*sinf(4*x+l.phase);
    float range=month?1.1f:.85f;
    float horizon=glow(1.72f*X,range*4.2f*z);
    float crest=bell(34*(z+.106f))+.55f*bell(54*(z+.124f+.01f*b));
    float gap=bell(8*(z+.091f));
    float ridge=expf(-fabsf(a+.43f*b-.25f*u+.22f*dust)*6.8f);
    float bank=glow(1.98f*X,(Y+.07f*a)*3)*(.41f+.70f*ridge+.52f*fabsf(b)+.32f*dust);
    float sunset=l.variant==0?.01f:l.variant==1?.43f:.99f;
    RGB air=blend((RGB){.46f,.76f,1},(RGB){1,.715f,.345f},sunset+.15f*a);
    float window=.36f*sinf(l.phase);
    float ray=glow((x-window+y*.44f)*3.3f,(z+.128f)*3.8f);
    float fire=(.47f*gap+.63f*crest)*bell(x*2.0f)*(.75f+.40f*b+.38f*a);
    float light=bank*.81f+fire;
    if(month) {
        light+=ray*(.76f+.34f*b+.38f*dust)+.31f*horizon;
        light+=.79f*bell((z-.175f+.074f*a-.07f*u)*18)*bell(2.4f*(x+.162f));
    } else light+=.86f*ray*gap+.23f*horizon;
    float recess=glow(x*4.3f,y*6.4f);
    float depth=unit(light+.26f*horizon+.11f*u);
    RGB mist=blend((RGB){.45f,.704f,.908f},(RGB){.96f,.696f,.397f},sunset+.16f*a);
    RGB c=blend(blend(mist,air,.25f),milk,unit(.08f+.41f*light+.29f*a+.23f*b+.14f*dust));
    c=blend(c,mist,.70f*recess);
    return ink(c,unit((depth*.87f+.39f*fire)*(1-.46f*recess)+.47f*recess)*smooth(.97f,.62f,hypotf(x,y)));
}

void sky_emblem(uint8_t *rgba,int side,SkyEmblem kind,uint32_t seed,int variant) {
    if(!rgba || side<16 || side>512) return;
    float *t=grainTable(seed);
    if(!t) return;
    Lens l={(Pixel *)rgba,side,t,random01(&seed)*tau,variant};
    for(int j=0;j<side;j++) for(int i=0;i<side;i++) {
        float x=pos(i,side), y=pos(j,side);
        if(x*x+y*y>1) continue;
        Pixel p;
        switch(kind) {
            case SkyEclipse: case SkySolstice: p=sphere(l,x,y,kind==SkySolstice); break;
            case SkyCluster: case SkySunCluster: case SkySpiral: case SkyComet: p=starlight(l,x,y,kind); break;
            case SkyGilt: case SkySurfaceLight: case SkyRefraction: p=waterlight(l,x,y,kind); break;
            case SkyDawn: case SkyHorizon: p=skyline(l,x,y,kind==SkyHorizon); break;
            default: p=ink(blend(moon,sun,.5f+x+y),.305f*glow(2.44f*x,3.25f*y)); break;
        }
        l.out[j*side+i]=p;
    }
    if(kind>=SkyGilt && kind<=SkyRefraction) drift(l,kind,seed);
    else if(kind>=SkyLeaf && kind<=SkyPrism) flake(l,kind,seed);
    scatterLight(l,scatter(seed),kind);
    free(t);
}
