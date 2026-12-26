import Foundation

/// World coordinates remain fixed while exploring. A scroll, once begun, can never open an entry.
struct SkyContact {
    enum Mode { case tap, seek, pan }
    enum Release: Equatable { case read(Int), menu, none }

    let origin: CGPoint
    let started: TimeInterval
    private(set) var point: CGPoint
    private(set) var previous: TimeInterval
    private(set) var mode = Mode.tap
    private(set) var offset: CGFloat = 0
    private var movesAcross = false
    private(set) var target: Int?
    private var acquired = false
    let holdsEmptySpace: Bool
    let scroll: CGFloat

    init(at point: CGPoint, time: TimeInterval, scroll: CGFloat, holdsEmptySpace: Bool = false) {
        self.point = point
        self.origin = point
        self.holdsEmptySpace = holdsEmptySpace
        self.started = time
        self.previous = time
        self.scroll = scroll
    }

    mutating func move(to next: CGPoint, time: TimeInterval, home: Bool, wide: Bool = false) {
        let dx = next.x - origin.x, dy = next.y - origin.y
        let distance = hypot(dx, dy)
        let step = next.y - point.y
        let elapsed = time - started
        let dt = max(0.008, time - previous)
        defer { point = next; previous = time }
        switch mode {
        case .tap:
            guard distance > (home ? 12 : 8) else { return }
            // The initial slop also gives a thumb time to settle. Do not convert this
            // small movement into a jump in the background once panning starts.
            let deliberate = (elapsed >= 0.16 && distance < 32) || distance < 112 * elapsed
            let across = abs(dx) > abs(dy) * 1.35 && distance < 420 * elapsed
            if home && (deliberate || across) {
                mode = .seek
            } else {
                mode = .pan
                movesAcross = wide && abs(dx) > abs(dy)
                offset = (movesAcross ? dx : dy) * max(0, 1 - 9 / distance)
            }
        case .seek:
            // A flick after exploring should still turn the page, never open an entry.
            let sideways = abs(next.x - point.x)
            if abs(step) > max(6, 480 * dt, sideways * 1.3) || sideways > max(9, 690 * dt) {
                mode = .pan
                movesAcross = wide && sideways > abs(step)
                offset = movesAcross ? next.x - point.x : step
            }
        case .pan:
            offset += movesAcross ? next.x - point.x : step
        }
    }

    /// Use the same target on contact, while moving and on release. A slightly wider
    /// exit boundary keeps the selection stable even between two close neighbours.
    mutating func resolve(_ spots: [SkySpot]) {
        guard mode != .pan else { target = nil; return }
        // A passing light cannot turn a stationary press into an accidental read.
        if holdsEmptySpace && !dragging { return }
        let nearest = spots.min { $0.distance(to: point) < $1.distance(to: point) }
        let candidate = nearest.flatMap { $0.distance(to: point) <= $0.captureRadius ? $0 : nil }
        if let current = spots.first(where: { $0.index == target }) {
            let distance = current.distance(to: point)
            if distance <= current.captureRadius + 15,
               candidate == nil || (candidate?.distance(to: point) ?? 0) + 14 >= distance {
                return
            }
        }
        target = candidate?.index
        if target != nil { acquired = true }
    }

    static let holdDelay = 0.24

    // A warm light spreads within the material on daylight themes.
    func innerLight(after elapsed: CGFloat) -> CGFloat {
        guard !dragging else { return 0 }
        return smooth((elapsed - Self.holdDelay) / 0.58)
    }

    // Zero is idle. At one the particles are gone and the light stays put.
    // A drag that crosses its origin can never restart the flight.
    func dustPhase(after elapsed: CGFloat) -> CGFloat {
        guard !dragging else { return 0 }
        return min(1, max(0, (elapsed - Self.holdDelay) / 1.64))
    }

    // Illuminate through the same small movements that still count as a resting finger.
    var dragging: Bool { mode != .tap }

    var release: Release {
        if mode == .pan { return .none }
        if let target { return .read(target) }
        return mode == .tap && !acquired && previous - started < Self.holdDelay ? .menu : .none
    }
}

extension SkySpot {
    var captureRadius: CGFloat { min(84, max(55, radius * 1.26)) }
}
