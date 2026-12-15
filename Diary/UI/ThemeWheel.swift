import SwiftUI

/// Angles increase clockwise from twelve o'clock. Opposite semicircles are day and night.
enum WheelGeometry {
    static let themes: [SkyTheme] = [.whiteNebula, .mist, .nebula, .fragments, .galaxy, .cloudDream]
    static let pitch = 2 * CGFloat.pi / CGFloat(themes.count)

    static func wrap(_ angle: CGFloat) -> CGFloat { atan2(sin(angle), cos(angle)) }

    static func index(_ rotation: CGFloat) -> Int {
        (Int((-rotation / pitch).rounded()) % themes.count + themes.count) % themes.count
    }

    static func blend(_ angle: CGFloat) -> (from: SkyTheme, to: SkyTheme, fraction: Double) {
        let step = -angle / pitch
        let whole = floor(step)
        let i = (Int(whole) % themes.count + themes.count) % themes.count
        let t = Double(step - whole)
        return (themes[i], themes[(i + 1) % themes.count], t * t * (3 - 2 * t))
    }

    static func destination(_ angle: CGFloat, spin: CGFloat) -> CGFloat {
        let throwAngle = min(1.7 * pitch, max(-1.7 * pitch, spin * 0.108))
        return ((angle + throwAngle) / pitch).rounded() * pitch
    }

    // Unwrap around the visible angle, including when a tap interrupts a turn.
    static func rotation(to index: Int, from angle: CGFloat) -> CGFloat {
        angle + wrap(-CGFloat(index) * pitch - angle)
    }
}

struct ThemeWheel: UIViewRepresentable {
    let initial: SkyTheme
    let river: SkyTheme
    let onReady: () -> Void
    let preview: (CGFloat) -> Void
    let select: (SkyTheme, Bool) -> Void

    func makeUIView(context: Context) -> WheelView {
        WheelView(initial: initial, preview: preview, select: select)
    }

    func updateUIView(_ view: WheelView, context: Context) {
        view.allowMotion = !context.environment.accessibilityReduceMotion
        view.exposeSectors(context.environment.isEnabled)
        view.paint(dark: context.environment.colorScheme == .dark, river: river, onReady: onReady)
    }
}

private final class WheelItem: UIAccessibilityElement {
    var select: (() -> Void)?
    override func accessibilityActivate() -> Bool {
        select?()
        return true
    }
}

final class WheelView: UIView {
    private let disc = UIImageView()
    private let rim = UIImageView()
    private static let spinKey = "discRotation"
    private let preview: (CGFloat) -> Void
    private var link: CADisplayLink?
    private let select: (SkyTheme, Bool) -> Void
    private var buttons: [WheelItem] = []
    private var job: Task<Void, Never>?
    private var finish: SkyTheme?
    private var dark = false
    private var angle: CGFloat = 0
    private var last: CGFloat?
    private var current: Int
    private lazy var tick = UISelectionFeedbackGenerator(view: self)
    var allowMotion = true {
        didSet { if !allowMotion && oldValue { disc.layer.removeAnimation(forKey: Self.spinKey) } }
    }

    init(initial: SkyTheme, preview: @escaping (CGFloat) -> Void, select: @escaping (SkyTheme, Bool) -> Void) {
        self.preview = preview
        self.select = select
        current = WheelGeometry.themes.firstIndex(of: initial.isRiver ? .mist : initial) ?? 0
        angle = WheelGeometry.rotation(to: current, from: 0)
        super.init(frame: .zero)
        accessibilityIdentifier = "theme.wheel"
        disc.transform = CGAffineTransform(rotationAngle: angle)
        addSubview(disc)
        // The setting is fixed to the housing, never to the disc behind it.
        addSubview(rim)
        for (i, theme) in WheelGeometry.themes.enumerated() {
            let button = WheelItem(accessibilityContainer: self)
            button.accessibilityIdentifier = "theme." + (theme.isRiver ? "river" : theme.rawValue)
            button.accessibilityLabel = theme.title
            button.select = { [weak self] in
                self?.catchDisc()
                self?.choose(i)
            }
            buttons.append(button)
        }
        exposeSectors(true)
        let spin = UIPanGestureRecognizer(target: self, action: #selector(drag(_:)))
        spin.maximumNumberOfTouches = 1
        addGestureRecognizer(spin)
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tap(_:))))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    // UIKit owns these virtual elements independently of the SwiftUI label.
    func exposeSectors(_ visible: Bool) {
        accessibilityElements = visible ? buttons : []
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        disc.bounds = bounds
        disc.center = CGPoint(x: bounds.midX, y: bounds.midY)
        let box = WheelArt.rimBounds
        let unit = bounds.width / WheelArt.side
        rim.frame = box.applying(CGAffineTransform(scaleX: unit, y: unit))
        updateButtons()
    }

    func paint(dark: Bool, river: SkyTheme, onReady: @escaping () -> Void) {
        guard self.dark != dark || finish != river else { return }
        self.dark = dark
        finish = river
        job?.cancel()
        let scale = min(3, traitCollection.displayScale)
        job = Task { [weak self] in
            let faces = await WheelArt.render(dark: dark, river: river, scale: scale)
            guard !Task.isCancelled, let self else { return }
            let firstPaint = disc.image == nil
            if allowMotion && !firstPaint {
                let fade = CATransition()
                fade.type = .fade
                fade.duration = 0.24
                disc.layer.add(fade, forKey: "theme")
                rim.layer.add(fade, forKey: "theme")
            }
            disc.image = faces.0
            rim.image = faces.1
            if firstPaint { onReady() }
        }
    }

    private func updateButtons(at visible: CGFloat? = nil) {
        guard bounds.width > 0 else { return }
        let r = bounds.width * 0.314
        for (i, button) in buttons.enumerated() {
            let theta = (visible ?? angle) + CGFloat(i) * WheelGeometry.pitch
            button.accessibilityFrameInContainerSpace = CGRect(
                x: bounds.midX + r * sin(theta) - 26, y: bounds.midY - r * cos(theta) - 26,
                width: 52, height: 52)
            button.accessibilityTraits = current == i && visible == nil ? [.button, .selected] : .button
        }
    }

    private func note(_ index: Int, settled: Bool = false) {
        if current != index {
            current = index
            tick.selectionChanged()
        } else if !settled { return }
        select(WheelGeometry.themes[index], settled)
    }

    private func settle(_ target: CGFloat, tapped: Bool = false) {
        stopFollowing()
        let start = atan2(disc.transform.b, disc.transform.a)
        let travel = WheelGeometry.wrap(target - start)
        angle = WheelGeometry.wrap(target)
        disc.transform = CGAffineTransform(rotationAngle: angle)
        // Pin the visible backdrop before the new preference reaches SwiftUI.
        preview(start)
        note(WheelGeometry.index(angle), settled: true)
        guard allowMotion, window != nil, abs(travel) > 0.001 else {
            updateButtons()
            preview(angle)
            return
        }
        updateButtons(at: start)

        // Interpolate the angle explicitly. Even a half-turn keeps the ring circular.
        let spin = CABasicAnimation(keyPath: "transform.rotation.z")
        spin.fromValue = start
        spin.toValue = start + travel
        let steps = Double(abs(travel) / WheelGeometry.pitch)
        spin.duration = tapped ? 0.26 + 0.15 * sqrt(steps) + 0.04 * steps : 0.24 + 0.12 * sqrt(steps)
        spin.timingFunction = tapped ? CAMediaTimingFunction(controlPoints: 0.30, 0.03, 0.19, 1)
                                   : CAMediaTimingFunction(controlPoints: 0.17, 0.76, 0.26, 1)
        disc.layer.add(spin, forKey: Self.spinKey)
        let clock = CADisplayLink(target: self, selector: #selector(followDisc))
        clock.add(to: .main, forMode: .common)
        link = clock
    }

    // The model already holds the destination. Follow the visible sector until the snap ends.
    @objc private func followDisc() {
        guard disc.layer.animation(forKey: Self.spinKey) != nil else {
            stopFollowing()
            updateButtons()
            preview(angle)
            return
        }
        if let visible = disc.layer.presentation()?.affineTransform() {
            let position = atan2(visible.b, visible.a)
            updateButtons(at: position)
            preview(position)
        }
    }

    private func stopFollowing() {
        link?.invalidate()
        link = nil
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { stopFollowing() }
    }

    private func catchDisc() {
        stopFollowing()
        guard disc.layer.animation(forKey: Self.spinKey) != nil else { return }
        let visible = disc.layer.presentation()?.affineTransform() ?? disc.transform
        angle = atan2(visible.b, visible.a)
        disc.layer.removeAnimation(forKey: Self.spinKey)
        disc.transform = CGAffineTransform(rotationAngle: angle)
        preview(angle)
    }

    private func choose(_ index: Int) {
        settle(WheelGeometry.rotation(to: index, from: angle), tapped: true)
    }

    private func vector(_ gesture: UIGestureRecognizer) -> CGPoint {
        let p = gesture.location(in: self)
        return CGPoint(x: p.x - bounds.midX, y: p.y - bounds.midY)
    }

    @objc private func tap(_ gesture: UITapGestureRecognizer) {
        let p = vector(gesture)
        guard (0.18...0.478).contains(hypot(p.x, p.y) / bounds.width) else { return }
        catchDisc()
        choose(WheelGeometry.index(angle - atan2(p.x, -p.y)))
    }

    @objc private func drag(_ gesture: UIPanGestureRecognizer) {
        let p = vector(gesture)
        let radius = hypot(p.x, p.y)
        let theta = radius > bounds.width * 0.145 ? atan2(p.x, -p.y) : nil
        switch gesture.state {
        case .began:
            catchDisc()
            tick.prepare()
            last = theta
        case .changed:
            if let last, let theta {
                angle += WheelGeometry.wrap(theta - last)
                note(WheelGeometry.index(angle))
                let near = angle - 0.021 * sin(angle * CGFloat(buttons.count))
                disc.transform = CGAffineTransform(rotationAngle: near)
                updateButtons(at: near)
                preview(near)
            }
            last = theta
        case .ended, .cancelled, .failed:
            let v = gesture.velocity(in: self)
            let speed = (theta == nil || gesture.state != .ended || !allowMotion) ? 0
                : (p.x * v.y - p.y * v.x) / (radius * radius)
            last = nil
            settle(WheelGeometry.destination(angle, spin: speed))
        default: break
        }
    }
}
