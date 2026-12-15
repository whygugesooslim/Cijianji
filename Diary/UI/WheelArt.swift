import UIKit

/// The rotating disc and the translucent, stationary top setting.
enum WheelArt {
    static let side: CGFloat = 360
    static let rimBounds = CGRect(x: 92, y: 4, width: 176, height: 110)

    @concurrent static func render(dark: Bool, river: SkyTheme, scale: CGFloat) async -> (UIImage, UIImage) {
        let format = UIGraphicsImageRendererFormat()
        format.scale = max(2, scale)
        format.preferredRange = .standard
        let printer = UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format)
        let disc = printer.image { page in
            let brush = DialBrush(page.cgContext, dark: dark)
            brush.drawSkies(river)
        }
        let reflection = UIGraphicsImageRenderer(size: rimBounds.size, format: format).image { page in
            page.cgContext.translateBy(x: -rimBounds.minX, y: -rimBounds.minY)
            let brush = DialBrush(page.cgContext, dark: dark)
            brush.drawRim()
        }
        return (disc, reflection)
    }
}

private struct DialBrush {
    let c: CGContext
    let dark: Bool
    let pitch = WheelGeometry.pitch

    init(_ context: CGContext, dark: Bool) {
        c = context
        self.dark = dark
        c.translateBy(x: WheelArt.side / 2, y: WheelArt.side / 2)
        c.interpolationQuality = .high
        c.setLineCap(.round)
    }

    func drawSkies(_ river: SkyTheme) {
        let shape = facet()
        for (i, theme) in WheelGeometry.themes.enumerated() {
            if Task.isCancelled { return }
            c.saveGState()
            c.rotate(by: pitch * CGFloat(i))
            // The cast shadow is cut from the same arc as the glass, leaving the centre open.
            c.saveGState()
            c.setShadow(offset: .zero, blur: 9, color: rgb(0x0a1426, dark ? 0.90 : 0.32))
            c.setFillColor(rgb(0x152237))
            c.addPath(shape)
            c.fillPath()
            c.restoreGState()
            c.saveGState()
            c.addPath(shape)
            c.clip()
            autoreleasepool {
                let image = SkyThumbnail.load(theme.isRiver ? river : theme)
                image?.draw(in: CGRect(x: -86, y: -150, width: 172, height: 86))
            }
            let darken: CGFloat = theme.isDaylight ? 0.57 : 0.74
            let shadow = rgb(0x071320, darken)
            let edge = rgb(0xfff1ce, 0.63)
            c.drawRadialGradient(gradient([shadow, edge, rgb(0xffffff, 0), rgb(0x977759, 0.02),
                                           rgb(0x102439, 0.10), edge, shadow],
                                         [0, 0.032, 0.13, 0.65, 0.925, 0.985, 1]),
                                 startCenter: .zero, startRadius: 78, endCenter: .zero, endRadius: 148,
                                 options: [.drawsAfterEndLocation, .drawsBeforeStartLocation])
            // Oblique caustic on the extremities of each segment.
            c.setBlendMode(.screen)
            linear([rgb(0xd2ecff, 0.26), rgb(0xffffff, 0), rgb(0xffefd2, 0.10), rgb(0xffefd2, 0)],
                   from: CGPoint(x: -67, y: -125), to: CGPoint(x: 53, y: -96))
            c.restoreGState()
            metal(shape, width: 1.16, phase: -0.97 * CGFloat(i))
            for r in [CGFloat(76), 150] {
                c.addArc(center: .zero, radius: r, startAngle: -.pi / 2 - pitch / 2 + 0.07,
                         endAngle: -.pi / 2 + pitch / 2 - 0.07, clockwise: false)
                c.setLineWidth(0.55)
                c.setStrokeColor(rgb(dark ? 0xf6dcaa : 0x83572a, 0.62))
                c.strokePath()
            }
            c.rotate(by: -pitch / 2)
            jewel(0, -152, width: 2.25, height: 3.4, tint: dark ? 0xf6ddaf : 0xa0754a)
            c.restoreGState()
        }
        for i in 0..<120 {
            let a = CGFloat(i) * .pi / 60
            let big = i % 10 == 0
            let r: CGFloat = big ? 163 : i % 5 == 0 ? 160.5 : 158.5
            c.setStrokeColor(rgb(dark ? 0xf0d8ad : 0x745136, big ? 0.86 : i % 5 == 0 ? 0.61 : 0.30))
            c.setLineWidth(big ? 0.82 : 0.47)
            c.move(to: at(155.4, a))
            c.addLine(to: at(r, a))
            c.strokePath()
        }
        for r: CGFloat in [70.5, 153.5, 167] {
            let circle = CGPath(ellipseIn: CGRect(x: -r, y: -r, width: r * 2, height: r * 2), transform: nil)
            metal(circle, width: r == 167 ? 0.52 : 0.82, phase: r)
        }
    }

    // Sweep a constant-width weave along the centre line. Sampling the bends
    // as part of the same path keeps the threads moving through all four turns.
    func drawRim() {
        let half: CGFloat = 3
        let corner: CGFloat = 6
        let inset = corner + 1.75
        let outer = pitch / 2 - asin(inset / (148 - corner))
        let inner = pitch / 2 - asin(inset / (78 + corner))
        let top = at(148 - corner, outer), base = at(78 + corner, inner)
        let normal = pitch / 2 + .pi / 2

        // Build one side at roughly one point per sample, then reflect it.
        var side: [(point: CGPoint, normal: CGPoint)] = []
        func arc(_ center: CGPoint, _ radius: CGFloat, from start: CGFloat, to end: CGFloat) {
            let steps = Int(ceil(radius * abs(end - start)))
            for i in 0..<steps {
                let angle = start + (end - start) * CGFloat(i) / CGFloat(steps)
                let p = at(radius, angle)
                side.append((CGPoint(x: center.x + p.x, y: center.y + p.y), at(end > start ? 1 : -1, angle)))
            }
        }
        arc(.zero, 148, from: 0, to: outer)
        arc(top, corner, from: outer, to: normal)
        let dx = base.x - top.x, dy = base.y - top.y
        let steps = Int(ceil(hypot(dx, dy)))
        let shift = at(corner, normal)
        for i in 0..<steps {
            let t = CGFloat(i) / CGFloat(steps)
            side.append((CGPoint(x: top.x + shift.x + dx * t, y: top.y + shift.y + dy * t), at(1, normal)))
        }
        arc(base, corner, from: normal, to: .pi + inner)
        arc(.zero, 78, from: inner, to: 0)
        side.append((at(78, 0), at(-1, 0)))

        func thread(_ radius: CGFloat, phase: CGFloat? = nil, width: CGFloat, color: CGColor) {
            let end = side.count - 1
            for i in 0..<(2 * end) {
                let (p, n) = side[i <= end ? i : 2 * end - i]
                let d = phase.map { radius * sin(5 * .pi * CGFloat(i) / CGFloat(end) + $0) } ?? radius
                let point = CGPoint(x: (i <= end ? 1 : -1) * (p.x + n.x * d), y: p.y + n.y * d)
                if i == 0 { c.move(to: point) } else { c.addLine(to: point) }
            }
            c.closePath()
            c.setLineWidth(width)
            c.setStrokeColor(color)
            c.strokePath()
        }

        c.setLineJoin(.round)
        if dark {
            thread(half, width: 0.40, color: rgb(0xf0f6ff, 0.75))
            thread(-half, width: 0.34, color: rgb(0xe0edf6, 0.68))
            for i in 0..<3 {
                let angle = CGFloat(i) * (2 * .pi / 3)
                thread(half * 0.86, phase: angle, width: 0.43, color: rgb(0xf4f8ff, 0.94))
                thread(half * 0.79, phase: angle + 0.58, width: 0.27, color: rgb(0xc0d7e6, 0.79))
            }
        } else {
            thread(half, width: 0.60, color: rgb(0xfffef7))
            thread(-half, width: 0.53, color: rgb(0xfffef7, 0.96))
            for i in 0..<4 {
                let angle = CGFloat(i) * .pi / 2
                thread(half * 0.80, phase: angle, width: 0.40, color: rgb(0xc9ae78, 0.91))
                thread(half * 0.84, phase: angle + .pi / 4, width: 0.44, color: rgb(i.isMultiple(of: 2) ? 0xfffef7 : 0xf0d59d))
            }
        }
    }

    private func at(_ r: CGFloat, _ a: CGFloat) -> CGPoint { CGPoint(x: r * sin(a), y: -r * cos(a)) }

    private func facet() -> CGPath {
        let path = CGMutablePath()
        let a = pitch / 2 - 0.012, b = pitch / 2 - 0.022
        path.addArc(center: .zero, radius: 148, startAngle: -.pi / 2 - a + 0.039,
                    endAngle: -.pi / 2 + a - 0.039, clockwise: false)
        path.addQuadCurve(to: at(142, a), control: at(148, a))
        path.addLine(to: at(82, b))
        path.addQuadCurve(to: at(78, b - 0.054), control: at(78, b))
        path.addArc(center: .zero, radius: 78, startAngle: -.pi / 2 + b - 0.054,
                    endAngle: -.pi / 2 - b + 0.054, clockwise: true)
        path.addQuadCurve(to: at(82, -b), control: at(78, -b))
        path.addLine(to: at(142, -a))
        path.addQuadCurve(to: at(148, -a + 0.039), control: at(148, -a))
        path.closeSubpath()
        return path
    }

    private func rgb(_ hex: Int, _ alpha: CGFloat = 1) -> CGColor {
        CGColor(red: CGFloat(hex >> 16) / 255, green: CGFloat(hex >> 8 & 255) / 255,
                blue: CGFloat(hex & 255) / 255, alpha: alpha)
    }

    private func gradient(_ colors: [CGColor], _ locations: [CGFloat]? = nil) -> CGGradient {
        CGGradient(colorsSpace: nil, colors: colors as CFArray, locations: locations)!
    }

    private func linear(_ colors: [CGColor], from start: CGPoint, to end: CGPoint) {
        c.drawLinearGradient(gradient(colors), start: start, end: end,
                             options: [.drawsAfterEndLocation, .drawsBeforeStartLocation])
    }

    private func metal(_ path: CGPath, width: CGFloat, phase: CGFloat) {
        c.saveGState()
        c.addPath(path)
        c.setLineWidth(width)
        c.replacePathWithStrokedPath()
        c.clip()
        let bright = rgb(0xffedc8), gold = rgb(0xbf9358), cool = rgb(0xe5f2f7)
        let shadow = rgb(dark ? 0x575258 : 0x927c64, 0.77)
        let v = at(1, phase + 0.49)
        let rect = path.boundingBoxOfPath
        let reach = 0.49 * max(rect.width, rect.height)
        let start = CGPoint(x: rect.midX - reach * v.x, y: rect.midY - reach * v.y)
        let end = CGPoint(x: rect.midX + reach * v.x, y: rect.midY + reach * v.y)
        linear([bright, shadow, gold, cool, shadow, gold, bright, shadow, cool, gold, bright],
               from: start, to: end)
        c.restoreGState()
    }

    private func jewel(_ x: CGFloat, _ y: CGFloat, width w: CGFloat, height h: CGFloat, tint: Int) {
        c.setFillColor(rgb(tint))
        c.move(to: CGPoint(x: x, y: y - h))
        c.addLine(to: CGPoint(x: x + w, y: y))
        c.addLine(to: CGPoint(x: x, y: y + h))
        c.addLine(to: CGPoint(x: x - w, y: y))
        c.fillPath()
    }
}
