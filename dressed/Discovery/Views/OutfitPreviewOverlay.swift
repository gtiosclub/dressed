import SwiftUI

/// A post card on its own, centred over a dimmed screen. Tapping outside the card or swiping it down
/// closes it. Present it in a clear full-screen cover.
struct OutfitPreviewOverlay<Card: View>: View {
    let onClose: () -> Void
    @ViewBuilder let card: () -> Card

    @State private var isShown = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            DSColor.scrim
                .ignoresSafeArea()
                .opacity(isShown ? 1 : 0)

            if isShown {
                GeometryReader { container in
                    ScrollView {
                        card()
                            .padding(.horizontal, DSSpacing.lg)
                            .padding(.vertical, DSSpacing.sm)
                            .frame(maxWidth: .infinity, minHeight: container.size.height)
                            .background {
                                Color.clear
                                    .contentShape(Rectangle())
                                    .onTapGesture(perform: close)
                                    .accessibilityElement()
                                    .accessibilityLabel("Close preview")
                                    .accessibilityAddTraits(.isButton)
                                    .accessibilityAction(.default, close)
                                    .accessibilityIdentifier("discovery.preview.close")
                            }
                    }
                    .scrollBounceBehavior(.always)
                    // Pulling past the top closes it.
                    .onScrollGeometryChange(for: Bool.self) { geometry in
                        geometry.contentOffset.y + geometry.contentInsets.top < -80
                    } action: { _, pulled in
                        if pulled { close() }
                    }
                }
                .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            }
        }
        .onAppear {
            withAnimation(.spring(response: 0.38, dampingFraction: 0.9)) { isShown = true }
        }
        .accessibilityAction(.escape, close)
    }

    private func close() {
        guard isShown else { return }
        withAnimation(.easeIn(duration: 0.2)) {
            isShown = false
        } completion: {
            onClose()
        }
    }
}

#Preview {
    OutfitPreviewOverlay(onClose: {}) {
        DSPostCard(handle: "@janedoe123", date: "11.21.26", caption: "Lorem Ipsum", commentCount: 0, likeCount: 1) {
            Image("OutfitPostPlaceholder").resizable().scaledToFill()
        }
    }
}
