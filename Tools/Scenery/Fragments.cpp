extern "C" {
#include "Art.h"
}
#include <cmath>
#include <cstdio>
#include <vector>
#include <algorithm>
#include <random>
namespace {
using namespace std;
// Original artwork lives in a 540×1174 coordinate system. Repaint its
// surfaces, mica and stars at display resolution before any compression.
constexpr int W=1440,H=3132,S=832;
constexpr float pixels=W/540.f;
constexpr float tau=6.28318530718f;
struct RGBA{ unsigned char r,g,b,a; };
struct RGB{ float r,g,b;
    void add(float x,float y,float z){r+=x;g+=y;b+=z;}
    void glow(float energy,float temp){
       add(energy*(.72f+.28f*temp),energy*(.861f+.024f*temp),energy*(1-.36f*temp));
    }
};
struct Chip{int seed; float x,y,width,angle,phase,alpha;};
struct Spark{float x,y,size,phase,sun,gain,move;};
struct Atlas{RGBA chip[S*S],rim[S*S];};
Atlas tiles[24];
RGBA base[W*H]; RGB work[W*H];
std::vector<Chip> points;
std::vector<Spark> dust;
float unit(float x){return min(1.f,max(0.f,x));}
float sq(float x){return x*x;}
unsigned char channel(float x){return (unsigned char)min(255.f,max(0.f,x+.5f));}
void scatter(float t) {
    for(const Spark &p:dust){
        float theta=t+p.phase;
        float x=pixels*(p.x+p.move*(sin(theta)+.26f*cos(theta+p.x))),y=pixels*(p.y+p.move*.66f*cos(theta+.23f));
        float e=p.gain*(.84f+.21f*cos(p.phase+t)+.08f*sin(2*t+p.x));
        float radius=.34f+p.size*pixels*.64f;
        int r=ceil(radius*5.f);
        for(int j=max(0,(int)y-r);j<=min(H-1,(int)y+r);j++)
            for(int i=max(0,(int)x-r);i<=min(W-1,(int)x+r);i++){
                float z=(sq(i-x)+sq(j-y))/sq(radius);
                if(z<24) work[j*W+i].glow((expf(-z)+.13f*expf(-z*.19f))*e,p.sun);
            }
    }
}
void render(const Chip &q,float t){
    auto &tile=tiles[q.seed-1];
    float theta=t+q.phase;
    float w=q.width*1.59f, mass=1/(.65f+.006f*w), angle=q.angle*tau/360.f+.045f*mass*sin(theta+.44f);
    float x=pixels*(q.x+4.7f*mass*sin(theta+q.phase)), y=pixels*(q.y+4.5f*mass*cos(theta));
    w*=pixels;
    float c=cosf(angle), s=sinf(angle);
    float tilt=.965f+.035f*cos(theta+.32f);
    float lighting=.95f+.05f*cos(theta-.14f);
    float sx=S/w,sy=sx/tilt;
    int n=ceil(w*.84f), grid=q.width<30?3:2;
    for(int j=max(0,(int)y-n);j<=min(H-1,(int)y+n);j++){
        for(int i=max(0,(int)x-n);i<=min(W-1,(int)x+n);i++){
            float u=((i-x)*c+(j-y)*s)*sx,v=(-(i-x)*s+(j-y)*c)*sy;
            auto &dst=work[j*W+i];
            float fall=(sq(u)+1.95f*sq(v))/(S*S);
            if(fall<.70f)dst.glow(q.alpha*(15.f+4.5f*cos(theta))*(expf(-7.34f*fall)+expf(-26.f*fall)*1.29f),.57f);
            if(abs(u)>S*.5f+sx||abs(v)>S*.5f+sy) continue;
            float r=0,g=0,b=0,a=0,edge=0;
            for(int k=0;k<grid;k++)for(int h=0;h<grid;h++){
                float dx=(k+.5f)/grid-.5f,dy=(h+.5f)/grid-.5f;
                float ix=u+(S-1)*.5f+sx*(c*dx+s*dy),iy=v+(S-1)*.5f+sy*(c*dy-s*dx);
                if(ix<0||ix>=S-1||iy<0||iy>=S-1) continue;
                int l=ix,m=iy;
                float fu=ix-l,fv=iy-m;
                for(int t0=0;t0<2;t0++)for(int t1=0;t1<2;t1++){
                    int z=(m+t0)*S+(l+t1);
                    float fac=(t1?fu:1-fu)*(t0?fv:1-fv);
                    auto &q0=tile.chip[z];
                    r+=fac*q0.r; g+=fac*q0.g;b+=fac*q0.b;a+=fac*q0.a;
                    edge+=fac*tile.rim[z].a;
                }
            }
            float mul=q.alpha/(grid*grid), trans=1.f-a*mul/255.f;
            float tone=(r+2*g+b)/4;
            float sweep=.5f+.5f*cosf((-u*.018f+.01f*v)*(300.f/S)+theta);
            float shine=(.32f+.56f*sweep)*edge;
            float silk=lighting*(.89f+.093f*sweep);
            float facets=(tone-129.f/255*a)*.32f;
            r+=facets; g+=facets; b+=facets;
            dst.r=dst.r*trans+mul*((.88f*r+.12f*tone)*silk+shine*.95f);
            dst.g=dst.g*trans+mul*((.84f*g+.16f*tone)*silk+shine*.92f);
            dst.b=dst.b*trans+mul*((.83f*b+.17f*tone)*silk+shine*.94f);
        }
    }
}
static void prepare() {
    constexpr int design=2, seed=7;
    points.clear(); dust.clear();
    if(!sky_paint_strip((uint8_t*)base,W,H,W,SkyFragments,seed,0,0,nullptr))abort();
    for(int i=0;i<24;i++){
        sky_paint_stamp((uint8_t*)tiles[i].chip,S,SkyNacre,i+1);
        sky_paint_rim((uint8_t*)tiles[i].rim,S,(uint8_t*)tiles[i].chip,S,SkyFacetEdge);
    }
    points={
        {5,433,232,45,-38,1,.78f},{20,113,338,91,38,.2f,.87f},
        {12,292,489,178,-40,3.1f,.96f},{6,441,609,72,53,5,.84f},
        {2,112,869,68,34,2.2f,.73f},{10,310,1121,90,-40,3,.74f}
    };
    mt19937 gen(402+design);
    auto ran=[&](){return (gen()>>8)/16777216.f;};
    auto heroes=points;
    for(int i=0;i<91;i++){
        float x=ran()*540,y=ran()*1174,m=ran();
        if(y<96||any_of(heroes.begin(),heroes.end(),[&](auto q){return hypot(x-q.x,y-q.y)<q.width*.6f;}))continue;
        points.push_back({int(1+ran()*23),x,y,4+16*m*m,ran()*180,ran()*tau,.19f+.4f*ran()});
    }
    for(int i=0;i<1120;i++){
        const auto p=heroes[i%heroes.size()];
        float th=ran()*tau,len=sqrtf(ran())*p.width*(i<710?.82f:1.56f);
        float r=p.angle*tau/360.f,dx=len*cosf(th),dy=.57f*len*sinf(th);
        float x=p.x+dx*cosf(r)-dy*sinf(r),y=p.y+dy*cosf(r)+dx*sinf(r),e=ran();
        dust.push_back({x,y,.42f+1.45f*e*e*e,ran()*tau,ran(),(45.f+98.f*ran())*(1-.36f*len/p.width),1.f+ran()*6.f});
    }
}
} // namespace

extern "C" void arc_fragments(uint8_t *bgra, int stride, int frame, int count) {
    if (frame == 0) prepare();
    const float theta = float(frame) / count * tau;
    for (int k=0; k<W*H; k++) work[k]={base[k].r*.91f+3,base[k].g*.94f+4,base[k].b*.971f+7};
    scatter(theta);
    for (auto p:points) render(p,theta);
    for (int y=0; y<H; y++) {
        auto row = reinterpret_cast<RGBA *>(bgra + y*stride);
        for (int x=0; x<W; x++) {
            auto &v=work[y*W+x];
            row[x]={channel(v.b),channel(v.g),channel(v.r),255};
        }
    }
}
