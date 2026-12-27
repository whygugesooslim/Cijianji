import SwiftUI

/// One position per scene. Both river finishes occupy the same position.
enum ThemeArc {
    static let dissolve: TimeInterval = 0.42
    static let themes = ThemePreferences.themes
    static let keys = ["Starlight", "Water", "Nebula", "Fragments", "Galaxy", "Cloud", "Crystal"]

    static func index(_ theme: SkyTheme) -> Int {
        themes.firstIndex(of: theme.isRiver ? .mist : theme) ?? 0
    }

    static func slot(_ n: Int) -> Int {
        (n % themes.count + themes.count) % themes.count
    }

    static func delta(_ d: CGFloat) -> CGFloat {
        let count = CGFloat(themes.count)
        return d - count * floor((d + count / 2) / count)
    }

    static func destination(_ position: CGFloat, inertia: CGFloat) -> CGFloat {
        (position + min(0.39, max(-0.39, inertia))).rounded()
    }
}

extension View {
    // Silver lettering can cross a white ridge even in a night scene. Keep
    // both penumbras close to the strokes so the sky around them stays clear.
    func skyInkContrast(night: Double) -> some View {
        let shade = Color(red: 0.026, green: 0.056, blue: 0.108)
        return shadow(color: shade.opacity(0.53 * night), radius: 1.05, y: 0.3)
            .shadow(color: shade.opacity(0.32 * night), radius: 3.4)
    }
}

/// On the live sky, let the outgoing strokes disappear before drawing the
/// next name. Both river finishes share the same inscription.
struct PaintedThemeTitle: View {
    let theme: SkyTheme
    let height: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        let half = ThemeArc.dissolve / 2
        let ink = theme.isDaylight ? Color(red: 0.18, green: 0.22, blue: 0.25) : .white
        ZStack {
            ThemeTitle(name: theme.title, height: height, ink: ink)
                .skyInkContrast(night: theme.isDaylight ? 0 : 1)
                .id(theme.title)
                .transition(reduced ? .identity : .asymmetric(
                    insertion: .opacity.animation(.easeOut(duration: half).delay(half)),
                    removal: .opacity.animation(.easeIn(duration: half))))
        }
        .animation(reduced ? nil : .linear(duration: ThemeArc.dissolve), value: theme.title)
    }
}

struct ThemeTile: Shape {
    func path(in rect: CGRect) -> Path {
        let w = rect.width, h = rect.height
        let corner = min(h * 0.21, 13), inset = w * 0.058
        let arc = min(h * 0.038, 3)
        var p = Path()
        p.move(to: CGPoint(x: corner, y: arc))
        p.addQuadCurve(to: CGPoint(x: w - corner, y: arc), control: CGPoint(x: w / 2, y: -arc))
        p.addQuadCurve(to: CGPoint(x: w - inset * 0.17, y: corner + arc), control: CGPoint(x: w, y: arc * 1.2))
        p.addLine(to: CGPoint(x: w - inset, y: h - corner))
        p.addQuadCurve(to: CGPoint(x: w - inset - corner, y: h), control: CGPoint(x: w - inset * 1.18, y: h))
        p.addQuadCurve(to: CGPoint(x: inset + corner, y: h), control: CGPoint(x: w / 2, y: h - 2 * arc))
        p.addQuadCurve(to: CGPoint(x: inset, y: h - corner), control: CGPoint(x: inset * 1.18, y: h))
        p.addLine(to: CGPoint(x: inset * 0.17, y: corner + arc))
        p.addQuadCurve(to: CGPoint(x: corner, y: arc), control: CGPoint(x: 0, y: arc * 1.2))
        p.closeSubpath()
        return p
    }
}

// The phone lens follows the viewport. On a desk the objects keep their
// physical size. A quarter turn of the wrist should still move one stop.
struct ThemeFan {
    let wide: Bool
    let width: CGFloat

    init(size: CGSize, wide: Bool) {
        self.wide = wide
        width = wide ? min(size.width, min(376, max(286, size.height * 0.44))) : size.width
    }

    var radius: CGFloat { wide ? innerRadius + width * 0.135 : width * 0.935 }
    var innerRadius: CGFloat { wide ? width * 2.74 : width * 321 / 402 }
    var rise: CGFloat { width * (wide ? 0.019 : 10 / 402) }

    func angle(_ d: CGFloat) -> CGFloat {
        if wide { return d * 0.079 }
        let foreshortening = 0.043 * smooth((abs(d) - 0.55) / 1.45)
        return d * 0.274 - (d < 0 ? -foreshortening : foreshortening)
    }
    var pitch: CGFloat { innerRadius * sin(angle(1)) }
    var selectedHeight: CGFloat { width * (wide ? 0.148 : 0.162) }
    var lowerEdge: CGFloat { radius - innerRadius - rise + selectedHeight / 2 }
    var titleHeight: CGFloat { width * (wide ? 0.072 : 0.085) }

    func size(at distance: CGFloat) -> CGSize {
        let focus = smooth(1 - distance)
        let edge = smooth(distance - 1)
        if wide {
            let w = width * (0.171 + 0.043 * focus - 0.019 * edge)
            return CGSize(width: w, height: w * (332 / 480))
        }
        return CGSize(
            width: width * (0.191 + 0.039 * focus - 0.031 * edge),
            height: selectedHeight - width * (0.020 * (1 - focus) + 0.018 * edge))
    }
}
