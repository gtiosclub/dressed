import SwiftUI

// "For You / Friends" switch from the Discovery mockups. The thumb stretches as it travels, then
// springs into place, squashing against the ends of the track without ever crossing them.
//
// Optionally one segment is also a dropdown: while `menuOption` is selected, tapping it again opens
// `menu`. There is no chevron; bumping `nudgeTrigger` makes the selected thumb dip down and spring back
// twice, hinting that it can be pulled open.
struct DSSegmentedControl<Option: Hashable, MenuContent: View>: View {
    let options: [Option]
    @Binding var selection: Option
    let title: (Option) -> String
    var menuOption: Option?
    /// Changing this value plays the dropdown hint once.
    var nudgeTrigger = 0
    @ViewBuilder var menu: () -> MenuContent

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 0) {
            ForEach(options, id: \.self) { option in
                segment(option)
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
                    .modifier(DropdownNudge(trigger: nudgeTrigger, isEnabled: selection == menuOption && !reduceMotion))
            }
        }
        .padding(4)
        .background {
            Capsule()
                .fill(DSColor.pressed.shadow(DSShadow.pressedInner))
                .overlay(Capsule().stroke(DSColor.pressedBorder, lineWidth: 1))
        }
    }

    @ViewBuilder
    private func segment(_ option: Option) -> some View {
        let isSelected = option == selection
        let label = Text(title(option))
            .font(DSFont.label)
            .foregroundStyle(isSelected ? DSColor.textPrimary : DSColor.textMuted)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .frame(width: 93, height: 34)
            .contentShape(Capsule())
            .modifier(DropdownNudge(trigger: nudgeTrigger, isEnabled: isSelected && option == menuOption && !reduceMotion))

        if isSelected, option == menuOption {
            Menu {
                menu()
            } label: {
                label
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .accessibilityAddTraits(.isSelected)
            .accessibilityHint("Shows filter options")
        } else {
            Button {
                // Eases whatever the selection drives; the thumb has its own spring below.
                withAnimation(.easeOut(duration: 0.2)) { selection = option }
            } label: {
                label
            }
            .buttonStyle(.plain)
            .sensoryFeedback(.selection, trigger: selection)
            .accessibilityAddTraits(isSelected ? .isSelected : [])
        }
    }
}

extension DSSegmentedControl where MenuContent == EmptyView {
    init(options: [Option], selection: Binding<Option>, title: @escaping (Option) -> String) {
        self.init(options: options, selection: selection, title: title, menuOption: nil) { EmptyView() }
    }
}

/// Two small downward tugs that settle back, as if the segment were being pulled open.
private struct DropdownNudge: ViewModifier {
    let trigger: Int
    let isEnabled: Bool

    func body(content: Content) -> some View {
        content.keyframeAnimator(initialValue: CGFloat.zero, trigger: trigger) { view, y in
            view.offset(y: isEnabled ? y : 0)
        } keyframes: { _ in
            KeyframeTrack {
                CubicKeyframe(0, duration: 0.35)
                SpringKeyframe(5, duration: 0.18, spring: .snappy)
                SpringKeyframe(0, duration: 0.3, spring: .bouncy)
                SpringKeyframe(3, duration: 0.16, spring: .snappy)
                SpringKeyframe(0, duration: 0.4, spring: .bouncy)
            }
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

#Preview("Dropdown segment") {
    @Previewable @State var selection = "For You"
    @Previewable @State var nudge = 0
    VStack(spacing: DSSpacing.lg) {
        DSSegmentedControl(options: ["For You", "Friends"], selection: $selection, title: { $0 },
                           menuOption: "For You", nudgeTrigger: nudge) {
            Button("All") {}
            Button("Posts") {}
            Button("Products") {}
        }
        Button("Play hint") { nudge += 1 }
    }
    .padding()
    .background(DSColor.background)
    .onAppear { nudge += 1 }
}
