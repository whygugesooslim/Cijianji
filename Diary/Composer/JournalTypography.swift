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

extension InkTone: Identifiable {
    var id: Self { self }
    var label: String {
        switch self {
        case .ivory: "月白"
        case .gold: "淡金"
        case .mist: "雾蓝"
        case .celadon: "青瓷"
        case .apricot: "杏红"
        case .silver: "银灰"
        }
    }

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

extension InkParagraph {
    var label: String {
        switch self {
        case .body: "正文"
        case .subhead: "小标题"
        case .title: "标题"
        }
    }

    // The old RTF body size is also the reference unit for print.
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

extension TextRun {
    // Only the default body size follows the page's reading or print scale.
    var authoredSize: CGFloat? {
        if let size { return size }
        guard let paragraph, paragraph != .body else { return nil }
        return paragraph.size
    }
}

enum InkAction {
    case bold, italic, underline, strike, scale(CGFloat), tone(InkTone), paragraph(InkParagraph)
}

@MainActor
struct JournalTypography: Hashable {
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

    // Only the live attributed text carries this value. Font substitutions,
    // resolved colours and TextKit decorations are not edits to the diary.
    private static let styleKey = NSAttributedString.Key("DiaryStyle")
    private static let headingKey = NSAttributedString.Key("DiaryHeading")

    init(_ attributes: Attributes) {
        if let style = attributes[Self.styleKey] as? Self {
            self = style
            return
        }
        // Untagged pasted text and old RTF have only presentation attributes.
        let font = attributes[.font] as? UIFont
        if let font {
            size = min(30, max(12, font.pointSize))
            let traits = font.fontDescriptor.symbolicTraits
            bold = traits.contains(.traitBold) || (attributes[.strokeWidth] as? NSNumber)?.doubleValue ?? 0 < 0
            italic = traits.contains(.traitItalic) || (attributes[.obliqueness] as? NSNumber)?.doubleValue ?? 0 > 0
        }
        if let style = attributes[.paragraphStyle] as? NSParagraphStyle {
            if InkParagraph.isHeading(style) {
                let role = (attributes[Self.headingKey] as? String).flatMap(InkParagraph.init(rawValue:))
                paragraph = role ?? (size >= 21 ? .title : .subhead)
            }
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

    // All body faces share lining figures. A letter typed immediately after
    // a digit can inherit its font. Keep the authored style in either case.
    static func alignFigures(in storage: NSTextStorage, range: NSRange) {
        storage.enumerateAttributes(in: range, options: .longestEffectiveRangeNotRequired) { attrs, run, _ in
            guard let current = attrs[.font] as? UIFont else { return }
            let inherited = current.familyName == "Palatino"
            if run.length == 1 {
                let digit = (48...57).contains(storage.mutableString.character(at: run.location))
                if digit == inherited { return }
            }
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
        if paragraph != .body { result[Self.headingKey] = paragraph.rawValue }
        if underlined { result[.underlineStyle] = NSUnderlineStyle.single.rawValue }
        if struck { result[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
        return result
    }

    var writingAttributes: Attributes {
        var result = attributes
        result[Self.styleKey] = self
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
    nonisolated static func legacyText(_ block: DiaryBlock) -> NSAttributedString? {
        let scale = NSTextScalingType.standard.rawValue
        // Same import budget as the portable reader. Keep oversized originals intact.
        guard block.styles == nil, let data = block.legacyRTF, data.count <= 4 * 1024 * 1024,
              let rich = try? NSAttributedString(data: data,
                    options: [.documentType: NSAttributedString.DocumentType.rtf,
                              .sourceTextScaling: scale, .targetTextScaling: scale], documentAttributes: nil),
              rich.string.utf16.elementsEqual(block.text.utf16) else { return nil }
        return rich
    }

    // Enlarging a short note must not make its heading or a hand-enlarged word look smaller.
    static func readingLimit(_ block: DiaryBlock) -> CGFloat {
        var limit: CGFloat = 24
        func include(_ size: CGFloat?) {
            guard let size, size > InkParagraph.storedBodySize else { return }
            limit = min(limit, max(InkParagraph.body.size, size - 1))
        }
        if let runs = block.validStyles {
            for run in runs { include(run.authoredSize) }
        } else if let rich = legacyText(block) {
            rich.enumerateAttribute(.font, in: NSRange(location: 0, length: rich.length)) { value, _, _ in
                include((value as? UIFont)?.pointSize)
            }
        }
        return limit
    }

    static func render(_ block: DiaryBlock, bodySize: CGFloat = InkParagraph.body.size) -> NSAttributedString {
        if block.supportsCaption {
            return NSAttributedString(string: block.text, attributes: captionAttributes(bodySize: bodySize))
        }
        var body = Self()
        body.size = bodySize
        guard block.hasFormatting else { return NSAttributedString(string: block.text, attributes: body.writingAttributes) }
        let result = NSMutableAttributedString(string: block.text, attributes: body.writingAttributes)
        if let runs = block.validStyles {
            for run in runs {
                var style = body
                style.paragraph = run.paragraph ?? .body
                style.indented = run.flush != true
                style.size = run.authoredSize ?? bodySize
                style.tone = run.tone ?? .ivory
                style.bold = run.bold == true
                style.italic = run.italic == true
                style.underlined = run.underline == true
                style.struck = run.strike == true
                result.setAttributes(style.writingAttributes, range: NSRange(location: run.start, length: run.length))
            }
        } else if let rich = legacyText(block) {
            rich.enumerateAttributes(in: NSRange(location: 0, length: rich.length)) { attrs, range, _ in
                var run = Self(attrs)
                if run.paragraph == .body, run.size == InkParagraph.storedBodySize { run.size = bodySize }
                result.setAttributes(run.writingAttributes, range: range)
            }
        }
        return result
    }

    // Ask for the longest range of just the authored value. Only unmarked
    // portions (e.g. an external paste) require inspecting individual fonts.
    static func enumerateStyles(in text: NSAttributedString, range: NSRange,
                                _ visit: (Self, NSRange) -> Void) {
        text.enumerateAttribute(styleKey, in: range) { value, span, _ in
            if let style = value as? Self {
                visit(style, span)
            } else {
                text.enumerateAttributes(in: span, options: .longestEffectiveRangeNotRequired) { attrs, run, _ in
                    visit(Self(attrs), run)
                }
            }
        }
    }

    static func needsStyles(in text: NSAttributedString, range: NSRange) -> Bool {
        var needed = false
        text.enumerateAttribute(styleKey, in: range, options: .longestEffectiveRangeNotRequired) { value, _, stop in
            if value as? Self != Self() { needed = true; stop.pointee = true }
        }
        return needed
    }

    static func removeIndent(in text: NSTextStorage, range: NSRange, typing: inout Attributes,
                             paragraph: NSParagraphStyle) {
        var first = Self(typing)
        first.indented = false
        typing[styleKey] = first
        typing[.paragraphStyle] = paragraph
        guard range.length > 0 else { return }
        text.beginEditing()
        enumerateStyles(in: text, range: range) { style, span in
            var updated = style
            updated.indented = false
            text.addAttribute(styleKey, value: updated, range: span)
        }
        text.addAttribute(.paragraphStyle, value: paragraph, range: range)
        text.endEditing()
    }

    static func styles(_ rich: NSAttributedString) -> [TextRun]? {
        guard rich.length > 0 else { return nil }
        var runs = [TextRun]()
        var prior: Self?
        let range = NSRange(location: 0, length: rich.length)
        enumerateStyles(in: rich, range: range) { style, span in
            guard style != Self() else { prior = nil; return }
            if style == prior {
                runs[runs.count - 1].length += span.length
                return
            }
            prior = style
            runs.append(TextRun(start: span.location, length: span.length,
                                paragraph: style.paragraph == .body ? nil : style.paragraph,
                                size: style.size == style.paragraph.size ? nil : style.size,
                                tone: style.tone == .ivory ? nil : style.tone,
                                bold: style.bold ? true : nil, italic: style.italic ? true : nil,
                                underline: style.underlined ? true : nil, strike: style.struck ? true : nil,
                                flush: style.indented ? nil : true))
        }
        return runs.isEmpty ? nil : runs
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
            enumerateStyles(in: rich, range: target) { original, range in
                var run = original
                run.apply(action, reference: style)
                rich.setAttributes(run.writingAttributes, range: range)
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
                .accessibilityLabel(tone.label)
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
            GlassSegments(name: "段落样式", options: InkParagraph.allCases, selected: style.paragraph,
                          title: \.label) { change(.paragraph($0)) }
                .fontDesign(.serif)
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
