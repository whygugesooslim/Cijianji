import UIKit

/// Lettering belongs to the material. Its position comes from the same sample as the hit target.
@MainActor
final class SkyCalendarInk {
    let layer = CALayer()
    private var sprites: [CALayer] = []
    private let ink: [String: CGImage]
    private var used = 0

    init(ink: [String: CGImage]) {
        self.ink = ink
        layer.name = "sky.calendar"
    }

    func place(_ text: String, at center: CGPoint, month: Bool, frame f: SkyFrame,
               touched: Bool, sparse: Bool = false) {
        // During a pinch neighbouring motifs can pass through one another. Let
        // the letters dissolve before that point, also when the gesture reverses.
        let weight = month ? 1 - smooth((f.zoom - 0.08) / 0.36) :
            smooth((f.zoom - 0.55) / 0.37) * (1 - smooth((f.zoom - 1) / 0.21))
        guard weight > 0.003 else { return }
        let inset = min(center.x, f.width - center.x, center.y, f.height - center.y)
        let margin: CGFloat = month ? 28 : 14
        let visible = weight * smooth((inset - margin * 0.6) / margin)
        guard visible > 0.003, let image = ink[text] else { return }
        if sprites.count == used {
            let sprite = CALayer()
            sprite.minificationFilter = .trilinear
            layer.addSublayer(sprite)
            sprites.append(sprite)
        }
        let sprite = sprites[used]
        used += 1
        if sprite.name != text {
            sprite.contents = image
            sprite.bounds = CGRect(x: 0, y: 0, width: CGFloat(image.width) / 3, height: CGFloat(image.height) / 3)
            sprite.name = text
        }
        let size = max(0.95, min(1.07, f.width / 394)) * (sparse ? 1.11 : 1)
        let scale = size * (1 + 0.15 * (f.zoom - (month ? 0 : 1)))
        sprite.isHidden = false
        sprite.position = center
        sprite.setAffineTransform(CGAffineTransform(scaleX: scale, y: scale))
        sprite.opacity = Float(visible * (touched ? 1 : 0.94))
    }

    func finish() {
        for sprite in sprites.dropFirst(used) where !sprite.isHidden { sprite.isHidden = true }
        used = 0
    }

    // Prepare small, reusable glyphs off the gesture path, alongside the sky.
    nonisolated static func color(_ style: SkyTheme.Lettering) -> UIColor {
        switch style {
        case .pearl: UIColor(red: 1, green: 0.998, blue: 0.971, alpha: 1)
        case .moon: UIColor(red: 1, green: 0.97, blue: 0.895, alpha: 1)
        }
    }

    nonisolated static func relief(_ style: SkyTheme.Lettering) -> UIColor {
        switch style {
        case .pearl: UIColor(red: 0.345, green: 0.449, blue: 0.564, alpha: 1)
        case .moon: .black
        }
    }

    nonisolated static func tiles(_ style: SkyTheme.Lettering) -> [String: CGImage] {
        let month = JournalFace.kai.font(22)
        let day = UIFont(name: "SnellRoundhand", size: 25) ?? .italicSystemFont(ofSize: 18)
        let slant = CGAffineTransform(a: 1, b: 0.018, c: 0.045, d: 1, tx: 0, ty: 0)
        var tiles: [String: CGImage] = [:]
        for text in SkyTimeline.monthMarks where !Task.isCancelled {
            tiles[text] = paint(text, font: month, transform: slant, style: style)
        }
        for text in SkyTimeline.dayNames where !Task.isCancelled {
            tiles[text] = paint(text, font: day, transform: .identity, style: style)
        }
        return tiles
    }

    // Center on the painted strokes, not the font's baseline or advance.
    nonisolated private static func paint(_ text: String, font: UIFont, transform: CGAffineTransform,
                                          style: SkyTheme.Lettering) -> CGImage? {
        let lettering = NSAttributedString(string: text, attributes: [
            .font: font, .kern: 0.48, .strokeWidth: style == .moon ? -1.31 : -1.77,
            .foregroundColor: color(style)
        ])
        let line = CTLineCreateWithAttributedString(lettering)
        let bounds = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds).applying(transform)
        let box = CGSize(width: ceil(bounds.width) + 8, height: ceil(bounds.height) + 6)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 3
        format.preferredRange = .standard
        return UIGraphicsImageRenderer(size: box, format: format).image { render in
            let context = render.cgContext
            context.translateBy(x: box.width / 2, y: box.height / 2)
            context.scaleBy(x: 1, y: -1)
            let ground = style == .moon ? UIColor(red: 0.009, green: 0.025, blue: 0.063, alpha: 1) : relief(style)
            if style == .moon {
                context.saveGState()
                context.scaleBy(x: box.width / 2, y: box.height / 2)
                let stops: [CGFloat] = [0.41, 0.34, 0.18, 0]
                let colors = stops.map { ground.withAlphaComponent($0).cgColor }
                if let shade = CGGradient(colorsSpace: nil, colors: colors as CFArray, locations: [0, 0.36, 0.67, 1]) {
                    context.drawRadialGradient(shade, startCenter: .zero, startRadius: 0, endCenter: .zero,
                                               endRadius: 1, options: [])
                }
                context.restoreGState()
            }
            context.translateBy(x: -bounds.midX, y: -bounds.midY)
            context.concatenate(transform)
            context.textMatrix = .identity
            if style == .pearl {
                // A narrow relief follows the strokes. Clear paper stays clear between them.
                context.setShadow(offset: CGSize(width: 0, height: 0.42), blur: 1.05, color: ground.cgColor)
                CTLineDraw(line, context)
                context.textPosition = .zero
                context.setShadow(offset: .zero, blur: 0.65, color: ground.cgColor)
            } else {
                context.setShadow(offset: .zero, blur: 2, color: ground.withAlphaComponent(0.80).cgColor)
            }
            CTLineDraw(line, context)
        }.cgImage
    }
}
