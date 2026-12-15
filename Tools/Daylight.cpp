// One independent ivory colourway of Night.png. Same orbit, light source and seeded dust.
// clang++ -std=c++17 -O3 Daylight.cpp -framework CoreGraphics -framework ImageIO -framework CoreFoundation -o ivory
#include <CoreGraphics/CoreGraphics.h>
#include <ImageIO/ImageIO.h>
#include <algorithm>
#include <cmath>
#include <cstdlib>
#include <string>
#include <vector>
using namespace std;
namespace {
constexpr int n=1024;
struct RGB {
    double r,g,b;
    RGB(int rgb=0):r((rgb>>16)&255),g((rgb>>8)&255),b(rgb&255){}
    RGB(double r,double g,double b):r(r),g(g),b(b){}
    RGB operator*(double a) const {return {r*a,g*a,b*a};}
    RGB operator+(RGB c) const {return {r+c.r,g+c.g,b+c.b};}
    RGB operator-(RGB c) const {return {r-c.r,g-c.g,b-c.b};}
};
inline double unit(double t){return clamp(t,0.,1.);}
inline double sm(double a,double b,double t){t=unit((t-a)/(b-a));return t*t*(3-2*t);}
inline double sq(double t){return t*t;}
inline double bell(double x){return exp(-sq(x));}
inline double glow(double x,double y,double a,double b,double angle=0){
    return exp(-sq((x*cos(angle)+y*sin(angle))/a)-sq((-x*sin(angle)+y*cos(angle))/b));
}
inline RGB mix(RGB a,RGB b,double t){return a+(b-a)*unit(t);}
struct Coordinates {
    double x,y,dx,dy,r,t,rim,star,spark;
    Coordinates(double u,double v):x(u-512),y(v-512),dx(u-603),dy(v-382){
        const double px=x*cos(.68)-y*sin(.68), py=x*sin(.68)+y*cos(.68);
        r=hypot((px+4)/310,(py-22)/90);
        t=atan2((py-22)/90,(px+4)/310);
        rim=.5+.5*cos(t+2.2);
        star=5*exp(-sqrt(abs(dx/20))-sqrt(abs(dy/28)))*glow(dx,dy,102,119);
        spark=1.5*glow(dx,dy,4,63)+1.52*glow(dx,dy,48,4);
    }
};
RGB ivory(int i,int j){
    const Coordinates p(i,j);
    const double a=p.x,b=p.y;
    const double w=glow(a-40,b+40,240,110,-.7),c=glow(a+80,b-25,235,151,-.85);
    RGB base=mix(0xfffef9,0xebeef4,sm(-534,665,.48*a+.81*b));
    base=mix(base,0xfff4e4,.43*glow(a+324,b-381,400,442));
    base=mix(base,0xe4edf8,.37*glow(a-353,b+327,333,402));
    base=mix(base,0xc5d7ec,.25*c);
    base=mix(base,0xfff0d9,.23*w);
    // Thin warm and cool bands remain attached to the original ellipse.
    double d=(p.r-1)*32.;
    double u=pow(p.rim,1.3),v=(1-p.rim)*(.65+.32*cos(2.6*p.t));
    double h=u/(u+v+.00001);
    // Delicate glints are only a few pixels wide, with a softer edge on the far side.
    double norm=32*hypot(cos(p.t)/310.,sin(p.t)/90.);
    double lift=cos(p.t)*.22+sin(p.t)*.92;
    double strength=unit(.48+.56*u+.16*v);
    double haze=bell((p.r-1)*6)*pow(p.rim,1.9), mist=bell((p.r-1)*7);
    RGB out=mix(base,mix(0x91badf,0xf6d9a6,h),.086*mist+.14*haze);
    out=mix(out,mix(0x4f6783,0xc49055,h),.28*bell((d-6*lift*norm)/(1.23+6*norm))*strength);
    out=mix(out,mix(0x6883a7,0xb98444,h),(.96*bell(d*.92)+.126*bell(d*.42))*strength);
    out=mix(out,mix(0xeaf8ff,0xfff8de,h),.72*bell((d+.09+.41*lift)/.68));
    out=mix(out,0xffffff,.49*bell((d+.19+.51*lift)/.253));

    // Keep the four original rays white against their own pale champagne halo.
    double halo=glow(p.dx,p.dy,80,80);
    double exposure=p.star*1.106+p.spark*1.20+.4*halo;
    double near=sm(.03,.87,exposure);
    out=mix(out,0xc6cfdb,.28*glow(p.dx,p.dy,103,101));
    out=mix(out,0xe5b361,.86*near);
    out=mix(out,0xffedc7,.78*sm(.59,1.08,exposure));
    out=mix(out,0xffffff,sm(.84,1.21,exposure));
    return out;
}
void draw(const string& filename){
    vector<unsigned char> pixels(n*n*4);
    auto channel=[](double b){return static_cast<unsigned char>(clamp(b+.5,0.,255.));};
    for (int j=0;j<n;j++)for(int i=0;i<n;i++){
        RGB color=ivory(i,j);
        unsigned char *p=pixels.data()+4*(j*n+i);
        p[0]=channel(color.r); p[1]=channel(color.g);p[2]=channel(color.b);p[3]=255;
    }
    CGColorSpaceRef rgb=CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef ctx=CGBitmapContextCreate(pixels.data(),n,n,8,4*n,rgb,kCGImageAlphaNoneSkipLast);
    if(!ctx)exit(2);
    srand(5);
    for(int i=0;i<680;i++){
        double t=1.6+(double(rand())/RAND_MAX)*2.45;
        double u=cos(t)*(301+rand()%41),v=sin(t)*(87+rand()%32)+18;
        double x=u*cos(.68)+v*sin(.68)+512,y=512+u*sin(.68)-v*cos(.68);
        double z=double(rand())/RAND_MAX,r=.33+pow(z,9)*2;
        CGContextSetRGBFillColor(ctx,.727,.506,.228,.15+.70*z);
        CGContextFillEllipseInRect(ctx,CGRectMake(x-r,y-r,r*2,r*2));
    }
    auto image=CGBitmapContextCreateImage(ctx);
    auto path=CFURLCreateFromFileSystemRepresentation(nullptr,(const UInt8*)filename.data(),filename.size(),false);
    auto output=CGImageDestinationCreateWithURL(path,CFSTR("public.png"),1,nullptr);
    if(!output)exit(3);
    CGImageDestinationAddImage(output,image,nullptr);
    if(!CGImageDestinationFinalize(output))exit(4);
    CFRelease(output); CFRelease(path); CGImageRelease(image); CGContextRelease(ctx);CGColorSpaceRelease(rgb);
}
}
int main(){
    draw("Daylight.png");
}
