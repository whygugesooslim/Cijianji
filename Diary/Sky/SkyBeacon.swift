import Foundation
import QuartzCore

// A frame can be prepared without touching CALayer. Only identical stamps
// share an edge. A cloud's trace always belongs to its own ridge and tilt.
struct SkyBeaconPaint: Sendable {
    let location: CGPoint
    let rank: Int
    let angle: CGFloat
    let variant: Int
    let surface, rim: CGImage?
    var haze: CGImage?

    init(art: SkyArt, rank: Int, location: CGPoint, sharing prior: [SkyBeaconPaint], ahead: Bool) {
        self.location = location
        self.rank = rank
        angle = art.theme == .fragments ? sin(CGFloat(rank) * 2.39 + 0.35) * 1.1
                                        : sin(CGFloat(rank) * 6.89 + 1.1) * 0.78
        let edge: SkyRim
        switch art.theme {
        case .nebula, .cloudDream:
            variant = 0
            surface = art.field.glowMask(position: location, angle: angle, seed: rank)
            edge = SkyCloudEdge
        case .galaxy:
            variant = rank % 2
            surface = art.stars[variant]
            edge = SkyRayEdge
        case .fragments:
            variant = rank % art.chips.count
            surface = art.chips[variant]
            edge = SkyFacetEdge
        case .whiteNebula:
            let count = art.chips.count
            let order = SkyIdentity.mix(art.seed &+ UInt64(rank / count))
            variant = (rank + Int(order % UInt64(count))) % count
            surface = art.chips[variant]
            edge = SkyRayEdge
        case .glass, .mist:
            variant = SkyIdentity.riverSlot(rank, seed: art.seed)
            surface = art.chips[variant]
            edge = SkyFacetEdge
        }
        guard let surface else { rim = nil; haze = nil; return }
        rim = prior.first(where: { $0.surface === surface })?.rim ?? SkyTexture.rim(surface, stamp: edge)
        // Night lights are only worth preparing once a hold begins.
        haze = ahead && (art.theme.isRiver || art.theme == .cloudDream)
            ? SkyTexture.afterglow(surface, warm: rank.isMultiple(of: 3), sunlight: true) : nil
    }
}

extension SkyRenderer {
    /// The nebula's illuminated shape is cut from that exact patch of cloud.
    /// Only the light travels. The field and mask always share the same scroll offset.
    @MainActor
    final class Beacon {
        // Width and tilt belong to the same artwork slot. Material changes
        // between water and glass must preserve both values.
        private typealias Form = (width: CGFloat, tilt: CGFloat)
        private static let rays: [Form] = [
            (0.78, -0.155), (1.18, 0.873), (0.92, -0.023), (1.02, 0.252), (0.72, 0.053), (1.1, -1.367)
        ]
        private static let river: [Form] = [
            (1, -0.6), (0.72, 0.77), (1.23, -0.84), (0.76, 0.56), (1.04, 0.11),
            (0.85, 1.02), (0.97, -0.35), (0.81, 0.68), (1.07, -0.69)
        ]
        private static let focusedEdge: CGFloat = 0.87
        let body = CALayer()
        private let core = CALayer()
        private let glow = CAGradientLayer()
        private let rim = CALayer()
        private let haze = CALayer()
        private let glint: CAGradientLayer?
        private(set) var paint: SkyBeaconPaint
        private var surface: CGImage? { paint.surface }
        private let theme: SkyTheme
        private let form: Form
        private let angle, phase: CGFloat
        private var touch: CGFloat = 0
        private var guideLight: CGFloat = 0
        private var radiance: CGFloat = 0
        private var previous: CGFloat?

        init(art: SkyArt, paint: SkyBeaconPaint, entry: SkyTimeline.Entry) {
            self.paint = paint
            let index = paint.rank
            glint = art.theme.isRiver || art.theme == .whiteNebula ? CAGradientLayer() : nil
            theme = art.theme
            phase = SkyFrame.phase(index)
            angle = paint.angle
            haze.contents = paint.haze
            rim.contents = paint.rim
            haze.isHidden = true
            haze.name = "sky.afterglow"
            rim.name = "sky.rim"
            body.addSublayer(haze)
            body.addSublayer(core)
            body.addSublayer(glow)
            body.addSublayer(rim)
            switch theme {
            case .nebula, .cloudDream:
                form = (0.52, 0)
                let mask = CALayer()
                mask.contents = surface
                glow.mask = mask
                if theme == .cloudDream {
                    // Without a drawable, let the trace carry the light. A moving
                    // white stop would put a separate bright spot under the cloud.
                    let (hue, edge) = entry.cloudTone.colors
                    let color = (art.largeScreen ? 0.35 * hue + 0.65 * edge : hue) / 255
                    glow.backgroundColor = SkyColor(red: CGFloat(color.x), green: CGFloat(color.y),
                                                   blue: CGFloat(color.z), alpha: 0.74).cgColor
                } else {
                    let pearl = SkyColor(red: 0.9, green: 0.95, blue: 1, alpha: 1)
                    let amber = SkyColor(red: 1, green: 0.87, blue: 0.66, alpha: 1)
                    let hue = index.isMultiple(of: 3) ? amber : pearl
                    glow.colors = [hue.withAlphaComponent(0.49).cgColor, hue.cgColor, SkyColor.white.cgColor,
                                   hue.cgColor, hue.withAlphaComponent(0.49).cgColor]
                    glow.locations = [0, 0.35, 0.5, 0.65, 1]
                }
            case .galaxy:
                form = (0.37, -0.64)
                glow.contents = art.stars[(index + 1) % 2]
            case .fragments:
                form = (0.387 + 0.094 * cos(phase * 5.11), -angle - 0.17)
                glow.contents = art.stars[index % 2]
            case .whiteNebula:
                form = Self.rays[paint.variant]
                glow.contents = surface
                if let glint {
                    glint.name = "sky.starlight"
                    glint.opacity = 0
                    glint.type = .radial
                    glint.startPoint = CGPoint(x: 0.5, y: 0.5)
                    glint.endPoint = CGPoint(x: 1, y: 1)
                    glint.colors = [1, 0.76, 0.36, 0.10, 0].map { SkyColor(white: 1, alpha: $0).cgColor }
                    glint.locations = [0, 0.09, 0.28, 0.58, 1]
                    body.addSublayer(glint)
                }
            case .glass, .mist:
                form = Self.river[paint.variant]
                glow.contents = art.sunlit[paint.variant]
                glow.name = "sky.sunlit"
                if let glint {
                    let mask = CALayer()
                    mask.contents = surface
                    glint.mask = mask
                    glint.colors = [SkyColor.clear.cgColor,
                                    SkyColor(red: 1, green: 0.97, blue: 0.84, alpha: 0.72).cgColor,
                                    SkyColor.white.cgColor,
                                    SkyColor(red: 1, green: 0.96, blue: 0.80, alpha: 0.58).cgColor,
                                    SkyColor.clear.cgColor]
                    glint.locations = [0, 0.29, 0.49, 0.74, 1]
                    body.insertSublayer(glint, below: rim)
                }
                core.shadowColor = SkyColor(red: 0.68, green: 0.45, blue: 0.20, alpha: 1).cgColor
                core.shadowOpacity = 0.14
                core.shadowOffset = CGSize(width: 0, height: 2)
                core.shadowRadius = 5
            }
            core.contents = surface
        }

        var needsAfterglow: Bool { haze.contents == nil && surface != nil }

        func receiveAfterglow(_ image: CGImage, for paint: SkyBeaconPaint) {
            guard self.paint.surface === paint.surface, self.paint.rank == paint.rank, needsAfterglow else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            haze.contents = image
            CATransaction.commit()
        }

        func anchor(_ index: Int, scale: CGFloat) -> SkyDustAnchor {
            let direction = (theme == .fragments || theme.isRiver) ? atan2(core.transform.m12, core.transform.m11) : angle
            return SkyDustAnchor(x: Float(body.position.x * scale), y: Float(body.position.y * scale),
                                 angle: Float(direction), weight: body.opacity, day: UInt32(index))
        }

        // A press reveals every visible entry. A moving thumb catches
        // the nearest contours without changing the landing points.
        private func respond(_ f: SkyFrame, to spot: SkySpot, visible: Bool)
            -> (edge: CGFloat, starlight: CGFloat, peak: CGFloat, accent: CGFloat) {
            let focus = f.touched == spot.index && f.level == .home
            let dt = max(0, f.time - (previous ?? f.time))
            previous = f.time
            let response = f.motion ? 1 - exp(-dt * 16) : 1
            let nearby = f.proximity(to: spot)
            let reach = f.dragging && theme.isDaylight ? Self.focusedEdge : 0.58
            let edge = focus ? Self.focusedEdge : reach * nearby
            touch = mix(touch, edge, response)
            if touch < 0.004 { touch = 0 }
            let hint = f.level == .home && !f.dragging ? f.reveal : 0
            guideLight = mix(guideLight, hint * (0.40 + 0.16 * nearby), response)
            if theme == .whiteNebula {
                var starlight: CGFloat = 0
                if f.zoom == 2 {
                    let flight = f.dustPhase < 1 ? smooth(f.dustPhase / 0.42) : 0
                    let press = f.dragging ? 0 : max(f.innerLight, flight, guideLight * 0.65)
                    let linger = f.motion ? CGFloat(glint?.opacity ?? 0) * exp(-dt * (f.dragging ? 12 : 3.6)) : 0
                    starlight = max(f.dragging ? touch / Self.focusedEdge : 0.48 * touch, press, linger)
                    if starlight < 0.002 { starlight = 0 }
                }
                radiance = f.zoom == 2 ? 0.09 + 0.53 * starlight : 0
                return (0.12 + 0.22 * max(starlight, touch), starlight, 0, 0)
            }
            guard theme.isDaylight else {
                return (max(touch, illuminate(f, visible: visible, dt: dt)), 0, 0, 0)
            }
            // A remembered pearl keeps its face lit. Its edge still answers a passing finger.
            let held = theme.isRiver && f.riverLights.contains(f.timeline.entries[spot.index].civil)
            let hover = held ? Self.focusedEdge : max(touch, f.dragging ? 0 : Self.focusedEdge * f.innerLight)
            let peak = max(hover / Self.focusedEdge, guideLight * 0.50)
            let accent = theme.isRiver ? touch / Self.focusedEdge : 0
            if f.zoom == 2 && visible {
                let warm = 0.19 + 0.05 * sin(f.time * 0.89 + phase)
                let intensity = warm + peak * (0.84 - warm) + 0.16 * accent
                radiance = f.motion ? max(intensity, radiance * exp(-dt * 4.5)) : intensity
            } else { radiance = 0 }
            return (theme.isRiver ? 0.78 * hover + 0.32 * accent : hover, 0, peak, accent)
        }

        func draw(_ f: SkyFrame, spot: SkySpot, fade: CGFloat, size: CGFloat) {
            body.isHidden = false
            body.position = spot.center
            body.opacity = Float(fade * f.home * (1 - f.lift * 0.86))
            let (edgeLight, starlight, peak, accent) = respond(f, to: spot, visible: fade > SkySpot.hitThreshold)
            let light = max(guideLight, 0.89 * radiance)
            let drift = 1 - smooth(radiance / 0.74)
            let flux = sin(f.time * 0.91 + phase) * drift

            switch theme {
            case .nebula, .cloudDream:
                let followsFold = theme == .cloudDream && f.projection.expanded
                let width = (followsFold ? f.projection.canvas.width * f.scale : size) * form.width
                let aspect = f.projection.expanded ? SkyCanvas.wideAspect : SkyCanvas.aspect
                let height = width * f.projection.canvas.height / f.projection.canvas.width / aspect
                core.place(.zero, width, 0.27 + 0.055 * flux + 0.39 * light, height: height)
                glow.place(.zero, width, 0.86 + 0.115 * flux + 0.23 * light, height: height)
                glow.mask?.frame = glow.bounds
                if theme == .nebula {
                    let u = cos(angle), v = sin(angle)
                    let mid = 0.5 + 0.21 * sin(f.time * 0.92 + phase) * drift
                    glow.startPoint = CGPoint(x: mid - 0.29 * u, y: 0.5 - 0.29 * v)
                    glow.endPoint = CGPoint(x: mid + 0.29 * u, y: 0.5 + 0.29 * v)
                }
            case .galaxy:
                core.place(.zero, size * form.width, 0.96 + 0.04 * flux + 0.04 * light)
                glow.place(.zero, size * 0.22, 0.66 + 0.13 * flux + 0.32 * light, form.tilt)
            case .fragments:
                let wide = f.projection.expanded
                let shape = form.width * (wide ? 0.75 : 1)
                let tilt = form.tilt + 0.11 * sin(f.time * 0.22 + phase)
                core.place(.zero, size * shape, wide ? mix(0.93, 0.98, min(1, edgeLight)) : 0.98, tilt)
                let gleam = CGPoint(x: cos(tilt) * size * shape * 0.137 * flux,
                                    y: sin(tilt) * size * shape * 0.137 * flux)
                glow.place(gleam, size * (wide ? 0.19 : 0.15), 0.49 + 0.21 * flux + 0.43 * light)
            case .whiteNebula:
                // Soften only the painted light. SkyFrame owns the hit target.
                let response = max(starlight, touch / Self.focusedEdge)
                let wide = f.projection.expanded
                body.opacity *= Float(mix(wide ? 0.58 : 0.79, 1, response))
                let width = size * 0.3686 * form.width * mix(wide ? 0.84 : 0.94, 1, response)
                core.place(.zero, width, 0.94 + 0.06 * flux + 0.08 * light, form.tilt)
                // The core is nearly white already. Extend its own fine rays and
                // bring white light into the surrounding gold without lifting the sky.
                let rays = mix(1.04, 1.48, starlight)
                glow.place(.zero, width * rays,
                           0.18 + 0.11 * flux + 0.68 * light + 0.21 * starlight, form.tilt)
                let halo = (wide ? 0.39 : 0.19) * (1 + starlight)
                glint?.place(.zero, width * halo, starlight)
            case .glass, .mist:
                let tilt = form.tilt + 0.1365 * sin(f.time * 0.212 + phase)
                let side = size * (f.projection.expanded ? 0.205 : 0.3143) * form.width
                core.place(.zero, side, f.projection.expanded ? mix(0.88, 1, peak) : 1, tilt)
                glow.place(.zero, side, mix(0.24 + 0.055 * flux, 1, peak), tilt)
                if let glint {
                    glint.place(.zero, side, 0.35 + 0.37 * peak + 0.28 * accent, tilt)
                    glint.mask?.frame = glint.bounds
                    let x = 0.5 + 0.19 * sin(phase + f.time * 0.48) * (1 - peak)
                    let span = 0.25 + 0.35 * accent
                    glint.startPoint = CGPoint(x: x - span, y: 0.37)
                    glint.endPoint = CGPoint(x: x + span, y: 0.63)
                }
            }
            haze.isHidden = radiance == 0
            if !haze.isHidden, let surface {
                let star = theme == .galaxy || theme == .whiteNebula
                if haze.contents == nil {
                    let warm = f.timeline.rank(spot.index).isMultiple(of: 3)
                    let image = star ? SkyArt.halo : SkyTexture.afterglow(surface, warm: warm, sunlight: theme.isDaylight)
                    if theme.isRiver { paint.haze = image }
                    haze.contents = image
                }
                let spread: CGFloat = switch theme {
                case .whiteNebula: f.projection.expanded ? 1.24 + 0.46 * starlight : 0.79 + 0.22 * starlight
                case .galaxy: 1.24
                default: 1.5 + 0.24 * accent
                }
                let power: CGFloat = star ? 0.38 + 0.24 * starlight : 0.84 + 0.16 * accent
                haze.place(.zero, core.bounds.width * spread, power * radiance, height: core.bounds.height * spread)
                haze.transform = core.transform
            }
            rim.isHidden = edgeLight == 0
            if !rim.isHidden {
                rim.bounds = core.bounds
                rim.position = core.position
                rim.transform = core.transform
                rim.opacity = Float(min(1, edgeLight))
            }
        }

        // A short glint settles into steady light on the existing mask. A day
        // drifting in after the flight never inherits another entry's light.
        private func illuminate(_ f: SkyFrame, visible: Bool, dt: CGFloat) -> CGFloat {
            let p = f.dragging ? 0 : f.dustPhase
            guard f.zoom == 2, visible, surface != nil else {
                radiance = 0
                return 0
            }
            // The outline also works without particles or a running display link.
            let quiet = theme == .fragments && !f.dragging ? f.innerLight : 0
            guard f.motion else {
                radiance = 0
                return Self.focusedEdge * quiet
            }
            let steady: CGFloat = 0.78
            if quiet > 0 {
                if quiet < 1 || radiance > 0 { radiance = quiet * steady }
                return Self.focusedEdge * radiance / steady
            }
            guard radiance > 0 || (p > 0.43 && p < 1) else { return 0 }
            let flash = smooth((p - 0.49) / 0.23) * smooth((0.98 - p) / 0.23)
            let settled = smooth((p - 0.43) / 0.35) * (steady + (1 - steady) * flash)
            radiance = max(settled, radiance * exp(-dt * 16))
            if radiance < 0.003 { radiance = 0 }
            // The flare passes. A collected shard keeps exactly the outline of a direct hold.
            if theme == .fragments {
                return Self.focusedEdge * min(1, radiance / steady) + (1 - Self.focusedEdge) * flash
            }
            return theme == .galaxy ? 0.30 * flash + 0.16 * radiance : 0.74 * flash + 0.41 * radiance
        }
    }
}
