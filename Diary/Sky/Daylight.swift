import Foundation
import CoreGraphics
import ImageIO
import Metal

/// Recompose the painted material in world space. A bank has five openings
/// with a little untouched sky at either end for the transition to its neighbour.
struct DaylightMap: Sendable {
    static let period: CGFloat = 2.555
    static let length: CGFloat = 0.94
    static let first = 2
    private let key: UInt64
    private let theme: SkyTheme
    let origin: CGFloat

    init(_ theme: SkyTheme, seed: UInt64) {
        let salt: UInt64 = switch theme {
        case .mist, .glass: 0xa8bb943763a82107
        case .whiteNebula: 0xb15407c683e19daf
        default: 0x405710bf17ba5f11
        }
        key = SkyIdentity.mix(seed ^ salt)
        self.theme = theme
        origin = theme == .cloudDream ? Self.bank(key, 0, theme).point(Self.first).y - SkyTimeline.horizon : 0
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
    private static func bank(_ key: UInt64, _ index: Int, _ theme: SkyTheme) -> Bank {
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
        let sy = (CloudOpening.height(first + step * 4) - y) / (length - 0.22)
        return Bank(x: x, y: y - sy * 0.11, sx: sx, sy: sy, first: first, step: step)
    }

    func bank(_ index: Int) -> Bank { Self.bank(key, index, theme) }

    func opening(_ i: Int) -> CGPoint {
        var p = bank(i / 5).point(i % 5)
        p.y += CGFloat(i / 5) * Self.length - origin
        return p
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

// Decoded once, then read-only on the background painter.
final class Daylight: @unchecked Sendable {
    let map: DaylightMap
    private let material: CGContext?
    var firstLight: Bool { material == nil }
    var cost: Int { material.map { $0.height * $0.bytesPerRow } ?? 0 }

    init?(_ theme: SkyTheme, seed: UInt64, firstLight: Bool = false) {
        map = DaylightMap(theme, seed: seed)
        if theme == .whiteNebula && firstLight {
            material = nil
        } else {
            guard let strip = Self.strip(theme) else { return nil }
            material = strip
        }
    }

    static func strip(_ theme: SkyTheme) -> CGContext? {
        let name = theme == .cloudDream ? "Cloud.jpg" : theme == .whiteNebula ? "Starlight.jpg" : "Riverbed.jpg"
        guard let image = Self.image(name), let material = Self.decode(image) else { return nil }
        if theme == .whiteNebula { Self.removeLensSpots(from: material) }
        return material
    }

    // Five translucent lens spots are baked into the original Starlight strip.
    // Undo the white overlay once, before mirroring, tiling or scaling. Inverting
    // the screen blend leaves pure white star cores intact and retains the grain.
    private static func removeLensSpots(from strip: CGContext) {
        guard strip.width == 516, strip.height == 2856, let data = strip.data else { return }
        let spots: [(x: CGFloat, y: CGFloat, radius: CGFloat, gain: CGFloat)] = [
            (270.9, 13.9, 9.45, 0.18), (321.8, 766.6, 19.3, 0.36),
            (166.6, 2406.1, 21.4, 0.237), (441.7, 2703.5, 15.1, 0.232), (317.2, 2801.8, 17.6, 0.331)
        ]
        let pixels = data.assumingMemoryBound(to: UInt8.self)
        let feather: CGFloat = 1.8 // Half the antialiased rim, in source pixels.
        for spot in spots {
            let outer = spot.radius + feather
            for y in Int(spot.y - outer)...Int(spot.y + outer) {
                for x in Int(spot.x - outer)...Int(spot.x + outer) {
                    let distance = hypot(CGFloat(x) - spot.x, CGFloat(y) - spot.y)
                    guard distance < outer else { continue }
                    let factor = spot.gain * smooth((outer - distance) / (2 * feather))
                    let p = pixels.advanced(by: y * strip.bytesPerRow + 4 * x)
                    for i in 0..<3 {
                        p[i] = UInt8(clamping: Int(p[i]) - Int((factor * CGFloat(255 - p[i])).rounded()))
                    }
                }
            }
        }
    }

    private func cut(_ index: Int) -> DaylightMap.Bank {
        guard firstLight, index == 0 else { return map.bank(index) }
        // Frame the opening on the original white-gold centre at 1719/2856.
        let sy = 0.934 * SkyTexture.aspect * 6 / 13
        return .init(x: 0.503, y: DaylightMap.period * 1719 / 2856 - sy / 2,
                     sx: 0.934, sy: sy, first: 0, step: 1)
    }

    func paint(_ raw: UnsafeMutablePointer<UInt8>, rows: Range<Int>, width: Int, density: CGFloat,
               progress: Progress?) -> Bool {
        func line(_ row: Int) -> SkyLightRow {
            let reach: CGFloat = 0.067
            let y = (CGFloat(row) + 0.5) / density + map.origin
            let bank = Int(floor((y + reach) / DaylightMap.length))
            let v = y - CGFloat(bank) * DaylightMap.length
            let a = cut(bank).row(v)
            let b = v < reach ? cut(bank - 1).row(v + DaylightMap.length) : a
            return SkyLightRow(current: a, previous: b, transition: Float((v + reach) / (2 * reach)))
        }
        guard progress?.isCancelled != true, !Task.isCancelled else { return false }
        if let material {
            guard let src = material.data?.assumingMemoryBound(to: UInt8.self) else { return false }
            for row in rows {
                if row % 32 == 0, progress?.isCancelled == true || Task.isCancelled { return false }
                let r = line(row)
                sky_daylight_row(raw.advanced(by: (row - rows.lowerBound) * width * 4), Int32(width),
                                 src, Int32(material.width), Int32(material.height), r.current, r.previous, r.transition)
            }
        } else {
            // Pass only coordinates across the bridge. Light and colour are
            // generated directly in the window, including freshly exposed rows.
            let period = Float(DaylightMap.period * 13 / 6)
            let painted = sky_first_light(raw, Int32(width), Int32(rows.count), rows.map(line), period) {
                progress?.isCancelled == true ? 1 : 0
            }
            guard painted != 0, !Task.isCancelled else { return false }
            sky_stellar_dust(raw, Int32(width), Int32(rows.count), Int64(rows.lowerBound))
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
