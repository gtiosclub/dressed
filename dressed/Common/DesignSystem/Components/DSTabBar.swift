import SwiftUI

// User-directed floating, icon-only glass navigation. Swipe across the bar to select
// on release. Keep the system TabView bar hidden; labels remain available to VoiceOver.
struct DSTabBar<Tag: Hashable>: View {
    struct Item {
        let tag: Tag
        let title: String
        let icon: String // asset name, tinted by selection
        var accessibilityIdentifier: String?
        var avatarPath: String? = nil
        var avatarName: String? = nil
    }

    let items: [Item]
    @Binding var selection: Tag

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.layoutDirection) private var layoutDirection
    @GestureState private var hoveredTag: Tag?
    @Namespace private var selectionAnimation

    private var activeTag: Tag { hoveredTag ?? selection }

    var body: some View {
        GeometryReader { geometry in
            HStack(spacing: 0) {
                ForEach(items, id: \.tag) { item in
                    let isSelected = item.tag == activeTag
                    Button {
                        selection = item.tag
                    } label: {
                        Group {
                            if let avatarName = item.avatarName {
                                ProfilePhotoView(path: item.avatarPath, name: avatarName, size: 28)
                                    .overlay {
                                        Circle().strokeBorder(isSelected ? DSColor.brand : .clear, lineWidth: 2)
                                    }
                            } else {
                                Image(item.icon).resizable().frame(width: 26, height: 26)
                            }
                        }
                        .accessibilityHidden(true)
                        .foregroundStyle(isSelected ? DSColor.textPrimary : DSColor.iconMuted)
                        .frame(maxWidth: .infinity, minHeight: 48)
                        .background {
                            if isSelected {
                                Capsule()
                                    .fill(DSColor.secondaryFill.opacity(0.65))
                                    .matchedGeometryEffect(id: "selection", in: selectionAnimation)
                            }
                        }
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(item.title)
                    .accessibilityAddTraits(item.tag == selection ? [.isSelected, .isButton] : .isButton)
                    .accessibilityIdentifier(item.accessibilityIdentifier ?? item.title)
                }
            }
            .padding(DSSpacing.xs)
            .contentShape(Capsule())
            .highPriorityGesture(
                DragGesture(minimumDistance: 12)
                    .updating($hoveredTag) { value, state, _ in
                        guard abs(value.translation.width) > abs(value.translation.height) else { return }
                        state = tab(at: value.location.x, width: geometry.size.width)
                    }
                    .onEnded { value in
                        guard abs(value.translation.width) > abs(value.translation.height),
                              abs(value.translation.height) < 48,
                              let tag = tab(at: value.location.x, width: geometry.size.width) else { return }
                        // Commit on release so scrubbing past Camera does not open it.
                        selection = tag
                    }
            )
        }
        .frame(height: 56)
        .modifier(TabBarGlass(reduceTransparency: reduceTransparency))
        .animation(reduceMotion ? nil : .smooth(duration: 0.22), value: activeTag)
        .sensoryFeedback(.selection, trigger: selection)
        .padding(.horizontal, DSSpacing.lg)
        .padding(.vertical, DSSpacing.sm)
    }

    private func tab(at x: CGFloat, width: CGFloat) -> Tag? {
        guard !items.isEmpty, width > 2 * DSSpacing.xs else { return nil }
        let fraction = (x - DSSpacing.xs) / (width - 2 * DSSpacing.xs)
        let index = min(items.count - 1, max(0, Int(fraction * CGFloat(items.count))))
        return items[layoutDirection == .rightToLeft ? items.count - 1 - index : index].tag
    }
}

private struct TabBarGlass: ViewModifier {
    let reduceTransparency: Bool

    @ViewBuilder func body(content: Content) -> some View {
        if reduceTransparency {
            content.background(DSColor.background, in: Capsule()).dsShadow(.card)
        } else if #available(iOS 26.0, *) {
            content.glassEffect(.regular.interactive(), in: Capsule())
        } else {
            content
                .background(.ultraThinMaterial, in: Capsule())
                .overlay { Capsule().strokeBorder(DSColor.glass, lineWidth: 1).allowsHitTesting(false) }
                .dsShadow(.card)
        }
    }

}

#Preview {
    @Previewable @State var selection = 0
    VStack(spacing: 0) {
        DSColor.tile
        DSTabBar(
            items: [
                .init(tag: 0, title: "Closet", icon: "TablerHanger2"),
                .init(tag: 1, title: "Discovery", icon: "TablerCompass"),
                .init(tag: 2, title: "Avatar", icon: "TablerUser"),
                .init(tag: 3, title: "Camera", icon: "TablerCamera"),
                .init(tag: 4, title: "Profile", icon: "TablerUser", avatarName: "Neal")
            ],
            selection: $selection
        )
    }
}
