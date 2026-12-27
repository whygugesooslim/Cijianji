import Foundation

/// The phone sky and the offline renderer share their sampling dimensions.
enum SkyCanvas {
    static let aspect: CGFloat = 2.0625
    static let wideAspect: CGFloat = 0.80
    static let period: CGFloat = 2.555
    static let coverage: CGFloat = 1.2

    static func width(for span: Int) -> Int { Int((CGFloat(span) * coverage).rounded()) }
}

/// Shared by the live sky and the launch portrait. The centre comes from the
/// original cloud pattern. The source is sampled at each output pixel centre.
enum FirstLightMap {
    static let bankLength: CGFloat = 1.2
    private static let sourceHeight = SkyCanvas.period * 13 / 6

    static func opening(at y: CGFloat, aspect: CGFloat = SkyCanvas.aspect) -> SkyDayRow {
        let scale: CGFloat = 0.934
        let v = 1719.0 / 2856 + (y - 0.5) * scale * aspect / sourceHeight
        return SkyDayRow(x: 0.503, y: Float(v), scale: Float(scale))
    }

    static func paint(_ pixels: UnsafeMutablePointer<UInt8>, width: Int, rows: [SkyLightRow],
                      firstRow: Int, progress: Progress? = nil) -> Bool {
        let painted = sky_first_light(pixels, Int32(width), Int32(rows.count), rows, Float(sourceHeight)) {
            progress?.isCancelled == true ? 1 : 0
        }
        guard painted != 0, !Task.isCancelled else { return false }
        sky_stellar_dust(pixels, Int32(width), Int32(rows.count), Int64(firstRow))
        return true
    }
}
