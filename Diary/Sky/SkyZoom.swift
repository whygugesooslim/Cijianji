import Foundation

/// The settled level controls navigation. The continuous value drives all artwork.
struct SkyZoom {
    private(set) var level: SkyLevel = .home
    private(set) var value: CGFloat = SkyLevel.home.zoom
    private struct Grip {
        let start: CGFloat
        let destination: SkyLevel
        var requested: CGFloat
        var age: CGFloat = 0
        var response: CGFloat = 0
    }
    private var grip: Grip?
    private var glide: Glide?
    var held: Bool { grip != nil }
    var moving: Bool { held || glide != nil }

    mutating func begin() {
        grip = Grip(start: value, destination: glide?.target ?? level, requested: value)
        glide = nil
    }

    mutating func change(_ scale: CGFloat, motion: Bool = true) {
        guard var grip, scale.isFinite else { return }
        let limit: SkyLevel = level == .home && grip.destination == .home ? .home : .month
        let next = limit.magnify(scale, from: grip.start)
        let delta = next - grip.requested
        guard delta != 0 else { return }
        // Normal samples and reversals follow the fingers directly. Smooth sparse
        // small steps between display refreshes without predicting past the fingers.
        let forward = (grip.requested - value) * delta >= 0
        let interval = grip.age > 0.024 ? min(0.052, grip.age * 0.55) : grip.response * 0.78
        grip.response = motion && forward && abs(delta) < 0.14 && interval > 0.008 ? interval : 0
        grip.age = 0
        grip.requested = next
        self.grip = grip
        if grip.response == 0 { value = next }
    }

    mutating func release(cancelled: Bool) -> SkyLevel.Landing? {
        guard let grip else { return nil }
        self.grip = nil
        let travel = grip.requested - grip.start
        let remaining = grip.destination.zoom - grip.start
        // Continuing towards an unfinished stop cannot send the user back a level.
        if cancelled || abs(travel) < 0.048 ||
            (travel * remaining > 0 && abs(travel) <= abs(remaining)) {
            return .level(grip.destination)
        }
        return grip.destination.release(at: grip.requested)
    }

    mutating func settle(_ target: SkyLevel, motion: Bool, velocity: CGFloat = 0) {
        grip = nil
        if motion, abs(value - target.zoom) > 0.001 {
            glide = Glide(from: value, target: target, velocity: velocity)
        } else {
            level = target
            value = target.zoom
            glide = nil
        }
    }

    /// Returns true once, at rest. Starting another pinch consumes the visible position.
    mutating func advance(_ dt: CGFloat) -> Bool {
        if var grip {
            grip.age += dt
            if grip.response > 0 {
                value += (grip.requested - value) * (1 - exp(-dt / grip.response))
                if abs(grip.requested - value) < 0.0001 { value = grip.requested }
            }
            self.grip = grip
            return false
        }
        guard var glide else { return false }
        glide.elapsed += dt
        if glide.elapsed >= glide.duration {
            settle(glide.target, motion: false)
            return true
        }
        self.glide = glide
        value = glide.sample()
        return false
    }

    /// Cubic Hermite. Keep the finger's outgoing speed, with no overshoot or end bounce.
    private struct Glide {
        let from: CGFloat
        let target: SkyLevel
        let duration: CGFloat
        let slope: CGFloat
        var elapsed: CGFloat = 0

        init(from: CGFloat, target: SkyLevel, velocity: CGFloat) {
            self.from = from
            self.target = target
            let delta = target.zoom - from
            duration = min(0.59, 0.125 + 0.31 * sqrt(abs(delta)))
            slope = velocity.isFinite ? min(2.8, max(0, velocity * duration / delta)) : 0
        }

        func sample() -> CGFloat {
            let t = elapsed / duration
            let u = t * t * (3 - 2 * t) + slope * t * (1 - t) * (1 - t)
            return from + (target.zoom - from) * u
        }
    }
}
