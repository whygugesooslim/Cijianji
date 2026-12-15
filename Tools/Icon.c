// Draw the dark icon and lightweight theme previews on macOS.
#include <CoreGraphics/CoreGraphics.h>
#include <ImageIO/ImageIO.h>
#include <math.h>
#include <stdlib.h>
#include <string.h>
#include "SkyBridge.h"

static void save(CGContextRef ctx, CFStringRef name, bool jpeg) {
    CGImageRef image = CGBitmapContextCreateImage(ctx);
    CFURLRef file = CFURLCreateWithFileSystemPath(NULL, name, kCFURLPOSIXPathStyle, false);
    if (!file || !image) exit(EXIT_FAILURE);
    CGImageDestinationRef dst = CGImageDestinationCreateWithURL(file, jpeg ? CFSTR("public.jpeg") : CFSTR("public.png"), 1, NULL);
    if (!dst) exit(EXIT_FAILURE);
    if (jpeg) {
        double quality = .94;
        CFNumberRef value = CFNumberCreate(NULL, kCFNumberDoubleType, &quality);
        const void *keys[] = { kCGImageDestinationLossyCompressionQuality }, *values[] = { value };
        CFDictionaryRef options = CFDictionaryCreate(NULL, keys, values, 1, NULL, NULL);
        CGImageDestinationAddImage(dst, image, options);
        CFRelease(options);
        CFRelease(value);
    } else {
        CGImageDestinationAddImage(dst, image, NULL);
    }
    if (!CGImageDestinationFinalize(dst)) exit(EXIT_FAILURE);
    CFRelease(dst);
    CFRelease(file);
    CGImageRelease(image);
}

enum { Width = 768, Height = 380 };

static CGContextRef bitmap(CGColorSpaceRef rgb, int w, int h) {
    CGContextRef ctx = CGBitmapContextCreate(NULL, w, h, 8, w * 4, rgb, kCGImageAlphaPremultipliedLast);
    if (!ctx) exit(EXIT_FAILURE);
    return ctx;
}

static void star(CGContextRef ctx, int seed, double x, double y, double fraction) {
    int pixels = 176;
    CGContextRef tile = bitmap(CGBitmapContextGetColorSpace(ctx), pixels, pixels);
    sky_paint_stamp(CGBitmapContextGetData(tile), pixels, SkyStar, seed);
    CGImageRef image = CGBitmapContextCreateImage(tile);
    if (!image) exit(EXIT_FAILURE);
    double side = Width * fraction;
    CGContextSaveGState(ctx);
    CGContextTranslateCTM(ctx, x * Width, (1 - y) * Height);
    CGContextDrawImage(ctx, CGRectMake(-side / 2, -side / 2, side, side), image);
    CGContextRestoreGState(ctx);
    CGImageRelease(image);
    CGContextRelease(tile);
}

static void cover(CGColorSpaceRef rgb, SkyPlate theme, double focus, CFStringRef name) {
    // Fixed examples for the theme chooser. The user's sky has its own seed.
    int span = 680;
    int w = span * 6 / 5, h = (int)round(span * 2.0625);
    CGContextRef field = bitmap(rgb, w, h);
    if (!sky_paint_strip(CGBitmapContextGetData(field), w, h, span, theme,
                         UINT64_C(0x437a1b05d2e9ca43), (int64_t)round((focus-.5)*h), NULL)) exit(EXIT_FAILURE);
    CGImageRef image = CGBitmapContextCreateImage(field);
    if (!image) exit(EXIT_FAILURE);
    CGContextRef ctx = bitmap(rgb, Width, Height);
    CGContextSetInterpolationQuality(ctx, kCGInterpolationHigh);
    double width = Width * 1.2, height = width * h / w;
    double bottom = (Height - height) * .5;
    CGContextDrawImage(ctx, CGRectMake((Width - width) / 2, bottom, width, height), image);
    CGImageRelease(image);
    CGContextRelease(field);
    if (theme == SkyGalaxy) {
        star(ctx, 0, .286, .38, .37);
        star(ctx, 1, .74, .55, .31);
    }
    save(ctx, name, true);
    CGContextRelease(ctx);
}

static double sq(double a) {
    return a * a;
}

static double glow(double x, double y, double cx, double cy, double a, double b, double theta) {
    x -= cx;
    y -= cy;
    double u = x * cos(theta) + y * sin(theta), v = -x * sin(theta) + y * cos(theta);
    return exp(-sq(u / a) - sq(v / b));
}

int main(int argc, char *argv[]) {
    const int s = 1024;
    CGColorSpaceRef rgb = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    if (!rgb) return EXIT_FAILURE;
    if (argc == 2 && !strcmp(argv[1], "--covers")) {
        cover(rgb, SkyNebula, .326, CFSTR("NebulaCover.jpg"));
        cover(rgb, SkyGalaxy, .509, CFSTR("GalaxyCover.jpg"));
        CGColorSpaceRelease(rgb);
        return EXIT_SUCCESS;
    }
    unsigned char *data = calloc(s * s, 4);
    if (!data)
        return EXIT_FAILURE;
    for (int y = 0; y < s; y++)
        for (int x = 0; x < s; x++) {
            double a = x - 512, b = y - 512, dx = x - 603, dy = y - 382;
            double l = .006 + glow(a, b, 40, -40, 240, 110, -.7) * .064;
            double cool = .003 + glow(a, b, -80, 25, 235, 151, -.85) * .071;
            double px = a * cos(.68) - b * sin(.68), py = a * sin(.68) + b * cos(.68);
            double r = hypot((px + 4) / 310, (py - 22) / 90);
            double t = atan2((py - 22) / 90, (px + 4) / 310);
            double edge = exp(-sq((r - 1) * 32));
            double rim = (cos(t + 2.2) + 1) * .5;
            l += edge * pow(rim, 1.3) * .77 + exp(-sq((r - 1) * 6)) * pow(rim, 1.9) * .12;
            cool += edge * .45 * (1 - rim) * (.65 + .32 * cos(t * 2.6)) + exp(-sq((r - 1) * 7)) * .04;
            double star =
                5 * exp(-sqrt(fabs(dx / 20)) - sqrt(fabs(dy / 28))) * exp(-(sq(dx / 102) + sq(dy / 119)));
            double spark = (1.5 * exp(-sq(dx / 4) - sq(dy / 63)) + 1.52 * exp(-sq(dx / 48) - sq(dy / 4)));
            l += star + spark + .40 * glow(dx, dy, 0, 0, 80, 80, 0);
            cool += star * .33 + spark * .4;
            unsigned char *p = data + 4 * (y * s + x);
            p[0] = fmin(255, 255 * l + 130 * cool);
            p[1] = fmin(255, 215 * l + 177 * cool);
            p[2] = fmin(255, 152 * l + 242 * cool);
            p[3] = 255;
        }
    CGContextRef ctx = CGBitmapContextCreate(data, s, s, 8, s * 4, rgb, kCGImageAlphaNoneSkipLast);
    if (!ctx)
        return EXIT_FAILURE;
    // Keep the dust pattern identical when the asset is regenerated.
    srand(5);
    for (int i = 0; i < 680; i++) {
        double t = 1.6 + ((double)rand() / RAND_MAX) * 2.45;
        double u = cos(t) * (301 + rand() % 41), v = sin(t) * (87 + rand() % 32) + 18;
        double x = u * cos(.68) + v * sin(.68) + 512, y = 512 + u * sin(.68) - v * cos(.68);
        double z = ((double)rand() / RAND_MAX), rad = .33 + pow(z, 9) * 2;
        CGContextSetRGBFillColor(ctx, 1, .91, .71, .12 + z * .65);
        CGContextFillEllipseInRect(ctx, CGRectMake(x - rad, y - rad, rad * 2, rad * 2));
    }
    save(ctx, CFSTR("Night.png"), false);
    CGContextRelease(ctx);
    free(data);
    CGColorSpaceRelease(rgb);
    return EXIT_SUCCESS;
}
