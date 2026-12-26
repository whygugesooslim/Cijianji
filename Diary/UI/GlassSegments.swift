import SwiftUI

/// The selection travels beneath the type. Only its horizontal offset can animate.
struct GlassSegments<Value: Hashable>: View {
    let name: String
    let options: [Value]
    let selected: Value
    var underline = false
    let title: (Value) -> String
    let select: (Value) -> Void

    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.layoutDirection) private var direction
    @GestureState private var sliding: CGFloat?

    private var dark: Bool { scheme == .dark }
    private var glide: Animation? {
        reduced || sliding != nil ? nil : .timingCurve(0.32, 0, 0.22, 1, duration: 0.32)
    }

    var body: some View {
        let index = options.firstIndex(of: selected) ?? 0
        let position = sliding ?? CGFloat(index)
        let highlighted = options[Int(position.rounded())]
        GeometryReader { box in
            let width = box.size.width / CGFloat(options.count)
            HStack(spacing: 0) {
                ForEach(options, id: \.self) { option in
                    Button { select(option) } label: {
                        Text(title(option))
                            .font(underline ? .body : .subheadline.weight(.medium))
                            .lineLimit(1).minimumScaleFactor(0.78)
                            .foregroundStyle(highlighted == option ? WritingInk.gold : WritingInk.moon
                                .opacity(contrast == .increased ? 1 : 0.72))
                            .frame(width: width, height: box.size.height)
                            .contentShape(Rectangle())
                    }
                    .accessibilityAddTraits(selected == option ? .isSelected : [])
                }
            }
            .buttonStyle(SegmentPress())
            .background(alignment: .leading) {
                Group {
                    if underline {
                        Capsule().fill(WritingInk.gold.opacity(0.76))
                            .frame(width: min(18, width * 0.40), height: 1.5)
                            .frame(width: width, height: 32, alignment: .bottom)
                    } else {
                        Color.clear
                            .frame(width: width, height: 30)
                            .modifier(WritingGlass(shape: Capsule()))
                    }
                }
                .offset(x: position * width)
                .allowsHitTesting(false)
            }
            // A horizontal drag must cancel the button where the finger went down.
            .highPriorityGesture(slide(width: width))
        }
        .animation(glide, value: position)
        .padding(.horizontal, 3)
        .frame(height: 44)
        .background {
            if !underline {
                Capsule().fill(WritingInk.mist.opacity(dark ? 0.13 : 0.105))
                    .frame(height: 36)
            }
        }
        // The drawer can change height in the very same tap. Move the track,
        // labels and glass as one before applying the local horizontal offset.
        .geometryGroup()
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

struct SearchRule: View {
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let ink = WritingInk.moon.opacity(contrast == .increased ? 0.42 : 0.17)
        LinearGradient(stops: [
            .init(color: .clear, location: 0), .init(color: ink, location: 0.07),
            .init(color: ink, location: 0.93), .init(color: .clear, location: 1)
        ], startPoint: .leading, endPoint: .trailing)
        .frame(height: 0.8)
        .allowsHitTesting(false)
    }
}

private struct SegmentPress: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.82 : 1)
    }
}
