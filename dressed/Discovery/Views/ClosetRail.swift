import SwiftUI

/// Horizontal deck of cards that swipes like pushing clothes along a closet rail: the front card
/// swings off on its hanger and ripples like fabric while the cards stacked behind move forward.
/// Reduce Motion keeps the stack and drops the swing and ripple.
/// Cards are drawn through a shader, so they cannot contain UIKit-backed views such as `Menu` or `ProgressView`.
struct ClosetRail<Item: Identifiable, Card: View>: View where Item.ID: Hashable {
    let items: [Item]
    @Binding var currentID: Item.ID?
    /// Width of the rail, used to size one card with a screen margin on each side.
    let width: CGFloat
    let height: CGFloat
    @ViewBuilder let card: (Item, _ isFront: Bool) -> Card

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var cardWidth: CGFloat { max(0, width - 2 * DSSpacing.lg) }
    private var frontID: Item.ID? { currentID ?? items.first?.id }

    var body: some View {
        ScrollView(.horizontal) {
            LazyHStack(spacing: DSSpacing.sm) {
                ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                    card(item, item.id == frontID)
                        .frame(width: cardWidth, height: height)
                        .visualEffect { [reduceMotion, stride = cardWidth + DSSpacing.sm] content, proxy in
                            let minX = proxy.frame(in: .scrollView(axis: .horizontal)).minX
                            // 0 for the front card, positive behind it, negative once swiped away.
                            let position = minX / max(stride, 1)
                            let pose = ClosetRailPose(position: position, stride: stride, reduceMotion: reduceMotion)
                            return content
                                .distortionEffect(
                                    ShaderLibrary.drape(
                                        .float2(proxy.size),
                                        .float(pose.ripple),
                                        .float(position * 7)
                                    ),
                                    maxSampleOffset: CGSize(width: 40, height: 16),
                                    isEnabled: pose.ripple > 0.001
                                )
                                .scaleEffect(pose.scale, anchor: .trailing)
                                .rotation3DEffect(.degrees(pose.turn), axis: (x: 0, y: 1, z: 0), perspective: 0.6)
                                .rotationEffect(.degrees(pose.swing), anchor: .top)
                                .offset(x: pose.offset)
                                .opacity(pose.opacity)
                        }
                        // Stacking puts later cards first in the accessibility tree; read front to back.
                        .accessibilitySortPriority(Double(-index))
                        // Earlier posts hang in front of later ones.
                        .zIndex(Double(-index))
                }
            }
            .scrollTargetLayout()
        }
        .contentMargins(.horizontal, DSSpacing.lg, for: .scrollContent)
        .scrollTargetBehavior(.viewAligned(limitBehavior: .alwaysByOne))
        .scrollPosition(id: $currentID)
        .scrollIndicators(.hidden)
        .scrollClipDisabled()
        .frame(height: height)
        .sensoryFeedback(.selection, trigger: currentID)
    }
}

/// Where one card sits for its distance from the front of the rail.
private struct ClosetRailPose {
    var offset: CGFloat = 0
    var scale: CGFloat = 1
    var turn: Double = 0
    var swing: Double = 0
    var opacity: Double = 1
    var ripple: CGFloat = 0

    /// How far each stacked card peeks past the one in front of it.
    private static let peek: CGFloat = 9

    nonisolated init(position: CGFloat, stride: CGFloat, reduceMotion: Bool) {
        if position > 0 {
            // Cancel the scroll offset so waiting cards stay stacked behind the front one.
            offset = position * (Self.peek - stride)
            scale = 1 - min(position, 3) * 0.05
            opacity = Double(max(0, min(1, 3 - position)))
        }
        guard !reduceMotion else { return }
        // Peaks halfway between two resting places.
        let motion = abs(sin(position * .pi))
        if position < 0 {
            let leaving = Double(min(-position, 1))
            turn = leaving * 38
            swing = leaving * 5
            ripple = motion
        } else {
            swing = -Double(motion) * 1.5
            ripple = position < 1 ? motion * 0.35 : 0
        }
    }
}
