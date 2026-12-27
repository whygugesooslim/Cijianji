import SwiftUI

extension ThemePreferences {
    // Steps include the join between the last and first scene. The two
    // finishes of the river share one place on the arc.
    func browse(_ step: Int) {
        let prior = current ?? .whiteNebula
        let item = ThemeArc.themes[ThemeArc.slot(ThemeArc.index(prior) + step)]
        if item.isRiver {
            choose(prior.isRiver ? (prior == .glass ? .mist : .glass) : river)
        } else if prior != item {
            choose(item)
        }
    }
}

/// The live sky underneath stays in the same window and at the same date.
/// Six fixed targets let the pointer compare two scenes without chasing them.
struct DesktopThemes: View {
    let themes: ThemePreferences
    let painted: SkyTheme
    let settings: () -> Void
    let close: () -> Void
    @Environment(\.accessibilityReduceMotion) private var quiet
    @State private var hover: Int?

    private static let pictures = ThemeArc.keys.map { Daylight.image("Arc" + $0 + "Tile.jpg") }
    private var choice: SkyTheme { themes.current ?? .whiteNebula }
    private var selected: Int { ThemeArc.index(choice) }
    private var ink: Color { painted.isDaylight ? Color(red: 0.18, green: 0.22, blue: 0.25) : .white }
    private var change: Animation { .easeInOut(duration: quiet ? 0.1 : 0.26) }
    private var dissolve: Animation? { quiet ? nil : .easeInOut(duration: ThemeArc.dissolve) }

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            let fan = ThemeFan(size: geo.size, wide: true)
            let pitch = min(fan.pitch, (w - 46) / 6)
            let title = min(25, fan.titleHeight)
            let y = h - min(62, max(38, h * 0.07))
            ZStack(alignment: .topLeading) {
                ForEach(ThemeArc.themes.indices, id: \.self) { i in
                    let d = CGFloat(i) - 2.5
                    let offset = pitch * d
                    let lift: CGFloat = (i == selected ? 6 : i == hover ? 3 : 0)
                    tile(i, width: pitch)
                        .rotationEffect(.radians(fan.angle(d) * 0.8))
                        .position(x: w / 2 + offset, y: y - title - pitch * 0.46 + d * d * pitch * 0.033 - lift)
                        .animation(change, value: selected)
                        .animation(change, value: hover)
                }
                Button {
                    if painted.isRiver && choice.isRiver { themes.browse(0) } else { close() }
                } label: {
                    PaintedThemeTitle(theme: painted, height: title)
                        .frame(minHeight: 38).contentShape(Rectangle())
                }
                .help(painted.isRiver ? "切换水纹与琉璃" : "回到星空")
                .position(x: w / 2, y: y)
                HStack(spacing: 8) {
                    Button(action: settings) {
                        ink.frame(width: 19, height: 19).mask(JournalGlyph.gear)
                            .frame(width: 38, height: 38).contentShape(Circle())
                    }
                    .help("设置 ⌘,").accessibilityLabel("设置")
                    Button(action: close) {
                        Image(systemName: "xmark").font(.system(size: 16, weight: .light))
                            .frame(width: 38, height: 38).contentShape(Circle())
                    }
                    .help("回到星空 Esc").accessibilityLabel("关闭")
                }
                .foregroundStyle(ink).opacity(0.84)
                .skyInkContrast(night: painted.isDaylight ? 0 : 1)
                .animation(dissolve, value: painted.isDaylight)
                .padding(.trailing, min(44, w * 0.046)).padding(.top, min(32, h * 0.044))
                .frame(width: w, height: h, alignment: .topTrailing)
            }
            .frame(width: w, height: h)
            .buttonStyle(.plain)
            .focusEffectDisabled()
        }
    }

    private func tile(_ i: Int, width: CGFloat) -> some View {
        let item = ThemeArc.themes[i]
        let active = selected == i
        let size = width * (active ? 0.94 : hover == i ? 0.83 : 0.77)
        let glass = item.isRiver && themes.river == .glass
        let index = glass ? 6 : i
        return Button { themes.browse(i - selected) } label: {
            Group {
                if let image = Self.pictures[index] {
                    Image(decorative: image, scale: 1).resizable().interpolation(.high).scaledToFill()
                } else {
                    Text(item.title).font(.system(size: 12)).foregroundStyle(ink)
                }
            }
            .frame(width: size, height: size * 332 / 480)
            .clipShape(ThemeTile())
            .shadow(color: .black.opacity(active ? 0.20 : 0.12), radius: 3, y: 1.5)
            .opacity(active || hover == i ? 1 : 0.80)
            .frame(width: width, height: max(44, width * 0.70))
            .contentShape(Rectangle())
        }
        .onHover { if $0 { hover = i } else if hover == i { hover = nil } }
        .accessibilityLabel(item.title)
        .accessibilityValue(item.isRiver ? (glass ? "琉璃" : "水纹") : "")
        .accessibilityAddTraits(active ? .isSelected : [])
        .help(active && item.isRiver ? "切换水纹与琉璃" : item.title)
    }
}
