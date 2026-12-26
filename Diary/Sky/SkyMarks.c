#include "SkyBridge.h"
#include "SkyBrush.h"
#include <limits.h>
#include <string.h>

static Pixel star(float x, float y, uint32_t seed) {
    float r2=x*x+y*y,edge=smooth(1,.36f,r2);
    // Inverse squared radii in stamp space. Smaller coefficients widen the
    // central light. Keep the two shoulders distinct from the axial rays.
    const float pinFalloff=1800, shoulderFalloff=218;
    float core=expf(-r2*pinFalloff)+.6f*expf(-r2*shoulderFalloff);
    float glow=.35f*expf(-r2*44)+.13f*expf(-r2*6);
    float rays=.83f*expf(-fabsf(x)*119-11*fabsf(y))+.92f*expf(-fabsf(y)*123-9*fabsf(x));
    float white=unit(core+rays);
    float warm=seed%2;
    return translucent(mix(.62f+.38f*warm,1,white),mix(.791f+.027f*warm,1,white),mix(1-.41f*warm,1,white),
                       (glow+core+rays)*edge);
}

// Four tapering rays share one white centre. Each contribution falls away
// monotonically, so enlarging the light never uncovers satellite specks.
static Pixel dayStar(float x, float y, uint32_t seed) {
    float r2 = x*x+y*y;
    float aspect = .89f + .044f*(seed%6);
    float width = .007f + .014f*expf(-72*r2);
    float rays = expf(-square(x/width)-4.6f*aspect*fabsf(y))
               + expf(-square(y/width)-5.1f/aspect*fabsf(x));
    float pearl = expf(-2100*r2) + .57f*expf(-370*r2);
    float mist = .27f*expf(-61*r2) + .058f*expf(-14*r2);
    float white = unit(.86f*rays + pearl);
    return translucent(1, mix(.932f,1,white), mix(.777f,1,white),
                       (white+mist)*smooth(.78f,.23f,r2));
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
    float *t=stamp==SkyNacre ? grainTable(r) : NULL;
    if (stamp==SkyNacre && !t) return;
    float phase=tau*random01(&r), aspect=.37f+.316f*random01(&r), bend=(random01(&r)-.5f)*1.44f;
    for (int j=0;j<side;++j) for (int i=0;i<side;++i) {
        float x=(i+.5f)*2/side-1, y=(j+.5f)*2/side-1;
        switch(stamp) {
            case SkyStar: *out++=star(x,y,seed); break;
            case SkyDayStar: *out++=dayStar(x,y,seed); break;
            case SkyNacre: *out++=nacre(t,x,y,phase,aspect,bend,random01(&r)); break;
            case SkyHalo: *out++=halo(x,y); break;
        }
    }
    free(t);
}

// Search a narrow band around a diary's chronological position. Score coherent
// luminous material at two scales. A single white speck cannot win a dark patch.
SkyLanding sky_landing(const uint8_t *rgba, int width, int height, int span, SkyPlate plate,
                       int row, float preferredX, float minOffset, float maxOffset) {
    SkyLanding best={preferredX,0};
    if (!rgba || plate==SkyFragments || span<64 || width<span || width>SkyStripMaxWidth ||
        height<1 || height>SkyStripMaxHeight || row<0 || row>=height) return best;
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

// One bit per eight consecutive pixels, or about 20 KiB for the full phone
// canvas. A grain can touch several groups, and several grains may overlap.
enum { dustGroup = 8, dustWord = 64*dustGroup };

int sky_dust_mask_words(int w,int h) {
    return w>0 && h>0 && w<=INT_MAX/h ? 1+(w*h-1)/dustWord : 0;
}

// Deposit a soft point in premultiplied sRGB. Subpixel coverage keeps the
// finest grains moving continuously. Only the brightest grains have a bloom.
static inline void dustPoint(Pixel *out,int width,int height,float x,float y,
                             float radius,float energy,float warmth,uint64_t *mask) {
    // A tap can change any 8-bit channel by at most 255 * energy * q².
    // Stay just below half a step to allow for float rounding at the edge.
    const float cutoff=.49f/255.f;
    if (energy<cutoff) return;
    const float threshold=sqrtf(cutoff/energy);
    int reach=(int)ceilf(radius);
    if (x < -reach || x > width+reach || y < -reach || y > height+reach) return;
    float scale=1/(radius*radius);
    float red=.82f+.18f*warmth, green=.928f-.07f*warmth, blue=1-.36f*warmth;
    int left=(int)x-reach, top=(int)y-reach;
    for (int j=top;j<=top+2*reach;++j) {
        if (j<0 || j>=height) continue;
        float dy=square(j+.5f-y)*scale;
        if (dy>=1-threshold) continue;
        for (int i=left;i<=left+2*reach;++i) {
            if (i<0 || i>=width) continue;
            float q=1-dy-square(i+.5f-x)*scale;
            if (q<=threshold) continue;
            Pixel *p=out+j*width+i;
            float a=unit(energy*q*q), remain=1-a, ink=255*a;
            // The sunlit pass replaces all four channels from final alpha.
            if (mask) {
                unsigned group=(j*width+i)/dustGroup;
                mask[group/64]|=UINT64_C(1)<<(group%64);
                p->a=byte(p->a*remain+ink);
                continue;
            }
            if (warmth<0) {
                // A white wisp has no bloom transfer. Write premultiplied
                // white directly, touching only the footprint of the grain.
                uint8_t alpha=byte(p->a*remain+ink);
                *p=(Pixel){alpha,alpha,alpha,alpha};
                continue;
            }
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

// Two currents from each edge, winding in the same direction. Each group
// starts with its centre line, followed by grains scattered around it.
enum { dustCurrents=8 };

void sky_scatter_wisps(SkyGrain *field,int grains,int w,int h,
                       const SkyDustAnchor *anchors,int count,uint32_t seed) {
    if (!field || grains<1 || w<1 || h<1 || !anchors || count<1 || count>7) return;
    const int group=1+(grains-1)/dustCurrents;
    int used=0;
    seed=scatter(seed);
    float winding=random01(&seed)<.5f ? 1 : -1;
    for (int j=0;j<dustCurrents && j*group<grains;j++) {
        SkyGrain path={0};
        int vertical=j%2;
        float u=j%4<2 ? -.065f : 1.065f;
        float v=(j<4 ? .25f : .75f)+.40f*(random01(&seed)-.5f);
        path.x=vertical ? v : u;
        path.y=vertical ? u : v;
        // Prefer a moderate trip with little crossing. Give every day a
        // turn before sending a second current to the same destination.
        if (used==(1<<count)-1) used=0;
        float best=-10;
        for (int k=0;k<count;k++) {
            if (used & (1<<k)) continue;
            float distance=fabsf((vertical ? anchors[k].y/h : anchors[k].x/w)-u);
            float lateral=(vertical ? anchors[k].x/w : anchors[k].y/h)-v;
            float score=-fabsf(distance-.48f)-.72f*fabsf(lateral)+.11f*random01(&seed);
            if (score>best) { path.destination=k; best=score; }
        }
        used|=1<<path.destination;
        path.birth=.014f+.103f*random01(&seed);
        path.launch=path.birth+.088f*random01(&seed);
        path.arrival=.865f+.129f*random01(&seed);
        path.pace=.108f+.085f*random01(&seed);
        path.bias=random01(&seed)-.5f;
        SkyDustAnchor star=anchors[path.destination];
        float dx=star.x-path.x*w,dy=star.y-path.y*h;
        // Freeze the sweep axis. The destination can still move slightly
        // with the star, even when the arc straddles a diagonal.
        path.along=fabsf(dy)>fabsf(dx);
        float turn=path.along ? -dy : dx;
        path.bend=winding*copysignf(.21f+.22f*random01(&seed),turn);
        path.warmth=random01(&seed);
        path.depth=path.fire=1;
        field[j*group]=path;
        // Changing the grain budget must not change the large-scale paths.
        uint32_t dust=scatter(seed);
        for (int i=j*group+1;i<grains && i-j*group<group;i++) {
            SkyGrain g=path;
            g.along=.32f*(random01(&dust)+random01(&dust)-1);
            g.across=random01(&dust)+random01(&dust)-1;
            g.depth=random01(&dust);
            g.fire=square(random01(&dust));
            field[i]=g;
        }
    }
}

static inline float dustPower(const SkyGrain *g,float weight,float phase,float t) {
    float fade=smooth(0,.122f,phase-g->birth)*smooth(1,.63f,t);
    float light=.77f+.23f*bell((t-.18f-.38f*g->depth)*6);
    return weight*fade*light*(.42f+1.02f*g->fire)*(.72f+.43f*g->depth);
}

// The core at full coverage bounds every tap, including bloom and trail.
// If even that rounds to zero on a clear RGBA8 surface, no tap can light it.
int sky_dust_can_light(const SkyDustAnchor *anchors,int count,const SkyGrain *field,int grains,float phase) {
    if (!anchors || count<1 || count>7 || !field || phase<=0 || phase>=1) return 0;
    for (int i=0;i<grains;++i) {
        const SkyGrain *g=&field[i];
        int k=g->destination;
        if (phase<=g->birth || phase>=g->arrival || k<0 || k>=count) continue;
        float t=unit((phase-g->launch)/(g->arrival-g->launch));
        if (byte(255*dustPower(g,anchors[k].weight,phase,t))) return 1;
    }
    return 0;
}

// Each grain eases along its own cubic arc. Both velocity endpoints are
// zero and the projection onto the chord always advances toward the day.
static inline void paintDust(uint8_t *rgba,int w,int h,const SkyDustAnchor *anchors,int count,
                             const SkyGrain *field,int grains,float phase,uint64_t *mask) {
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
        float power=dustPower(&g,a.weight,phase,t);
        float radius=pixel*(1.04f+g.depth*.48f+g.fire*.66f);
        if (g.fire>.12f) {
            float tangent=4*g.bend*((1-2*travel)*slope+2*g.bias*span);
            float trail=.016f*span;
            dustPoint(out,w,h,x,y,radius*3.74f,power*.15f,g.warmth,mask);
            dustPoint(out,w,h,x-trail*(dx-tangent*dy),y-trail*(dy+tangent*dx),
                      radius*1.11f,power*.37f,g.warmth,mask);
        }
        dustPoint(out,w,h,x,y,radius,power,g.warmth,mask);
    }
}

void sky_paint_dust(uint8_t *rgba,int w,int h,const SkyDustAnchor *anchors,
                    int count,const SkyGrain *field,int grains,float phase) {
    paintDust(rgba,w,h,anchors,count,field,grains,phase,NULL);
}

// The soft cross-section and the moving grains follow one tapered arc.
// Folding two narrower strands through the haze gives the flight depth
// without enlarging individual points or stamping a trail on every pixel.
typedef struct { float axis, radius, fold, ridge; } DustSection;

static inline DustSection dustSection(SkyGrain p,float t,float phase,float v,float dv,
                                      float bend,float width) {
    float fold=sinf(9*t+tau*p.warmth-2*phase);
    float axis=v+t*dv+4*t*(1-t)*bend*(1+p.bias*(2*t-1));
    float radius=width*(1-t)*(1+.29f*fold);
    float ridge=.43f*sinf(6*t+tau*p.warmth+2*phase);
    return (DustSection){axis,radius,fold,ridge};
}

static inline void dustVeil(Pixel *out,int stride,int across,DustSection s,float energy,int sunlit) {
    if (s.radius<1 || energy<.001f) return;
    float inverse=1/s.radius, sharpness=5.6f+3.6f*s.fold;
    int start=fmaxf(0,ceilf(s.axis-s.radius-.5f)),end=fminf(across,ceilf(s.axis+s.radius-.5f));
    for (int n=start;n<end;n++) {
        float x=(n+.5f-s.axis)*inverse;
        float haze=square(square(square(1-x*x)));
        float line=fmaxf(0,1-square((x-s.ridge)*sharpness));
        float braid=fmaxf(0,1-square((x+.34f*s.fold)*6));
        float a=unit((.38f*haze+.45f*line*line+.30f*braid*braid)*energy);
        Pixel *q=out+n*stride;
        uint8_t alpha=byte(q->a+(255-q->a)*a);
        if (sunlit) *q=(Pixel){alpha,alpha,alpha,alpha};
        else *q=(Pixel){byte(mix(q->r,242,a)),byte(mix(q->g,232,a)),byte(mix(q->b,209,a)),alpha};
    }
}

void sky_paint_wisps(uint8_t *rgba,int w,int h,const SkyDustAnchor *anchors,int count,
                     const SkyGrain *field,int grains,float phase,float scale,int sunlit) {
    if (!rgba || w<1 || h<1 || w>INT_MAX/h || !anchors || count<1 || count>7 ||
        !field || grains<1 || !(scale>0) || phase<=0 || phase>=1) return;
    Pixel *out=(Pixel *)rgba;
    const int group=1+(grains-1)/dustCurrents;
    for (int j=0;j<dustCurrents && j*group<grains;j++) {
        const SkyGrain p=field[j*group];
        if (p.destination<0 || p.destination>=count || phase<=p.birth || phase>=p.arrival) continue;
        SkyDustAnchor a=anchors[p.destination];
        // This first grain bounds the light of the whole group, including
        // both filaments, so sky_dust_can_light can still skip empty frames.
        float age=unit((phase-p.launch)/(p.arrival-p.launch));
        float light=dustPower(&p,a.weight,phase,age)*.78f*smooth(p.birth,p.birth+.17f,phase);
        if (light<.001f) continue;
        int vertical=p.along!=0, length=vertical ? h : w, across=vertical ? w : h;
        float u=vertical ? p.y*h : p.x*w, v=vertical ? p.x*w : p.y*h;
        float du=(vertical ? a.y : a.x)-u, dv=(vertical ? a.x : a.y)-v;
        if (fabsf(du)<1) continue;
        float bend=p.bend*fminf(.88f*across,fabsf(du)), width=p.pace*fminf(w,h);
        float stop=mix(p.launch,p.arrival,.84f);
        float center=smooth(p.launch,stop,phase);
        float tail=smooth(p.launch,stop,phase-.33f),head=smooth(p.launch,stop,phase+.32f);
        for (int i=0;i<length;i++) {
            float t=(i+.5f-u)/du;
            if (t<=tail || t>=head) continue;
            DustSection s=dustSection(p,t,phase,v,dv,bend,width);
            float energy=light*smooth(1,.91f,t)*smooth(0,.14f,t)*(sunlit ? 1 : .40f);
            energy*=t<center ? smooth(tail,center,t) : smooth(head,center,t);
            dustVeil(out+(vertical ? i*w : i),vertical ? 1 : w,across,s,energy,sunlit);
        }
        for (int i=j*group+1;i<grains && i-j*group<group;i++) {
            SkyGrain g=field[i];
            float t=smooth(p.launch,stop,phase+g.along);
            if (t<=0 || t>=1) continue;
            DustSection s=dustSection(p,t,phase,v,dv,bend,width);
            float offset=g.depth>.65f ? s.ridge+.23f*g.across : .86f*g.across;
            float along=u+t*du,side=s.axis+s.radius*offset;
            float x=vertical ? side : along, y=vertical ? along : side;
            float power=light*smooth(0,.14f,t)*(.41f+.84f*g.fire)*smooth(1,.72f,t)*(sunlit ? 1 : .63f);
            float radius=fmaxf(1.22f,scale*(.57f+.17f*g.depth+.12f*g.fire));
            float warmth=sunlit ? -1 : g.warmth;
            dustPoint(out,w,h,x,y,radius,power,warmth,NULL);
            if (g.fire>.77f) dustPoint(out,w,h,x,y,3.8f*radius,power*.17f,warmth,NULL);
        }
    }
}

// Screen white light over a sunlit field. R=G=B=alpha is premultiplied
// white, so even the edge of a grain can only brighten what lies below.
static void whiteTable(Pixel table[256]) {
    for (unsigned a=0; a<256; ++a) {
        unsigned d=255-a;
        uint8_t energy=(uint8_t)(255-(d*d*d+32512)/65025);
        table[a]=(Pixel){energy,energy,energy,energy};
    }
}

void sky_paint_white_dust(uint8_t *rgba,int w,int h,const SkyDustAnchor *anchors,
                          int count,const SkyGrain *field,int grains,float phase,
                          uint64_t *mask,int capacity) {
    const int words=sky_dust_mask_words(w,h);
    if (!rgba || !words) return;
    if (!mask || capacity<words) {
        sky_paint_dust(rgba,w,h,anchors,count,field,grains,phase);
        sky_white_dust(rgba,w*h);
        return;
    }
    memset(mask,0,words*sizeof(*mask));
    paintDust(rgba,w,h,anchors,count,field,grains,phase,mask);
    Pixel table[256];
    whiteTable(table);
    Pixel *pixels=(Pixel *)rgba;
    // Apply the transfer curve exactly once, after all overlapping alpha
    // deposits. Clear the lowest set bit on each step, skipping empty groups.
    for (int i=0;i<words;++i) {
        for (uint64_t bits=mask[i];bits;bits&=bits-1) {
            unsigned start=i*dustWord+__builtin_ctzll(bits)*dustGroup;
            for (unsigned k=start;k<start+dustGroup && k<(unsigned)(w*h);++k)
                pixels[k]=table[pixels[k].a];
        }
    }
}

void sky_white_dust(uint8_t *rgba, int count) {
    if (!rgba || count<=0) return;
    Pixel table[256];
    whiteTable(table);
    // Most of the sky stays transparent. Skip eight empty pixels at once
    // without assuming aligned storage or a width divisible by eight.
    Pixel *pixels=(Pixel *)rgba;
    int i=0;
    for (; i<=count-8; i+=8) {
        uint64_t words[4];
        memcpy(words,pixels+i,sizeof words);
        if (!(words[0]|words[1]|words[2]|words[3])) continue;
        for (int j=0; j<8; ++j) pixels[i+j]=table[pixels[i+j].a];
    }
    for (; i<count; ++i) pixels[i]=table[pixels[i].a];
}
