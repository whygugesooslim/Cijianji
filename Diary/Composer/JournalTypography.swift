import SwiftUI

enum JournalFace: String, CaseIterable {
    case original, kai, song, light

    static let preference = "journalBodyFont"
    static let defaultFace = Self.kai
    static var current: Self {
        Self(rawValue: UserDefaults.standard.string(forKey: preference) ?? "") ?? defaultFace
    }

    var title: String {
        switch self {
        case .original: "原版"
        case .kai: "手写楷体"
        case .song: "宋体"
        case .light: "细苹方"
        }
    }

    // Each bundled face is registered once, on demand, only in this process.
    private static let kaiName = register("DiaryKai")
    private static let songName = register("DiarySong")

    private static func register(_ file: String) -> String {
        if let url = Bundle.main.url(forResource: file, withExtension: "woff2") {
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        }
        return file + "-Regular"
    }

    @concurrent static func prepare(_ faces: [Self]) async {
        for face in faces where face == .kai || face == .song {
            guard !Task.isCancelled else { return }
            _ = face.font(InkParagraph.body.size)
        }
    }

    func font(_ size: CGFloat) -> UIFont {
        switch self {
        case .original:
            UIFont(name: "STSongti-SC-Regular", size: size)
                ?? UIFont(name: "Georgia", size: size) ?? .systemFont(ofSize: size)
        case .kai: UIFont(name: Self.kaiName, size: size) ?? .systemFont(ofSize: size)
        case .song: UIFont(name: Self.songName, size: size) ?? .systemFont(ofSize: size)
        case .light: UIFont(name: "PingFangSC-Light", size: size) ?? .systemFont(ofSize: size, weight: .light)
        }
    }
}

enum InkTone: String, CaseIterable, Identifiable {
    case ivory = "月白", gold = "淡金", mist = "雾蓝", celadon = "青瓷", apricot = "杏红", silver = "银灰"

    var id: Self { self }

    private static let palette: [Self: UIColor] = [
        .ivory: WritingInk.pair(0x302e2a, 0.93, 0.92, 0.89),
        .gold: WritingInk.pair(0x825620, 0.92, 0.77, 0.55),
        .mist: WritingInk.pair(0x365e80, 0.71, 0.84, 0.94),
        .celadon: WritingInk.pair(0x316653, 0.66, 0.82, 0.76),
        .apricot: WritingInk.pair(0x984d3a, 0.90, 0.67, 0.60),
        .silver: WritingInk.pair(0x646269, 0.67, 0.66, 0.67)
    ]
    var color: UIColor { Self.palette[self]! }

    // Existing RTF, transparent drawings and the print palette share the original inks.
    var storedColor: UIColor {
        color.resolvedColor(with: UITraitCollection(userInterfaceStyle: .dark))
    }
}

enum InkParagraph: String, CaseIterable {
    case body = "正文", subhead = "小标题", title = "标题"

    // Keep the original RTF reference size for backups, syncing and print.
    static let storedBodySize: CGFloat = 15.5

    static func isHeading(_ style: NSParagraphStyle) -> Bool {
        style.firstLineHeadIndent < 1 && style.alignment != .justified
    }

    var size: CGFloat {
        switch self {
        case .body: 16.5
        case .subhead: 19
        case .title: 23
        }
    }
}

enum InkAction {
    case bold, italic, underline, strike, scale(CGFloat), tone(InkTone), paragraph(InkParagraph)
}

@MainActor
struct JournalTypography: Equatable {
    typealias Attributes = [NSAttributedString.Key: Any]

    var paragraph: InkParagraph = .body
    var indented = true
    var size = InkParagraph.body.size
    var bold = false
    var italic = false
    var underlined = false
    var struck = false
    var tone = InkTone.ivory

    init() {}

    init(_ attributes: Attributes) {
        let font = attributes[.font] as? UIFont
        if let font {
            size = min(30, max(12, font.pointSize))
            let traits = font.fontDescriptor.symbolicTraits
            bold = traits.contains(.traitBold) || (attributes[.strokeWidth] as? NSNumber)?.doubleValue ?? 0 < 0
            italic = traits.contains(.traitItalic) || (attributes[.obliqueness] as? NSNumber)?.doubleValue ?? 0 > 0
        }
        if let style = attributes[.paragraphStyle] as? NSParagraphStyle {
            if InkParagraph.isHeading(style) { paragraph = size >= 21 ? .title : .subhead }
            else { indented = style.firstLineHeadIndent >= 1 }
        }
        underlined = (attributes[.underlineStyle] as? NSNumber)?.intValue ?? 0 != 0
        struck = (attributes[.strikethroughStyle] as? NSNumber)?.intValue ?? 0 != 0
        if let color = attributes[.foregroundColor] as? UIColor {
            let source = Self.rgb(color)
            tone = Self.samples.min(by: { a, b in
                let lhs = a.1 - source, rhs = b.1 - source
                return (lhs * lhs).sum() < (rhs * rhs).sum()
            })?.0 ?? .ivory
        }
    }

    // TextKit may return the dynamic colour or either resolved appearance.
    private static let samples = InkTone.allCases.flatMap { tone in
        let light = tone.color.resolvedColor(with: UITraitCollection(userInterfaceStyle: .light))
        return [(tone, rgb(tone.storedColor)), (tone, rgb(light))]
    }

    private static func rgb(_ color: UIColor) -> SIMD3<Double> {
        var red = CGFloat.zero, green = CGFloat.zero, blue = CGFloat.zero
        color.getRed(&red, green: &green, blue: &blue, alpha: nil)
        return SIMD3(Double(red), Double(green), Double(blue))
    }

    private static let numberFace = "Palatino-Roman"

    // The iOS Georgia face has no lining figures. Only replace the numeric runs.
    // A letter typed immediately after a digit can inherit the digit's font.
    static func alignFigures(in storage: NSTextStorage, range: NSRange) {
        storage.enumerateAttributes(in: range, options: .longestEffectiveRangeNotRequired) { attrs, run, _ in
            guard let current = attrs[.font] as? UIFont else { return }
            let inherited = current.familyName == "Palatino"
            let part = storage.mutableString.substring(with: run)
            let changes = part.ranges(of: inherited ? /[^0-9]+/ : /[0-9]+/)
            guard !changes.isEmpty else { return }
            let size = current.pointSize
            let base = inherited ? JournalFace.current.font(size) : UIFont(name: numberFace, size: size) ?? .systemFont(ofSize: size)
            let replacement = Self(attrs).fontAttributes(base)
            for change in changes {
                var span = NSRange(change, in: part)
                span.location += run.location
                for key in [NSAttributedString.Key.strokeWidth, .obliqueness] where attrs[key] != nil && replacement[key] == nil {
                    storage.removeAttribute(key, range: span)
                }
                storage.addAttributes(replacement, range: span)
            }
        }
    }

    static func stamp(_ text: String) -> AttributedString {
        var value = AttributedString(text)
        for digits in text.ranges(of: /[0-9]+/) {
            if let span = Range(digits, in: value) {
                value[span].font = Font.custom(numberFace, size: 11, relativeTo: .caption2)
            }
        }
        return value
    }

    private static func styled(_ base: UIFont, traits: UIFontDescriptor.SymbolicTraits) -> UIFont {
        guard !traits.isEmpty, let descriptor = base.fontDescriptor.withSymbolicTraits(traits) else { return base }
        return UIFont(descriptor: descriptor, size: base.pointSize)
    }

    private var traits: UIFontDescriptor.SymbolicTraits {
        var value: UIFontDescriptor.SymbolicTraits = []
        if bold { value.insert(.traitBold) }
        if italic { value.insert(.traitItalic) }
        return value
    }

    private func fontAttributes(_ base: UIFont) -> Attributes {
        let font = Self.styled(base, traits: traits)
        var result: Attributes = [.font: font]
        if bold && !font.fontDescriptor.symbolicTraits.contains(.traitBold) { result[.strokeWidth] = -2.5 }
        if italic && !font.fontDescriptor.symbolicTraits.contains(.traitItalic) { result[.obliqueness] = 0.21 }
        return result
    }

    static func captionAttributes(bodySize: CGFloat) -> Attributes {
        let size = max(12, bodySize - 2.5)
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        style.minimumLineHeight = size * 1.45
        style.lineBreakStrategy = .pushOut
        return [.font: JournalFace.current.font(size), .paragraphStyle: style,
                .foregroundColor: InkTone.ivory.color.withAlphaComponent(0.70)]
    }

    var attributes: Attributes {
        let style = NSMutableParagraphStyle()
        style.firstLineHeadIndent = paragraph == .body && indented ? 2 * size : 0
        style.alignment = paragraph == .body ? .justified : .natural
        style.minimumLineHeight = size * (paragraph == .body ? 1.90 : 1.56)
        style.paragraphSpacing = 0.68 * InkParagraph.body.size
        style.lineBreakMode = .byWordWrapping
        if paragraph == .body, size > 18 { style.lineBreakStrategy = .pushOut }

        var result = fontAttributes(JournalFace.current.font(size))
        result[.paragraphStyle] = style
        result[.foregroundColor] = tone.color
        if underlined { result[.underlineStyle] = NSUnderlineStyle.single.rawValue }
        if struck { result[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
        return result
    }

    mutating func apply(_ action: InkAction, reference: JournalTypography) {
        switch action {
        case .bold: bold = !reference.bold
        case .italic: italic = !reference.italic
        case .underline: underlined = !reference.underlined
        case .strike: struck = !reference.struck
        case .tone(let tone): self.tone = tone
        case .scale(let increment): size = min(30, max(12, size + increment))
        case .paragraph(let level):
            if level != paragraph { indented = true }
            paragraph = level
            size = level.size
        }
    }

    // The diary owns screen and print scaling. Match the source and target
    // so UIKit reads the stored points even for RTF written on a Mac.
    nonisolated static func richText(_ block: DiaryBlock) -> NSAttributedString? {
        let scale = NSTextScalingType.standard.rawValue
        guard let data = block.rtf,
              let rich = try? NSAttributedString(data: data,
                    options: [.documentType: NSAttributedString.DocumentType.rtf,
                              .sourceTextScaling: scale, .targetTextScaling: scale], documentAttributes: nil),
              rich.string.utf16.elementsEqual(block.text.utf16) else { return nil }
        return rich
    }

    // Enlarging a short note must not make its heading or a hand-enlarged word look smaller.
    static func readingLimit(_ block: DiaryBlock) -> CGFloat {
        guard let rich = richText(block) else { return 24 }
        var limit: CGFloat = 24
        rich.enumerateAttribute(.font, in: NSRange(location: 0, length: rich.length)) { value, _, _ in
            if let size = (value as? UIFont)?.pointSize, size > InkParagraph.storedBodySize {
                limit = min(limit, max(InkParagraph.body.size, size - 1))
            }
        }
        return limit
    }

    static func render(_ block: DiaryBlock, bodySize: CGFloat = InkParagraph.body.size) -> NSAttributedString {
        if block.kind == .photo {
            return NSAttributedString(string: block.text, attributes: captionAttributes(bodySize: bodySize))
        }
        guard let rich = richText(block) else {
            var body = Self()
            body.size = bodySize
            return NSAttributedString(string: block.text, attributes: body.attributes)
        }
        // Retain only the formatting supported by this diary, including after an import.
        let result = NSMutableAttributedString(string: block.text)
        rich.enumerateAttributes(in: NSRange(location: 0, length: rich.length)) { attrs, range, _ in
            var run = Self(attrs)
            if run.paragraph == .body, run.size == InkParagraph.storedBodySize { run.size = bodySize }
            result.setAttributes(run.attributes, range: range)
        }
        return result
    }

    static func encoded(_ rich: NSAttributedString) -> Data? {
        guard rich.length > 0 else { return nil }
        let range = NSRange(location: 0, length: rich.length)
        // Store the writer's emphasis, not this device's choice of reading font.
        let output = NSMutableAttributedString(attributedString: rich)
        rich.enumerateAttributes(in: range) { attrs, span, _ in
            let style = Self(attrs)
            let normal = style.paragraph == .body && style.size == InkParagraph.body.size
            let base = UIFont.systemFont(ofSize: normal ? InkParagraph.storedBodySize : style.size)
            output.addAttribute(.font, value: styled(base, traits: style.traits), range: span)
            if let color = attrs[.foregroundColor] as? UIColor {
                let source = rgb(color)
                if samples.contains(where: { $0.1 == source }) {
                    output.addAttribute(.foregroundColor, value: style.tone.storedColor, range: span)
                }
            }
        }
        output.removeAttribute(.strokeWidth, range: range)
        output.removeAttribute(.obliqueness, range: range)
        return try? output.data(from: range, documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf])
    }

    // A collapsed selection edits the current paragraph. Empty paragraphs remember the typing style.
    static func format(_ action: InkAction, in rich: NSMutableAttributedString,
                       selection: NSRange, style: JournalTypography) -> JournalTypography {
        let text = rich.string as NSString
        var target = selection
        if case .paragraph = action {
            target = text.paragraphRange(for: selection)
        } else if target.length == 0 {
            target = text.paragraphRange(for: selection)
        }
        var next = style
        next.apply(action, reference: style)
        if target.length > 0 {
            rich.beginEditing()
            rich.enumerateAttributes(in: target, options: .longestEffectiveRangeNotRequired) { attrs, range, _ in
                var run = Self(attrs)
                run.apply(action, reference: style)
                rich.setAttributes(run.attributes, range: range)
            }
            rich.endEditing()
        }
        return next
    }
}

private struct InkButton: View {
    let name: String
    let symbol: String
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 16, weight: .medium))
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(name)
        .accessibilityIdentifier("format." + symbol)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .foregroundStyle(selected ? Color(uiColor: InkTone.gold.color) : Color.primary.opacity(0.72))
    }
}

struct InkColorPicker: View {
    let selected: InkTone?
    var drawing = false
    let change: (InkTone) -> Void

    var body: some View {
        HStack(spacing: 0) {
            ForEach(InkTone.allCases) { tone in
                Button { change(tone) } label: {
                    Circle()
                        .fill(Color(uiColor: drawing ? tone.storedColor : tone.color))
                        .colorMultiply(drawing ? WritingInk.strokes : .white)
                        .frame(width: 18, height: 18)
                        .padding(4)
                        .overlay(Circle().stroke(.primary.opacity(tone == selected ? 0.62 : 0)))
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel(tone.rawValue)
                .accessibilityIdentifier("ink." + String(describing: tone))
                .accessibilityAddTraits(tone == selected ? .isSelected : [])
            }
        }
    }
}

struct InkPalette: View {
    let style: JournalTypography
    let change: (InkAction) -> Void

    var body: some View {
        VStack(spacing: 3) {
            HStack(spacing: 0) {
                ForEach(InkParagraph.allCases, id: \.self) { level in
                    let active = style.paragraph == level
                    Button { change(.paragraph(level)) } label: {
                        Text(level.rawValue)
                            .font(.system(size: 14, design: .serif))
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .accessibilityAddTraits(active ? .isSelected : [])
                    .foregroundStyle(active ? Color(uiColor: InkTone.gold.color) : Color.primary.opacity(0.72))
                }
            }
            HStack(spacing: 0) {
                InkButton(name: "加粗", symbol: "bold", selected: style.bold) { change(.bold) }
                InkButton(name: "斜体", symbol: "italic", selected: style.italic) { change(.italic) }
                InkButton(name: "下划线", symbol: "underline", selected: style.underlined) { change(.underline) }
                InkButton(name: "删除线", symbol: "strikethrough", selected: style.struck) { change(.strike) }
                InkButton(name: "减小字号", symbol: "textformat.size.smaller", selected: false) { change(.scale(-1.5)) }
                InkButton(name: "增大字号", symbol: "textformat.size.larger", selected: false) { change(.scale(1.5)) }
            }
            InkColorPicker(selected: style.tone) { change(.tone($0)) }
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
    }
}
