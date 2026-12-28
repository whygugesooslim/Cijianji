import DiaryDomain
import SwiftUI

struct WritingGlass<S: InsettableShape>: ViewModifier {
    let shape: S
    var active = false
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        let light = scheme == .light
        let glass: Glass = light && !opaque ? .clear : .regular
        let base = WritingInk.glass.opacity(opaque ? 1 : 0.10)
        let sheen = Color.white.opacity(light ? 0.86 : 0.24)
        let shade = Color(red: 0.46, green: 0.40, blue: 0.31)
        content.background {
            // Feather the glass independently. The label stays sharp.
            shape.fill(base)
                .glassEffect(glass.tint(WritingInk.glass.opacity(light ? 0.10 : 0.34)), in: shape)
                .opacity(opaque || active ? 1 : 0.86)
                .mask { shape.fill(.white).blur(radius: opaque ? 0 : 1.45) }
                .overlay {
                    shape.fill(RadialGradient(colors: [sheen, .clear],
                        center: UnitPoint(x: 0.36, y: -0.12), startRadius: 1, endRadius: 25))
                    shape.fill(LinearGradient(colors: [.white.opacity(light ? 0.14 : 0.035), .clear,
                        shade.opacity(light ? 0.15 : 0.075)], startPoint: .top, endPoint: .bottom))
                    shape.strokeBorder(sheen, lineWidth: 2.1).blur(radius: 1.95).clipShape(shape)
                }
                .shadow(color: shade.opacity(light ? 0.10 : 0), radius: 2.35, y: 1.8)
                .allowsHitTesting(false)
        }
    }
}

// Layout and prefetch use the same column and uncropped image rows.
struct PaperMeasure {
    static let fullText: CGFloat = 560
    static let paletteWidth: CGFloat = 282

    static func toolsFit(in viewport: CGSize) -> Bool {
        let margin = (viewport.width - fullText) / 2
        return margin >= paletteWidth + 24 && viewport.height >= 248
    }

    static func dateInset(_ width: CGFloat) -> CGFloat {
        min(124, max(76, (width - 920) / 3))
    }

    // Let the first lines sit between the date and the quill when both
    // margins can fit their controls. A late page also carries a subtitle.
    static func headerOverlap(width: CGFloat, late: Bool, room: CGFloat) -> CGFloat {
        let gutter = (width - fullText) / 2
        let free = gutter - (late ? 270 : 222)
        return min(max(0, free * 2), 46 + room * 37)
    }

    let text: CGFloat
    let inset: CGFloat
    let top: CGFloat
    let single: CGFloat
    private let rowLimit: CGFloat

    func rows(for block: DiaryBlock) -> [DiaryImages.Row] {
        let photo = block.kind == .photo && block.assets.count == 1
        return DiaryImages.rows(block.assets, width: photo ? single : text, limit: rowLimit)
    }

    static func viewport(_ available: CGSize, paired: Bool) -> CGSize {
        guard paired, available.width >= 854 else { return available }
        return CGSize(width: available.width / 2, height: available.height)
    }

    @MainActor init(width: CGFloat, room: CGFloat, height: CGFloat = .infinity,
                    pad: Bool = SkyPlatform.largeScreen, pageMargin: CGFloat? = nil) {
        let margin = pageMargin ?? min(72, max(20, width * (0.107 + room * 0.014)))
        let content = max(1, width - 2 * margin)
        let space = max(14, width * (0.046 + room * 0.035))
        if pad {
            text = min(content, Self.fullText)
            // On a full page, echo the two-character indent on both sides.
            // Reclaim that space gradually when the window becomes narrower.
            single = text - min(80, max(0, text - 320) / 3)
            rowLimit = min(360, max(220, height * 0.46))
            inset = (width - text) / 2
            top = min(space, 32 + 24 * room)
        } else {
            text = content
            single = content
            rowLimit = .infinity
            inset = margin
            top = space
        }
    }
}
