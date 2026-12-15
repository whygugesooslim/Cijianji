import SwiftUI

enum WritingInk {
    static func pair(_ day: Int, _ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> UIColor {
        let light = UIColor(red: CGFloat(day >> 16) / 255, green: CGFloat(day >> 8 & 255) / 255,
                            blue: CGFloat(day & 255) / 255, alpha: 1)
        let dark = UIColor(red: r, green: g, blue: b, alpha: 1)
        return UIColor { $0.userInterfaceStyle == .light ? light : dark }
    }

    static let moon = Color(uiColor: pair(0x302e2a, 0.98, 0.98, 0.96))
    static let mist = Color(uiColor: pair(0x4d6576, 0.76, 0.86, 0.97))
    static let gold = Color(uiColor: pair(0x825620, 1, 0.84, 0.59))
    static let glass = Color(uiColor: pair(0xfffcf6, 0.025, 0.052, 0.092))
    static let paper = Color(uiColor: pair(0xfaf8f2, 0.031, 0.041, 0.059))
    static let strokes = Color(uiColor: pair(0x696969, 1, 1, 1))
}

/// The same 24-point drawing grid keeps the nib, check and type optically aligned.
enum JournalGlyph: View, Sendable {
    case check, nib, close, add, type, keyboard(down: Bool), sealed, history, book, photo, sound
    case gear

    var body: some View {
        Canvas { context, size in
            context.scaleBy(x: size.width / 24, y: size.height / 24)
            func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }
            var ink = Path(), foil = Path(), stroke = Path(), accent = Path()
            switch self {
            case .gear:
                for index in 0..<8 {
                    let a = CGFloat(index) * .pi / 4
                    func rim(_ delta: CGFloat, _ r: CGFloat) -> CGPoint {
                        p(12 + r * cos(a + delta), 12 + r * sin(a + delta))
                    }
                    if index == 0 { stroke.move(to: rim(-0.24, 7.6)) }
                    stroke.addLine(to: rim(-0.12, 9.8))
                    stroke.addLine(to: rim(0.12, 9.8))
                    stroke.addLine(to: rim(0.24, 7.6))
                    stroke.addLine(to: rim(.pi / 4 - 0.24, 7.6))
                }
                stroke.closeSubpath()
                accent.addEllipse(in: CGRect(x: 8.6, y: 8.6, width: 6.8, height: 6.8))
            case .check:
                // A soft downstroke gathering into the longer, tapering upstroke.
                ink.move(to: p(2.2, 10.5))
                ink.addCurve(to: p(8.6, 15.7), control1: p(4.3, 10.8), control2: p(7.1, 13.7))
                ink.addCurve(to: p(22.1, 4.1), control1: p(12, 11.6), control2: p(17.4, 6))
                ink.addCurve(to: p(9.6, 19), control1: p(17.7, 8.6), control2: p(13.2, 14))
                ink.addQuadCurve(to: p(7.5, 18.8), control: p(8.5, 20.5))
                ink.addQuadCurve(to: p(2.2, 10.5), control: p(4.9, 14))
                foil.move(to: p(8.6, 15.7))
                foil.addQuadCurve(to: p(22.1, 4.1), control: p(16.3, 6.1))
                foil.addCurve(to: p(9.6, 19), control1: p(17.7, 8.6), control2: p(13.2, 14))
                foil.addQuadCurve(to: p(8.6, 15.7), control: p(10.2, 17.2))
            case .nib:
                ink.move(to: p(8.1, 10.6))
                ink.addLine(to: p(16.3, 2.6))
                ink.addCurve(to: p(21.2, 7.5), control1: p(19.1, -0.3), control2: p(24.1, 4.7))
                ink.addLine(to: p(13.1, 15.6))
                ink.closeSubpath()
                foil.move(to: p(7.2, 11.7))
                foil.addLine(to: p(12, 16.5))
                foil.addQuadCurve(to: p(2.9, 21.6), control: p(8.5, 17.2))
                foil.addLine(to: p(7.6, 16.7))
                foil.addCurve(to: p(6.9, 16), control1: p(10.3, 16.5), control2: p(7, 13.1))
                foil.addLine(to: p(2.2, 20.9))
                foil.addQuadCurve(to: p(7.2, 11.7), control: p(6.6, 15.7))
                foil.move(to: p(6, 21.9))
                foil.addQuadCurve(to: p(22.5, 20.4), control: p(14.8, 17.3))
                foil.addQuadCurve(to: p(6, 21.9), control: p(16.1, 19.9))
            case .close:
                ink.move(to: p(4.4, 4.3))
                ink.addCurve(to: p(19.6, 19.7), control1: p(8.1, 5.7), control2: p(17.8, 15.3))
                ink.addCurve(to: p(4.4, 4.3), control1: p(15.5, 18.1), control2: p(5.6, 8.1))
                foil.move(to: p(4.4, 19.7))
                foil.addCurve(to: p(19.6, 4.3), control1: p(7.7, 17.9), control2: p(18.4, 7.3))
                foil.addCurve(to: p(4.4, 19.7), control1: p(15.9, 5.7), control2: p(5.8, 16.1))
            case .add:
                ink.addRoundedRect(in: CGRect(x: 10.9, y: 2.8, width: 2.2, height: 18.4),
                                   cornerSize: CGSize(width: 1.1, height: 1.1))
                foil.move(to: p(3, 11.3))
                foil.addQuadCurve(to: p(21, 11.3), control: p(12, 10.6))
                foil.addQuadCurve(to: p(21, 12.7), control: p(22.3, 12))
                foil.addQuadCurve(to: p(3, 12.7), control: p(12, 13.4))
                foil.addQuadCurve(to: p(3, 11.3), control: p(1.7, 12))
            case .type:
                stroke.move(to: p(2.2, 18.4))
                stroke.addLine(to: p(7.3, 4.9))
                stroke.move(to: p(4.2, 13.7))
                stroke.addLine(to: p(10.5, 13.7))
                stroke.move(to: p(0.9, 18.6))
                stroke.addLine(to: p(4.1, 18.6))
                ink.move(to: p(6.9, 5.4))
                ink.addLine(to: p(8.1, 4.2))
                ink.addLine(to: p(13.5, 18))
                ink.addLine(to: p(14.7, 18.3))
                ink.addLine(to: p(14.7, 19.2))
                ink.addLine(to: p(9.4, 19.2))
                ink.addLine(to: p(9.4, 18.3))
                ink.addLine(to: p(11, 18))
                ink.closeSubpath()
                accent.move(to: p(15.4, 11.1))
                accent.addCurve(to: p(21.4, 13.4), control1: p(17.3, 8.9), control2: p(21.4, 9.3))
                accent.addCurve(to: p(22.9, 18.3), control1: p(21.4, 16.4), control2: p(20.8, 19.6))
                accent.move(to: p(21.3, 13.1))
                accent.addCurve(to: p(21, 17.1), control1: p(10, 14.5), control2: p(16.3, 22.3))
            case .keyboard(let down):
                stroke.addRoundedRect(in: CGRect(x: 1.7, y: 3.2, width: 20.6, height: 13.1),
                                      cornerSize: CGSize(width: 3.4, height: 3.4))
                for row in 0..<2 {
                    for key in 0..<5 {
                        let x = 4.4 + CGFloat(key) * 3.4
                        ink.addRoundedRect(in: CGRect(x: x, y: 5.75 + CGFloat(row) * 3.25, width: 1.7, height: 1.6),
                                           cornerSize: CGSize(width: 0.5, height: 0.5))
                    }
                }
                stroke.move(to: p(8.3, 13.2))
                stroke.addLine(to: p(15.7, 13.2))
                accent.move(to: p(8.4, down ? 19 : 21.5))
                accent.addLine(to: p(12, down ? 21.5 : 19))
                accent.addLine(to: p(15.6, down ? 19 : 21.5))
            case .sealed:
                stroke.move(to: p(7.5, 10))
                stroke.addCurve(to: p(16.5, 10), control1: p(6.7, -0.6), control2: p(17.3, -0.6))
                stroke.addRoundedRect(in: CGRect(x: 4.8, y: 9.8, width: 14.4, height: 11.1),
                                      cornerSize: CGSize(width: 3.5, height: 3.5))
                foil.addEllipse(in: CGRect(x: 10.5, y: 13, width: 3, height: 3))
                accent.move(to: p(12, 15.4))
                accent.addLine(to: p(12, 17.6))
            case .history:
                stroke.addEllipse(in: CGRect(x: 3.1, y: 3.1, width: 17.8, height: 17.8))
                accent.move(to: p(12, 7))
                accent.addLine(to: p(12, 12))
                accent.addLine(to: p(15.5, 14.1))
            case .book:
                for side: CGFloat in [-1, 1] {
                    stroke.move(to: p(12, 6.5))
                    stroke.addQuadCurve(to: p(12 + side * 9, 5), control: p(12 + side * 4, 3.8))
                    stroke.addLine(to: p(12 + side * 9, 18))
                    stroke.addQuadCurve(to: p(12, 19.5), control: p(12 + side * 4, 16.8))
                }
                accent.move(to: p(12, 6.5))
                accent.addLine(to: p(12, 19.5))
            case .photo:
                stroke.addRoundedRect(in: CGRect(x: 2.2, y: 4.2, width: 19.6, height: 15.6),
                                      cornerSize: CGSize(width: 3.8, height: 3.8))
                foil.addEllipse(in: CGRect(x: 6, y: 7.7, width: 3.6, height: 3.6))
                accent.move(to: p(3, 18))
                accent.addCurve(to: p(21.5, 13.4), control1: p(8.8, 9.5), control2: p(10.2, 23.4))
            case .sound:
                for (i, height) in [3, 7, 16, 10, 20, 9, 4].enumerated() {
                    let x = 3 + CGFloat(i) * 3
                    let bar = CGRect(x: x - 0.92, y: 12 - CGFloat(height) / 2, width: 1.84, height: CGFloat(height))
                    let shape = Path(roundedRect: bar, cornerRadius: 0.92)
                    if i == 4 || i == 5 { foil.addPath(shape) } else { ink.addPath(shape) }
                }
            }
            let white = GraphicsContext.Shading.linearGradient(
                Gradient(colors: [WritingInk.moon, WritingInk.mist]), startPoint: p(8, 6), endPoint: p(16, 22))
            let gilt = GraphicsContext.Shading.linearGradient(
                Gradient(colors: [WritingInk.moon, WritingInk.gold]), startPoint: p(2, 3), endPoint: p(17, 17))
            context.fill(ink, with: white)
            context.fill(foil, with: gilt)
            context.stroke(stroke, with: white, style: StrokeStyle(lineWidth: 1.4, lineCap: .round, lineJoin: .round))
            context.stroke(accent, with: gilt, style: StrokeStyle(lineWidth: 1.45, lineCap: .round, lineJoin: .round))
        }
        .frame(width: 24, height: 24)
    }
}
