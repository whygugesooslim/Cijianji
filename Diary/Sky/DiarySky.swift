import SwiftUI

struct DiarySky: View {
    let days: [Day]
    let focus: Day?
    let theme: SkyTheme
    let cloudHours: [Day: Int]?
    let limited: Bool
    let previewing: Bool
    var selector: ScenePortraits?
    var timeline: SkyTimeline {
        let hours = theme == .cloudDream ? cloudHours : nil
        return layout?.timeline(days, hours: hours)
            ?? SkyTimeline(days: days, cloudHours: hours, largeScreen: SkyPlatform.largeScreen)
    }
    let fingerGlow: Bool
    let visit: Int
    let painted: (SkyTheme) -> Void
    let onCompose: () -> Void
    let bookmark: SkyBookmark?
    var writingScroll: CGFloat?
    let onVisible: ([Day]) -> Void
    let onRead: (SkyBookmark, @escaping @MainActor () -> Void) -> Void
    let cancelRead: () -> Void
    let onPanel: (HomePanel) -> Void
    let onRandom: () -> Void
    let onRevisit: ((SkyBookmark?) -> Void)?
    let restoreMenu: Bool
    var protectedReview: ((PrivacyLock.Review) -> Void)? = nil
    var overview: Binding<Bool> = .constant(false)
    var layout: SkyLayout? = nil
    var history: SkyHistory? = nil

    // Before the first diary opens there is no home surface behind the iPad
    // fan. Use the normal renderer with an empty sky and no diary interaction.
    static func preview(_ theme: SkyTheme, selector: ScenePortraits, limited: Bool) -> some View {
        DiarySky(days: [], focus: nil, theme: theme, cloudHours: [:], limited: limited,
                 previewing: true, selector: selector, fingerGlow: false, visit: 0,
                 painted: { _ in }, onCompose: {}, bookmark: nil, onVisible: { _ in },
                 onRead: { _, _ in }, cancelRead: {}, onPanel: { _ in }, onRandom: {},
                 onRevisit: nil, restoreMenu: false)
            .disabled(true).allowsHitTesting(false).accessibilityHidden(true)
    }

    var body: some View {
        SkyHost(content: self).ignoresSafeArea()
    }
}

private struct SkyHost: UIViewRepresentable {
    let content: DiarySky

    func makeUIView(context: Context) -> SkySurface {
        SkySurface(content)
    }

    func updateUIView(_ view: SkySurface, context: Context) {
        let environment = context.environment
        view.apply(content, enabled: environment.isEnabled, foreground: environment.scenePhase == .active,
                   motion: !environment.accessibilityReduceMotion)
    }

    static func dismantleUIView(_ view: SkySurface, coordinator: ()) { view.stop() }
}

@MainActor
private final class SkyClock {
    weak var surface: SkySurface?
    @objc func refresh(_ link: CADisplayLink) {
        guard let surface else { link.invalidate(); return }
        surface.advance(link.timestamp)
    }
}

@MainActor
final class SkySurface: UIView {
    private var content: DiarySky
    private var timeline: SkyTimeline
    private let controls = SkyControls()
    private var renderer: SkyRenderer?
    private var firstFrame: (() -> Void)?
    private var loader: Task<Void, Never>?
    private var refill: Task<Void, Never>?
    private var departure: SkyArt?
    private var arrival: (time: CGFloat, origin: CGFloat)?
    private var link: CADisplayLink?
    private var previous: TimeInterval?
    private var active = false {
        didSet {
            isUserInteractionEnabled = active
            accessibilityElementsHidden = !active
            controls.setActionsVisible(active)
        }
    }
    // A selector may keep the sky moving while the journal itself has no input.
    private var foreground = false
    private var appPaused = false
    private var scenePaused = false
    private var canPaint: Bool { foreground && !appPaused && !scenePaused && (active || content.previewing) }
    private var playing: Bool { canPaint && (active || content.selector != nil) }
    private var onscreen: Bool {
        !appPaused && !scenePaused && window?.windowScene?.activationState == .foregroundActive &&
            UIApplication.shared.applicationState == .active
    }
    private var motion = true
    private var constrained = false
    private var clock: CGFloat = 0
    private var guideStart: CGFloat = 0
    private var guideExpiry: Task<Void, Never>?
    private var menuPortraits: ScenePortraits?
    private var selectorScroll: CGFloat = 0
    private var menuTask: Task<Void, Never>?
    private var awaitingPinch = false

    private var zoom = SkyZoom()
    private var level: SkyLevel { zoom.level }
    private var focus: Int?
    private var scroll = SkyScroll()
    private var swipe: CGFloat = 0
    private var spots: [SkySpot] = []
    private var lastVisible: Range<Int>?
    private var displayedScroll: CGFloat = 0
    private var touched: Int?
    private var hoverPoint: CGPoint?
    private var clearAt: CGFloat?
    // The overview keeps the last sky until a new day has actually landed.
    private var route: (index: Int?, scroll: CGFloat, pivot: CGPoint)?

    private var drag: SkyContact?
    private var pressStart: CGFloat = 0
    // A long press on empty space can finish after lift without capturing input.
    private var releasedPress: SkyContact?
    private var finishingPress: Bool {
        guard motion, let releasedPress else { return false }
        if !content.theme.collectsDust || !content.fingerGlow {
            return releasedPress.innerLight(after: clock - pressStart) < 1
        }
        return releasedPress.dustPhase(after: clock - pressStart) < 1
    }
    private lazy var selection = UISelectionFeedbackGenerator(view: self)
    private var lastTick = -TimeInterval.infinity

    init(_ content: DiarySky) {
        self.content = content
        timeline = content.timeline
        super.init(frame: .zero)
        backgroundColor = .clear
        isMultipleTouchEnabled = true
        isAccessibilityElement = false
        accessibilityIdentifier = "sky.surface"
        addSubview(controls)
        controls.onSelect = { [weak self] in self?.select($0) }
        controls.onMenu = { [weak self] in self?.menu($0) }
        controls.onThemePress = { [weak self] in self?.prepareTheme($0) }
        controls.onSettings = { [weak self] in
            guard let self, active, controls.menuVisible else { return }
            guideStart = clock - 7
            controls.setMenu(false, motion: motion)
            content.onPanel(.settings)
        }
        controls.onExit = { [weak self] in self?.settle(.home) }
        controls.onSpread = { [weak self] in self?.compose() }
        controls.onPinch = { [weak self] in
            guard let self, active, !zoom.moving else { return }
            settle(level == .month ? .year : .month)
        }
        addGestureRecognizer(UIPinchGestureRecognizer(target: self, action: #selector(pinch(_:))))
        addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(hover(_:))))
        position(at: content.focus)
        timeline.frameFirstLight(content.theme == .whiteNebula, centered: SkyPlatform.largeScreen,
                                 to: scroll.position, worldScroll: content.writingScroll ?? 0)
        if let mark = content.bookmark, mark.fromMonth || mark.day == content.focus,
           let restored = mark.position(in: timeline, days: content.days) {
            scroll.position = restored
            timeline.restoreFirstLight(mark)
            clock = mark.time
            if mark.fromMonth {
                focus = content.days.firstIndex(of: mark.day)
                zoom.settle(.month, motion: false)
            }
        }
        if content.restoreMenu { controls.setMenu(true, motion: false) }
        let center = NotificationCenter.default
        for event in [Notification.Name.NSProcessInfoPowerStateDidChange, ProcessInfo.thermalStateDidChangeNotification] {
            center.addObserver(self, selector: #selector(powerChanged(_:)), name: event, object: nil)
        }
        for event in [UIApplication.willResignActiveNotification, UIApplication.didEnterBackgroundNotification,
                      UIApplication.didBecomeActiveNotification, UIScene.willDeactivateNotification,
                      UIScene.didEnterBackgroundNotification, UIScene.didActivateNotification] {
            center.addObserver(self, selector: #selector(activationChanged(_:)), name: event, object: nil)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    private func position(at day: Day?, sameLayout: Bool = false) {
        stopLoading()
        route = nil
        zoom.settle(level, motion: false)
        focus = timeline.focus(day)
        scroll.position = focus.map { timeline.entries[$0].distance } ?? 0
        if focus == 0, !(SkyPlatform.largeScreen && content.theme == .whiteNebula) {
            let start: CGFloat = SkyPlatform.largeScreen ? 0.014 : content.theme.isDaylight ? 0.26 : 0.22
            scroll.position += min(start, max(0, timeline.last - 0.28) * 0.64)
        }
        resetContact()
        spots.removeAll(keepingCapacity: true)
        controls.reset()
        renderer?.clearDays(reusing: sameLayout ? timeline.visible(at: scroll.position) : nil)
    }

    private func stopLoading() {
        renderer?.stopPreparing()
        loader?.cancel()
        loader = nil
        stopRefill()
    }

    private func loadArt() {
        stopLoading()
        let theme = content.theme
        let offset = scroll.position
        let position = offset - timeline.fieldOrigin
        let cached = SkyCache.ready(theme, at: position)
        let lights = level == .home && (theme == .nebula || theme.isRiver) && !timeline.entries.isEmpty
        let prior = content.layout?.takeLights(for: cached) ?? [:]
        if let art = cached, !lights || timeline.visible(at: offset).allSatisfy({ index in
            guard let light = prior[index], light.rank == timeline.rank(index) else { return false }
            return !theme.isRiver || light.haze != nil
        }) {
            install(art, prepared: lights ? prior : [:])
            return
        }
        loader = Task { [weak self, timeline] in
            let art: SkyArt?
            if let cached { art = cached } else { art = await SkyCache.load(theme, at: position) }
            var prepared = [Int: SkyBeaconPaint]()
            if let art, lights, !Task.isCancelled, art.field.bounded(position) == position {
                prepared = await SkyRenderer.opening(timeline, at: offset, art: art, reusing: prior)
            }
            guard let self, !Task.isCancelled else { return }
            loader = nil
            if let art, canPaint, content.theme == theme { install(art, prepared: prepared) }
        }
    }

    private func stopRefill() {
        refill?.cancel()
        refill = nil
        departure = nil
        arrival = nil
    }

    // Keep a single paint in flight. Cancelling on every touch sample would
    // starve the painter on fast swipes. A stale answer never displaces a better one.
    private func extend(to position: CGFloat) {
        guard refill == nil, departure == nil, active, window != nil else { return }
        let theme = content.theme
        refill = Task { [weak self, source = renderer?.art] in
            let next = await SkyCache.load(theme, at: position, advance: true, sharing: source)
            guard let self, !Task.isCancelled else { return }
            refill = nil
            guard active, window != nil, let next, let renderer, renderer.art.theme == theme else { return }
            let from = (arrival?.origin ?? scroll.position) - timeline.fieldOrigin
            let now = (route?.scroll ?? scroll.position) - timeline.fieldOrigin
            let current = renderer.art
            // A swipe can outrun the requested month while it is painting.
            // Leave the complete calendar in place and request the new target.
            let landing = route != nil || arrival != nil
            if (!landing || next.field.bounded(now) == now),
               abs(next.field.center - now) < abs(current.field.center - now) {
                if route != nil || arrival != nil, next.field.bounded(from) != from, current.field.bounded(from) == from {
                    departure = current
                }
                let jump = abs(current.field.bounded(now) - now)
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                renderer.replaceWindow(next, fade: motion && jump > 0.065 && !zoom.moving && arrival == nil)
                SkyCache.keep(next)
                CATransaction.commit()
            }
            drawFrame() // Reduced Motion can leave the display link stopped.
        }
    }

    private func locateDays(_ frame: inout SkyFrame) {
        guard let renderer else { return }
        let target = frame.worldScroll
        if frame.home == 0 { arrival = nil }
        if route == nil, arrival == nil, let origin = departure {
            // Reversing a pinch must uncover the exact scene it started from.
            if origin.field.bounded(target) == target, renderer.art.field.bounded(target) != target {
                renderer.replaceWindow(origin, fade: false)
                SkyCache.keep(origin)
            }
            departure = nil
        }
        let field = renderer.art.field
        let delta = target - field.center
        let bounded = field.bounded(target)
        if renderer.art.theme == content.theme, frame.home > 0 || (level == .month && frame.zoom >= 1 && zoom.moving),
           abs(delta) > (constrained ? 0.255 : 0.165) {
            let lead: CGFloat = constrained || zoom.moving || abs(delta) > 0.42 ? 0 : 0.105
            extend(to: target + (delta < 0 ? -lead : lead))
        }
        frame.calendarField = departure?.field
        guard frame.approachHome(from: scroll.position, bounded: bounded, arrival: &arrival) else { return }
        if arrival == nil, route == nil, departure != nil {
            departure = nil
            // With Reduce Motion there may be no following display-link tick.
            if bounded != target { extend(to: target) }
        }
        renderer.locate(&frame)
    }

    private func completion(for view: SkyRenderer) -> () -> Void {
        { [weak self, weak view] in
            guard let self, let view, renderer === view, content.theme == view.art.theme else { return }
            // A resign/activate pair can fit between the render and this callback
            // without a SwiftUI phase update. Require another complete frame.
            guard canPaint, onscreen else {
                firstFrame = completion(for: view)
                return
            }
            content.painted(view.art.theme)
        }
    }

    private func install(_ art: SkyArt, prepared: [Int: SkyBeaconPaint]) {
        SkyCache.keep(art)
        controls.setTheme(art.theme)
        let view = SkyRenderer(art: art, prepared: prepared)
        let old = renderer?.layer
        if old == nil { guideStart = clock }
        // Let the status bar sample the finished sky, even when a drawer pauses the clock.
        let finished = completion(for: view)
        let fadeIn = old != nil && motion && window != nil && (!content.previewing || content.selector != nil)
        firstFrame = fadeIn ? nil : finished
        renderer = view
        layer.insertSublayer(view.layer, below: controls.layer)
        drawFrame()
        if let old, fadeIn {
            // Keep the outgoing sky under the new one until it is opaque.
            CATransaction.begin()
            CATransaction.setCompletionBlock {
                old.removeFromSuperlayer()
                finished()
            }
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0
            fade.toValue = 1
            fade.duration = ThemeArc.dissolve
            fade.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            view.layer.add(fade, forKey: "turn")
            CATransaction.commit()
        } else {
            old?.removeFromSuperlayer()
        }
        setClock()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        controls.frame = bounds
        drawFrame()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { scenePaused = false; stopRefill() }
        else { drawFrame() }
        setClock()
    }

    func apply(_ next: DiarySky, enabled: Bool, foreground: Bool, motion: Bool) {
        let enabled = enabled && foreground
        let resuming = !canPaint && foreground && (enabled || next.previewing)
        let leaving = self.foreground && !foreground
        self.foreground = foreground
        let returningToMonth = !active && enabled && level == .month && content.bookmark?.fromMonth == true
        let themeChanged = content.theme != next.theme
        let layoutChanged = (content.theme == .cloudDream) != (next.theme == .cloudDream)
        let hoursChanged = next.theme == .cloudDream && content.cloudHours != next.cloudHours
        let datesChanged = content.days != next.days
        if datesChanged { lastVisible = nil }
        let priorDays = content.days
        let focusChanged = content.focus != next.focus
        if next.limited { releaseMenu() }
        content = next
        if next.onRevisit == nil {
            controls.onRevisit = nil
        } else if controls.onRevisit == nil {
            controls.onRevisit = { [weak self] in
                guard let self, active, controls.menuVisible else { return }
                guideStart = clock - 7
                controls.setMenu(false, motion: motion)
                content.onRevisit?(currentBookmark)
            }
        }
        self.motion = motion
        let quiet = !motion || (!content.fingerGlow && content.theme.collectsDust)
        if !enabled || themeChanged || datesChanged || (quiet && releasedPress?.holdsEmptySpace != true) {
            releasedPress = nil
        }
        if !motion { swipe = 0 }
        if leaving || active && !enabled || themeChanged {
            stopLoading()
            if controls.menuVisible { guideStart = clock - 7 }
            controls.setMenu(false, motion: false)
            awaitingPinch = false
            hoverPoint = nil
            resetContact()
            if zoom.held || themeChanged {
                zoom.settle(level, motion: false)
                route = nil
            }
        }
        // A failed attempt to write (both days sealed) returns to a usable sky.
        let resume = !active && enabled && !zoom.moving && zoom.value != level.zoom
        active = enabled
        if enabled, next.overview.wrappedValue {
            Task { @MainActor [weak self] in
                guard let self, active, content.overview.wrappedValue else { return }
                content.overview.wrappedValue = false
                settle(.month)
            }
        }
        let prior = timeline, before = scroll.position
        var anchored = false
        if datesChanged || layoutChanged || hoursChanged {
            let updated = content.timeline
            let center = level == .home ? timeline.centered(at: scroll.position) : focus
            if SkyPlatform.largeScreen, !datesChanged, level == .home {
                scroll.position = updated.matchingScroll(before, in: timeline)
            } else if let center, priorDays.indices.contains(center),
               let index = content.days.firstIndex(of: priorDays[center]) {
                let delta = scroll.position - timeline.entries[center].distance
                scroll.position = updated.entries[index].distance + delta
                if datesChanged {
                    anchored = true
                    stopLoading()
                    resetContact()
                    route = nil
                    zoom.settle(level, motion: false)
                    focus = index
                    controls.reset()
                    renderer?.clearDays()
                }
            }
            timeline = updated
        }
        if (datesChanged || focusChanged) && !anchored {
            position(at: content.focus, sameLayout: !datesChanged && !themeChanged && !hoursChanged)
        }
        if themeChanged || datesChanged {
            timeline.frameFirstLight(content.theme == .whiteNebula, centered: SkyPlatform.largeScreen,
                                     keeping: themeChanged ? nil : prior, from: before, to: scroll.position,
                                     worldScroll: selectorScroll)
        }
        if enabled { selectorScroll = 0 }
        if hoursChanged { renderer?.clearDays() }
        if canPaint, loader == nil, renderer?.art.theme != content.theme ||
           (datesChanged && renderer?.art.field.bounded(scroll.position - timeline.fieldOrigin) != scroll.position - timeline.fieldOrigin) {
            loadArt()
        }
        // A frame produced while protected or inactive cannot reveal the UI.
        // Re-announce the complete renderer when the window becomes usable.
        let cloudReady = hoursChanged && content.theme == .cloudDream && content.cloudHours != nil
        if (resuming || themeChanged || cloudReady), firstFrame == nil, let view = renderer, view.art.theme == content.theme {
            firstFrame = completion(for: view)
        }
        if returningToMonth && motion { renderer?.returnToMonth(controls: controls.layer) }
        if resume {
            renderer?.approachPage(at: nil, motion: motion)
            settle(level)
        }
        setClock()
        drawFrame()
    }

    func stop() {
        if let renderer, foreground, !constrained { content.layout?.remember(renderer, days: content.days) }
        active = false
        foreground = false
        NotificationCenter.default.removeObserver(self)
        releaseMenu()
        stopLoading()
        guideExpiry?.cancel()
        link?.invalidate()
        link = nil
    }

    // UIKit sends these on the main thread, before SwiftUI necessarily
    // delivers its phase change. Close the gate in the notification itself.
    @objc private func activationChanged(_ note: Notification) {
        if let scene = note.object as? UIScene {
            guard scene === window?.windowScene else { return }
            scenePaused = note.name != UIScene.didActivateNotification
        } else {
            appPaused = note.name != UIApplication.didBecomeActiveNotification
        }
        guard onscreen else {
            link?.invalidate()
            link = nil
            previous = nil
            renderer?.stopPreparing()
            return
        }
        if canPaint && loader == nil && renderer?.art.theme != content.theme { loadArt() }
        setClock()
        drawFrame()
    }

    @objc nonisolated private func powerChanged(_ notification: Notification) {
        Task { @MainActor [weak self] in self?.setClock() }
    }

    private func setClock() {
        let process = ProcessInfo.processInfo
        constrained = content.limited || process.isLowPowerModeEnabled ||
            process.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue
        if constrained { renderer?.stopPreparing() }
        if !playing || renderer == nil || !onscreen || (!motion && clearAt == nil && !zoom.moving) {
            link?.invalidate()
            link = nil
            return
        }
        if link == nil {
            previous = nil
            let target = SkyClock()
            target.surface = self
            let link = CADisplayLink(target: target, selector: #selector(SkyClock.refresh(_:)))
            link.add(to: .main, forMode: .common)
            self.link = link
        }
        let interacting = drag != nil || finishingPress || scroll.fast || (controls.guiding && !constrained)
        let peak = Float(window?.windowScene?.screen.maximumFramesPerSecond ?? 60)
        let rate = SkyFrame.rate(peak: peak, constrained: constrained, interacting: interacting, zoom: zoom.moving)
        link?.preferredFrameRateRange = CAFrameRateRange(minimum: zoom.moving ? min(60, rate) : 15,
                                                       maximum: rate, preferred: rate)
    }

    func advance(_ stamp: TimeInterval) {
        guard playing, onscreen else { return }
        let dt = CGFloat(min(0.068, max(0, stamp - (previous ?? stamp))))
        previous = stamp
        let wasFlying = finishingPress
        clock += dt
        if !active { drawFrame(); return }
        if wasFlying && !finishingPress { setClock() }
        if let clearAt, clock >= clearAt {
            touched = nil
            self.clearAt = nil
            if !motion { setClock() }
        }
        if motion && drag == nil { swipe *= exp(-dt * 11) }
        if zoom.moving {
            let before = level
            if zoom.advance(dt) { land(from: before) }
        } else if motion, drag == nil, level == .home, !controls.menuVisible,
                  touched == nil, !finishingPress, arrival == nil {
            if scroll.advance(dt, theme: content.theme, in: timeline) { setClock() }
        }
        drawFrame()
    }

    private func drawFrame() {
        // UIKit can lay out for a snapshot after SwiftUI has stopped the
        // display link. Leave the last complete layer in place, including Metal.
        guard canPaint, onscreen, bounds.width > 0, bounds.height > 0 else { return }
        // Leave the whole previous composition (including targets) in place
        // if the GPU still has two frames. A running clock will retry.
        if link != nil && firstFrame == nil && renderer?.backedUp == true { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        var frame = SkyFrame(size: bounds.size, time: motion ? clock : 0, timeline: timeline,
                             scroll: route?.scroll ?? scroll.position, level: level, zoom: zoom.value,
                             focus: route?.index ?? focus, touched: touched, swipe: swipe,
                             expanded: SkyPlatform.largeScreen, calendarHeader: max(104, safeAreaInsets.top + 55))
        frame.motion = motion
        frame.constrained = constrained
        if let route { frame.pivot = route.pivot }
        // Preserve the outgoing scene while the new material loads. Its targets are no longer live.
        let ready = renderer?.art.theme == content.theme
        if ready { locateDays(&frame) }
        if ready, let selector = content.selector, selector.painted != content.theme {
            // Names also change between two daylight scenes. Wait for the
            // first real frame and ignore a superseded request.
            Task { @MainActor [weak self] in
                guard let self, content.selector === selector,
                      renderer?.art.theme == content.theme, canPaint,
                      selector.painted != content.theme else { return }
                selector.painted = content.theme
            }
        }
        if ready, content.theme.isDaylight || frame.projection.expanded,
           let hoverPoint, level == .home, drag == nil, !zoom.moving, !controls.menuVisible {
            if frame.projection.expanded { frame.finger = hoverPoint }
            frame.touched = frame.targets(for: content.theme)
                .filter { $0.distance(to: hoverPoint) <= (frame.projection.expanded ? $0.captureRadius : $0.radius) }
                .min { $0.distance(to: hoverPoint) < $1.distance(to: hoverPoint) }?.index
        }
        if level == .home, !zoom.moving, arrival == nil {
            if var contact = drag {
                contact.resolve(ready ? frame.targets(for: content.theme) : [])
                if let target = contact.target, target != touched, contact.previous - lastTick > 0.12 {
                    selection.selectionChanged(at: contact.point)
                    selection.prepare()
                    lastTick = contact.previous
                }
                drag = contact
                touched = contact.target
                frame.touched = touched
                frame.finger = contact.point
                frame.dragging = contact.dragging
                frame.reveal = contact.dragging ? 0 : motion ? min(1, max(0, (clock - pressStart - 0.12) * 6)) : 1
            } else if let clearAt, touched == nil {
                frame.reveal = motion ? min(1, max(0, (clearAt - clock) / 0.82)) : 0
            } else if !motion && controls.menuVisible {
                frame.reveal = 1
            }
            if active, let press = drag ?? releasedPress {
                // The press controls the sustained light independently of the particle flight.
                let flying = content.theme.collectsDust && content.fingerGlow && motion
                if flying { frame.dustPhase = press.dustPhase(after: clock - pressStart) }
                let quietShard = content.theme == .fragments && press.holdsEmptySpace && !flying
                if content.theme.isDaylight && (drag != nil || !content.theme.collectsDust) || quietShard {
                    if motion { frame.innerLight = press.innerLight(after: clock - pressStart) }
                    else if !press.dragging, drag == nil || CACurrentMediaTime() - press.started >= SkyContact.holdDelay {
                        frame.innerLight = 1
                    }
                    if drag == nil, frame.innerLight == 1, !quietShard { releasedPress = nil }
                }
            }
        }
        spots = ready ? (renderer?.draw(frame, history: content.history) ?? []) : []
        if ready, active, level == .home, !zoom.moving, arrival == nil {
            if scroll.fast, !constrained { renderer?.prepareDays(timeline, at: scroll.ahead) }
            displayedScroll = frame.scroll
            let visible = timeline.visible(at: frame.scroll)
            if lastVisible != visible {
                lastVisible = visible
                content.onVisible(Array(content.days[visible]))
            }
        }
        if let firstFrame, ready, window != nil {
            self.firstFrame = nil
            // A cache hit can install before layout. Never uncover a zero-size layer.
            Task { @MainActor in firstFrame() }
        }
        controls.update(frame, spots: spots)
        let show = active && ready && level == .home && route == nil && arrival == nil && drag == nil && !awaitingPinch
        let wasGuiding = controls.guiding
        controls.guide(visit: show ? content.visit : 0, elapsed: clock - guideStart, motion: motion,
                       empty: show && timeline.entries.isEmpty)
        if !motion && controls.guiding {
            if guideExpiry == nil {
                guideExpiry = Task { [weak self] in
                    do { try await Task.sleep(for: .seconds(3)) } catch { return }
                    guard let self else { return }
                    guideStart = clock - 7
                    drawFrame()
                }
            }
        } else {
            guideExpiry?.cancel()
            guideExpiry = nil
        }
        if wasGuiding != controls.guiding { setClock() }
        let camera = (frame.worldScroll, frame.scale, UnitPoint(x: frame.pivot.x, y: frame.pivot.y), frame.camera)
        if SkyPlatform.largeScreen, let layout = content.layout {
            layout.camera = camera
            if layout.scene !== renderer?.art { layout.scene = renderer?.art }
        } else { SkyCache.camera = camera }
    }

    @objc private func hover(_ gesture: UIHoverGestureRecognizer) {
        hoverPoint = gesture.state == .began || gesture.state == .changed ? gesture.location(in: self) : nil
        if content.theme.isDaylight || SkyPlatform.largeScreen, active, link == nil { drawFrame() }
    }

    private func closest(_ point: CGPoint, always: Bool = false) -> Int? {
        let best = spots.min { $0.distance(to: point) < $1.distance(to: point) }
        guard let best, always || best.distance(to: point) <= best.radius else { return nil }
        return best.index
    }

    private func linger(_ index: Int?) {
        touched = index
        clearAt = index == nil ? nil : clock + 1.55
        if !motion { setClock() }
    }

    private func portraits() -> ScenePortraits {
        ScenePortraits(sky: renderer?.art, at: displayedScroll, timeline: timeline)
    }

    private func prepareTheme(_ pressing: Bool) {
        guard pressing else { releaseMenu(); return }
        guard !SkyPlatform.largeScreen, menuPortraits == nil, active, !constrained, !content.limited else { return }
        let portraits = portraits()
        menuPortraits = portraits
        menuTask = Task { [theme = content.theme] in await portraits.prepareMenu(theme) }
    }

    private func releaseMenu() {
        menuTask?.cancel()
        menuTask = nil
        menuPortraits?.trim()
        menuPortraits = nil
    }

    private var currentBookmark: SkyBookmark? {
        guard let i = timeline.centered(at: displayedScroll) else { return nil }
        return timeline.bookmark(i, at: displayedScroll, time: clock)
    }

    private func menu(_ index: Int) {
        let prepared = menuPortraits
        if index == 0 {
            // Hand off an in-flight decode too. Closing the menu must not
            // throw its result away before the selector has mounted.
            menuPortraits = nil
            menuTask = nil
        }
        guideStart = clock - 7
        controls.setMenu(false, motion: motion)
        switch index {
        case 0:
            let scenes = prepared ?? portraits()
            selectorScroll = scenes.firstLight?.scroll ?? 0
            content.onPanel(.themes(scenes))
        case 1: content.onPanel(.search(currentBookmark))
        default: content.onRandom()
        }
    }

    private func select(_ index: Int) {
        guard active, !zoom.moving, timeline.entries.indices.contains(index) else { return }
        releasedPress = nil
        controls.setMenu(false, motion: motion)
        touched = nil
        switch level {
        case .year:
            prepareRoute(index: index)
            settle(.month)
        case .month:
            // Start reading on lift, without loading a second sky at a distant
            // date. The current month remains live until its paper is ready.
            let day = content.days[index]
            linger(index)
            if motion, let spot = spots.first(where: { $0.index == index }) { renderer?.liftDay(spot) }
            let origin = timeline.bookmark(index, at: scroll.position, time: clock, fromMonth: true)
            content.onRead(origin) { [weak self] in self?.openDay(day) }
        case .home:
            content.onRead(timeline.bookmark(index, at: displayedScroll, time: clock)) {}
        }
    }

    private func cancelDayOpening() {
        guard level == .month else { return }
        renderer?.cancelLift()
        content.cancelRead()
    }

    private func openDay(_ day: Day) {
        guard active, level == .month, !zoom.moving,
              let spot = spots.first(where: { content.days.indices.contains($0.index) && content.days[$0.index] == day })
        else { return }
        // Only the compositor is needed for the outgoing month.
        active = false
        setClock()
        renderer?.openDay(spot, controls: controls.layer, motion: motion)
    }

    private func compose() {
        guard active, level == .home, !zoom.moving else { return }
        // Keep the final frame under the incoming page, including its zoom and pivot.
        drawFrame()
        if motion, let route { renderer?.approachPage(at: route.pivot, motion: true) }
        content.onCompose()
    }

    private func prepareRoute(index: Int?, pinchCenter: CGPoint? = nil) {
        var pivot = CGPoint(x: 0.5, y: 0.5)
        if let pinchCenter {
            pivot.x = min(1, max(0, pinchCenter.x / max(1, bounds.width)))
            pivot.y = min(1, max(0, pinchCenter.y / max(1, bounds.height)))
        }
        var destination = scroll.position
        if level != .home, let index { destination = timeline.entries[index].distance }
        route = (index, destination, pivot)
        if level == .month, motion, !constrained { renderer?.prepareDays(timeline, at: destination) }
    }

    private func settle(_ target: SkyLevel, speed: CGFloat = 0) {
        cancelDayOpening()
        if target != .home, let review = content.protectedReview {
            zoom.settle(.home, motion: false)
            route = nil
            drawFrame()
            review(.overview)
            return
        }
        releasedPress = nil
        controls.setMenu(false, motion: motion)
        scroll.stop()
        touched = nil
        let before = level
        if route == nil {
            let index = level == .home ? timeline.centered(at: scroll.position) : focus
            prepareRoute(index: index)
        }
        zoom.settle(target, motion: motion, velocity: speed)
        if zoom.moving {
            setClock()
        } else {
            land(from: before)
            drawFrame()
        }
    }

    private func land(from previousLevel: SkyLevel) {
        if level != .home { renderer?.stopPreparing() }
        if level != previousLevel, let route {
            focus = route.index
            if level == .home {
                let target = route.scroll - timeline.fieldOrigin
                if let field = renderer?.art.field, field.bounded(target) != target, arrival == nil {
                    arrival = (clock, scroll.position)
                }
                scroll.position = route.scroll
                linger(focus)
            }
        }
        route = nil
        setClock()
    }

    @objc private func pinch(_ gesture: UIPinchGestureRecognizer) {
        guard active else { return }
        switch gesture.state {
        case .began:
            cancelDayOpening()
            awaitingPinch = false
            resetContact()
            controls.setMenu(false, motion: motion)
            if !zoom.moving {
                let point = gesture.location(in: self)
                let fallback = level == .home ? timeline.centered(at: scroll.position) : focus
                let index = closest(point, always: true) ?? fallback
                prepareRoute(index: index, pinchCenter: point)
            }
            zoom.begin()
            zoom.change(gesture.scale, motion: motion)
            setClock()
        case .changed:
            // Coalesce multiple input events into one render per display refresh.
            zoom.change(gesture.scale, motion: motion)
        case .ended, .failed, .cancelled:
            let ended = gesture.state == .ended
            if ended { zoom.change(gesture.scale, motion: motion) }
            guard let action = zoom.release(cancelled: !ended) else { return }
            switch action {
            case .write: compose()
            case .level(let target):
                let speed = ended ? 0.84 * gesture.velocity / (max(0.01, gesture.scale) * log(2)) : 0
                settle(target, speed: speed)
            }
        default: break
        }
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard active, !zoom.moving, let touch = touches.first else { return }
        cancelDayOpening()
        releasedPress = nil
        if (event?.allTouches?.count ?? touches.count) > 1 {
            // The second touch cancels the first before UIKit recognises the pinch.
            awaitingPinch = true
            cancelContact()
            return
        }
        let point = touch.location(in: self)
        pressStart = clock
        let empty = level == .home && (content.theme == .fragments || content.theme.isDaylight) &&
            !spots.contains { $0.distance(to: point) <= $0.captureRadius }
        drag = SkyContact(at: point, time: touch.timestamp, scroll: scroll.position, holdsEmptySpace: empty)
        if !motion, empty || (level == .home && content.theme.isDaylight) {
            // Reduced Motion has no display link. Repaint once if this is still the same press.
            let start = touch.timestamp
            DispatchQueue.main.asyncAfter(deadline: .now() + SkyContact.holdDelay) { [weak self] in
                guard let self, self.active, self.drag?.started == start, self.drag?.dragging == false else { return }
                self.drawFrame()
            }
        }
        scroll.stop()
        clearAt = nil
        touched = level == .home ? nil : closest(point)
        if level == .home {
            lastTick = -.infinity
            selection.prepare()
        }
        setClock()
        drawFrame()
    }

    private func move(_ touch: UITouch) {
        guard var contact = drag, bounds.height > 0 else { return }
        let point = touch.location(in: self)
        let dt = touch.timestamp - contact.previous
        let prior = contact.point
        contact.move(to: point, time: touch.timestamp, home: level == .home, wide: SkyPlatform.largeScreen)
        if contact.mode != .tap { controls.setMenu(false, motion: motion) }
        if contact.mode == .pan {
            if level == .home {
                let viewport = SkyProjection(bounds.size, expanded: SkyPlatform.largeScreen)
                scroll.move(to: contact.scroll + viewport.travel(contact.offset), in: timeline,
                            sample: point == prior ? nil : dt)
            } else if motion {
                swipe = 0.17 * (point.x - contact.origin.x) / max(1, bounds.width)
            }
        }
        drag = contact
        if level != .home { touched = contact.mode == .tap ? closest(point) : nil }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = touches.first, !zoom.moving else { return }
        move(touch)
        // The clock coalesces rapid events. Reduced Motion has no continuous clock.
        if link == nil { drawFrame() }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        awaitingPinch = false
        guard let touch = touches.first, let previous = drag?.previous, !zoom.moving else { return }
        move(touch)
        guard var contact = drag else { return }
        // A lift between refreshes still resolves the final sample.
        if level == .home { contact.resolve(renderer?.art.theme == content.theme ? spots : []) }
        drag = nil
        let dx = contact.point.x - contact.origin.x
        let dy = contact.point.y - contact.origin.y
        let hit = touched
        touched = nil
        if arrival != nil {
            scroll.stop()
            setClock()
            drawFrame()
            return
        }
        if !motion || touch.timestamp - previous > 0.09 { scroll.stop() }
        if level == .home {
            switch contact.release {
            case .read(let index):
                select(index)
            case .menu:
                controls.setMenu(!controls.menuVisible, motion: motion)
                guideStart = controls.menuVisible ? clock : clock - 7
                clearAt = motion && controls.menuVisible ? clock + 2.25 : nil
            case .none:
                if (contact.holdsEmptySpace && content.theme == .fragments) || !content.theme.collectsDust || (motion && content.fingerGlow),
                   !contact.dragging, !spots.isEmpty,
                   contact.previous - contact.started >= SkyContact.holdDelay {
                    releasedPress = contact
                } else {
                    clearAt = motion && !contact.dragging ? clock + 0.54 : nil
                }
            }
        } else if contact.mode == .tap, touch.timestamp - contact.started < 0.5, let hit {
            select(hit)
        } else if abs(dx) > bounds.width * 0.17 && abs(dx) > abs(dy) * 1.35 {
            adjacent(older: dx > 0)
        } else {
            linger(hit)
        }
        setClock()
        drawFrame()
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        awaitingPinch = false
        cancelContact()
    }

    private func resetContact() {
        drag = nil
        releasedPress = nil
        touched = nil
        clearAt = nil
        scroll.stop()
    }

    private func cancelContact() {
        resetContact()
        setClock()
        drawFrame()
    }

    @discardableResult private func adjacent(older: Bool) -> Bool {
        guard let focal = focus,
              let index = timeline.adjacent(to: focal, level: level, older: older) else { return false }
        cancelDayOpening()
        focus = index
        swipe = !motion ? 0 : older ? -0.15 : 0.15
        return true
    }

    override func accessibilityScroll(_ direction: UIAccessibilityScrollDirection) -> Bool {
        guard active, !zoom.moving, !timeline.entries.isEmpty else { return false }
        releasedPress = nil
        let older = direction == .down || direction == .right || direction == .previous
        if level == .home {
            let target = min(timeline.last, max(0, scroll.position + (older ? 0.69 : -0.69)))
            guard older ? target > scroll.position : target < scroll.position else { return false }
            scroll.stop()
            scroll.move(to: target, in: timeline)
            focus = timeline.centered(at: scroll.position)
        } else {
            guard adjacent(older: older) else { return false }
        }
        drawFrame()
        UIAccessibility.post(notification: .pageScrolled, argument: focus.map { timeline.entries[$0].spoken })
        return true
    }
}
