import DiaryDomain
import SwiftUI
import UIKit

/// Both pages share one displacement. Swipe left to read an earlier day,
/// right to read a later day, including within the anniversary list.
struct PageGlide {
    let from: CGFloat
    let to: CGFloat
    let duration: TimeInterval
    private let tangent: CGFloat

    init(from: CGFloat, to: CGFloat, velocity: CGFloat, width: CGFloat) {
        self.from = from
        self.to = to
        let distance = abs(to - from)
        let speed = max(0, (to < from ? -1 : 1) * velocity)
        let span = max(1, width)
        // Hermite interpolation starts at the release speed and ends at rest.
        // Bound the slope for a short flick so it never runs past the page.
        duration = max(0.115, min(0.16 + 0.22 * distance / span,
                                  2.55 * max(distance, 1) / max(1, speed)))
        tangent = min(2.8, speed * duration / max(1, distance))
    }

    func position(at elapsed: TimeInterval) -> CGFloat {
        let t = min(1, max(0, elapsed / duration))
        let u = 1 - t
        return from + (to - from) * (t * t * (3 - 2 * t) + tangent * t * u * u)
    }

    static func advances(_ displacement: CGFloat, velocity: CGFloat, width: CGFloat) -> Bool {
        let distance = abs(displacement)
        guard distance >= min(48, width * 0.13) else { return false }
        let speed = displacement < 0 ? -velocity : velocity
        let projected = distance + min(0.26 * width, max(-0.46 * width, speed * 0.14))
        return projected >= min(0.30 * width, 156)
    }

    static func resisted(_ travel: CGFloat, limit: CGFloat, from displayed: CGFloat = 0) -> CGFloat {
        // The finger takes over a displacement that has already been damped.
        // Follow on the way back. Dampen only the new outward stretch.
        // Crossing back twice can invalidate the mounted neighbour. A former
        // full-page offset must never expose an unprepared replacement.
        let anchor = travel.sign == displayed.sign && abs(displayed) <= limit ? abs(displayed) : 0
        let extra = abs(travel) - anchor
        guard extra > 0 else { return travel }
        let room = max(0, limit - anchor)
        let amount = room > 0 ? anchor + room * tanh(extra * 0.48 / room) : anchor
        return travel < 0 ? -amount : amount
    }

    static func displacement(from day: Day, to target: Day, width: CGFloat) -> CGFloat {
        target == day ? 0 : (target < day ? -width : width)
    }

    // Account only for frames we can present. Mounting a new photo grid
    // can take several refresh periods before the first callback arrives.
    static func frameStep(_ interval: TimeInterval) -> TimeInterval {
        min(1.0 / 30, max(0, interval))
    }

    static func remainingGap(at elapsed: TimeInterval) -> CGFloat {
        let t = min(1, elapsed / 0.11)
        return (1 - t) * (1 - t) * (1 + 2 * t)
    }
}

/// No live day change until the incoming paper occupies the viewport.
/// A new contact can take over the last *displayed* offset, even during a return.
@MainActor @Observable
final class ReaderTurn {
    @MainActor private final class Clock {
        weak var owner: ReaderTurn?
        @objc func refresh(_ link: CADisplayLink) {
            guard let owner else { link.invalidate(); return }
            owner.tick(link)
        }
    }

    private(set) var offset: CGFloat = 0
    private(set) var incoming: Notebook.Reading?
    private(set) var engaged = false
    var waiting: Bool { released != nil && incoming == nil }
    // Waveform frames move with the paper. Recording them must not invalidate
    // the entire reader on every display tick.
    @ObservationIgnored var seekBounds: [CGRect] = []
    private var origin: Day?
    private var target: Day?
    private var followsNeighbor = false
    private var reduceMotion = false
    private var width: CGFloat = 1
    private var base: CGFloat?
    private var travel: CGFloat = 0
    private var released: CGFloat?
    private var queuedYear: Day?
    private var failure: Error?
    private weak var book: Notebook?
    private var access: UUID?
    private var loading: Task<Void, Never>?
    private var clock: CADisplayLink?
    private var glide: PageGlide?
    private var catchUp: CGFloat?
    @ObservationIgnored private var elapsed: TimeInterval = 0

    func begin(_ book: Notebook, day: Day, width: CGFloat, reduceMotion: Bool = false) {
        guard let access = book.store.media.session.openID, width > 0 else { reset(); return }
        // Only a moving page can be taken over by a new contact.
        if reduceMotion || self.reduceMotion || self.book !== book || origin != day ||
            width != self.width || self.access != access { reset() }
        guard book.beginTurn(self, from: day) else { reset(); return }
        self.access = access
        self.book = book
        self.width = width
        self.reduceMotion = reduceMotion
        origin = day
        engaged = true
        queuedYear = nil
        released = nil
        base = offset
        travel = target == nil ? 0 : offset
        stopClock()
    }

    func move(_ translation: CGFloat) {
        guard let base, let book, let origin else { return }
        guard access == book.store.media.session.openID else { reset(); return }
        let previous = travel
        travel = min(width, max(-width, base + translation))
        // Look up the neighbour only when crossing the origin, not on every
        // touch sample in a multi-year library.
        if travel == 0 || previous == 0 || travel.sign != previous.sign {
            followsNeighbor = true
            let destination = travel == 0 ? nil : book.neighbor(of: origin, older: travel < 0)
            // Reduced motion tracks the same target, but waits for release
            // before opening it and never moves the current sheet.
            if reduceMotion { target = destination }
            else if destination != target { prepare(destination) }
        }
        guard !reduceMotion else { return }
        if incoming != nil {
            follow()
        } else {
            let margin = max(20, width * 0.075)
            offset = PageGlide.resisted(travel, limit: min(margin, target == nil ? 24 : 36), from: base)
        }
    }

    func end(velocity: CGFloat, cancelled: Bool = false) {
        guard base != nil else { return }
        guard let book, access == book.store.media.session.openID else { reset(); return }
        base = nil
        stopClock()
        guard !cancelled, target != nil, PageGlide.advances(travel, velocity: velocity, width: width) else {
            settle(to: 0, velocity: velocity)
            return
        }
        released = velocity
        if reduceMotion { prepare(target) }
        else { continueTurn() }
    }

    func select(_ day: Day, in book: Notebook, from current: Day, width: CGFloat) {
        guard book.readingDays.contains(day) else { return }
        begin(book, day: current, width: width)
        guard engaged else { return }
        followsNeighbor = false
        base = nil
        if current == day { settle(to: 0, velocity: 0); return }
        // A new year must not replace a different, partly visible sheet.
        if incoming != nil, target != day, abs(offset) > 0.5 {
            queuedYear = day
            settle(to: 0, velocity: 0)
            return
        }
        travel = PageGlide.displacement(from: current, to: day, width: width)
        if target != day { prepare(day) }
        released = 0
        continueTurn()
    }

    func receiveChange(_ day: Day, orderChanged: Bool) {
        if day == target || day == queuedYear { reset(); return }
        // An explicit year can skip dates. A swipe must still lead to the
        // same adjacent page, even while its first image is being prepared.
        guard orderChanged, followsNeighbor, let origin, travel != 0, let book else { return }
        if book.neighbor(of: origin, older: travel < 0) != target { reset() }
    }

    private func prepare(_ destination: Day?) {
        loading?.cancel()
        stopClock()
        target = destination
        incoming = nil
        failure = nil
        guard let destination, let book else { return }
        loading = Task { [weak self] in
            do {
                let paper = try await book.prepareReading(destination)
                guard let self, !Task.isCancelled, target == destination else { return }
                guard access == book.store.media.session.openID, book.accepts(paper) else { reset(); return }
                incoming = paper
                if released != nil {
                    continueTurn()
                } else if base != nil {
                    // Ease out only the distance lost to a cold image load.
                    // Further movement by the finger remains one-to-one.
                    let gap = travel - offset
                    if abs(gap) <= 5 { offset = travel }
                    else {
                        catchUp = gap
                        startClock()
                    }
                }
            } catch {
                guard let self, !Task.isCancelled, target == destination else { return }
                if error is CancellationError || access != book.store.media.session.openID { reset(); return }
                failure = error
                if released != nil { continueTurn() }
            }
        }
    }

    private func continueTurn() {
        guard let released else { return }
        if let failure, let target, let book {
            book.reportReadFailure(failure, day: target, revisit: book.revisit)
            settle(to: 0, velocity: 0)
        } else if let target, let origin, incoming != nil {
            settle(to: PageGlide.displacement(from: origin, to: target, width: width), velocity: released)
        }
    }

    private func follow() {
        guard let gap = catchUp else { offset = travel; return }
        let remaining = PageGlide.remainingGap(at: elapsed)
        let difference = min(abs(travel), abs(gap) * remaining)
        offset = travel + (gap < 0 ? difference : -difference)
        if remaining <= 0 { stopClock() }
    }

    private func settle(to end: CGFloat, velocity: CGFloat) {
        if end == 0 {
            released = nil
            loading?.cancel()
            if incoming == nil { target = nil }
        }
        if reduceMotion || abs(offset - end) < 0.5 { finish(at: end); return }
        glide = PageGlide(from: offset, to: end, velocity: velocity, width: width)
        startClock()
    }

    private func startClock() {
        guard clock == nil else { return }
        elapsed = 0
        let target = Clock()
        target.owner = self
        let link = CADisplayLink(target: target, selector: #selector(Clock.refresh(_:)))
        if !DiaryImages.constrained {
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        }
        link.add(to: .main, forMode: .common)
        clock = link
    }

    private func tick(_ link: CADisplayLink) {
        guard link === clock else { return }
        guard let book, access == book.store.media.session.openID else { reset(); return }
        elapsed += PageGlide.frameStep(link.targetTimestamp - link.timestamp)
        if let path = glide {
            if elapsed >= path.duration { finish(at: path.to) }
            else { offset = path.position(at: elapsed) }
        } else { follow() }
    }

    private func stopClock() {
        clock?.invalidate()
        clock = nil
        glide = nil
        catchUp = nil
    }

    private func finish(at end: CGFloat) {
        guard let book, let origin, access == book.store.media.session.openID else { reset(); return }
        if let queuedYear {
            reset()
            select(queuedYear, in: book, from: origin, width: width)
            return
        }
        if end != 0, let incoming {
            do { try book.completeTurn(incoming, from: origin) }
            catch is CancellationError {}
            catch { book.notice = error.localizedDescription }
        }
        reset()
    }

    func reset() {
        if incoming?.images !== book?.firstScreen { incoming?.images?.clear() }
        book?.endTurn(self)
        book = nil
        access = nil
        stopClock()
        loading?.cancel()
        loading = nil
        offset = 0
        base = nil
        released = nil
        queuedYear = nil
        target = nil
        followsNeighbor = false
        reduceMotion = false
        incoming = nil
        origin = nil
        failure = nil
        engaged = false
    }
}
