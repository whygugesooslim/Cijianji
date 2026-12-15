import SwiftUI

/// The glass travels beneath the type. Only its horizontal offset can animate.
struct GlassSegments<Value: Hashable>: View {
    let name: String
    let options: [Value]
    let selected: Value
    let title: (Value) -> String
    let select: (Value) -> Void

    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.layoutDirection) private var direction
    @GestureState private var sliding: CGFloat?

    private var dark: Bool { scheme == .dark }

    var body: some View {
        GeometryReader { box in
            let width = box.size.width / CGFloat(options.count)
            let index = options.firstIndex(of: selected) ?? 0
            let position = sliding ?? CGFloat(index)
            let highlighted = options[Int(position.rounded())]
            HStack(spacing: 0) {
                ForEach(options, id: \.self) { option in
                    Button { select(option) } label: {
                        Text(title(option))
                            .font(.subheadline.weight(.medium))
                            .lineLimit(1).minimumScaleFactor(0.78)
                            .foregroundStyle(highlighted == option ? WritingInk.gold : WritingInk.moon
                                .opacity(contrast == .increased ? 1 : 0.72))
                            .animation(reduced ? nil : .easeInOut(duration: 0.16), value: highlighted)
                            .frame(width: width, height: box.size.height)
                            .contentShape(Rectangle())
                    }
                    .accessibilityAddTraits(selected == option ? .isSelected : [])
                }
            }
            .buttonStyle(SegmentPress())
            .background(alignment: .leading) {
                Color.clear
                    .frame(width: width, height: 30)
                    .modifier(WritingGlass(shape: Capsule()))
                    .offset(x: position * width)
                    .animation(reduced || sliding != nil ? nil :
                        .timingCurve(0.25, 0.05, 0.22, 1, duration: 0.24), value: position)
                    .allowsHitTesting(false)
            }
            // A horizontal drag must cancel the button where the finger went down.
            .highPriorityGesture(slide(width: width))
        }
        .padding(.horizontal, 3)
        .frame(height: 44)
        .background {
            Capsule().fill(WritingInk.mist.opacity(dark ? 0.13 : 0.105))
                .frame(height: 36)
        }
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(name)
    }

    // Preview a drag locally. Moving past another password mode or export
    // range must not clear its fields until the user actually picks it.
    private func slide(width: CGFloat) -> some Gesture {
        func position(_ drag: DragGesture.Value) -> CGFloat? {
            guard width > 0, abs(drag.translation.width) > abs(drag.translation.height),
                  (-12...56).contains(drag.location.y) else { return nil }
            let last = CGFloat(options.count - 1)
            let center = min(last, max(0, drag.location.x / width - 0.5))
            return direction == .rightToLeft ? last - center : center
        }
        return DragGesture(minimumDistance: 12)
            .updating($sliding) { value, state, _ in state = position(value) }
            .onEnded { value in
                guard let end = position(value) else { return }
                let option = options[Int(end.rounded())]
                if option != selected { select(option) }
            }
    }
}

private struct SegmentPress: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.82 : 1)
    }
}
