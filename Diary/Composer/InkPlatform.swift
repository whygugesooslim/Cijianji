import SwiftUI

// Keep platform-specific TextKit details outside the stored runs and the PDF layout.
#if os(macOS)
typealias InkColor = NSColor
typealias InkFont = NSFont
typealias InkTraits = NSFontDescriptor.SymbolicTraits

extension InkTraits {
    static let traitBold = Self.bold
    static let traitItalic = Self.italic
}

enum InkPlatform {
    static func dynamic(light: InkColor, dark: InkColor) -> InkColor {
        InkColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light }
    }

    static func resolved(_ color: InkColor, dark: Bool) -> InkColor {
        var result = color
        NSAppearance(named: dark ? .darkAqua : .aqua)?.performAsCurrentDrawingAppearance {
            result = color.usingColorSpace(.sRGB) ?? .black
        }
        return result
    }

    static func styled(_ base: InkFont, traits: InkTraits) -> InkFont {
        guard !traits.isEmpty else { return base }
        let descriptor = base.fontDescriptor.withSymbolicTraits(traits)
        return InkFont(descriptor: descriptor, size: base.pointSize) ?? base
    }

    static var rtf: [NSAttributedString.DocumentReadingOptionKey: Any] {
        [.documentType: NSAttributedString.DocumentType.rtf]
    }

    static func rgb(_ color: InkColor) -> SIMD3<Double> {
        guard let rgb = color.usingColorSpace(.sRGB) else { return .zero }
        return SIMD3(Double(rgb.redComponent), Double(rgb.greenComponent), Double(rgb.blueComponent))
    }
}
#else
typealias InkColor = UIColor
typealias InkFont = UIFont
typealias InkTraits = UIFontDescriptor.SymbolicTraits

enum InkPlatform {
    static func dynamic(light: InkColor, dark: InkColor) -> InkColor {
        InkColor { $0.userInterfaceStyle == .light ? light : dark }
    }

    static func resolved(_ color: InkColor, dark: Bool) -> InkColor {
        color.resolvedColor(with: UITraitCollection(userInterfaceStyle: dark ? .dark : .light))
    }

    static func styled(_ base: InkFont, traits: InkTraits) -> InkFont {
        guard !traits.isEmpty, let descriptor = base.fontDescriptor.withSymbolicTraits(traits) else { return base }
        return InkFont(descriptor: descriptor, size: base.pointSize)
    }

    static var rtf: [NSAttributedString.DocumentReadingOptionKey: Any] {
        // Match source and target so UIKit reads the stored points, also for RTF written on a Mac.
        let scale = NSTextScalingType.standard.rawValue
        return [.documentType: NSAttributedString.DocumentType.rtf,
                .sourceTextScaling: scale, .targetTextScaling: scale]
    }

    static func rgb(_ color: InkColor) -> SIMD3<Double> {
        var red = CGFloat.zero, green = CGFloat.zero, blue = CGFloat.zero
        color.getRed(&red, green: &green, blue: &blue, alpha: nil)
        return SIMD3(Double(red), Double(green), Double(blue))
    }
}
#endif
