import Foundation
import CoreGraphics
import ImageIO
import Metal

/// Recompose the painted material in world space. A bank has five openings
/// with a little untouched sky at either end for the transition to its neighbour.
struct DaylightMap: Sendable {
    static let period = SkyCanvas.period
    static let length: CGFloat = 0.94
    static let first = 2
    fileprivate let key: UInt64
    fileprivate let theme: SkyTheme
    let origin: CGFloat
    let bankLength: CGFloat

    init(_ theme: SkyTheme, seed: UInt64, largeScreen: Bool = false) {
        let salt: UInt64 = switch theme {
        case .mist, .glass: 0xa8bb943763a82107
        case .whiteNebula: 0xb15407c683e19daf
        default: 0x405710bf17ba5f11
        }
        key = SkyIdentity.mix(seed ^ salt)
        self.theme = theme
        // Fit fewer openings across a landscape view. The painted material,
        // the travelling light and each dated opening must all use this span.
        bankLength = theme == .cloudDream && largeScreen ? 1.82 : Self.length
        origin = theme == .cloudDream
            ? Self.bank(key, 0, theme, bankLength).point(Self.first).y - SkyTimeline.horizon : 0
    }

    struct Bank {
        let x, y, sx, sy: CGFloat
        let first, step: Int

        func slot(_ i: Int) -> Int { (first + i * step) % CloudOpening.all.count }

        func point(_ i: Int) -> CGPoint {
            let u = CloudOpening.all[slot(i)].x
            let v = CloudOpening.height(first + i * step)
            return CGPoint(x: 0.5 + (u - x) / sx, y: (v - y) / sy)
        }

        func row(_ local: CGFloat) -> SkyDayRow {
            let v = (y + local * sy) / DaylightMap.period
            return SkyDayRow(x: Float(x), y: Float(v - floor(v)), scale: Float(sx))
        }
    }

    // Each run is cut through gaps in the material, never through a diary.
    private static func bank(_ key: UInt64, _ index: Int, _ theme: SkyTheme, _ length: CGFloat) -> Bank {
        let row = UInt64(bitPattern: Int64(index))
        let n = SkyIdentity.mix(key &+ row)
        func random(_ shift: Int) -> CGFloat { CGFloat((n >> shift) & 4095) / 4095 }
        let x = 0.5 + (random(0) - 0.5) * 0.044
        let sx = (0.923 + 0.085 * random(12)) * (n & (1 << 48) == 0 ? -1 : 1)
        let step = n & (1 << 49) == 0 ? 1 : -1
        if theme.isRiver {
            // Advance by √2 − 1 of a turn. Three sectors mean adjacent
            // stretches never share a leaf, even when read in reverse.
            let phase = key &+ row &* 0x6a09e667f3bcc909
            let lo, hi: CGFloat
            var center = x, scale = min(abs(sx), 1 - 2 * abs(x - 0.5))
            switch phase.multipliedFullWidth(by: 3).high {
            case 0 where n & (1 << 50) != 0:
                // Sometimes frame only the left fan, ending in clear water.
                lo = -0.17 + 0.04 * random(24)
                hi = 0.488
                center = 0.41 + 0.008 * (random(0) - 0.5)
                scale = 0.762
            case 0:
                lo = -0.11 + 0.14 * random(24)
                hi = 0.815 + 0.02 * random(36)
            case 1:
                lo = 0.81 + 0.03 * random(24)
                hi = 1.885 + 0.07 * random(36)
            default:
                lo = 1.82 + 0.08 * random(24)
                hi = 2.61 + 0.10 * random(36)
            }
            return Bank(x: center, y: step > 0 ? lo : hi, sx: sx < 0 ? -scale : scale,
                        sy: CGFloat(step) * (hi - lo) / length, first: 0, step: 1)
        }
        guard theme == .cloudDream else {
            return Bank(x: x, y: random(24) * period, sx: sx,
                        sy: CGFloat(step) * (0.88 + random(36) * 0.25), first: 0, step: 1)
        }
        let starts = (key ^ UInt64(bitPattern: Int64(index))) & 1 == 0 ? [0, 9, 11] : [6, 7]
        let first = starts[Int(n >> 50) % starts.count] + (step < 0 ? 4 : 0)
        let y = CloudOpening.height(first)
        let margin = 0.11 * (length / Self.length)
        let sy = (CloudOpening.height(first + step * 4) - y) / (length - 2 * margin)
        // Keep the reflected pullback margin outside the visible sky. The
        // opening masks must use exactly this same crop, including its sign.
        let span = length == Self.length ? sx : copysign(min(abs(sx), 0.99 - 2 * abs(x - 0.5)), sx)
        return Bank(x: x, y: y - sy * margin, sx: span, sy: sy, first: first, step: step)
    }

    func bank(_ index: Int) -> Bank { Self.bank(key, index, theme, bankLength) }

    // Clear reaches of Riverbed, in normalised source coordinates. Use them at
    // their own scale, independent of the small fans in the same painting.
    private static let water: [(CGFloat, CGFloat)] = [
        (0.002, 0.168), (0.192, 0.057), (0.301, 0.050),
        (0.425, 0.050), (0.569, 0.075), (0.714, 0.070), (0.957, 0.104)
    ]
    private static let fans: [(CGFloat, CGFloat)] = [
        (0.224, 0.132), (0.704, 0.486), (0.185, 0.645), (0.303, 0.862)
    ]

    func waterRow(_ index: Int, fraction: CGFloat) -> SkyDayRow {
        let phase = key &+ UInt64(bitPattern: Int64(index)) &* 0x6a09e667f3bcc909
        let (y, height) = Self.water[Int(phase.multipliedFullWidth(by: UInt64(Self.water.count)).high)]
        let n = SkyIdentity.mix(phase)
        let scale = min(0.96, height * 8)
        let x = 0.5 + (CGFloat(n & 255) / 255 - 0.5) * (1 - scale)
        let v = y + (fraction - 0.5) * (n & 256 == 0 ? height : -height)
        return SkyDayRow(x: Float(x), y: Float(v - floor(v)), scale: Float(n & 512 == 0 ? scale : -scale))
    }

    // Each leaf belongs to the river, never to a page or a date. Scrolling,
    // changing the water finish and generating partial rows use the same centre.
    func ginkgo(at y: CGFloat) -> (row: SkyDayRow, x: Float, dy: Float)? {
        let reach: CGFloat = 2.16
        let index = floor(y / reach)
        let n = SkyIdentity.mix(key ^ UInt64(bitPattern: Int64(index)))
        let center = 0.27 + (CGFloat(n & 255) / 255 - 0.5) * 0.18
        let dy = (y - (index + center) * reach) * SkyCanvas.wideAspect
        let scale = 3.38 + CGFloat((n >> 8) & 255) / 255 * 0.78
        guard abs(dy * scale) < 0.30 else { return nil }
        let (u, v) = Self.fans[Int(n >> 32) % Self.fans.count]
        let x = 0.311 + Float((n >> 16) & 255) / 255 * 0.072
        let row = SkyDayRow(x: Float(u), y: Float(v),
                            scale: Float(n & (1 << 24) == 0 ? scale : -scale))
        return (row, n & (1 << 25) == 0 ? x : -x, Float(dy * scale))
    }

    func opening(_ i: Int) -> CGPoint {
        var p = bank(i / 5).point(i % 5)
        p.y += CGFloat(i / 5) * bankLength - origin
        return p
    }

    /// Include both neighbouring banks. An opening can be outside the
    /// requested rows while its cloud still casts a shadow into the strip.
    func cloudSites(rows: Range<Int>, density: CGFloat) -> [SkyCloudSite] {
        let top = Int(floor((CGFloat(rows.lowerBound) / density + origin - 1) / bankLength))
        let bottom = Int(floor((CGFloat(rows.upperBound) / density + origin + 1) / bankLength))
        var sites = [SkyCloudSite]()
        for i in top...bottom {
            let patch = bank(i)
            for k in 0..<5 {
                let point = patch.point(k)
                let row = (point.y + CGFloat(i) * bankLength - origin) * density
                let seed = SkyIdentity.mix(key &+ UInt64(bitPattern: Int64(i * 5 + k)))
                sites.append(SkyCloudSite(row: row, x: Float(point.x), seed: UInt32(truncatingIfNeeded: seed)))
            }
        }
        return sites
    }
}

extension MTLTexture {
    // All sky textures have one mip level and four bytes per pixel. The
    // simulator can report zero allocated bytes even for resident images.
    var skyBytes: Int { max(allocatedSize, width * height * 4) }
}

/// A shared linear buffer lets Core Animation, CPU placement and the shader
/// reference one immutable window. The image provider retains its storage.
final class DaylightBuffer: @unchecked Sendable {
    let buffer: MTLBuffer
    let texture: MTLTexture
    let cost: Int
    init?(_ width: Int, _ height: Int) {
        let description = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: width,
                                                                    height: height, mipmapped: false)
        description.storageMode = .shared
        description.usage = .shaderRead
        guard let device = MTLCreateSystemDefaultDevice(),
              let storage = device.makeBuffer(length: width * height * 4, options: .storageModeShared) else { return nil }
        #if targetEnvironment(simulator)
        // MTLSimBuffer only supports linear textures in private storage.
        guard let image = device.makeTexture(descriptor: description) else { return nil }
        cost = max(storage.length, storage.allocatedSize) + image.skyBytes
        #else
        guard (width * 4).isMultiple(of: device.minimumLinearTextureAlignment(for: .rgba8Unorm)) else { return nil }
        guard let image = storage.makeTexture(descriptor: description, offset: 0, bytesPerRow: width * 4) else { return nil }
        cost = max(storage.length, storage.allocatedSize)
        #endif
        buffer = storage
        texture = image
    }

    func finish() {
        #if targetEnvironment(simulator)
        texture.replace(region: MTLRegionMake2D(0, 0, texture.width, texture.height), mipmapLevel: 0,
                        withBytes: buffer.contents(), bytesPerRow: texture.width * 4)
        #endif
    }
}

// Cloud and river read immutable strips. First Light has no source bitmap.
final class Daylight: @unchecked Sendable {
    let map: DaylightMap
    let hasCloudEdges: Bool
    private let material: CGContext?
    var cost: Int { material.map { $0.height * $0.bytesPerRow } ?? 0 }

    init?(_ theme: SkyTheme, seed: UInt64, largeScreen: Bool = false) {
        map = DaylightMap(theme, seed: seed, largeScreen: largeScreen)
        hasCloudEdges = largeScreen && theme == .cloudDream
        if theme == .whiteNebula {
            material = nil
        } else {
            let name = theme == .cloudDream ? "Cloud.jpg" : "Riverbed.jpg"
            guard let image = Self.image(name), let strip = Self.decode(image) else { return nil }
            material = strip
        }
    }

    func paint(_ raw: UnsafeMutablePointer<UInt8>, rows: Range<Int>, width: Int, density: CGFloat,
               aspect: CGFloat = SkyCanvas.aspect, progress: Progress?) -> Bool {
        guard progress?.isCancelled != true, !Task.isCancelled else { return false }
        // The opening covers an entire portrait. Keep both joins outside it,
        // even when the neighbouring banks vary from one installation to another.
        let length = material == nil ? FirstLightMap.bankLength : map.bankLength
        let inset = material == nil ? (length - 1) / 2 : 0
        let reach: CGFloat = 0.067 * (map.bankLength / DaylightMap.length)
        let broadRiver = aspect == SkyCanvas.wideAspect && map.theme.isRiver
        func line(_ row: Int) -> SkyLightRow {
            let y = (CGFloat(row) + 0.5) / density + map.origin
            let bank = Int(floor((y + inset + reach) / length))
            let v = y + inset - CGFloat(bank) * length
            func sample(_ index: Int, _ local: CGFloat) -> SkyDayRow {
                if material == nil, index == 0 { return FirstLightMap.opening(at: y, aspect: aspect) }
                if broadRiver { return map.waterRow(index, fraction: (local + reach) / (length + 2 * reach)) }
                let patch = map.bank(index)
                if aspect == SkyCanvas.wideAspect, map.theme != .cloudDream {
                    let mid = length / 2
                    return patch.row(mid + (local - mid) * aspect / SkyCanvas.aspect)
                }
                return patch.row(local)
            }
            let a = sample(bank, v)
            let b = v < reach ? sample(bank - 1, v + length) : a
            return SkyLightRow(current: a, previous: b, transition: Float((v + reach) / (2 * reach)))
        }
        guard let material else {
            return FirstLightMap.paint(raw, width: width, rows: rows.map(line),
                                       firstRow: rows.lowerBound, progress: progress)
        }
        guard let src = material.data?.assumingMemoryBound(to: UInt8.self) else { return false }
        if hasCloudEdges {
            let sites = map.cloudSites(rows: rows, density: density)
            return sky_cloud_strip(raw, Int32(width), Int32(rows.count), src, Int32(material.width), Int32(material.height),
                                   rows.map(line), sites, Int32(sites.count),
                                   UInt32(truncatingIfNeeded: map.key), Int64(rows.lowerBound)) {
                progress?.isCancelled == true ? 1 : 0
            } != 0 && !Task.isCancelled
        }
        for row in rows {
            if row % 32 == 0, progress?.isCancelled == true || Task.isCancelled { return false }
            let r = line(row)
            let lineStart = raw.advanced(by: (row - rows.lowerBound) * width * 4)
            sky_daylight_row(lineStart, Int32(width), src, Int32(material.width), Int32(material.height),
                             r.current, r.previous, r.transition, 0)
            if broadRiver, let leaf = map.ginkgo(at: (CGFloat(row) + 0.5) / density) {
                sky_ginkgo_row(lineStart, Int32(width), src, Int32(material.width), Int32(material.height),
                               leaf.row, leaf.x, leaf.dy)
            }
        }
        return true
    }

    static func image(_ file: String) -> CGImage? {
        guard let url = Bundle.main.url(forResource: file, withExtension: nil),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    static func decode(_ image: CGImage) -> CGContext? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: image.width, height: image.height,
                                      bitsPerComponent: 8, bytesPerRow: 4 * image.width, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return context
    }

    static func tiles(_ file: String, rows: Int) -> [CGImage] {
        guard let sheet = image(file) else { return [] }
        let side = sheet.width / 3
        return (0..<(3 * rows)).compactMap { i in
            let rect = CGRect(x: (i % 3) * side, y: (i / 3) * side, width: side, height: side)
            guard let tile = sheet.cropping(to: rect) else { return nil }
            return decode(tile)?.makeImage()
        }
    }
}
