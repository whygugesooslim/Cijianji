import SwiftUI

/// A day has a large touch target and a spoken name, without a visible button above the artwork.
@MainActor
private final class SkyAction: UIAccessibilityElement {
    var perform: (() -> Void)?

    override func accessibilityActivate() -> Bool {
        guard let perform else { return false }
        perform()
        return true
    }
}

@MainActor
final class SkyControls: UIView {
    private let title = UILabel()
    private let month = UILabel()
    private let back = UIButton(type: .custom)
    private var dayGlass: UIVisualEffectView?
    private let cross: UIImage?
    private let hint = UILabel()
    private var illustration: SkyGestureGuide?
    private var daylight = false
    var guiding: Bool {
        guard let art = illustration?.layer else { return false }
        return !art.isHidden && art.opacity > 0
    }
    private let menu = SkyShelf()
    private let quill = SkyPlatform.largeScreen ? UIButton(type: .custom) : nil
    private let revisit = UIButton(type: .custom)
    private var actions: [Int: SkyAction] = [:]
    private var lastLevel: SkyLevel?
    private var lastPeriod: Int?
    private var showMenu = false
    private static let pearl = UIColor(red: 1, green: 0.964, blue: 0.887, alpha: 1)
    var onSelect: ((Int) -> Void)?
    var onMenu: ((Int) -> Void)?
    var onRevisit: (() -> Void)? {
        didSet {
            guard (oldValue == nil) != (onRevisit == nil) else { return }
            revisit.isHidden = onRevisit == nil
            if !revisit.isHidden { styleRevisit() }
            lastLevel = nil
        }
    }
    var onSettings: (() -> Void)?
    var onThemePress: ((Bool) -> Void)?
    var onExit: (() -> Void)?
    var onSpread: (() -> Void)?
    var onPinch: (() -> Void)?

    private lazy var spread = shortcut("写日记", id: "sky.compose") { [weak self] in self?.onSpread?() }
    private lazy var pinch = shortcut("时间总览", id: "sky.overview") { [weak self] in self?.onPinch?() }

    var menuVisible: Bool { showMenu }

    init() {
        let mark = ImageRenderer(content: JournalGlyph.close.environment(\.colorScheme, .dark))
        mark.scale = 3
        cross = mark.uiImage?.withRenderingMode(.alwaysOriginal)
        super.init(frame: .zero)
        for label in [title, month, hint] {
            label.textColor = Self.pearl
            label.layer.shadowColor = UIColor.black.cgColor
            label.layer.shadowOpacity = 0.96
            label.layer.shadowRadius = 6
            label.layer.shadowOffset = .zero
            label.isHidden = true
            addSubview(label)
        }
        month.isAccessibilityElement = false
        title.isAccessibilityElement = true
        title.accessibilityTraits = .header
        hint.numberOfLines = 2
        hint.isAccessibilityElement = false
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        style.lineSpacing = 9
        hint.attributedText = NSAttributedString(string: "双指展开，写下此刻\n向内捏合，回望年月", attributes: [
            .font: UIFont.systemFont(ofSize: 13, weight: .light), .kern: 1.2, .paragraphStyle: style
        ])
        menu.alpha = 0
        menu.isUserInteractionEnabled = false
        menu.transform = CGAffineTransform(translationX: 0, y: 7).scaledBy(x: 0.96, y: 0.96)
        addSubview(menu)
        if let quill {
            let pen = ImageRenderer(content: SkySymbol.quill)
            pen.scale = 3
            quill.setImage(pen.uiImage?.withRenderingMode(.alwaysOriginal), for: .normal)
            quill.accessibilityLabel = "写日记"
            quill.accessibilityIdentifier = "sky.compose"
            quill.alpha = 0
            quill.transform = menu.transform
            quill.imageView?.alpha = 0.97
            quill.layer.shadowOffset = .zero
            quill.layer.shadowRadius = 1.2
            quill.layer.shadowColor = UIColor(red: 0.34, green: 0.23, blue: 0.12, alpha: 1).cgColor
            quill.layer.shadowOpacity = 0.55
            quill.addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(hoverQuill)))
            quill.addAction(UIAction { [weak self] _ in self?.onSpread?() }, for: .touchUpInside)
            addSubview(quill)
        }
        // Keep a separate target above the shelf. Its absence never changes
        // the three keys' positions or intercepts a touch on the sky.
        revisit.isHidden = true
        revisit.alpha = 0
        revisit.transform = menu.transform
        revisit.accessibilityIdentifier = "sky.revisit"
        revisit.accessibilityLabel = "那年今日"
        revisit.accessibilityHint = "阅读最近一年的今天"
        revisit.layer.shadowOffset = .zero
        revisit.layer.shadowOpacity = 0.92
        revisit.layer.shadowRadius = 3
        revisit.addAction(UIAction { [weak self] _ in self?.onRevisit?() }, for: .touchUpInside)
        addSubview(revisit)
        let icons = [("主题", "sky.theme"), ("搜索", "sky.search"), ("随机回看", "sky.random")]
        for (index, icon) in icons.enumerated() {
            let button = menu.buttons[index]
            button.accessibilityLabel = icon.0
            button.accessibilityIdentifier = icon.1
            button.addAction(UIAction { [weak self] _ in self?.onMenu?(index) }, for: .touchUpInside)
            if index == 0 {
                // Opening the menu alone must not decode a full-screen image.
                button.addAction(UIAction { [weak self] _ in self?.onThemePress?(true) }, for: .touchDown)
                button.addAction(UIAction { [weak self] _ in self?.onThemePress?(false) },
                                 for: [.touchCancel, .touchUpOutside])
                // Recognizing a hold cancels the button's normal touch-up and its
                // speculative portrait. Commit only on release inside the mark.
                let hold = UILongPressGestureRecognizer(target: self, action: #selector(settingsHeld))
                hold.minimumPressDuration = 0.45
                button.addGestureRecognizer(hold)
                button.accessibilityCustomActions = [UIAccessibilityCustomAction(name: "打开设置") { [weak self] _ in
                    self?.onSettings?()
                    return true
                }]
            }
        }
        back.isHidden = true
        back.accessibilityLabel = "回到首页"
        back.accessibilityIdentifier = "sky.overview.back"
        back.addAction(UIAction { [weak self] _ in self?.onExit?() }, for: .touchUpInside)
        addSubview(back)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    private func shortcut(_ label: String, id: String, perform: @escaping () -> Void) -> SkyAction {
        let action = SkyAction(accessibilityContainer: self)
        action.accessibilityIdentifier = id
        action.accessibilityLabel = label
        action.accessibilityTraits = .button
        action.perform = perform
        return action
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let y = max(58, safeAreaInsets.top + 9)
        title.frame = CGRect(x: bounds.width * 0.105, y: y, width: 94, height: 44)
        month.frame = CGRect(x: title.frame.maxX + 2, y: y + 4, width: 96, height: 44)
        back.frame = CGRect(x: bounds.width * 0.89 - 22, y: y, width: 44, height: 44)
        dayGlass?.frame = back.frame
        menu.bounds = CGRect(x: 0, y: 0, width: min(246, max(210, bounds.width * 0.64)), height: 56)
        let step = quill == nil ? 0 : menu.bounds.width / 3
        menu.center = CGPoint(x: bounds.midX - step / 2, y: bounds.height - max(58, safeAreaInsets.bottom + 36))
        quill?.bounds = CGRect(x: 0, y: 0, width: 68, height: 56)
        quill?.center = CGPoint(x: bounds.midX + step * 1.5, y: menu.center.y)
        revisit.bounds = CGRect(x: 0, y: 0, width: 142, height: 48)
        revisit.center = CGPoint(x: bounds.midX, y: menu.center.y - 58)
        hint.frame = CGRect(x: 0, y: bounds.height * 0.71, width: bounds.width, height: 68)
        spread.accessibilityFrameInContainerSpace = CGRect(x: 18, y: menu.center.y - 22, width: 44, height: 44)
        pinch.accessibilityFrameInContainerSpace = CGRect(x: bounds.width - 62, y: menu.center.y - 22, width: 44, height: 44)
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        return hit === self || hit === menu ? nil : hit
    }

    private func styleRevisit() {
        let gold = UIColor(red: 0.43, green: 0.33, blue: 0.22, alpha: 1)
        revisit.setAttributedTitle(NSAttributedString(string: "那年今日", attributes: [
            .font: JournalFace.kai.font(18), .kern: 3,
            .foregroundColor: daylight ? gold : Self.pearl
        ]), for: .normal)
        revisit.layer.shadowColor = (daylight ? UIColor.white : .black).cgColor
    }

    func setTheme(_ theme: SkyTheme) {
        if daylight != theme.isDaylight {
            illustration?.layer.removeFromSuperlayer()
            illustration = nil
            daylight = theme.isDaylight
            if !revisit.isHidden { styleRevisit() }
        }
        menu.setDaylight(daylight)
        let ink = SkyCalendarInk.color(theme.lettering)
        back.overrideUserInterfaceStyle = theme.isDaylight ? .light : .dark
        var close: UIButton.Configuration = theme.isDaylight ? .plain() : .glass()
        close.contentInsets = .zero
        close.cornerStyle = .capsule
        close.image = cross
        if theme.isDaylight {
            // Fade only the clear glass so the mark stays legible over pale clouds.
            if dayGlass == nil {
                let effect = UIGlassEffect(style: .clear)
                effect.tintColor = .white.withAlphaComponent(0.20)
                let pane = UIVisualEffectView(effect: effect)
                pane.cornerConfiguration = .capsule()
                pane.overrideUserInterfaceStyle = .light
                pane.isUserInteractionEnabled = false
                pane.isHidden = back.isHidden
                pane.frame = back.frame
                insertSubview(pane, belowSubview: back)
                dayGlass = pane
            }
            let gold = UIColor(red: 0.67, green: 0.51, blue: 0.30, alpha: 0.88)
            close.image = cross?.withTintColor(gold, renderingMode: .alwaysOriginal)
            close.background = .clear()
        } else {
            dayGlass?.removeFromSuperview()
            dayGlass = nil
        }
        back.configuration = close
        for label in [title, month, hint] {
            label.textColor = ink
            label.layer.shadowRadius = theme.isDaylight ? 0.95 : 6
            label.layer.shadowOffset = theme.isDaylight ? CGSize(width: 0, height: 0.5) : .zero
            label.layer.shadowColor = SkyCalendarInk.relief(theme.lettering).cgColor
        }
    }

    @objc private func hoverQuill(_ hover: UIHoverGestureRecognizer) {
        let lit = hover.state == .began || hover.state == .changed
        UIView.animate(withDuration: UIAccessibility.isReduceMotionEnabled ? 0 : 0.18) {
            self.quill?.imageView?.alpha = lit ? 1 : 0.97
            self.quill?.layer.shadowOpacity = lit ? 0.74 : 0.55
        }
    }

    @objc private func settingsHeld(_ hold: UILongPressGestureRecognizer) {
        guard hold.state == .ended, showMenu, let button = hold.view,
              button.bounds.contains(hold.location(in: button)) else { return }
        onSettings?()
    }

    func setMenu(_ show: Bool, motion: Bool) {
        guard showMenu != show else { return }
        showMenu = show
        if !show { onThemePress?(false) }
        lastLevel = nil
        menu.isUserInteractionEnabled = show
        quill?.isUserInteractionEnabled = show
        revisit.isUserInteractionEnabled = show
        UIView.animate(withDuration: motion ? 0.28 : 0, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
            self.menu.alpha = show ? 1 : 0
            self.menu.transform = show || !motion ? .identity :
                CGAffineTransform(translationX: 0, y: 7).scaledBy(x: 0.96, y: 0.96)
            self.revisit.alpha = self.menu.alpha
            self.revisit.transform = self.menu.transform
            self.quill?.alpha = self.menu.alpha
            self.quill?.transform = self.menu.transform
        }
    }

    func guide(visit: Int, elapsed: CGFloat, motion: Bool, empty: Bool) {
        let replay = visit > 0 && empty && showMenu
        hint.isHidden = visit != 2 || replay
        hint.alpha = 0.46
        guard (visit == 1 || replay) && elapsed < (empty ? 3 : 6.24) else {
            illustration?.dismiss(motion: motion)
            return
        }
        if illustration == nil {
            let art = SkyGestureGuide(daylight: daylight)
            layer.insertSublayer(art.layer, below: menu.layer)
            illustration = art
        }
        illustration?.show(at: CGPoint(x: bounds.midX, y: bounds.height * 0.55),
                           elapsed: elapsed, motion: motion, empty: empty)
    }

    func update(_ f: SkyFrame, spots: [SkySpot]) {
        let entry = f.focus.map { f.timeline.entries[$0] }
        let period = entry?.period ?? 0
        let changing = f.zoom != f.level.zoom
        let visible = 1 - f.home
        title.isHidden = visible == 0
        month.isHidden = visible == 0 || f.month == 0
        back.isHidden = visible == 0
        title.alpha = visible
        month.alpha = f.month * visible
        back.alpha = visible
        if let dayGlass {
            dayGlass.isHidden = back.isHidden
            dayGlass.alpha = visible * (UIAccessibility.isReduceTransparencyEnabled ? 1 : 0.44)
        }
        back.isUserInteractionEnabled = !changing
        if f.level != lastLevel || period != lastPeriod {
            lastLevel = f.level
            lastPeriod = period
            updateTitle(f.level, entry: entry)
            updateActions(f, spots: spots)
        } else if !changing && (actions.count != spots.count || spots.contains { actions[$0.index] == nil }) {
            updateActions(f, spots: spots)
        }
        guard !changing else { return }
        for spot in spots {
            let size = f.level == .month && spots.count > 13 ? 44 : max(44, min(70, spot.radius * 1.48))
            actions[spot.index]?.accessibilityFrameInContainerSpace = CGRect(
                x: spot.center.x - size / 2, y: spot.center.y - size / 2, width: size, height: size
            )
        }
    }

    private func updateTitle(_ level: SkyLevel, entry: SkyTimeline.Entry?) {
        let now = Calendar(identifier: .gregorian).dateComponents([.year, .month], from: Date())
        let month = SkyTimeline.monthNames[(entry?.month ?? now.month ?? 1) - 1]
        let year = entry?.year ?? now.year ?? 0
        title.attributedText = NSAttributedString(string: "\(year)", attributes: [
            .font: UIFont(name: "Georgia", size: 27) ?? .systemFont(ofSize: 27, weight: .light), .kern: 3.2
        ])
        self.month.attributedText = NSAttributedString(string: month, attributes: [
            .font: UIFont.systemFont(ofSize: 14, weight: .light), .kern: 2.4
        ])
        title.accessibilityIdentifier = level == .home ? nil : level == .month ? "sky.month" : "sky.year"
        title.accessibilityLabel = level == .month ? "\(year)年\(month)" : "\(year)年"
        let name = level == .month ? "查看年览" : "回到月览"
        title.accessibilityCustomActions = level == .home ? nil : [UIAccessibilityCustomAction(name: name) { [weak self] _ in
            guard let self, !accessibilityElementsHidden, lastLevel == level, let onPinch else { return false }
            onPinch()
            return true
        }]
    }

    // A UIKit container can keep publishing virtual elements even when
    // SwiftUI hides its parent behind a search or settings panel.
    func setActionsVisible(_ visible: Bool) {
        guard accessibilityElementsHidden == visible else { return }
        accessibilityElementsHidden = !visible
        if !visible {
            actions.removeAll(keepingCapacity: true)
            accessibilityElements = []
        }
        reset()
    }

    private func updateActions(_ f: SkyFrame, spots: [SkySpot]) {
        guard !accessibilityElementsHidden else { return }
        var elements: [Any] = f.level == .home ? [spread, pinch] : [title, back]
        if showMenu {
            if let quill { elements = [quill, pinch] }
            if !revisit.isHidden { elements.append(revisit) }
            elements.append(contentsOf: menu.buttons)
        }
        actions.removeAll(keepingCapacity: true)
        for point in spots {
            let index = point.index
            let day = f.timeline.entries[index]
            let (id, label) = switch f.level {
            case .home: ("sky.day." + day.key, "阅读\(day.spoken)")
            case .month: ("sky.locate." + day.key, "阅读\(day.spoken)")
            case .year: ("sky.period." + day.key.prefix(7), "查看\(day.month)月")
            }
            let action = shortcut(label, id: id) { [weak self] in self?.onSelect?(index) }
            actions[index] = action
            elements.append(action)
        }
        accessibilityElements = elements
    }

    func reset() { lastLevel = nil }
}
