#if os(macOS)
import AppKit

typealias SkyColor = NSColor
typealias SkyFont = NSFont

enum SkyPlatform {
    @MainActor static var canPresent: Bool { !NSApplication.shared.isHidden }
    @MainActor static var largeScreen: Bool { true }

    static var dayFont: SkyFont {
        SkyFont(name: "SnellRoundhand", size: 25) ?? SkyFont(name: "Georgia-Italic", size: 18)
            ?? .systemFont(ofSize: 18)
    }

    // Match UIKit's top-left canvas at 3×. The typesetter flips the baseline once.
    static func glyph(size: CGSize, draw: (CGContext) -> Void) -> CGImage? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let canvas = CGContext(data: nil, width: Int(size.width * 3), height: Int(size.height * 3),
                                     bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        canvas.translateBy(x: 0, y: size.height * 3)
        canvas.scaleBy(x: 3, y: -3)
        draw(canvas)
        return canvas.makeImage()
    }
}
#else
import UIKit

typealias SkyColor = UIColor
typealias SkyFont = UIFont

enum SkyPlatform {
    @MainActor static var canPresent: Bool { UIApplication.shared.applicationState == .active }
    @MainActor static var largeScreen: Bool { UIDevice.current.userInterfaceIdiom == .pad }
    static var dayFont: SkyFont { SkyFont(name: "SnellRoundhand", size: 25) ?? .italicSystemFont(ofSize: 18) }

    static func glyph(size: CGSize, draw: (CGContext) -> Void) -> CGImage? {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 3
        format.preferredRange = .standard
        return UIGraphicsImageRenderer(size: size, format: format).image { draw($0.cgContext) }.cgImage
    }
}
#endif
