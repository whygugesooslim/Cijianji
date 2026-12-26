import SwiftUI

/// The night sky needs a diffuse backing. Daylight shows through between the marks.
@MainActor
final class SkyShelf: UIView {
    private let shade = CAGradientLayer()
    private let keys = [
        Key(day: .planet, night: .planet),
        Key(day: .lens, night: .lens),
        Key(day: .crossing, night: .crossing)
    ]
    var buttons: [UIButton] { keys }

    func setDaylight(_ daylight: Bool) {
        guard shade.isHidden != daylight else { return }
        shade.isHidden = daylight
        for key in keys { key.setDaylight(daylight) }
    }

    init() {
        super.init(frame: .zero)
        shade.type = .radial
        shade.startPoint = CGPoint(x: 0.5, y: 0.5)
        shade.endPoint = CGPoint(x: 1, y: 1)
        let midnight = UIColor(red: 0.016, green: 0.036, blue: 0.076, alpha: 1)
        shade.locations = [0, 0.43, 0.76, 1]
        shade.colors = [0.82, 0.64, 0.16, 0].map { midnight.withAlphaComponent($0).cgColor }
        layer.addSublayer(shade)
        for key in keys { addSubview(key) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        let interval = bounds.width / CGFloat(keys.count)
        shade.frame = bounds.insetBy(dx: -interval, dy: -58)
        for (i, key) in keys.enumerated() {
            key.bounds = CGRect(x: 0, y: 0, width: 68, height: bounds.height)
            key.center = CGPoint(x: interval * (CGFloat(i) + 0.5), y: bounds.midY)
        }
    }

    private final class Key: UIButton {
        private let day: DaylightSymbol
        private let night: SkySymbol
        private let mark = UIImageView()
        private let light = CAGradientLayer()
        private let halo = UIView()

        init(day: DaylightSymbol, night: SkySymbol) {
            self.day = day
            self.night = night
            super.init(frame: .zero)
            mark.layer.shadowOffset = .zero
            light.type = .radial
            light.startPoint = CGPoint(x: 0.5, y: 0.5)
            light.endPoint = CGPoint(x: 1, y: 1)
            light.colors = [UIColor.black.withAlphaComponent(0.64).cgColor,
                            UIColor.black.withAlphaComponent(0.25).cgColor, UIColor.clear.cgColor]
            layer.addSublayer(light)
            halo.isUserInteractionEnabled = false
            halo.layer.contents = SkyArt.halo
            halo.alpha = 0
            addSubview(halo)
            addSubview(mark)
            setDaylight(false)
            registerForTraitChanges([UITraitAccessibilityContrast.self]) { (view: Key, _) in view.updateAppearance() }
            addAction(UIAction { [weak self] _ in
                guard let self else { return }
                UIImpactFeedbackGenerator(style: .light, view: self).impactOccurred(intensity: 0.44)
            }, for: .touchDown)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { nil }

        override func layoutSubviews() {
            super.layoutSubviews()
            let center = CGPoint(x: bounds.midX, y: bounds.midY)
            light.frame = CGRect(x: center.x - 42, y: center.y - 42, width: 84, height: 84)
            mark.bounds = CGRect(x: 0, y: 0, width: 30, height: 30)
            mark.center = center
            halo.bounds = CGRect(x: 0, y: 0, width: 97, height: 97)
            halo.center = center
        }

        private func render(_ symbol: some View) -> UIImage? {
            let image = ImageRenderer(content: symbol)
            image.scale = 3
            return image.uiImage
        }

        func setDaylight(_ daylight: Bool) {
            light.isHidden = daylight
            mark.image = daylight ? render(day) : render(night)
            updateAppearance()
        }

        private func updateAppearance() {
            let highContrast = traitCollection.accessibilityContrast == .high
            // In bright water a dark keyline keeps the pearl readable without covering the gaps.
            let daylight = light.isHidden
            let onPaper = daylight && !highContrast && SkyPlatform.largeScreen
            let ink = UIColor(red: 0.34, green: 0.23, blue: 0.12, alpha: 1)
            mark.layer.shadowColor = (onPaper ? ink : daylight && !highContrast ? .white : .black).cgColor
            mark.layer.shadowOpacity = onPaper ? 0.48 : daylight || highContrast ? 1 : 0.78
            mark.layer.shadowRadius = onPaper ? 1.15 : daylight ? (highContrast ? 0.95 : 1.5) : 2.4
            light.opacity = highContrast ? 1 : 0.78
            mark.alpha = daylight || isHighlighted || highContrast ? 1 : 0.92
        }

        override var isHighlighted: Bool {
            didSet {
                guard oldValue != isHighlighted else { return }
                let down = isHighlighted
                let motion = !UIAccessibility.isReduceMotionEnabled
                UIView.animate(withDuration: motion ? (down ? 0.09 : 0.26) : 0, delay: 0,
                               options: [.beginFromCurrentState, .allowUserInteraction]) {
                    self.updateAppearance()
                    self.mark.transform = down && motion ? CGAffineTransform(scaleX: 0.92, y: 0.92) : .identity
                    self.halo.alpha = down ? 0.29 : 0
                    self.halo.transform = down || !motion ? .identity : CGAffineTransform(scaleX: 0.82, y: 0.82)
                }
            }
        }
    }
}
