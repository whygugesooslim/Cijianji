import AppKit
import DiaryDomain
import SwiftUI

/// The window owns navigation and the page. Keep this view in place while peeking
/// so a key release restores the exact, stationary sky that was under the pointer.
struct DesktopSky: NSViewRepresentable {
    let days: [Day]
    let focus: Day?
    var theme: SkyTheme = .whiteNebula
    var fingerGlow = true
    var cloudHours: [Day: Int]? = nil
    var history: SkyHistory?
    var active = true
    var limited = false
    var level: Binding<SkyLevel> = .constant(.home)
    let onRead: (Day) -> Void
    var onCancelRead: () -> Void = {}
    let onPreview: (Day?) -> Void
    let onPin: (Day) -> Void
    let onCompose: () -> Void
    let onBlank: () -> Void
    var onReady: (SkyTheme) -> Void = { _ in }
    var onBrowse: ((Int) -> Void)?

    func makeNSView(context: Context) -> DesktopSkyView { DesktopSkyView(self) }

    func updateNSView(_ view: DesktopSkyView, context: Context) {
        view.apply(self, enabled: context.environment.isEnabled, motion: !context.environment.accessibilityReduceMotion)
    }

    static func dismantleNSView(_ view: DesktopSkyView, coordinator: ()) { view.stop() }
}

@MainActor
private final class DesktopSkyClock {
    weak var owner: DesktopSkyView?
    @objc func tick(_ link: CADisplayLink) {
        guard let owner else { link.invalidate(); return }
        owner.advance(link.timestamp)
    }
}

private final class DesktopDay: NSAccessibilityElement {
    private let press: @MainActor @Sendable () -> Void

    init(press: @escaping @MainActor @Sendable () -> Void) {
        self.press = press
        super.init()
    }

    override func accessibilityPerformPress() -> Bool {
        Task { @MainActor [press] in press() }
        return true
    }
}

@MainActor
final class DesktopSkyView: NSView {
    private var content: DesktopSky
    private var timeline: SkyTimeline
    private var renderer: SkyRenderer?
    private var painting: Task<Void, Never>?
    private var pendingReady = false
    private var active = false
    private var motion = true
    private var requested: SkyLevel
    private var scroll = SkyScroll()
    private var firstLightOrigin: CGFloat = 0
    private var zoom = SkyZoom()
    private var focus: Int?
    private var pointer: CGPoint?
    private var selected: Int?
    private var preview: Day?
    private var pendingPreviewEnd: Task<Void, Never>?
    private var contact: SkyContact?
    private var shift = false
    private var spots: [SkySpot] = []
    private var pressTime: CGFloat = 0
    private var pinchScale: CGFloat = 1
    private var pivot = CGPoint(x: 0.5, y: 0.5)
    private var departure: SkyArt?
    private var monthOrigin: CGFloat?
    private var arrival: (time: CGFloat, origin: CGFloat)?
    private var clock: CGFloat = 0
    private var lastTick: TimeInterval?
    private var link: CADisplayLink?
    private var wheel: CGFloat = 0
    private var wheelTime: TimeInterval = 0
    private var wheelLanded = false
    private var labels: [Int: DesktopDay] = [:]

    private let heading = NSButton()
    private let earlier = NSButton()
    private let later = NSButton()
    private let close = NSButton()
    private var headerKey = ""
    private var controls: [NSButton] { [earlier, heading, later, close] }
    private var level: SkyLevel { zoom.level }
    private var settled: Bool { !zoom.moving && arrival == nil }
    private var pinchFocus: Int? { zoom.held && level != .home ? selected ?? focus : nil }
    private var frameScroll: CGFloat { pinchFocus.map { timeline.entries[$0].distance } ?? scroll.position }

    private var acceptsPointer: Bool {
        active && !isHiddenOrHasHiddenAncestor && window != nil && window?.attachedSheet == nil
    }
    private var interactive: Bool { acceptsPointer && window?.isKeyWindow == true }

    init(_ content: DesktopSky) {
        self.content = content
        timeline = SkyTimeline(days: content.days, cloudHours: content.theme == .cloudDream ? content.cloudHours : nil,
                               largeScreen: true)
        timeline.frameFirstLight(content.theme == .whiteNebula)
        requested = content.level.wrappedValue
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = true
        focusRingType = .none
        setAccessibilityRole(.group)
        setAccessibilityLabel("日记星空")
        setAccessibilityIdentifier("sky.surface")
        let items = [("chevron.left", "更早"), ("", "切换年月"), ("chevron.right", "更晚"), ("xmark", "回到星空")]
        for (button, (image, title)) in zip(controls, items) {
            button.isBordered = false
            button.focusRingType = .none
            button.isHidden = true
            button.title = ""
            if !image.isEmpty { button.image = NSImage(systemSymbolName: image, accessibilityDescription: title) }
            button.setAccessibilityLabel(title)
            button.toolTip = title
            button.target = self
            button.action = #selector(navigate(_:))
            addSubview(button)
        }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeInKeyWindow, .mouseEnteredAndExited,
                                                             .mouseMoved, .inVisibleRect], owner: self))
        restoreFocus(content.focus)
        zoom.settle(timeline.entries.isEmpty ? .home : requested, motion: false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { active }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { acceptsPointer }
    override func hitTest(_ point: NSPoint) -> NSView? { active ? super.hitTest(point) : nil }

    private func restoreFocus(_ day: Day?) {
        focus = timeline.focus(day)
        scroll.stop()
        scroll.position = focus.map { timeline.entries[$0].distance } ?? 0
        if focus == 0, content.theme != .whiteNebula { scroll.position += min(0.014, timeline.last * 0.16) }
        monthOrigin = nil
        arrival = nil
        departure = nil
    }

    func apply(_ next: DesktopSky, enabled: Bool, motion: Bool) {
        let changingTheme = content.theme != next.theme
        let datesChanged = content.days != next.days
        let fresh = datesChanged || (content.theme == .cloudDream) != (next.theme == .cloudDream)
            || (next.theme == .cloudDream && content.cloudHours != next.cloudHours)
        let changedDay = content.focus != next.focus
        let destination: SkyLevel = next.days.isEmpty ? .home : next.level.wrappedValue
        let previous = active
        let changedMode = (content.onBrowse == nil) != (next.onBrowse == nil)
        let old = (fresh || changingTheme) && !changedDay ? (level == .home ? timeline.centered(at: scroll.position) : focus) : nil
        let bookmark = old.map { timeline.bookmark($0, at: scroll.position, time: clock) }
        if changingTheme, content.theme == .whiteNebula { firstLightOrigin = timeline.fieldOrigin }
        if next.limited && !content.limited { renderer?.stopPreparing() }
        content = next
        active = next.active && enabled
        self.motion = motion
        if fresh || changingTheme {
            let prior = timeline, before = scroll.position
            // Leave the old painting intact until its successor can dissolve in.
            if !changingTheme { renderer?.clearDays() }
            headerKey = ""
            spots = []
            labels = [:]
            setAccessibilityChildren([])
            if fresh {
                timeline = SkyTimeline(days: next.days, cloudHours: next.theme == .cloudDream ? next.cloudHours : nil,
                                       largeScreen: true)
            }
            restoreFocus(next.focus)
            if !changedDay, !datesChanged, level == .home {
                scroll.position = timeline.matchingScroll(before, in: prior)
                focus = timeline.centered(at: scroll.position)
            } else if let bookmark, let position = bookmark.position(in: timeline, days: next.days) {
                focus = timeline.focus(bookmark.day)
                scroll.position = position
            }
            timeline.frameFirstLight(next.theme == .whiteNebula, keeping: changingTheme ? nil : prior,
                                     from: before, to: scroll.position, worldScroll: scroll.position - firstLightOrigin)
            // The first dates can arrive while the empty window is still painting.
            // Reuse that work when the requested strip has not moved.
            let shift = (scroll.position - timeline.fieldOrigin) - (before - prior.fieldOrigin)
            if changingTheme || !prior.entries.isEmpty || abs(shift) > 1e-9 {
                painting?.cancel()
                painting = nil
            }
            zoom.settle(destination, motion: false)
        } else if changedDay, preview == nil, let day = next.focus,
                  !spots.contains(where: { timeline.entries[$0.index].civil == day }) {
            restoreFocus(day)
        }
        if !active || changedMode || changingTheme || fresh { clearInput() }
        if changedMode { wheel = 0; wheelLanded = false; wheelTime = 0 }
        if requested != destination {
            requested = destination
            go(destination, report: false)
        }
        if destination != next.level.wrappedValue {
            // A menu command or removal of the last day can outlive the overview.
            Task { @MainActor [weak self] in
                guard let self, timeline.entries.isEmpty, content.level.wrappedValue != .home else { return }
                content.level.wrappedValue = .home
            }
        }
        if active && (!previous || changedMode) {
            if !previous, let editor = window?.firstResponder as? NSTextView,
               editor is DesktopTextView || DesktopSearch.owns(editor) {
                // The outgoing text view can outlive the transition back to the sky.
                Task { @MainActor [weak self, weak editor] in self?.takeFocus(leaving: editor) }
            } else { takeFocus() }
        }
        if renderer?.art.theme != next.theme { prepare(at: scroll.position) }
        refreshClock()
        drawScene()
    }

    private func takeFocus(leaving editor: NSTextView? = nil) {
        guard interactive, let window, window.firstResponder !== self else { return }
        if let text = window.firstResponder as? NSText {
            guard let editor, text === editor, !editor.hasMarkedText() else { return }
        }
        window.makeFirstResponder(self)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        let center = NotificationCenter.default
        center.removeObserver(self)
        link?.invalidate()
        link = nil
        lastTick = nil
        guard let window else { clearInput(); return }
        for event in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification,
                      NSWindow.didChangeOcclusionStateNotification, NSWindow.didChangeScreenNotification] {
            center.addObserver(self, selector: #selector(windowChanged(_:)), name: event, object: window)
        }
        takeFocus()
        refreshClock()
        drawScene()
    }

    @objc private func windowChanged(_ event: Notification) {
        if !interactive {
            clearInput(immediate: true)
        } else if event.name == NSWindow.didBecomeKeyNotification {
            takeFocus()
        }
        refreshClock()
        drawScene()
    }

    private func clearInput(immediate: Bool = false) {
        contact = nil
        pointer = nil
        selected = nil
        if preview != nil {
            preview = nil
            if immediate { content.onPreview(nil) }
            else {
                // apply() runs inside updateNSView. A new space press can arrive
                // before SwiftUI allows us to retract the old preview.
                pendingPreviewEnd = Task { @MainActor [weak self, end = content.onPreview] in
                    guard let self, !Task.isCancelled else { return }
                    pendingPreviewEnd = nil
                    end(nil)
                }
            }
        }
        scroll.stop()
        if zoom.held { zoom.settle(level, motion: false) }
    }

    func stop() {
        active = false
        link?.invalidate()
        link = nil
        painting?.cancel()
        painting = nil
        renderer?.stopPreparing()
        NotificationCenter.default.removeObserver(self)
        clearInput()
    }

    override func layout() {
        super.layout()
        let edge = min(88, max(12, bounds.width * 0.052))
        let y = min(64, max(34, bounds.height * 0.048))
        earlier.frame = CGRect(x: edge, y: y, width: 35, height: 40)
        heading.frame = CGRect(x: earlier.frame.maxX, y: y, width: 146, height: 40)
        later.frame = CGRect(x: heading.frame.maxX, y: y, width: 35, height: 40)
        close.frame = CGRect(x: bounds.width - edge - 40, y: y, width: 40, height: 40)
        drawScene()
    }

    private func refreshClock() {
        let running = interactive && preview == nil && window?.occlusionState.contains(.visible) == true &&
            (motion || contact != nil || zoom.moving)
        if running, link == nil {
            let target = DesktopSkyClock()
            target.owner = self
            let display = displayLink(target: target, selector: #selector(DesktopSkyClock.tick(_:)))
            display.add(to: .main, forMode: .common)
            link = display
        } else if !running, let link {
            link.invalidate()
            self.link = nil
            lastTick = nil
        }
        let peak = Float(max(60, window?.screen?.maximumFramesPerSecond ?? 60))
        let rate = SkyFrame.rate(peak: peak, constrained: constrained,
                                 interacting: contact != nil || scroll.fast, zoom: zoom.moving)
        link?.preferredFrameRateRange = CAFrameRateRange(minimum: 15, maximum: rate, preferred: rate)
    }

    private var constrained: Bool { content.limited }

    func advance(_ time: TimeInterval) {
        let dt = CGFloat(max(0, min(0.068, time - (lastTick ?? time))))
        lastTick = time
        clock += dt
        if zoom.moving {
            if zoom.advance(dt) { refreshClock() }
        } else if level == .home, motion, content.onBrowse == nil, contact == nil, selected == nil, preview == nil, arrival == nil,
                  scroll.fast || pointer.flatMap(closest) == nil {
            if scroll.advance(dt, theme: content.theme, in: timeline) { refreshClock() }
        }
        if renderer?.backedUp != true { drawScene() }
    }

    // Each window keeps its own camera. Nearby requests share one paint.
    private func prepare(at offset: CGFloat) {
        guard painting == nil else { return }
        let position = offset - timeline.fieldOrigin
        let theme = content.theme
        let initial = renderer?.art.theme != theme
        painting = Task { [weak self, source = renderer?.art] in
            let result = await SkyCache.load(theme, at: position, advance: !initial, sharing: initial ? nil : source)
            guard !Task.isCancelled, let result else {
                if !Task.isCancelled { self?.painting = nil }
                return
            }
            guard let self else { return }
            let ready = initial ? await SkyRenderer.opening(timeline, at: scroll.position, art: result, reusing: [:]) : [:]
            guard !Task.isCancelled, content.theme == theme else { return }
            painting = nil
            let target = frameScroll - timeline.fieldOrigin
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            if let renderer, renderer.art.theme == theme {
                if abs(result.field.center - target) < abs(renderer.art.field.center - target) {
                    if departure == nil, monthOrigin != nil || pinchFocus != nil { departure = renderer.art }
                    let fade = motion && departure == nil && abs(renderer.art.field.bounded(target) - target) > 0.065
                    renderer.replaceWindow(result, fade: fade)
                }
            } else {
                let old = renderer?.layer
                let next = SkyRenderer(art: result, prepared: ready)
                layer?.insertSublayer(next.layer, at: 0)
                renderer = next
                pendingReady = true
                if let old, motion {
                    CATransaction.setCompletionBlock { old.removeFromSuperlayer() }
                    let blend = CABasicAnimation(keyPath: "opacity")
                    blend.fromValue = 0
                    blend.toValue = 1
                    blend.duration = ThemeArc.dissolve
                    blend.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                    next.layer.superlayer?.insertSublayer(next.layer, above: old)
                    next.layer.add(blend, forKey: "change")
                } else { old?.removeFromSuperlayer() }
            }
            if let renderer { SkyCache.keep(renderer.art) }
            drawScene()
            CATransaction.commit()
        }
    }

    private func drawScene() {
        guard window != nil, bounds.width > 0, bounds.height > 0, let renderer,
              renderer.art.theme == content.theme else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        var f = SkyFrame(size: bounds.size, time: motion ? clock : 0, timeline: timeline,
                         scroll: frameScroll, level: level, zoom: zoom.value, focus: pinchFocus ?? focus,
                         touched: selected, swipe: 0, expanded: true, calendarHeader: 80)
        f.motion = motion
        f.constrained = constrained
        f.pivot = pivot
        if f.home == 0 {
            arrival = nil
            // A reversed pinch keeps the month on its original patch of sky.
            if let departure {
                renderer.replaceWindow(departure, fade: false)
                SkyCache.keep(departure)
                self.departure = nil
            }
        }
        f.calendarField = departure?.field
        let field = renderer.art.field
        let delta = f.worldScroll - field.center
        if f.home > 0, abs(delta) > (constrained ? 0.26 : 0.17) {
            let ahead: CGFloat = abs(delta) > 0.4 || constrained ? 0 : delta.sign == .minus ? -0.105 : 0.105
            prepare(at: f.scroll + ahead)
        }
        if f.approachHome(from: monthOrigin ?? scroll.position, bounded: field.bounded(f.worldScroll), arrival: &arrival) {
            renderer.locate(&f)
            if f.home == 1, !zoom.held { monthOrigin = nil; departure = nil }
        }
        if active, settled {
            if var press = contact, level == .home {
                press.resolve(f.targets(for: content.theme))
                contact = press
                let elapsed = clock - pressTime
                f.touched = press.target
                f.finger = press.point
                f.dragging = press.dragging
                f.reveal = press.dragging ? 0 : smooth((elapsed - 0.12) / 0.17)
                f.innerLight = press.innerLight(after: elapsed)
                if motion && content.fingerGlow && content.theme.collectsDust { f.dustPhase = press.dustPhase(after: elapsed) }
            } else if let pointer, selected == nil {
                f.finger = pointer
                f.touched = closest(pointer)
            }
        }
        spots = renderer.draw(f, history: content.history)
        updateHeader(f)
        updateAccessibility()
        if pendingReady {
            Task { @MainActor [weak self, weak renderer] in
                guard let self, let renderer, pendingReady, self.renderer === renderer,
                      content.theme == renderer.art.theme, window != nil else { return }
                pendingReady = false
                content.onReady(renderer.art.theme)
            }
        }
    }

    private func updateHeader(_ f: SkyFrame) {
        guard f.home < 1, let focus = f.focus, timeline.entries.indices.contains(focus) else {
            if !close.isHidden { controls.forEach { $0.isHidden = true }; headerKey = "" }
            return
        }
        let day = timeline.entries[focus]
        let role: SkyLevel = f.month < 0.5 ? .year : .month
        let token = "\(content.theme.rawValue).\(day.period).\(role.rawValue)"
        if token != headerKey {
            headerKey = token
            let label = role == .month ? "\(day.year) · \(SkyTimeline.monthNames[day.month - 1])" : "\(day.year)"
            let ink = content.theme.isDaylight ? NSColor(srgbRed: 0.34, green: 0.27, blue: 0.19, alpha: 1)
                : NSColor(srgbRed: 0.99, green: 0.95, blue: 0.86, alpha: 1)
            heading.attributedTitle = NSAttributedString(string: label, attributes: [
                .font: JournalFace.kai.font(22), .kern: 1.0, .foregroundColor: ink
            ])
            heading.setAccessibilityLabel(label)
            for button in controls { button.contentTintColor = ink }
            earlier.isHidden = timeline.adjacent(to: focus, level: role, older: true) == nil
            later.isHidden = timeline.adjacent(to: focus, level: role, older: false) == nil
            heading.isHidden = false
            close.isHidden = false
        }
        for button in controls {
            if button.alphaValue != 1 - f.home { button.alphaValue = 1 - f.home }
            let enabled = active && settled
            if button.isEnabled != enabled { button.isEnabled = enabled }
        }
    }

    private func updateAccessibility() {
        guard active, settled, content.onBrowse == nil else {
            if !labels.isEmpty { labels = [:]; setAccessibilityChildren([]) }
            return
        }
        let changed = labels.count != spots.count || spots.contains { labels[$0.index] == nil }
        if changed {
            labels = [:]
            for spot in spots {
                let entry = timeline.entries[spot.index]
                let label = DesktopDay { [weak self, day = entry.civil] in
                    guard let self, let current = content.days.firstIndex(of: day),
                          spots.contains(where: { $0.index == current }) else { return }
                    select(current)
                }
                label.setAccessibilityParent(self)
                label.setAccessibilityRole(.button)
                label.setAccessibilityEnabled(true)
                label.setAccessibilityLabel(level == .year ? "\(entry.year)年\(entry.month)月" : entry.spoken)
                labels[spot.index] = label
            }
            setAccessibilityChildren(controls.filter { !$0.isHidden } + spots.compactMap { labels[$0.index] } as [Any])
        }
        guard let window else { return }
        for spot in spots {
            let side = max(44, min(70, spot.radius * 1.5))
            let rect = CGRect(x: spot.center.x - 0.5 * side, y: spot.center.y - 0.5 * side, width: side, height: side)
            labels[spot.index]?.setAccessibilityFrame(window.convertToScreen(convert(rect, to: nil)))
        }
    }

    @objc private func navigate(_ sender: NSButton) {
        guard active else { return }
        if sender === close { go(.home) }
        else if sender === heading { go(level == .month ? .year : .month) }
        else { step(older: sender === earlier) }
        takeFocus()
    }

    private func closest(_ point: CGPoint) -> Int? {
        guard let best = spots.min(by: { $0.distance(to: point) < $1.distance(to: point) }),
              best.distance(to: point) <= (level == .home ? best.captureRadius : best.radius) else { return nil }
        return best.index
    }

    private var current: Int? {
        selected ?? pointer.flatMap(closest) ?? (level == .home ? timeline.centered(at: scroll.position) : focus)
    }

    func select(_ index: Int, pin: Bool = false) {
        guard active, settled, timeline.entries.indices.contains(index) else { return }
        let day = timeline.entries[index].civil
        if level == .year { focus = index; go(.month); return }
        if pin { content.onPin(day) } else { content.onRead(day) }
    }

    private func go(_ proposed: SkyLevel, report: Bool = true) {
        let target: SkyLevel = timeline.entries.isEmpty ? .home : proposed
        if level == .home && target != .home {
            focus = current
            monthOrigin = scroll.position
        } else if level != .home, target == .home, let focus {
            monthOrigin = scroll.position
            scroll.position = timeline.entries[focus].distance
        }
        if preview != nil, target != level { clearInput(immediate: report) }
        selected = nil
        pointer = nil
        contact = nil
        scroll.stop()
        labels = [:]
        setAccessibilityChildren([])
        zoom.settle(target, motion: motion)
        if report {
            content.level.wrappedValue = target
            requested = content.level.wrappedValue
        }
        refreshClock()
        drawScene()
    }

    private func step(older: Bool) {
        guard let i = current, settled else { return }
        if level == .home {
            let next = i + (older ? 1 : -1)
            guard timeline.entries.indices.contains(next) else { return }
            content.onCancelRead()
            selected = next
            if !spots.contains(where: { $0.index == next }) {
                scroll.position = timeline.entries[next].distance
            }
            if preview != nil {
                preview = timeline.entries[next].civil
                content.onPreview(preview)
            }
        } else if let focus, let next = timeline.adjacent(to: focus, level: level, older: older) {
            content.onCancelRead()
            self.focus = next
            if motion {
                let fade = CATransition()
                fade.type = .fade
                fade.duration = 0.23
                renderer?.layer.add(fade, forKey: "period")
            }
        }
        pointer = nil
        drawScene()
    }

    private func local(_ event: NSEvent) -> CGPoint { convert(event.locationInWindow, from: nil) }

    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }
    override func mouseMoved(with event: NSEvent) {
        guard interactive, settled, preview == nil, content.onBrowse == nil else { return }
        let point = local(event)
        selected = nil
        pointer = point
        (closest(point) == nil ? NSCursor.arrow : NSCursor.pointingHand).set()
        if link == nil { drawScene() }
    }

    override func mouseExited(with event: NSEvent) {
        pointer = nil
        if link == nil { drawScene() }
    }

    override func mouseDown(with event: NSEvent) {
        guard acceptsPointer, settled else { return }
        takeFocus()
        if content.onBrowse != nil { content.onBlank(); return }
        let point = local(event)
        pressTime = clock
        shift = event.modifierFlags.contains(.shift)
        pointer = nil
        selected = level == .home ? nil : closest(point)
        contact = SkyContact(at: point, time: event.timestamp, scroll: scroll.position,
                             holdsEmptySpace: level == .home && closest(point) == nil)
        scroll.stop()
        refreshClock()
        drawScene()
    }

    override func mouseDragged(with event: NSEvent) {
        guard var press = contact else { return }
        let dt = event.timestamp - press.previous
        let point = local(event)
        press.move(to: point, time: event.timestamp, home: level == .home, wide: true)
        if level == .home && press.mode == .pan {
            let viewport = SkyProjection(bounds.size, expanded: true)
            scroll.move(to: press.scroll + viewport.travel(press.offset), in: timeline,
                        sample: motion && dt > 0 ? dt : nil)
        }
        contact = press
        drawScene()
    }

    override func mouseUp(with event: NSEvent) {
        guard var press = contact else { return }
        let point = local(event)
        if event.timestamp - press.previous > 0.09 { scroll.stop() }
        press.move(to: point, time: event.timestamp, home: level == .home, wide: true)
        contact = nil
        pointer = point
        let down = selected
        selected = nil
        refreshClock()
        if level == .home {
            press.resolve(spots)
            switch press.release {
            case .read(let index): select(index, pin: shift)
            case .menu: content.onBlank()
            case .none: break
            }
        } else if press.mode == .tap, let down, down == closest(point) {
            select(down, pin: shift)
        } else if abs(point.x - press.origin.x) > bounds.width * 0.13 {
            step(older: point.x > press.origin.x)
        }
        drawScene()
    }

    override func scrollWheel(with event: NSEvent) {
        guard acceptsPointer, settled, preview == nil else { return }
        let x = event.scrollingDeltaX, y = event.scrollingDeltaY
        let delta = abs(x) > abs(y) ? x : y
        let distance = delta * (event.hasPreciseScrollingDeltas ? 1 : 32)
        if level == .home, content.onBrowse == nil {
            let viewport = SkyProjection(bounds.size, expanded: true)
            selected = nil
            scroll.stop()
            scroll.move(to: scroll.position + viewport.travel(distance), in: timeline)
            drawScene()
        } else if event.momentumPhase.isEmpty {
            if event.phase == .began || event.timestamp - wheelTime > 0.33 ||
                (!event.hasPreciseScrollingDeltas && event.timestamp - wheelTime > 0.09) {
                wheel = 0
                wheelLanded = false
            }
            wheelTime = event.timestamp
            wheel += distance
            if abs(wheel) >= (event.hasPreciseScrollingDeltas ? 44 : 24), !wheelLanded {
                if let browse = content.onBrowse { browse(wheel > 0 ? -1 : 1) }
                else { step(older: wheel > 0) }
                wheelLanded = true
            }
        }
    }

    override func magnify(with event: NSEvent) {
        guard interactive, content.onBrowse == nil, preview == nil, arrival == nil || zoom.held else { return }
        if event.phase == .began || !zoom.held {
            contact = nil
            scroll.stop()
            let point = local(event)
            pivot = CGPoint(x: min(1, max(0, point.x / max(1, bounds.width))),
                            y: min(1, max(0, point.y / max(1, bounds.height))))
            selected = closest(point)
            if level == .home { focus = current }
            pinchScale = 1
            zoom.begin()
            refreshClock()
        }
        pinchScale *= max(0.1, 1 + event.magnification)
        zoom.change(pinchScale, motion: motion)
        if event.phase == .ended || event.phase == .cancelled {
            let result = zoom.release(cancelled: event.phase == .cancelled)
            switch result {
            case .write:
                content.onCompose()
                zoom.settle(.home, motion: motion)
            case .level(let target):
                if target.rawValue > level.rawValue, let selected { focus = selected }
                go(target)
            case nil: break
            }
        }
        drawScene()
    }

    override func keyDown(with event: NSEvent) {
        guard interactive, event.modifierFlags.intersection([.command, .control, .option]).isEmpty else {
            super.keyDown(with: event); return
        }
        if let browse = content.onBrowse {
            switch event.keyCode {
            case 36, 76, 53: content.onBlank()
            case 123, 126: browse(-1)
            case 124, 125: browse(1)
            case 49: if !event.isARepeat && content.theme.isRiver { browse(0) }
            default: super.keyDown(with: event)
            }
            return
        }
        switch event.keyCode {
        case 49:
            guard !event.isARepeat, settled, level != .year, preview == nil, let current else { return }
            pendingPreviewEnd?.cancel()
            pendingPreviewEnd = nil
            scroll.stop()
            preview = timeline.entries[current].civil
            refreshClock()
            content.onPreview(preview)
        case 36, 76:
            if let day = preview {
                preview = nil
                refreshClock()
                content.onRead(day)
            } else if let current { select(current, pin: event.modifierFlags.contains(.shift)) }
        case 53:
            if preview != nil { preview = nil; refreshClock(); content.onPreview(nil) }
            else if level != .home { go(level == .year ? .month : .home) }
            else { content.onCancelRead(); selected = nil; drawScene() }
        case 123, 126: step(older: true)
        case 124, 125: step(older: false)
        default:
            switch event.charactersIgnoringModifiers {
            case "-", "_": go(level == .home ? .month : .year)
            case "+", "=": go(level == .year ? .month : .home)
            default: super.keyDown(with: event)
            }
        }
    }

    override func keyUp(with event: NSEvent) {
        if event.keyCode == 49 {
            if preview != nil { preview = nil; refreshClock(); content.onPreview(nil) }
        } else { super.keyUp(with: event) }
    }
}
