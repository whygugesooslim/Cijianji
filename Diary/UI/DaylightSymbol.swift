import SwiftUI

/// Pearlescent counterparts to the three sky controls. Each mark is rendered
/// once when switching palettes, with the moving sky left visible around it.
enum DaylightSymbol: View, Sendable {
    case planet, lens, crossing

    var body: some View {
        Canvas { context, _ in
            context.withCGContext { draw(in: $0) }
        }
        .frame(width: 32, height: 32)
    }

    func draw(in c: CGContext) {
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }
        func color(_ hex: Int, _ alpha: CGFloat = 1) -> CGColor {
            CGColor(
                srgbRed: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255,
                blue: CGFloat(hex & 255) / 255, alpha: alpha)
        }
        func circle(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat) -> CGPath {
            CGPath(ellipseIn: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r), transform: nil)
        }
        func line(_ a: CGPoint, _ action: (CGMutablePath) -> Void) -> CGPath {
            let path = CGMutablePath()
            path.move(to: a)
            action(path)
            return path
        }
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        func paint(_ path: CGPath, _ palette: [CGColor], _ a: CGPoint, _ b: CGPoint, width: CGFloat? = nil) {
            c.saveGState()
            defer { c.restoreGState() }
            c.addPath(path)
            if let width {
                c.setLineWidth(width)
                c.replacePathWithStrokedPath()
            }
            c.clip()
            guard let g = CGGradient(colorsSpace: space, colors: palette as CFArray, locations: nil) else { return }
            c.drawLinearGradient(g, start: a, end: b, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        }
        func light(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat, _ palette: [CGColor]) {
            guard let g = CGGradient(colorsSpace: space, colors: palette as CFArray, locations: nil) else { return }
            c.drawRadialGradient(g, startCenter: p(x, y), startRadius: 0, endCenter: p(x, y), endRadius: r, options: [])
        }
        let white = color(0xfffffb)
        let silk = color(0xffedcf)
        let gold = color(0xe0b885)
        let azure = color(0x5789bd)
        let blue = color(0x96bfeb)
        let rose = color(0xd49e89)
        let bronze = color(0xae743e)
        let honey = color(0xc79559)
        let metal = [bronze, honey, silk, honey, bronze, gold, honey]
        func glint(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat) {
            let shape = CGMutablePath()
            shape.move(to: p(x, y - r))
            for i in 0..<4 {
                func pos(_ u: CGFloat, _ v: CGFloat) -> CGPoint {
                    let a = CGFloat(i) * .pi / 2
                    return p(x + r * 0.8 * (u * cos(a) - v * sin(a)), y + r * (u * sin(a) + v * cos(a)))
                }
                shape.addCurve(to: pos(1, 0), control1: pos(0.135, -0.21), control2: pos(0.21, -0.135))
            }
            light(x, y, r * 1.85, [color(0xfffcdf), color(0xffdb97, 0.29), color(0xffdb97, 0)])
            paint(shape, [honey, bronze, honey], p(x, y - r), p(x, y + r), width: 0.55)
            paint(shape, [bronze, gold, honey, bronze, gold], p(x - r * 0.7, y - r), p(x + r * 0.7, y + r))
            light(x, y, r * 0.39, [white, color(0xfff8d9, 0.85), color(0xfffbeb, 0)])
            let ray = line(p(x, y - r * 0.78)) { t in
                t.addQuadCurve(to: p(x, y + r * 0.78), control: p(x - r * 0.15, y))
                t.addQuadCurve(to: p(x, y - r * 0.78), control: p(x + r * 0.15, y))
            }
            paint(ray, [gold, white, silk], p(x, y - r), p(x, y + r))
        }
        c.saveGState()
        defer { c.restoreGState() }
        c.setLineJoin(.round)
        c.setLineCap(.round)
        switch self {
        case .planet:
            c.saveGState()
            c.translateBy(x: 15.65, y: 16.35)
            c.rotate(by: -0.43)
            let orbit = CGPath(ellipseIn: CGRect(x: -14.9, y: -4.2, width: 29.8, height: 8.4), transform: nil)
            paint(orbit, metal, p(-15, 0), p(15, 0), width: 1.25)

            // Soft, irregular bands of reflected sky fold around a warm pearl.
            let pearl = circle(0, 0, 9.1)
            paint(
                pearl,
                [
                    color(0xa0d4f6), white, color(0xffedce), color(0xdeadd2), color(0x7a97da),
                    color(0x538acb), color(0xffdea2),
                ], p(-3, -8.4), p(4.7, 8))
            c.saveGState()
            c.addPath(pearl)
            c.clip()
            light(
                -4.6, -4.1, 12.9,
                [
                    white, color(0xfffcef), color(0xd0ecff), color(0xb0d8fd, 0.88),
                    color(0x679cde, 0.68), color(0x5a95cf, 0),
                ])
            light(5.5, -4, 7.2, [color(0xffebb8), color(0xffe0bf, 0.53), color(0xf7b6ba, 0)])
            light(-7.5, 3.2, 7, [color(0xc3fff7), color(0xbddfff, 0.55), color(0xf7b6ba, 0)])
            light(
                0, 0, 9.3,
                [
                    color(0xe1e8ff, 0), color(0xe1e8ff, 0), color(0xe1e8ff, 0),
                    color(0xe1e8ff, 0), color(0xe1e8ff, 0), color(0xfff9e7, 0.26), color(0xfff5d5, 0.96),
                ])
            light(-3.6, -5, 2.3, [white, color(0xffffff, 0.95), color(0xfffefa, 0)])
            let crescent = line(p(7.1, -3)) { t in
                t.addCurve(to: p(2, 7.7), control1: p(8.6, 2.3), control2: p(5.6, 6.5))
                t.addQuadCurve(to: p(7.1, -3), control: p(9.2, 5.7))
            }
            paint(crescent, [silk, white, gold], p(7, -3), p(4, 8))
            c.restoreGState()
            paint(pearl, [gold, white, blue, azure, color(0xfbc68b)], p(1, -9), p(-1, 9), width: 0.56)
            let band = line(p(-14.9, 0)) { t in
                t.addCurve(to: p(14.9, 0), control1: p(-14.3, 4.2), control2: p(12.9, 4.2))
                t.addCurve(to: p(-14.9, 0), control1: p(14.6, 6.8), control2: p(-14.7, 6.8))
            }
            paint(band, [bronze, gold, bronze, gold, bronze], p(-14, 3), p(14, 3), width: 0.49)
            paint(band, [gold, bronze, gold, silk, white, gold, bronze, silk, gold], p(-14, 3), p(14, 3))
            let reflection = line(p(-14.8, 0)) { t in
                t.addCurve(to: p(14.8, 0), control1: p(-14.3, 4.34), control2: p(12.9, 4.34))
            }
            paint(reflection, [silk, white, silk, gold], p(-14, 3), p(14, 3), width: 0.55)
            c.restoreGState()
            glint(24.9, 5.7, 3.27)
            light(10.4, 13.3, 2.8, [white, color(0xffffff, 0.86), color(0xfffefa, 0)])
        case .lens:
            c.saveGState()
            c.translateBy(x: 13.3, y: 13.3)
            c.rotate(by: -.pi / 4)
            let neck = line(p(0, 9.5)) { $0.addLine(to: p(0, 12.8)) }
            paint(neck, [honey, silk, bronze], p(-1, 10), p(1, 10), width: 1.9)
            let handle = line(p(-1.3, 12.3)) { t in
                t.addLine(to: p(1.3, 12.3))
                t.addLine(to: p(1.88, 19.7))
                t.addCurve(to: p(-1.88, 19.7), control1: p(1.96, 22.7), control2: p(-1.96, 22.7))
                t.closeSubpath()
            }
            paint(handle, [bronze, honey, silk, white, gold, honey, bronze], p(-1.9, 18), p(1.95, 18))
            let collar = line(p(-1.85, 12.3)) { $0.addLine(to: p(1.85, 12.3)) }
            paint(collar, metal, p(-2, 12), p(2, 12), width: 1.3)
            c.restoreGState()

            let lens = circle(13.3, 13.3, 9.4)
            paint(lens, [color(0xfff4da, 0.4), color(0xd6e9ff, 0.69), color(0xffffff, 0.4)], p(6, 5), p(20, 21))
            light(
                13.3, 13.3, 9.5,
                [
                    color(0xfff9e9, 0.1), color(0xfffefc, 0.2), color(0xfeffff, 0.25),
                    color(0x8cb8ec, 0.66), color(0xfffdf9, 0.94),
                ])
            paint(lens, [gold, honey, azure, blue, rose, bronze, gold], p(5, 8), p(19, 20), width: 1.95)
            paint(lens, [bronze, white, gold, white, honey, gold, white], p(6, 20), p(21, 7), width: 0.64)
            let caustic = line(p(20.3, 13.9)) { t in
                t.addCurve(to: p(11.6, 20.3), control1: p(20.8, 18.7), control2: p(16.6, 21.6))
                t.addQuadCurve(to: p(20.3, 13.9), control: p(18.9, 19.8))
            }
            paint(caustic, [white, gold, white], p(12, 20), p(20, 14))
            let flare = line(p(6.3, 14.3)) { t in
                t.addCurve(to: p(15.2, 6.5), control1: p(6, 9), control2: p(10.6, 5.4))
                t.addQuadCurve(to: p(6.3, 14.3), control: p(9.2, 8.2))
            }
            paint(flare, [color(0xcbdfff, 0.3), white, color(0xffe8d6, 0.1)], p(6, 13), p(14, 7))
            glint(13.97, 13.93, 5.25)
            light(7.1, 6.2, 2.8, [white, color(0xfffcda, 0.45), color(0xfffbeb, 0)])
        case .crossing:
            let tail = line(p(1.6, 24.9)) { t in
                t.addCurve(to: p(24.6, 7.1), control1: p(13.5, 22), control2: p(12.3, 8))
                t.addCurve(to: p(1.6, 24.9), control1: p(15.9, 11.1), control2: p(13.9, 24.9))
            }
            let trace = line(p(2.8, 8.3)) { t in
                t.addCurve(to: p(13.72, 14.25), control1: p(7.7, 7.3), control2: p(10.8, 9.5))
                t.addQuadCurve(to: p(13.09, 15.19), control: p(13.38, 14.5))
                t.addQuadCurve(to: p(2.8, 8.3), control: p(7.45, 9.36))
                t.move(to: p(17.24, 18.25))
                t.addQuadCurve(to: p(25.9, 23), control: p(21.7, 22.7))
                t.addQuadCurve(to: p(16.56, 19.27), control: p(21.85, 25.45))
                t.addQuadCurve(to: p(17.24, 18.25), control: p(16.9, 18.95))
            }
            paint(tail, [rose, bronze, honey, gold, bronze], p(2, 25), p(24, 7), width: 0.75)
            paint(tail, [gold, bronze, gold, honey, silk, bronze, gold], p(2, 25), p(24, 7))
            paint(trace, [blue, azure, azure, rose, gold], p(3, 8), p(24, 24), width: 0.68)
            paint(trace, [blue, azure, blue, white, blue, rose, gold], p(3, 8), p(24, 24))
            let glimmer = line(p(3, 8.3)) { t in
                t.addCurve(to: p(13.45, 14.6), control1: p(7.7, 7.7), control2: p(10.4, 9.6))
                t.move(to: p(17.2, 18.7))
                t.addQuadCurve(to: p(25.8, 23.55), control: p(21.7, 23.1))
            }
            paint(glimmer, [white, blue, white, silk], p(3, 8), p(24, 24), width: 0.49)
            let edge = line(p(2.2, 24.8)) { t in
                t.addCurve(to: p(24.4, 7.2), control1: p(13.5, 22), control2: p(12.3, 8))
            }
            paint(edge, [silk, white, gold, silk], p(3, 24), p(24, 7), width: 0.54)
            let wake = line(p(6.1, 26.2)) { $0.addQuadCurve(to: p(14.4, 20.9), control: p(11.2, 25)) }
            paint(wake, [color(0xeab377, 0), gold, color(0xeab377, 0)], p(6, 26), p(14, 20), width: 0.9)
            glint(25.5, 7.6, 5.6)
            glint(26.25, 23.5, 4.7)
        }
    }
}
