import SwiftUI

/// Only the first visit waits for “进入”.
struct ThemeSelector: View {
    let initial: SkyTheme
    let first: Bool
    let apply: (SkyTheme) -> Void
    @AppStorage("riverGlass") private var rememberedGlass = false
    @State private var slot: SkyTheme?
    @State private var glass: Bool?
    @State private var rotation: CGFloat?
    @State private var facing: SkyTheme?
    @State private var artworkReady = false
    @State private var backdropReady = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduced

    private var river: SkyTheme {
        (glass ?? (initial.isRiver ? initial == .glass : rememberedGlass)) ? .glass : .mist
    }
    private var choice: SkyTheme { (slot ?? initial).isRiver ? river : (slot ?? initial) }
    private var dark: Bool { scheme == .dark }
    private var ready: Bool { artworkReady && backdropReady }
    private var inFrame: Bool { facing == nil || facing == (choice.isRiver ? .mist : choice) }

    var body: some View {
        GeometryReader { box in
            let gap: CGFloat = first ? min(30, box.size.height * 0.032) : 4
            // Reserve the river row to keep the wheel still.
            let choiceHeight: CGFloat = first ? 84 : 74
            let free = box.size.height - choiceHeight - (first ? 106 + 2 * gap : 24)
            let size = max(0, min(box.size.width, free, 448))
            VStack(spacing: gap) {
                if first {
                    Text("选择主题").font(.custom("STSongti-SC-Regular", size: 18))
                        .tracking(5).padding(.leading, 5)
                        .foregroundStyle(WritingInk.moon.opacity(0.90))
                        .accessibilityAddTraits(.isHeader)
                }
                ThemeWheel(initial: initial, river: river, onReady: { artworkReady = true }, preview: { angle in
                    rotation = angle
                    facing = WheelGeometry.themes[WheelGeometry.index(angle)]
                }) { item, settled in
                    slot = item
                    if settled && !first { apply(item.isRiver ? river : item) }
                }
                .frame(width: size, height: size)
                VStack(spacing: 16) {
                    ZStack {
                        selection
                            .id(choice.title)
                            .transition(reduced ? .identity : .asymmetric(
                                insertion: .opacity.animation(.easeOut(duration: 0.16).delay(0.09)),
                                removal: .opacity.animation(.easeIn(duration: 0.09))))
                    }
                    .frame(height: choiceHeight)
                    .animation(reduced ? nil : .easeInOut(duration: 0.25), value: choice.title)
                    // Keep a quick tap on Enter tied to the destination. Reveal its
                    // name only once the visible sector reaches the fixed setting.
                    .opacity(inFrame ? 1 : 0)
                    .allowsHitTesting(inFrame)
                    .accessibilityHidden(!inFrame)
                    .animation(reduced ? nil : .easeOut(duration: inFrame ? 0.16 : 0.08), value: inFrame)
                    if first { proceed }
                }
            }
            .frame(width: box.size.width, height: box.size.height)
        }
        .background {
            WheelBackdrop(initial: initial, river: river, rotation: $rotation, ready: $backdropReady)
                .mask(LinearGradient(colors: [.clear, .white, .white, .clear],
                                     startPoint: .top, endPoint: .bottom))
                .ignoresSafeArea(edges: first ? .all : [])
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            RadialGradient(colors: [WritingInk.gold.opacity(dark ? 0.04 : 0.065),
                                    WritingInk.mist.opacity(0.08), .clear],
                           center: .center, startRadius: 18, endRadius: 260)
                .allowsHitTesting(false)
        }
        .opacity(ready ? 1 : 0)
        .disabled(!ready)
        .accessibilityHidden(!ready)
        .animation(.easeInOut(duration: reduced ? 0.12 : 0.25), value: ready)
        .background { if first { WritingInk.paper.ignoresSafeArea() } }
    }

    @concurrent static func previewImage(_ theme: SkyTheme) async -> UIImage? {
        if theme == .cloudDream || theme == .whiteNebula {
            let source = theme == .cloudDream ? "Cloud.jpg" : "Starlight.jpg"
            if let url = Bundle.main.url(forResource: source, withExtension: nil),
               let image = UIImage(contentsOfFile: url.path) {
                // UIKit fits the long side. Match the source ratio to cap both axes.
                let height = min(1800, floor(320 * image.size.height / image.size.width))
                if let small = image.preparingThumbnail(of: CGSize(width: 320, height: height)) {
                    return small
                }
            }
        }
        // Rotate only the preview, leaving the source untouched.
        guard let cover = SkyThumbnail.load(theme),
              let pixels = (cover.preparingForDisplay() ?? cover).cgImage else { return nil }
        return UIImage(cgImage: pixels, scale: cover.scale, orientation: .right)
    }

    private var selection: some View {
        VStack(spacing: first ? 11 : 8) {
            ThemeTitle(name: choice.title, first: first)
            if choice.isRiver {
                Picker("梦河纹理", selection: Binding(get: { river }, set: {
                    glass = $0 == .glass
                    if !first { apply($0) }
                })) {
                    Text("水纹").tag(SkyTheme.mist)
                    Text("琉璃").tag(SkyTheme.glass)
                }
                .pickerStyle(.segmented).frame(width: 156)
                .accessibilityIdentifier("theme.finish")
            }
        }
        .padding(.horizontal, 18)
    }

    private var proceed: some View {
        Button { apply(choice) } label: {
            HStack(spacing: 12) {
                Text("进入")
                    .tracking(3).font(.system(size: 16, weight: .medium, design: .serif))
                Image(systemName: "arrow.right").font(.system(size: 15, weight: .light))
            }
            .foregroundStyle(WritingInk.moon)
            .frame(width: 140, height: 52)
            .contentShape(Capsule())
        }
        .buttonStyle(DialButton())
        .accessibilityLabel("进入" + choice.title)
        .accessibilityIdentifier("theme.confirm")
    }
}

private struct WheelBackdrop: View {
    let initial: SkyTheme
    let river: SkyTheme
    @Binding var rotation: CGFloat?
    @Binding var ready: Bool
    @State private var images: [SkyTheme: UIImage] = [:]
    @Environment(\.colorScheme) private var scheme
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        let pair = rotation.map(WheelGeometry.blend) ?? (from: initial, to: initial, fraction: 0)
        let a = pair.from.isRiver ? river : pair.from
        let b = pair.to.isRiver ? river : pair.to
        // Keep the two weights additive so the paper never flashes through.
        ZStack {
            if let image = images[a], pair.fraction < 1 {
                backdrop(image, for: a).id(a).opacity(images[b] == nil ? 1 : 1 - pair.fraction)
            }
            if let image = images[b], pair.fraction > 0 {
                backdrop(image, for: b).id(b).opacity(images[a] == nil ? 1 : pair.fraction)
                    .blendMode(.plusLighter)
            }
        }
        .compositingGroup()
        .animation(reduced ? nil : .easeInOut(duration: 0.24), value: river)
        .task(id: phase == .active) {
            guard phase == .active else { return }
            for theme in [initial] + SkyTheme.allCases where images[theme] == nil {
                let image = await ThemeSelector.previewImage(theme)
                guard !Task.isCancelled else { return }
                images[theme] = image
                if theme == initial { ready = true }
            }
        }
    }

    private func backdrop(_ image: UIImage, for theme: SkyTheme) -> some View {
        let dark = scheme == .dark
        let cloud = theme == .cloudDream
        let sky = cloud || theme == .whiteNebula
        let strength: Double = switch theme {
        case .cloudDream: dark ? 0.34 : 0.50
        case .whiteNebula: dark ? 0.35 : 0.42
        case .mist, .glass: dark ? 0.38 : 0.37
        case .fragments: dark ? 0.49 : 0.18
        case .galaxy, .nebula: dark ? 0.40 : 0.18
        }
        return GeometryReader { box in
            Image(uiImage: image)
                .renderingMode(.original).resizable().scaledToFill()
                .frame(width: box.size.width, height: box.size.height,
                       alignment: cloud ? .bottom : sky ? .top : .center)
                .clipped()
        }
        .saturation(sky ? 1.42 : theme.isRiver ? 1.22 : 0.9)
        .brightness(dark && theme.isDaylight ? -0.18 : 0)
        .contrast(dark && sky ? 1.65 : theme.isRiver ? 1.20 : 1)
        .opacity(strength)
    }
}

private struct DialButton: ButtonStyle {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.accessibilityReduceTransparency) private var opaque

    func makeBody(configuration: Configuration) -> some View {
        let down = configuration.isPressed
        let dark = scheme == .dark
        let shape = Capsule()
        let glass: Glass = dark && !opaque ? .clear : .regular
        let shade = dark ? Color.black : WritingInk.mist
        let light = Color.white.opacity(dark ? 0.22 : 0.82)
        return configuration.label
            .background {
                // Feather the glass alone so the type and the touch target stay intact.
                shape.fill(LinearGradient(stops: [
                    .init(color: light, location: 0),
                    .init(color: light.opacity(0.23), location: 0.17),
                    .init(color: .clear, location: 0.5),
                    .init(color: shade.opacity(dark ? 0.08 : 0.05), location: 0.88),
                    .init(color: light.opacity(0.30), location: 1)
                ], startPoint: .top, endPoint: .bottom))
                .glassEffect(glass, in: shape)
                .opacity(opaque ? 1 : dark ? 0.91 : 0.81)
                .mask { shape.inset(by: 0.75).fill(.white).blur(radius: 1.4) }
                .shadow(color: shade.opacity(dark ? 0.21 : 0.14),
                        radius: down ? 1.5 : 4, y: down ? 0.8 : 2.2)
            }
            .scaleEffect(down && !reduced ? 0.976 : 1)
            .animation(reduced ? nil : .smooth(duration: down ? 0.14 : 0.26), value: down)
            .sensoryFeedback(.selection, trigger: down) { _, pressed in pressed }
    }
}
