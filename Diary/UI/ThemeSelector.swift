import SwiftUI

private func clamp(_ a: CGFloat) -> CGFloat { min(1, max(0, a)) }
private func ease(_ a: CGFloat) -> CGFloat { let x = clamp(a); return x * x * (3 - 2 * x) }
private let dayInk = Color(red: 0.18, green: 0.22, blue: 0.25)
private let moonInk = Color(red: 0.99, green: 0.99, blue: 0.976)
private let dayPaper = Color(red: 0.96, green: 0.979, blue: 0.99)
private let nightPaper = Color(red: 0.062, green: 0.089, blue: 0.127)

private extension View {
    /// The preview uses the same exposure on the large plate and on the tile.
    /// Apply before glass, only in this chooser. Video planes stay untouched.
    @ViewBuilder func previewLight(_ i: Int) -> some View {
        if i == 5 {
            saturation(1.22).colorMultiply(Color(red: 0.895, green: 0.924, blue: 0.954))
        } else {
            self
        }
    }
}

private struct Tile: Shape {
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

// One geometry for the lens, its fan and the swipe distance. The selected
// image, title and entry stay in place regardless of the scene or material.
private struct Fan {
    let width: CGFloat
    var radius: CGFloat { width * 0.935 }
    var innerRadius: CGFloat { width * 321 / 402 }
    var rise: CGFloat { width * 10 / 402 }
    func angle(_ d: CGFloat) -> CGFloat {
        let foreshortening = 0.043 * ease((abs(d) - 0.55) / 1.45)
        return d * 0.274 - (d < 0 ? -foreshortening : foreshortening)
    }
    var pitch: CGFloat { innerRadius * sin(angle(1)) }
    var selectedHeight: CGFloat { width * 0.162 }
    var lowerEdge: CGFloat { radius - innerRadius - rise + selectedHeight / 2 }
    func size(at distance: CGFloat) -> CGSize {
        let focus = ease(1 - distance)
        let edge = ease(distance - 1)
        return CGSize(
            width: width * (0.191 + 0.039 * focus - 0.031 * edge),
            height: selectedHeight - width * (0.020 * (1 - focus) + 0.018 * edge))
    }
}

// Share the actual animation position between the image and its controls,
// including the status bar during the launch dissolve.
struct ScenePosition<Content: View>: View, Animatable {
    nonisolated var position: CGFloat
    let render: (CGFloat) -> Content
    nonisolated var animatableData: CGFloat {
        get { position }
        set { position = newValue }
    }
    var body: some View { render(position) }
}

// A drag can begin inside the button. Give a press a little light, never
// the elastic enlargement that would travel with the glass under a swipe.
private struct QuietPress: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(Capsule())
            .overlay {
                Capsule().fill(.white.opacity(configuration.isPressed ? 0.067 : 0))
                    .allowsHitTesting(false)
                    .animation(.easeOut(duration: 0.10), value: configuration.isPressed)
            }
    }
}

// Keep the image legible when a press turns into a drag.
private struct PreviewPress: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.974 : 1)
            .animation(.easeOut(duration: 0.10), value: configuration.isPressed)
    }
}

// The ink crosses its narrow contrast band just before the midpoint.
// The fill can take the entire trip; held halfway, the type is already pale.
private struct SceneInk {
    let night: Double
    var color: Color { dayInk.mix(with: moonInk, by: ease((night - 0.44) / 0.060)) }
    var relief: Double { ease(1 - abs(night - 0.47) / 0.20) }
}
private extension View {
    func sceneInk(_ ink: SceneInk) -> some View {
        // Tint the type and symbol as one shape. A separate animation on
        // each glyph can leave the arrow a frame behind the lettering.
        foregroundStyle(.white)
            .compositingGroup()
            .colorMultiply(ink.color)
            .shadow(color: nightPaper.opacity(0.40 * ink.relief), radius: 0.48, y: 0.55)
    }
}
private struct EntryFace: View {
    let night: Double
    private func color(_ white: Color, _ dark: Color) -> Color {
        white.mix(with: dark, by: night)
    }
    var body: some View {
        HStack(spacing: 13) {
            Text("进入").tracking(1.7)
            Image(systemName: "arrow.right").font(.system(size: 16, weight: .light))
        }
        .font(.system(size: 17, weight: .regular))
        .sceneInk(SceneInk(night: night))
        .frame(width: 138, height: 50)
        .background {
            ZStack {
                Color.clear.glassEffect(.clear, in: Capsule())
                    .mask {
                        Capsule().inset(by: 0.42).fill(.white).blur(radius: 0.85)
                    }
                Capsule().fill(
                    LinearGradient(
                        stops: [
                            .init(color: color(.white, Color(red: 0.235, green: 0.255, blue: 0.29)), location: 0),
                            .init(
                                color: color(
                                    Color(red: 0.947, green: 0.966, blue: 0.985),
                                    Color(red: 0.121, green: 0.134, blue: 0.151)), location: 0.18),
                            .init(
                                color: color(
                                    Color(red: 0.919, green: 0.951, blue: 0.98),
                                    Color(red: 0.068, green: 0.077, blue: 0.091)), location: 0.84),
                            .init(
                                color: color(
                                    Color(red: 0.973, green: 0.988, blue: 1),
                                    Color(red: 0.120, green: 0.14, blue: 0.166)), location: 1),
                        ], startPoint: .top, endPoint: .bottom)
                ).opacity(0.71)
            }
            .environment(\.colorScheme, .light)
            .allowsHitTesting(false)
        }
        .accessibilityElement(children: .ignore).accessibilityLabel("进入")
    }
}

/// First launch commits on Enter. Returning from the sky commits on snap.
struct ThemeSelector: View {
    let initial: SkyTheme
    let first: Bool
    let controlsHidden: Bool
    let settings: () -> Void
    let dismiss: () -> Void
    let apply: (SkyTheme) -> Void

    @Environment(ThemePreferences.self) private var preferences
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.scenePhase) private var phase
    @AppStorage("riverGlass") private var rememberedGlass = false
    @State private var finish: Bool?
    @State private var switchingSurface = false
    @State private var pendingSurface: Bool?
    @State private var portraits: ScenePortraits
    @Environment(\.diaryResourcesLimited) private var limited
    private struct Preparation: Equatable {
        let order: [Int]
        let needed: Int
    }
    @State private var surfaceChange = 0
    @State private var target: CGFloat
    @State private var origin: CGFloat?
    @State private var dragHeight: CGFloat = 0
    @State private var vertical = false
    @State private var moving = false
    @State private var generation = 0

    init(
        initial: SkyTheme, first: Bool, portraits: ScenePortraits = ScenePortraits(),
        controlsHidden: Bool = false, settings: @escaping () -> Void = {},
        dismiss: @escaping () -> Void = {}, apply: @escaping (SkyTheme) -> Void
    ) {
        self.initial = initial
        self.first = first
        _portraits = State(initialValue: portraits)
        self.controlsHidden = controlsHidden
        self.settings = settings
        self.dismiss = dismiss
        self.apply = apply
        _target = State(initialValue: CGFloat(ThemeArc.index(initial)))
    }

    private var crystal: Bool {
        finish ?? (initial.isRiver ? initial == .glass : rememberedGlass)
    }

    private func choice(_ position: CGFloat) -> SkyTheme {
        let scene = ThemeArc.themes[ThemeArc.slot(Int(position.rounded()))]
        return scene.isRiver && crystal ? .glass : scene
    }

    var body: some View {
        GeometryReader { geo in
            ScenePosition(position: target) { current in
                let blending = switchingSurface || pendingSurface != nil
                let visible = SceneArt.visible(at: current, crystal: crystal, dissolving: blending)
                let order = limited || controlsHidden ? visible
                    : SceneArt.window(at: current, crystal: crystal, dissolving: blending)
                let preparation = Preparation(order: phase == .active ? order : [], needed: visible.count)
                return ZStack {
                    if let frame = portraits.frame(at: current, crystal: crystal, dissolving: switchingSurface) {
                        stage(geo.size, at: frame.position, crystal: frame.crystal, switchingSurface: frame.dissolving)
                            .transition(first ? .identity : .opacity)
                    }
                }
                .animation(first ? nil : .easeOut(duration: 0.16), value: portraits.images.isEmpty)
                .task(id: preparation) {
                    guard phase == .active else { return }
                    await portraits.prepare(preparation.order, required: preparation.needed)
                }
                .onChange(of: portraits.images[1] != nil && portraits.images[6] != nil) { _, ready in
                    if ready, let pendingSurface { switchMaterial(pendingSurface, change: surfaceChange) }
                }
            }
        }
        .ignoresSafeArea()
        .onChange(of: preferences.automaticChange) {
            guard !first, let scene = preferences.current else { return }
            origin = nil
            finish = scene.isRiver ? scene == .glass : nil
            let distance = ThemeArc.delta(CGFloat(ThemeArc.index(scene)) - target)
            select(target + distance, automatic: true)
        }
        .onDisappear {
            preferences.previewDaylight = nil
            portraits.trim(keepingFrame: false)
        }
        .onChange(of: phase) { if phase == .background { portraits.trim() } }
        .accessibilityAction(.escape) { if !first { dismiss() } }
    }

    private func stage(_ size: CGSize, at current: CGFloat, crystal: Bool, switchingSurface: Bool) -> some View {
        let index = ThemeArc.slot(Int(current.rounded()))
        let mix = SceneMix(current)
        let ink = SceneInk(night: mix.night)
        let w = size.width, h = size.height
        let entryY = h * 0.906
        let gap = min(52, w * 0.116, h * 0.056)
        let halfTitle = w * 0.085 / 2
        let nameY = first ? entryY - 25 - halfTitle - gap : h * 0.899
        let crest = nameY - halfTitle - gap - Fan(width: w).lowerEdge
        let waterTop = h * 0.16
        let waterBottom = first ? entryY - 28 : h * 0.96
        return ZStack(alignment: .topLeading) {
            // The full-size sky already covers the window. Fading the paper
            // and the image separately would expose the pale paper midway.
            if mix.weight(0) < 1 {
                dayPaper.mix(with: nightPaper, by: mix.night)
            }
            SkyBackground(
                mix: mix, size: size, crystal: crystal, switchingSurface: switchingSurface,
                // A confirmed first choice keeps its motion until the live sky is ready.
                running: (first || !controlsHidden) && !reduced && phase == .active,
                destination: moving && origin == nil ? ThemeArc.slot(Int(target.rounded())) : nil,
                portraits: portraits
            )
            .allowsHitTesting(false)
            // Settings owns its own controls. On first entry, retire the fan
            // and let the selected portrait bridge straight into the sky.
            if !controlsHidden {
                ZStack(alignment: .topLeading) {
                    Surface(mix: mix, size: size, crest: crest)
                        .allowsHitTesting(false)
                    Color.clear
                        .frame(width: w, height: max(0, waterBottom - waterTop))
                        .contentShape(Rectangle())
                        .onTapGesture { changeRiver() }
                        .offset(y: waterTop)
                        .allowsHitTesting(index == 1 && !moving)
                        .accessibilityHidden(true)
                    Choices(position: current, crystal: crystal, width: w, nameY: nameY, crest: crest) { i in
                        if i == 1 && index == 1 {
                            changeRiver()
                        } else {
                            select(current + ThemeArc.delta(CGFloat(i) - current))
                        }
                    }
                    .frame(width: w, height: h, alignment: .topLeading)
                    if first {
                        Button {
                            apply(pendingSurface.map { $0 ? .glass : .mist } ?? choice(target))
                        } label: {
                            EntryFace(night: mix.night)
                        }
                        .buttonStyle(QuietPress())
                        .accessibilityIdentifier("theme.confirm")
                        .accessibilityLabel("进入" + choice(target).title)
                        .position(x: w / 2, y: entryY)
                    } else {
                        Button(action: dismiss) {
                            Image(systemName: "xmark").font(.system(size: 19, weight: .light))
                                .frame(width: 48, height: 48).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).sceneInk(ink)
                        .accessibilityLabel("关闭").accessibilityIdentifier("theme.close")
                        .position(x: w * 0.105, y: h * 0.11)
                        Button(action: settings) {
                            Color.white.frame(width: 24, height: 24).mask(JournalGlyph.gear)
                                .frame(width: 48, height: 48).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).sceneInk(ink)
                        .accessibilityLabel("设置").accessibilityIdentifier("theme.settings")
                        .position(x: w * 0.895, y: h * 0.11)
                    }
                    Text(first ? "选择主题" : "主题")
                        .tracking(3.5).font(.custom("STSongti-SC-Regular", size: 18))
                        .sceneInk(ink).accessibilityAddTraits(.isHeader)
                        .position(x: w / 2, y: h * 0.11)
                }
                .frame(width: w, height: h)
                .contentShape(Rectangle())
                .offset(y: dragHeight * 0.37)
                .highPriorityGesture(swiping(width: w, at: current))
                .zIndex(1)
                .transition(.opacity)
            }
        }
        .frame(width: w, height: h).clipped()
        .animation(.easeOut(duration: reduced ? 0.12 : 0.22), value: first && controlsHidden)
        .onChange(of: mix.night < 0.5, initial: true) { _, daylight in
            preferences.previewDaylight = daylight
        }
        .sensoryFeedback(.selection, trigger: index)
        .sensoryFeedback(.selection, trigger: crystal)
    }

    private func changeRiver() {
        guard !moving, origin == nil, ThemeArc.slot(Int(target.rounded())) == 1 else { return }
        surfaceChange += 1
        let newGlass = !(pendingSurface ?? crystal)
        finish = crystal
        if !first { apply(newGlass ? .glass : .mist) }
        if portraits.images[1] != nil, portraits.images[6] != nil {
            switchMaterial(newGlass, change: surfaceChange)
        } else {
            pendingSurface = newGlass == crystal ? nil : newGlass
        }
    }

    private func switchMaterial(_ newGlass: Bool, change: Int) {
        pendingSurface = nil
        switchingSurface = true
        withAnimation(.easeInOut(duration: reduced ? 0.12 : 0.58)) {
            finish = newGlass
        } completion: {
            if change == surfaceChange { switchingSurface = false }
        }
    }

    private func swiping(width: CGFloat, at current: CGFloat) -> some Gesture {
        let pitch = Fan(width: width).pitch
        return DragGesture(minimumDistance: 8).onChanged { e in
            if origin == nil {
                generation += 1
                origin = current
                vertical = abs(e.translation.height) > abs(e.translation.width) * 1.45
                moving = !vertical
            }
            if vertical {
                if !first { dragHeight = min(180, max(0, e.translation.height)) }
                return
            }
            let p = (origin ?? target) - e.translation.width / pitch
            target = p - 0.032 * sin(p * 2 * CGFloat.pi)
        }.onEnded { e in
            origin = nil
            if vertical {
                if !first && dragHeight > 70 { dismiss() }
                withAnimation(.easeOut(duration: reduced ? 0.12 : 0.27)) {
                    dragHeight = 0
                }
                moving = false
            } else {
                let inertia = -(e.predictedEndTranslation.width - e.translation.width) * 0.21 / pitch
                select(ThemeArc.destination(target, inertia: inertia))
            }
        }
    }
    private func select(_ n: CGFloat, automatic: Bool = false) {
        let difference = abs(n - target)
        if let pendingSurface { finish = pendingSurface; self.pendingSurface = nil }
        generation += 1
        let id = generation
        let end = n.rounded()
        if !first && !automatic { apply(choice(end)) }
        if difference < 0.001 || reduced {
            target = end
            moving = false
            return
        }
        moving = true
        withAnimation(.timingCurve(0.32, 0.08, 0.39, 1, duration: min(0.75, 0.23 + Double(difference) * 0.28))) {
            target = end
        } completion: {
            if generation == id { moving = false }
        }
    }
}

// The background and its glass share the same fractional position. This
// keeps the edge and transmitted colour continuous while crossing midnight.
private struct Surface: View {
    let mix: SceneMix
    let size: CGSize
    let crest: CGFloat

    private let cool = Color(red: 0.44, green: 0.60, blue: 0.71)
    private let silver = Color(red: 0.83, green: 0.88, blue: 0.95)

    var body: some View {
        let r = Fan(width: size.width).radius
        let cloud = mix.weight(5)
        let night = mix.night
        ZStack(alignment: .top) {
            LinearGradient(
                colors: [dayPaper.opacity(0.17 * (1 - night) - 0.13 * cloud), .clear],
                startPoint: .top, endPoint: .bottom
            ).frame(height: size.height * 0.26)
            ZStack {
                Circle().fill(.ultraThinMaterial)
                    .environment(\.colorScheme, .light)
                    .opacity(0.105)
                Circle().fill(.clear).glassEffect(.clear, in: Circle())
                    .environment(\.colorScheme, .light)
                    .opacity(0.56)
                Circle().fill(cool.opacity((1 - night) * 0.046))
                Circle().fill(silver.opacity(night * 0.046))
                Circle().fill(nightPaper.opacity(0.10 * night))
            }
            .frame(width: 2 * r, height: 2 * r)
            // Let the scene reappear gradually at the lip of the lens.
            .mask(
                RadialGradient(
                    stops: [
                        .init(color: .black, location: 0),
                        .init(color: .black.opacity(0.87), location: 0.48),
                        .init(color: .black.opacity(0.35), location: 0.77),
                        .init(color: .clear, location: 1),
                    ], center: .center, startRadius: r - 9, endRadius: r)
            )
            .overlay {
                // A broad light roll with a pearly shoulder, no stroked contour.
                Circle().fill(
                    RadialGradient(
                        stops: [
                            .init(color: .white.opacity(0), location: 0),
                            .init(color: .white.opacity(0.10), location: 0.29),
                            .init(color: .white.opacity(0.45), location: 0.52),
                            .init(color: .white, location: 0.64),
                            .init(color: .white.opacity(0.48), location: 0.72),
                            .init(color: .white.opacity(0), location: 0.85),
                            .init(color: .white.opacity(0), location: 1),
                        ], center: .center, startRadius: r - 17, endRadius: r + 6)
                )
                .frame(width: 2 * r + 12, height: 2 * r + 12)
                .blur(radius: 0.65)
                .opacity(0.24 - 0.08 * night)
            }
            .position(x: size.width / 2, y: crest + r)
        }.frame(width: size.width, height: size.height, alignment: .top)
    }
}

private struct SkyBackground: View {
    let mix: SceneMix
    let size: CGSize
    let crystal: Bool
    let switchingSurface: Bool
    let running: Bool
    let destination: Int?
    let portraits: ScenePortraits
    @State private var waterClock = SceneLoop.SharedPhase()
    var body: some View {
        let blend = mix.advance
        let first = mix.first, second = mix.second
        // Identify the layers by scene, so crossing a detent doesn't reset a
        // playing clip when it changes from the upper to the lower layer.
        ZStack {
            ForEach(0..<6) { i in
                if i == first || (i == second && blend > 0.00001) {
                    let front = i == second
                    sky(i, dx: ((front ? 1 : 0) - blend) * 9)
                        .opacity(front ? mix.progress : 1)
                        .zIndex(front ? 1 : 0)
                }
            }
        }.frame(width: size.width, height: size.height).clipped()
    }
    private func layer(_ i: Int) -> some View {
        let art = SceneArt.all[i]
        let water = i == 1 || i == 6
        let visible = mix.weight(water ? 1 : i) > 0.03
        let needed = !water || switchingSurface || crystal == (i == 6)
        let play = running && visible && needed
        return ZStack {
            // Keep the container stable for a reversible dissolve, without
            // decoding a full-screen still for the hidden side during a swipe.
            if needed, let image = portraits.images[i] {
                if i == 0 {
                    // Only the pre-rendered phone portrait is already cropped.
                    let projection = SkyProjection(size, expanded: SkyPlatform.largeScreen)
                    let strip = projection.expanded || portraits.firstLight != nil
                    let shift = portraits.firstLightShift(in: projection)
                    Image(uiImage: image).resizable()
                        .frame(width: projection.canvas.width * (strip ? SkyArt.coverage : 1),
                               height: projection.canvas.height * (strip ? 2 : 1))
                        .rotationEffect(.radians(-projection.angle))
                        .offset(x: shift.x, y: shift.y)
                        .frame(width: size.width + (projection.expanded ? 20 : 0), height: size.height)
                        .clipped()
                        .transition(.identity)
                } else {
                    Image(uiImage: image).resizable().interpolation(.high).scaledToFill()
                        .frame(width: size.width + 20, height: size.height)
                        .clipped()
                        .previewLight(i)
                        .transition(.identity)
                }
            }
            if needed, let url = art.movie {
                // A multi-stop tap should not create a decoder for a passing scene.
                SceneLoop(url: url, active: play, mayStart: destination == nil || destination == (water ? 1 : i),
                          phase: water ? waterClock : nil, settled: !switchingSurface)
                    .frame(width: size.width + 20, height: size.height)
                    .transition(.identity)
            }
        }
    }
    private func sky(_ i: Int, dx: CGFloat) -> some View {
        // Keep the water opaque underneath the facets throughout a dissolve.
        // Fading both out and in at once exposes the white backing midway.
        ZStack {
            layer(i)
            if i == 1 { layer(6).opacity(crystal ? 1 : 0) }
        }
        .frame(width: size.width + 20, height: size.height)
        .offset(x: i == 0 && !SkyPlatform.largeScreen ? 0 : dx)
    }
}

private struct Choices: View {
    var position: CGFloat
    let crystal: Bool
    let width, nameY, crest: CGFloat
    let action: (Int) -> Void
    private func thumbnail(_ i: Int, size: CGSize) -> some View {
        Image(uiImage: SceneArt.all[i].cut)
            .resizable().interpolation(.high).scaledToFill()
            .frame(width: size.width, height: size.height)
            .previewLight(i)
    }
    var body: some View {
        let selected = ThemeArc.slot(Int(position.rounded()))
        let fan = Fan(width: width)
        ZStack(alignment: .topLeading) {
            ForEach(0..<6) { i in
                let d = ThemeArc.delta(CGFloat(i) - position)
                let focus = ease(1 - abs(d))
                if abs(d) < 2.79 {
                    let theta = fan.angle(d), r = fan.innerRadius + focus * fan.rise
                    let x = width / 2 + r * sin(theta)
                    let y = crest + fan.radius - r * cos(theta)
                    let tileSize = fan.size(at: abs(d))
                    let edge = ease(abs(d) - 1)
                    let light = ThemeArc.themes[i].isDaylight
                    let opacity =
                        light
                        ? 0.86 + 0.14 * focus - 0.075 * edge
                        : 0.78 + 0.22 * focus - 0.15 * edge
                    let shade =
                        light
                        ? Color(red: 0.09, green: 0.17, blue: 0.22).opacity(0.23 + 0.045 * focus)
                        : Color.black.opacity(0.12 + 0.13 * focus)
                    Button {
                        action(i)
                    } label: {
                        ZStack {
                            thumbnail(i, size: tileSize)
                            if i == 1 { thumbnail(6, size: tileSize).opacity(crystal ? 1 : 0) }
                        }
                        .clipShape(Tile())
                        .shadow(color: shade, radius: 5 + focus * 2, y: 3)
                        .opacity(opacity * ease((2.78 - abs(d)) / 0.58))
                        .frame(minHeight: 48).contentShape(Rectangle())
                    }
                    .accessibilityIdentifier("theme." + (i == 1 ? "river" : ThemeArc.themes[i].rawValue))
                    .accessibilityLabel(ThemeArc.themes[i].title)
                    .accessibilityValue(i == 1 ? (crystal ? "琉璃" : "水纹") : "")
                    .accessibilityHint(i == 1 && i == selected ? "轻点切换水纹与琉璃" : "")
                    .accessibilityAddTraits(i == selected ? .isSelected : [])
                    .buttonStyle(PreviewPress()).rotationEffect(.radians(theta)).position(x: x, y: y)
                }
            }
            let distance = abs(position - position.rounded())
            let selectedTheme = ThemeArc.themes[selected]
            ThemeTitle(
                name: selectedTheme.title, height: width * 0.085, ink: selectedTheme.isDaylight ? dayInk : moonInk
            )
            .opacity(0.285 + 0.715 * ease(1 - 2 * distance))
            .position(x: width * 0.504, y: nameY).allowsHitTesting(false)
        }
    }
}
