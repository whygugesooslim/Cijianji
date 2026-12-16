// Build-time refraction map. Sample the same 576 × 1536 facets at 3× density
// so the feathering and the light on a cut stay narrow on a Retina display.
#include "Art.h"
#include <algorithm>
#include <array>
#include <cmath>
#include <vector>
#include <dispatch/dispatch.h>

namespace {
constexpr int width = 1728, height = 4608, span = 37;
constexpr int columns = (576 + span - 1) / span + 4, rows = (1536 + span - 1) / span + 4;
struct Random {
    uint32_t state;
    double operator()() {
        state = 1664525u * state + 1013904223u;
        return state / 4294967296.0;
    }
    double normal() {
        double magnitude = sqrt(-2 * log(std::max((*this)(), 1e-9)));
        return magnitude * cos(2 * M_PI * (*this)());
    }
};

double smooth(double a, double b, double x) {
    double u = std::clamp((x-a)/(b-a), 0., 1.);
    return u*u*(3-2*u);
}
double hill(double x) { return exp(-x*x); }
uint8_t byte(double x) { return uint8_t(std::clamp(nearbyint(x), 0., 255.)); }

struct Lattice {
    std::array<float, 65536> samples;
    Lattice() {
        Random r{8773};
        for (auto &v : samples) v = r()*2-1;
    }
    double operator()(double x, double y) const {
        int i = floor(x), j = floor(y), k = i+j*256;
        double u = smooth(0,1,x-i), v = smooth(0,1,y-j);
        auto row = [&](int a) {
            double l = samples[a&65535], r = samples[(a+1)&65535];
            return l + (r-l)*u;
        };
        return row(k) + (row(k+256)-row(k))*v;
    }
};

struct Facet { double x,y,dx,dy,tilt,scale,sheen; };
struct Crystal {
    Lattice noise;
    std::vector<Facet> nearby[rows*columns];

    Crystal() {
        Random r{191384};
        for (int j=-1; j<rows-3; ++j) for (int i=-1; i<columns-3; ++i) {
            double x = (i+.1+r()*.8)*span, y = (j+.17+r()*.7)*span;
            int count = 1+floor((noise(x*.009,y*.009)+1.02)*5.9*pow(r(),1.68));
            for (int l=0; l<count; ++l) {
                double a=x+(l ? (r()-.5)*span : 0), b=y+(l ? (r()-.5)*span : 0);
                Facet point{a,b,r.normal()*.81,r.normal()*.76,r.normal()*.66,.36+.64*r(),r()-.5};
                int cell = (int(floor(b/span))+2)*columns + int(floor(a/span))+2;
                for (int di=-2; di<=2; ++di) for (int dj=-2; dj<=2; ++dj) {
                    int k = cell+dj*columns+di;
                    if (k>=0 && k<rows*columns) nearby[k].push_back(point);
                }
            }
        }
    }

    void sample(double i, double j, uint8_t *out) const {
        double s=noise(i*.009,j*.008), t=noise(i*.013+27,j*.009-5);
        double x=i+13*s+2.2*noise(i*.033,j*.069+3)+.65*noise(i*.219,j*.167);
        double y=j+27*t+3.4*noise(i*.037-3,j*.053)+.64*noise(i*.181+2,j*.21);
        int k=(int(floor(y/span))+2)*columns+int(floor(x/span))+2;
        double d1=1e5,d2=d1,d3=d1, turn=.65*s-.3*t+.22*sin(j*.018);
        const Facet *one=nullptr, *two=nullptr;
        for (const auto &p: nearby[k]) {
            double u=x-p.x,v=y-p.y+turn*u, d=.75*u*u+1.57*v*v;
            if (d<d1) { d3=d2; d2=d1; d1=d; two=one; one=&p; }
            else if (d<d2) { d3=d2; d2=d; two=&p; }
            else d3=std::min(d3,d);
        }
        double edge=sqrt(d2)-sqrt(d1), corner=sqrt(d3)-sqrt(d2);
        double u=(x-one->x)/span, v=(y-one->y)/span;
        double polish=smooth(-.26,.76,.16+.59*s+.65*t+.25*noise(.028*x,.027*y));
        double bevel=smooth(5.9,.51,edge), ridge=hill((edge-.62)*1.17), star=hill(.35*corner)*hill(.31*edge);
        double fracture=smooth(-.53,.26,one->sheen+.21*noise(.08*x,.09*y)-.1);
        double glint=(two->dx-one->dx)*.41+one->dy*.7;
        double slice=((two->x-one->x)-(two->y-one->y)*.56)/span;
        double band=sin((u+v*.56)*8+one->tilt*6);
        double face=.28*one->tilt+one->sheen*.39+.74*u+.37*v+.41*slice;
        double scale=(.18+.88*polish)*one->scale;
        float nx=(one->dx+.89*bevel*glint+.71*u+.47*slice+.11*band)*scale;
        float ny=(one->dy-.46*bevel*glint+.62*v+.32*slice-.18*band)*scale;
        float tint=(face+.39*bevel*glint)*scale;
        float glimmer=(25*face+(ridge*52+bevel*22*glint+star*91)*fracture+4*band)*scale;
        out[0]=byte(128+double(nx)*60);
        out[1]=byte(128+double(ny)*60);
        out[2]=byte(128+(double(tint)*23+glimmer*.74)*2.1);
        out[3]=255;
    }
};
}

extern "C" void arc_prism(uint8_t *rgba) {
    const Crystal field;
    const auto *map = &field;
    dispatch_apply(height, DISPATCH_APPLY_AUTO, ^(size_t y) {
        for (int x=0; x<width; ++x)
            map->sample((x+.5)/3-.5,(y+.5)/3-.5,rgba+4*(width*y+x));
    });
}
