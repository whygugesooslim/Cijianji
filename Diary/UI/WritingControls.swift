import SwiftUI

// Reject a pull even if it ends inside the control. Leave the same touch
// available to the page turn and to the vertical scroll view.
struct PaperTapStyle: PrimitiveButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        let tap = DragGesture(minimumDistance: 10, coordinateSpace: .global)
            .exclusively(before: TapGesture())
            .onEnded { if case .second = $0 { configuration.trigger() } }
        return configuration.label
            .simultaneousGesture(tap)
            .accessibilityAction { configuration.trigger() }
    }
}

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

private struct WritingFace<Label: View>: View {
    let label: Label
    let resting: Double
    let active: Bool
    let pressed: Bool
    let disc: Bool
    @State private var hovering = false
    @Environment(\.isFocused) private var focused
    @Environment(\.isEnabled) private var enabled
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let lit = enabled && (active || focused || hovering)
        let idle = max(scheme == .light ? 0.34 : 0.26, resting)
        let brightness = lit ? 1 : (contrast == .increased ? 0.86 : idle)
        Group {
            if disc {
                face(lit: lit, brightness: brightness)
                    .modifier(WritingGlass(shape: Circle(), active: lit))
                    .scaleEffect(pressed && !reduceMotion ? 1.065 : 1)
            } else {
                face(lit: lit, brightness: brightness)
            }
        }
        .opacity(enabled ? 1 : 0.36)
        .animation(reduceMotion ? nil : .easeOut(duration: lit ? 0.12 : 0.43), value: lit)
        .onHover { hovering = $0 }
        .sensoryFeedback(.impact(weight: .light, intensity: 0.44), trigger: pressed) { _, down in down }
    }

    private func face(lit: Bool, brightness: Double) -> some View {
        label
            .opacity(brightness)
            .scaleEffect(pressed && !reduceMotion ? 0.93 : 1)
            .shadow(color: WritingInk.gold.opacity(lit ? 0.27 : 0), radius: 4)
            .frame(width: 44, height: 44)
            .background {
                Circle().fill(RadialGradient(
                    colors: [WritingInk.gold.opacity(lit ? 0.14 : 0), .clear],
                    center: .center, startRadius: 0, endRadius: 22))
            }
            .contentShape(Rectangle())
    }
}

struct JournalButtonStyle: ButtonStyle {
    var resting = 0.56
    var nearby: Bool?
    var disc = true

    func makeBody(configuration: Configuration) -> some View {
        WritingFace(label: configuration.label, resting: resting,
                    active: nearby ?? configuration.isPressed, pressed: configuration.isPressed, disc: disc)
    }
}

struct DiaryFinishButton: View {
    let isWriting: Bool
    let action: () -> Void
    let seal: () -> Void
    @State private var start: ContinuousClock.Instant?
    @State private var timer: Task<Void, Never>?
    @State private var progress = 0.0
    @State private var cancelled = false
    @GestureState private var held = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.scenePhase) private var phase
    @State private var showingConfirmation = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme
    private let gold = WritingInk.gold

    private var mark: some View {
        let pressing = start != nil && !cancelled
        let sealing = pressing && progress > 0
        return WritingFace(label: JournalGlyph.check, resting: scheme == .light ? 0.49 : 0.67,
                           active: pressing, pressed: pressing, disc: true)
            .overlay {
                ZStack {
                    Circle()
                        .stroke(WritingInk.mist.opacity(sealing ? 0.16 : 0), lineWidth: 0.65)
                    Circle().trim(from: 0.745, to: 0.875)
                        .stroke(LinearGradient(colors: [.clear, gold.opacity(0.62)],
                                               startPoint: .leading, endPoint: .trailing),
                                style: StrokeStyle(lineWidth: 1.4, lineCap: .round))
                        .blur(radius: 1)
                    Circle().trim(from: 0, to: progress)
                        .stroke(gold, style: StrokeStyle(lineWidth: 1.05, lineCap: .round))
                        .rotationEffect(.degrees(-45))
                    Circle()
                        .fill(scheme == .light ? gold : WritingInk.moon)
                        .frame(width: 2.6, height: 2.6)
                        .shadow(color: gold, radius: 1.4)
                        .shadow(color: gold.opacity(0.86), radius: 3.8)
                        .offset(y: -21)
                        .rotationEffect(.degrees(45 + (reduceMotion ? 0 : 360 * progress)))
                }
                .padding(1)
                // Expand past a thumb only once sealing has started. Keep the
                // progress stroke on its own 1.1 s clock and the hit area at 44 pt.
                .animation(reduceMotion ? nil : .easeOut(duration: 0.18)) { ring in
                    ring.scaleEffect(sealing ? 1.79 : 1)
                }
                .opacity(pressing ? 1 : (scheme == .light ? 0.42 : 0.68))
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
            .contentShape(Circle())
            .sensoryFeedback(.impact(weight: .medium, intensity: 0.54), trigger: progress) { _, amount in amount > 0 }
    }

    var body: some View {
        if isWriting {
            mark
                .gesture(hold)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("完成书写")
                .accessibilityIdentifier("entry.finish")
                .accessibilityHint("轻点保存并阅读，长按封存整篇")
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { action() }
                .accessibilityAction(named: "永久封存") { showingConfirmation = true }
                .confirmationDialog("封存后永远只读", isPresented: $showingConfirmation) {
                    Button("封存整篇", role: .destructive, action: seal)
                    Button("取消", role: .cancel) {}
                }
                .onChange(of: held) { _, down in if !down && start != nil { reset() } }
                .onChange(of: phase) { _, value in if value != .active { reset() } }
                .onChange(of: enabled) { _, value in if !value { reset() } }
                .onDisappear { reset() }
        } else {
            Button(action: action) { SkySymbol.quill }
                .buttonStyle(JournalButtonStyle(resting: 0.87, disc: false))
                .accessibilityLabel("继续书写")
                .accessibilityIdentifier("entry.edit")
        }
    }

    // The halo expands past the thumb. The hit area stays on the original disc.
    private func insideButton(_ value: DragGesture.Value) -> Bool {
        let radius: CGFloat = 22
        return hypot(value.location.x - radius, value.location.y - radius) <= radius
            && hypot(value.translation.width, value.translation.height) <= radius
    }

    private var hold: some Gesture {
        DragGesture(minimumDistance: 0)
            .updating($held) { _, state, _ in state = true }
            .onChanged { value in
                guard enabled, phase == .active else { return }
                if start == nil {
                    start = .now
                    cancelled = false
                    timer = Task { @MainActor in
                        do {
                            try await Task.sleep(for: .milliseconds(260))
                            withAnimation(.linear(duration: 1.1)) { progress = 1 }
                            try await Task.sleep(for: .milliseconds(1100))
                            guard !cancelled, held, enabled, phase == .active else { return }
                            cancelled = true
                            seal()
                        } catch { }
                    }
                }
                if !insideButton(value) {
                    cancelled = true
                    timer?.cancel()
                    progress = 0
                }
            }
            .onEnded { value in
                let tap = !cancelled && start != nil && insideButton(value)
                    && (start?.duration(to: .now) ?? .zero) < .milliseconds(260)
                reset()
                if tap { action() }
            }
    }

    private func reset() {
        timer?.cancel()
        timer = nil
        start = nil
        progress = 0
    }
}

struct DiaryWritingTools: View {
    let add: () -> Void
    let format: () -> Void
    let dismissKeyboard: () -> Void
    var keyboardPresented = true
    var captioning = false
    @GestureState private var contact: CGPoint?

    var body: some View {
        GeometryReader { bounds in
            let right = bounds.size.width - 22
            HStack {
                HStack(spacing: 0) {
                    tool("插入照片、录音或手绘", .add, "editor.add", center: 22, action: add)
                    tool("文字格式", .type, "editor.format", center: 66, action: format)
                }
                .overlay {
                    Rectangle()
                        .fill(LinearGradient(colors: [.clear, WritingInk.mist.opacity(0.21), .clear],
                                             startPoint: .top, endPoint: .bottom))
                        .frame(width: 0.65, height: 20)
                        .allowsHitTesting(false)
                }
                .modifier(WritingGlass(shape: Capsule()))
                .opacity(captioning ? 0 : 1)
                .allowsHitTesting(!captioning)
                .accessibilityHidden(captioning)
                Spacer()
                tool(keyboardPresented ? "收起键盘" : "展开键盘", .keyboard(down: keyboardPresented),
                     "editor.keyboard", center: right, action: dismissKeyboard)
                    .modifier(WritingGlass(shape: Circle()))
            }
            .contentShape(Rectangle())
            .simultaneousGesture(DragGesture(minimumDistance: 0)
                .updating($contact) { drag, point, _ in point = drag.location })
        }
        .frame(height: 44)
    }

    private func near(center: CGFloat) -> Bool? {
        guard let contact else { return nil }
        if (center == 22 && contact.x >= 44) || (center == 66 && contact.x < 44) { return false }
        return hypot(contact.x - center, contact.y - 22) < 39
    }

    private func tool(_ name: String, _ glyph: JournalGlyph, _ id: String,
                      center: CGFloat, action: @escaping () -> Void) -> some View {
        Button(action: action) { glyph }
            .buttonStyle(JournalButtonStyle(resting: 0.17, nearby: near(center: center), disc: false))
            .accessibilityLabel(name)
            .accessibilityIdentifier(id)
    }
}
