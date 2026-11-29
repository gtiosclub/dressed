import SwiftUI

// "For You / Friends" switch from the Discovery mockups. The thumb stretches as it travels, then
// springs into place, squashing against the ends of the track without ever crossing them.
struct DSSegmentedControl<Option: Hashable>: View {
    let options: [Option]
    @Binding var selection: Option
    let title: (Option) -> String

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 0) {
            ForEach(options, id: \.self) { option in
                let isSelected = option == selection
                Button {
                    // Eases whatever the selection drives; the thumb has its own spring below.
                    withAnimation(.easeOut(duration: 0.2)) { selection = option }
                } label: {
                    Text(title(option))
                        .font(DSFont.label)
                        .foregroundStyle(isSelected ? DSColor.textPrimary : DSColor.textMuted)
                        .frame(width: 93, height: 34)
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .sensoryFeedback(.selection, trigger: selection)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .background {
            if let index = options.firstIndex(of: selection) {
                DSSegmentThumb(position: CGFloat(index), count: options.count,
                               stretch: reduceMotion ? 0 : 22)
                    .fill(DSColor.raised)
                    .dsShadow(.raised)
                    .animation(reduceMotion ? .easeOut(duration: 0.15) : .spring(response: 0.42, dampingFraction: 0.58),
                               value: index)
            }
        }
        .padding(4)
        .background {
            Capsule()
                .fill(DSColor.pressed.shadow(DSShadow.pressedInner))
                .overlay(Capsule().stroke(DSColor.pressedBorder, lineWidth: 1))
        }
    }
}

// A capsule at a fractional segment position, clipped to the control's own bounds.
private struct DSSegmentThumb: Shape {
    var position: CGFloat
    let count: Int
    /// Extra width halfway between two segments.
    let stretch: CGFloat

    var animatableData: CGFloat {
        get { position }
        set { position = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let width = rect.width / CGFloat(max(count, 1))
        let extra = abs(sin(position * .pi)) * stretch
        let leading = rect.minX + position * width - extra / 2
        // An overshooting spring pushes one edge out of bounds; holding it there squashes the thumb.
        let minX = max(leading, rect.minX)
        let maxX = min(leading + width + extra, rect.maxX)
        return Capsule().path(in: CGRect(x: minX, y: rect.minY, width: max(maxX - minX, rect.height), height: rect.height))
    }
}

#Preview {
    @Previewable @State var selection = "For You"
    DSSegmentedControl(options: ["For You", "Friends"], selection: $selection) { $0 }
        .padding()
        .background(DSColor.background)
}
