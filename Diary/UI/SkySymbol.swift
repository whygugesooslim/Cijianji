import SwiftUI

/// Drawn at 32 points. A pale edge and a second, dimmer face survive downsampling.
enum SkySymbol: View, Sendable {
    case planet, lens, crossing, quill

    var body: some View {
        Canvas { context, _ in
            context.withCGContext { draw(in: $0) }
        }
        .frame(width: 32, height: 32)
    }

    private func draw(in c: CGContext) {
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }
        func rgb(_ code: Int, _ alpha: CGFloat = 1) -> CGColor {
            CGColor(
                srgbRed: CGFloat((code >> 16) & 255) / 255, green: CGFloat((code >> 8) & 255) / 255,
                blue: CGFloat(code & 255) / 255, alpha: alpha)
        }
        let snow = rgb(0xf9fcff)
        let sun = rgb(0xffdaa4)
        let mist = rgb(0xb3cce9)
        let glint = [mist, snow, rgb(0xffefda), rgb(0xc89661)]
        let brass = [rgb(0xd69758), sun, rgb(0xfff9eb), rgb(0xdda764)]
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        func oval(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat) -> CGRect {
            CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r)
        }
        func path(_ a: CGPoint, _ action: (CGMutablePath) -> Void) -> CGMutablePath {
            let line = CGMutablePath()
            line.move(to: a)
            action(line)
            return line
        }
        func gradient(_ line: CGPath, _ colors: [CGColor], _ a: CGPoint, _ b: CGPoint, stroke: CGFloat? = nil) {
            c.saveGState()
            defer { c.restoreGState() }
            c.addPath(line)
            if let stroke {
                c.setLineWidth(stroke)
                c.replacePathWithStrokedPath()
            }
            c.clip()
            guard let g = CGGradient(colorsSpace: space, colors: colors as CFArray, locations: nil) else { return }
            c.drawLinearGradient(g, start: a, end: b, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        }
        func shine(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat, _ code: Int, _ a: CGFloat) {
            let colors = [rgb(code, a), rgb(code, a * 0.23), rgb(code, 0)]
            guard let grad = CGGradient(colorsSpace: space, colors: colors as CFArray, locations: [0, 0.36, 1])
            else { return }
            c.drawRadialGradient(
                grad, startCenter: p(x, y), startRadius: 0, endCenter: p(x, y), endRadius: r, options: [])
        }
        func star(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat) {
            let a = path(p(x, y - r)) { s in
                s.addCurve(
                    to: p(x + r * 0.83, y), control1: p(x + 0.14 * r, y - 0.17 * r),
                    control2: p(x + 0.18 * r, y - 0.15 * r))
                s.addCurve(
                    to: p(x, y + r), control1: p(x + 0.18 * r, y + 0.15 * r),
                    control2: p(x + 0.14 * r, y + 0.17 * r))
                s.addCurve(
                    to: p(x - r * 0.83, y), control1: p(x - 0.14 * r, y + 0.17 * r),
                    control2: p(x - 0.18 * r, y + 0.15 * r))
                s.addCurve(
                    to: p(x, y - r), control1: p(x - 0.18 * r, y - 0.15 * r),
                    control2: p(x - 0.14 * r, y - 0.17 * r))
            }
            shine(x, y, 1.72 * r, 0xffcb78, 0.50)
            gradient(a, [sun, snow, sun], p(x, y - r), p(x, y + r))
            c.setFillColor(snow)
            c.fillEllipse(in: oval(x, y, r * 0.205))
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
            let ring = CGPath(ellipseIn: CGRect(x: -14.9, y: -4.2, width: 29.8, height: 8.4), transform: nil)
            gradient(ring, [mist, rgb(0xffdec0, 0.44), sun], p(-15, 0), p(15, 0), stroke: 0.95)
            let globe = CGPath(ellipseIn: oval(0, 0, 9.1), transform: nil)
            gradient(
                globe, [rgb(0xf7fbff), rgb(0xbad1e8), rgb(0x52627f), rgb(0x1b2333), rgb(0x9b8263)],
                p(-3, -8), p(5, 8.3))
            let rim = path(p(5.4, -7.3)) { t in
                t.addCurve(to: p(-6.8, 6.1), control1: p(-2.4, -10.1), control2: p(-10, -1.3))
                t.addCurve(to: p(5.4, -7.3), control1: p(-10.4, 0.3), control2: p(-2.8, -12.3))
            }
            gradient(rim, [snow, sun], p(-6, -5), p(2, 8))
            gradient(globe, [snow, rgb(0xc2d6f4, 0.36), sun], p(-5, -7), p(5, 8.3), stroke: 0.87)
            let band = path(p(-14.9, 0)) { t in
                t.addCurve(to: p(14.9, 0), control1: p(-14.3, 4.4), control2: p(12.9, 4.4))
                t.addCurve(to: p(-14.9, 0), control1: p(14.6, 6.8), control2: p(-14.7, 6.8))
            }
            gradient(band, [mist, snow, rgb(0xffcf89), snow], p(-14.9, 3), p(14.9, 3))
            c.restoreGState()
            star(24.9, 5.7, 3.27)
        case .lens:
            let lens = CGPath(ellipseIn: oval(13.3, 13.3, 9.4), transform: nil)
            gradient(
                lens, [rgb(0x9cc5fc, 0.44), rgb(0x102639, 0.57), rgb(0x20263a, 0.45), rgb(0xe5f0ff, 0.4)],
                p(8, 6), p(19, 23))
            gradient(lens, glint, p(7, 3), p(20, 23), stroke: 1.65)
            gradient(
                path(p(6.55, 13.8)) { t in
                    t.addCurve(to: p(15, 6.9), control1: p(6.2, 9.3), control2: p(10.6, 5.8))
                    t.addQuadCurve(to: p(6.55, 13.8), control: p(9.2, 8))
                }, [rgb(0xcbdfff, 0.3), snow, rgb(0xffe8d6, 0.1)], p(6, 13), p(14, 7))
            star(13.97, 13.93, 5.25)
            c.translateBy(x: 13.3, y: 13.3)
            c.rotate(by: -CGFloat.pi / 4)
            gradient(path(p(0, 9.7)) { $0.addLine(to: p(0, 12.5)) }, [mist, sun], p(-1, 10), p(1, 10), stroke: 1.7)
            let handle = path(p(-1.3, 12.3)) { t in
                t.addLine(to: p(1.3, 12.3))
                t.addLine(to: p(1.88, 19.7))
                t.addCurve(to: p(-1.88, 19.7), control1: p(1.96, 22.7), control2: p(-1.96, 22.7))
                t.closeSubpath()
            }
            gradient(handle, brass, p(-1.9, 18), p(1.95, 18))
            gradient(
                path(p(-1.85, 12.3)) { $0.addLine(to: p(1.85, 12.3)) }, [snow, sun], p(-2, 12), p(2, 12),
                stroke: 1.2)
        case .crossing:
            let tail = path(p(1.6, 24.9)) { t in
                t.addCurve(to: p(24.6, 7.1), control1: p(13.5, 22.0), control2: p(12.3, 8))
                t.addCurve(to: p(1.6, 24.9), control1: p(15.9, 11.1), control2: p(13.9, 24.9))
            }
            gradient(tail, [rgb(0xb2cdfd, 0.4), snow, sun], p(4, 25), p(23, 7))
            let trace = path(p(2.8, 8.3)) { t in
                t.addCurve(to: p(13.8, 13.4), control1: p(7.7, 7.3), control2: p(10.7, 9.5))
                t.addQuadCurve(to: p(12.8, 15), control: p(13.6, 14))
                t.addQuadCurve(to: p(2.8, 8.3), control: p(8.4, 9.5))
                t.move(to: p(17.5, 18.2))
                t.addQuadCurve(to: p(25.9, 23), control: p(21.7, 22.7))
                t.addQuadCurve(to: p(16.4, 20.1), control: p(21.9, 25.6))
            }
            gradient(trace, [sun, rgb(0xd2e2ff), snow], p(4, 8), p(24, 24))
            star(25.5, 7.6, 5.6)
            star(26.25, 23.5, 4.7)
            gradient(
                path(p(6.1, 26.2)) { t in
                    t.addQuadCurve(to: p(14.4, 20.9), control: p(11.2, 25))
                }, [rgb(0xffd492, 0.05), sun, rgb(0xffe6ae, 0)], p(6, 26), p(14, 20), stroke: 1)
        case .quill:
            Self.drawQuill(in: c, withStroke: true)
            shine(3.8, 27.3, 4.2, 0xffca7c, 0.62)
            c.setFillColor(snow)
            c.fillEllipse(in: oval(3.9, 27.15, 0.88))
        }
    }

    static func drawQuill(in c: CGContext, withStroke: Bool) {
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }
        func light(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor {
            CGColor(red: r, green: g, blue: b, alpha: a)
        }
        func wash(_ colors: [CGColor], _ from: CGPoint, _ to: CGPoint) {
            c.saveGState()
            c.clip(using: .evenOdd)
            if let tint = CGGradient(
                colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors as CFArray, locations: nil)
            {
                c.drawLinearGradient(
                    tint, start: from, end: to, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
            }
            c.restoreGState()
        }
        let white = light(1, 0.99, 0.94)
        let pearl = light(0.88, 0.93, 0.98)
        let shadow = light(0.53, 0.66, 0.79)
        let straw = light(1, 0.90, 0.70)
        let amber = light(0.85, 0.62, 0.36)

        // The gesture demonstration reveals the ink separately from the pen.
        if withStroke {
            c.beginPath()
            c.move(to: p(2.85, 29.45))
            c.addCurve(to: p(16.7, 26.9), control1: p(6.5, 26.45), control2: p(11.7, 26.25))
            c.addCurve(to: p(28.1, 25.2), control1: p(21.5, 27.55), control2: p(24.6, 27.25))
            c.addCurve(to: p(16.3, 28.45), control1: p(24.7, 28.35), control2: p(21.3, 29.3))
            c.addCurve(to: p(2.85, 29.45), control1: p(10.7, 27.5), control2: p(7.5, 27.65))
            wash([amber, straw, light(1, 0.91, 0.72, 0.42)], p(3, 29), p(27, 26))
        }

        // Work along the quill's axis. The gaps on either side of the rachis are transparent.
        c.saveGState()
        defer { c.restoreGState() }
        c.translateBy(x: 3.65, y: 26.8)
        c.rotate(by: -.pi / 4)

        c.move(to: p(6.65, -3.18))
        c.addCurve(to: p(15.5, -8.25), control1: p(8.35, -5.95), control2: p(11.2, -7.5))
        c.addQuadCurve(to: p(12.7, -5.49), control: p(13.6, -6.94))
        c.addCurve(to: p(23.15, -7.7), control1: p(16.45, -8.25), control2: p(19.4, -8.85))
        c.addLine(to: p(21.3, -6.66))
        c.addCurve(to: p(34.15, -0.24), control1: p(26.7, -6.6), control2: p(31.8, -3.45))
        c.addCurve(to: p(6.65, -3.18), control1: p(25.4, -4.65), control2: p(16.65, -6.08))
        wash([pearl, white, light(0.75, 0.85, 0.94)], p(11, -4), p(30, -6))

        c.move(to: p(7.4, -0.05))
        c.addCurve(to: p(34.15, -0.24), control1: p(15.2, -2.2), control2: p(25.9, -2.1))
        c.addCurve(to: p(22.5, 4.96), control1: p(29.25, 1.2), control2: p(27.6, 4.36))
        c.addQuadCurve(to: p(25.04, 2.13), control: p(24.14, 3.49))
        c.addCurve(to: p(13.38, 4.37), control1: p(21.48, 4.32), control2: p(18.5, 5.98))
        c.addLine(to: p(16.34, 2.92))
        c.addQuadCurve(to: p(7.4, -0.05), control: p(10.45, 3.52))
        wash([white, pearl, shadow], p(20, -1.7), p(18, 5.15))

        // Two narrow reflections follow the split feather.
        c.move(to: p(14.05, 4.32))
        c.addQuadCurve(to: p(23.28, 3.21), control: p(18.25, 6.12))
        c.addQuadCurve(to: p(14.05, 4.32), control: p(18.15, 5.05))
        c.move(to: p(23.05, 4.65))
        c.addQuadCurve(to: p(32.18, 0.55), control: p(27.2, 3.94))
        c.addQuadCurve(to: p(23.05, 4.65), control: p(27.36, 3.05))
        c.setFillColor(light(1, 0.96, 0.83, 0.88))
        c.fillPath()

        // The shaft widens into a split metal nib with a small breathing hole.
        c.move(to: p(0.05, 0.02))
        c.addLine(to: p(3.18, -2.96))
        c.addQuadCurve(to: p(6.05, -2.37), control: p(4.44, -2.91))
        c.addCurve(to: p(31.85, -0.76), control1: p(14.6, -4.64), control2: p(24.5, -4.12))
        c.addCurve(to: p(6.46, -0.77), control1: p(21.9, -3.48), control2: p(13.02, -2.02))
        c.addLine(to: p(4.25, 1.6))
        c.addLine(to: p(0.15, 0.53))
        c.addLine(to: p(3.72, -0.34))
        c.addLine(to: p(3.55, -1.02))
        c.closePath()
        c.addEllipse(in: CGRect(x: 3.04, y: -1.48, width: 1.38, height: 1.38))
        wash([white, straw, amber, straw], p(1.8, -0.4), p(30.4, -1.2))
    }
}
