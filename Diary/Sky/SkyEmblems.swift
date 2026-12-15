import Foundation
import CoreGraphics
import Synchronization

/// Both scales are painted off the gesture path. A moving window reuses the tiles.
struct SkyEmblems: Sendable {
    let days: [CGImage]
    let months: [CGImage]
    var cost: Int { (days + months).reduce(0) { $0 + $1.height * $1.bytesPerRow } }

    init?(theme: SkyTheme, seed: UInt64, progress: Progress?) {
        let pair: (SkyEmblem, SkyEmblem) = switch theme {
        case .nebula: (SkyEclipse, SkyCluster)
        case .whiteNebula: (SkySolstice, SkySunCluster)
        case .galaxy: (SkyComet, SkySpiral)
        case .fragments: (SkyLeaf, SkyGilt)
        case .mist: (SkyOpal, SkySurfaceLight)
        case .glass: (SkyPrism, SkyRefraction)
        case .cloudDream: (SkyDawn, SkyHorizon)
        }
        // Each worker owns its pixels. Keep variants in seed order regardless
        // of which one finishes first, including across a cold launch.
        let images = Mutex([CGImage?](repeating: nil, count: 12))
        DispatchQueue.concurrentPerform(iterations: 12) { index in
            guard !Task.isCancelled, progress?.isCancelled != true else { return }
            let i = index % 6, side = index < 6 ? 192 : 216
            let image = SkyTexture(width: side, height: side) { raw in
                let key = SkyIdentity.mix(seed &+ UInt64(i))
                sky_emblem(raw, Int32(side), index < 6 ? pair.0 : pair.1, UInt32(truncatingIfNeeded: key), Int32(i % 3))
            }?.image
            images.withLock { $0[index] = image }
        }
        days = images.withLock { $0.prefix(6).compactMap { $0 } }
        months = images.withLock { $0.suffix(6).compactMap { $0 } }
        guard days.count == 6, months.count == 6 else { return nil }
    }
}
