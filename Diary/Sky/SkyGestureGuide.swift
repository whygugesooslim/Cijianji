import UIKit

/// Non-interactive artwork. The sky owns the gesture and the only display link.
@MainActor
final class SkyGestureGuide {
    let layer = CALayer()
    private let fingers: [CALayer]
    private let pen: CALayer
    private let ink: CALayer
    private let flow = CAGradientLayer()
    private let shade = CAGradientLayer()

    init(daylight: Bool) {
        fingers = [false, true].map { Self.pad(warm: $0, daylight: daylight) }
        pen = Self.stamp(width: 84, height: 84) { c in
            // Anchor the drawing at the tip so the nib keeps contact as the feather tilts.
            c.saveGState()
            c.scaleBy(x: 1.5, y: 1.5)
            c.translateBy(x: -3.65, y: -26.8)
            c.setShadow(offset: .zero, blur: 2.7, color: daylight ? Self.rgb(0x617f98, 0.72) : Self.rgb(0x00020a, 0.86))
            c.beginTransparencyLayer(auxiliaryInfo: nil)
            SkySymbol.drawQuill(in: c, withStroke: false)
            c.endTransparencyLayer()
            c.restoreGState()
            Self.halo(c, .zero, 13, 0xffbb63, 0.78)
            c.setFillColor(Self.rgb(0xfffaeb))
            c.fillEllipse(in: CGRect(x: -1.6, y: -1.6, width: 3.2, height: 3.2))
        }
        ink = Self.stamp(width: 52, height: 12) { c in
            func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }
            c.move(to: p(-26, 4))
            c.addCurve(to: p(5, -1), control1: p(-19, -4), control2: p(-11, -2))
            c.addCurve(to: p(26, -4), control1: p(16, 0), control2: p(19, -2))
            c.addCurve(to: p(5, 1), control1: p(19, 1), control2: p(14, 1))
            c.addCurve(to: p(-26, 4), control1: p(-9, 1), control2: p(-15, -2))
            c.clip()
            Self.wash(c, 26, daylight
                ? [Self.rgb(0xc88e47, 0.65), Self.rgb(0xeaae55), Self.rgb(0xd9923b), Self.rgb(0xf2c680, 0.42)]
                : [Self.rgb(0xfad490, 0.52), Self.rgb(0xfff6e0), Self.rgb(0xffce89), Self.rgb(0xfff2df, 0.25)])
        }
        ink.anchorPoint = CGPoint(x: 0, y: 0.5)
        ink.position = CGPoint(x: -26, y: 18)
        // A soft advancing edge lets the gold taper as it leaves the nib.
        flow.bounds = CGRect(x: 0, y: 0, width: 60, height: 12)
        flow.startPoint = CGPoint(x: 0.87, y: 0.5)
        flow.endPoint = CGPoint(x: 1, y: 0.5)
        flow.colors = [UIColor.black.cgColor, UIColor.clear.cgColor]
        ink.mask = flow
        layer.bounds = CGRect(x: -160, y: -112, width: 320, height: 224)
        shade.frame = layer.bounds
        shade.type = .radial
        shade.startPoint = CGPoint(x: 0.5, y: 0.5)
        shade.endPoint = CGPoint(x: 1, y: 1)
        shade.locations = [0, 0.23, 0.55, 1]
        shade.colors = [0.78, 0.52, 0.18, 0].map { Self.rgb(daylight ? 0xe3eef7 : 0x020918, $0) }
        layer.addSublayer(shade)
        layer.addSublayer(ink)
        layer.addSublayer(pen)
        for finger in fingers { layer.addSublayer(finger) }
    }

    func show(at center: CGPoint, elapsed: CGFloat, motion: Bool, empty: Bool) {
        let phase = motion ? elapsed : 2.04
        let inward = phase >= 3.24 && !empty
        let t = phase >= 3.24 ? phase - 3.24 : phase
        func ease(_ start: CGFloat, _ end: CGFloat) -> CGFloat {
            let x = min(1, max(0, (t - start) / (end - start)))
            return x * x * (3 - 2 * x)
        }
        layer.position = center
        if layer.opacity == 0 {
            layer.removeAnimation(forKey: "leave")
            layer.opacity = 1
        }
        layer.isHidden = t >= 3
        guard !layer.isHidden else { return }
        let reach = ease(0.36, 1.78)
        let distance = 32 + 68 * (inward ? 1 - reach : reach)
        let press = ease(0.06, 0.43) * (1 - ease(2.18, 2.67))
        let appearance = inward ? 0 : ease(0.85, 1.45) * (1 - ease(2.39, 3))
        shade.opacity = Float(max(0.58 * press, appearance))
        for (index, finger) in fingers.enumerated() {
            let side: CGFloat = index == 0 ? -1 : 1
            finger.position = CGPoint(x: side * 0.85 * distance, y: -side * 0.53 * distance)
            finger.opacity = Float(press * 0.94)
            let scale = 0.88 + 0.12 * press
            finger.setAffineTransform(CGAffineTransform(scaleX: scale, y: scale))
        }
        pen.opacity = Float(appearance)
        ink.opacity = pen.opacity
        guard appearance > 0 else { return }
        let land = ease(0.86, 1.32)
        let write = ease(1.21, 1.58)
        pen.position = CGPoint(x: -25 + 10 * write, y: 13 + 8 * land - 4 * write)
        pen.setAffineTransform(CGAffineTransform(rotationAngle: -0.14 + 0.14 * write))
        flow.position = CGPoint(x: -30 + 13 * write + 47 * ease(1.51, 1.94), y: 6)
    }

    func dismiss(motion: Bool) {
        guard layer.opacity > 0 else { return }
        layer.opacity = 0
        if motion && !layer.isHidden {
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 1
            fade.toValue = 0
            fade.duration = 0.14
            layer.add(fade, forKey: "leave")
        }
    }

    // Create the small transparent images once. Only their placement and opacity animate.
    private static func stamp(width: CGFloat, height: CGFloat, draw: (CGContext) -> Void) -> CALayer {
        let size = CGSize(width: width, height: height)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 3
        format.preferredRange = .standard
        let mark = CALayer()
        mark.bounds = CGRect(origin: .zero, size: size)
        mark.contents = UIGraphicsImageRenderer(size: size, format: format).image { canvas in
            canvas.cgContext.translateBy(x: width / 2, y: height / 2)
            draw(canvas.cgContext)
        }.cgImage
        return mark
    }

    private static func pad(warm: Bool, daylight: Bool) -> CALayer {
        let light = warm ? 0xffd494 : 0xb6daff
        let tint = warm ? 0xd7a55c : 0x719abd
        return stamp(width: 88, height: 88) { c in
            c.rotate(by: warm ? -0.56 : .pi - 0.56)
            halo(c, .zero, 44, daylight ? tint : 0x020715, daylight ? 0.50 : 0.80)
            halo(c, .zero, 33, light, 0.26)
            let rim = CGRect(x: -15, y: -15, width: 30, height: 30)
            c.saveGState()
            c.addEllipse(in: rim)
            c.clip()
            wash(c, 15, daylight
                ? [rgb(0xfffefb, 0.58), rgb(tint, 0.60), rgb(light, 0.52)]
                : [rgb(light, 0.26), rgb(0x101a25, 0.55), rgb(light, 0.4)])
            c.restoreGState()
            c.saveGState()
            c.addEllipse(in: rim)
            c.setLineWidth(1.15)
            c.replacePathWithStrokedPath()
            c.clip()
            wash(c, 15, [rgb(light, 0.35), rgb(light, 0.8), rgb(0xfffdf6)])
            c.restoreGState()
            c.addArc(center: .zero, radius: 18.4, startAngle: -1.03, endAngle: 1.03, clockwise: false)
            c.addQuadCurve(to: CGPoint(x: 9.47, y: -15.78), control: CGPoint(x: 25.4, y: 0))
            c.setFillColor(rgb(daylight ? tint : light, 0.6))
            c.fillPath()
            halo(c, CGPoint(x: 14, y: -4), 11, light, 0.8)
            c.setFillColor(rgb(0xfffdf6))
            c.fillEllipse(in: CGRect(x: 13.1, y: -5.4, width: 2.6, height: 2.6))
        }
    }

    private static func rgb(_ value: Int, _ alpha: CGFloat = 1) -> CGColor {
        CGColor(srgbRed: CGFloat(value >> 16) / 255, green: CGFloat((value >> 8) & 255) / 255,
                blue: CGFloat(value & 255) / 255, alpha: alpha)
    }

    private static func wash(_ c: CGContext, _ radius: CGFloat, _ colors: [CGColor]) {
        if let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors as CFArray, locations: nil) {
            c.drawLinearGradient(g, start: CGPoint(x: -radius, y: 0), end: CGPoint(x: radius, y: 0),
                                 options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        }
    }

    private static func halo(_ c: CGContext, _ center: CGPoint, _ radius: CGFloat, _ tint: Int, _ alpha: CGFloat) {
        let colors = [rgb(tint, alpha), rgb(tint, alpha * 0.44), rgb(tint, 0)]
        if let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                              colors: colors as CFArray, locations: [0, 0.34, 1]) {
            c.drawRadialGradient(g, startCenter: center, startRadius: 0, endCenter: center, endRadius: radius, options: [])
        }
    }
}
