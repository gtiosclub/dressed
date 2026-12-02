import SwiftUI

// Friends feed card (`922:1100`): handle and date, outfit photo, shop button, caption, comment and like counts.
// Presentational only; the parent owns liking, comments and the shop sheet.
struct DSPostCard<Photo: View>: View {
    let handle: String
    let date: String
    let caption: String
    let commentCount: Int
    var commentCountText: String? = nil
    let likeCount: Int
    var isLiked = false
    var isLikeEnabled = true
    /// Overrides the default "N likes" label, e.g. "Like outfit" / "Unlike outfit".
    var likeLabel: String?
    var shopID: String? = nil
    var commentID: String?
    var likeID: String?
    var errorMessage: String? = nil
    var onShop: () -> Void = {}
    var onComment: () -> Void = {}
    var onLike: () -> Void = {}
    var onRetryLike: (() -> Void)? = nil
    var onAuthorTap: (() -> Void)? = nil
    var isOwnPost = false
    /// False for cards waiting behind the front one, which are drawn without a shadow.
    var isFront = true
    /// Width over height of the photo box; nil lets the photo fill the height the parent proposes.
    var photoAspectRatio: CGFloat? = Self.defaultPhotoAspectRatio
    /// Insets the photo inside the card with rounded corners that echo the card's, instead of running
    /// it edge to edge.
    var isPhotoInset = false
    /// Outfit Preview: the photo sizes itself (its own proportions, uncropped) instead of filling a box.
    var photoSizesItself = false
    var onDelete: (() -> Void)? = nil
    var onReport: (() -> Void)? = nil
    var onBlockAuthor: (() -> Void)? = nil
    var isFollowingAuthor = false
    var followsYou = false
    var isFollowPending = false
    var showInlineFollow = false
    var onToggleFollow: (() -> Void)? = nil
    @ViewBuilder let photo: () -> Photo

    static var defaultPhotoAspectRatio: CGFloat { 361 / 475 }

    @State private var isCaptionExpanded = false
    @State private var isShowingOptions = false

    private var commentDisplayText: String {
        commentCountText ?? "\(commentCount)"
    }

    private var hasMenuActions: Bool {
        (isOwnPost && onDelete != nil) || (!isOwnPost && (onToggleFollow != nil || onReport != nil || onBlockAuthor != nil))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: DSSpacing.xs) {
                if let onAuthorTap {
                    Button(action: onAuthorTap) {
                        Text(handle)
                            .font(DSFont.bodyEmphasis)
                            .foregroundStyle(DSColor.textPrimary)
                    }
                    .buttonStyle(.plain)
                    .frame(minHeight: 44)
                    .accessibilityLabel("View \(handle) profile")
                } else {
                    Text(handle)
                        .font(DSFont.bodyEmphasis)
                        .foregroundStyle(DSColor.textPrimary)
                }

                Text("· \(Text(date).foregroundStyle(DSColor.textMuted))")
                    .font(DSFont.bodyEmphasis)
                    .foregroundStyle(DSColor.textPrimary)
                    .lineLimit(1)

                Spacer(minLength: 0)

                if showInlineFollow, !isOwnPost, let onToggleFollow {
                    CompactFollowButton(
                        isFollowing: isFollowingAuthor,
                        followsYou: followsYou,
                        isPending: isFollowPending,
                        action: onToggleFollow
                    )
                    .accessibilityIdentifier("postCard.followButton")
                }

                if hasMenuActions {
                    // A plain button and dialog: the Friends rail's shader cannot draw a `Menu`.
                    Button { isShowingOptions = true } label: {
                        DSIcon("TablerDots", size: 24)
                            .foregroundStyle(DSColor.iconMuted)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Post options")
                    .confirmationDialog("Post options", isPresented: $isShowingOptions) {
                        if isOwnPost {
                            if let onDelete {
                                Button("Delete Post", role: .destructive, action: onDelete)
                            }
                        } else {
                            if let onToggleFollow {
                                Button(
                                    isFollowingAuthor ? "Unfollow \(handle)" : "Follow \(handle)",
                                    action: onToggleFollow
                                )
                            }
                            if let onReport {
                                Button("Report Post", action: onReport)
                            }
                            if let onBlockAuthor {
                                Button("Block User", role: .destructive, action: onBlockAuthor)
                            }
                        }
                    }
                }
            }
            .padding(.leading, DSSpacing.lg)
            .padding(.trailing, hasMenuActions ? DSSpacing.xs : DSSpacing.lg)
            .frame(height: 56)

            photoBox
                .overlay(alignment: .bottomTrailing) {
                    Button(action: onShop) {
                        Image("TablerShoppingBagQuestion").resizable().frame(width: 24, height: 24)
                    }
                    .buttonStyle(.ds(.glass))
                    .accessibilityLabel("Shop this look")
                    .optionalAccessibilityIdentifier(shopID)
                    .padding(11)
                }
                .padding(.horizontal, isPhotoInset ? DSSpacing.sm : 0)

            HStack(alignment: isCaptionExpanded ? .top : .center, spacing: DSSpacing.lg) {
                Text(caption)
                    .lineLimit(isCaptionExpanded ? nil : 1)
                    .fixedSize(horizontal: false, vertical: isCaptionExpanded)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        guard !caption.isEmpty else { return }
                        withAnimation(.easeInOut(duration: 0.2)) {
                            isCaptionExpanded.toggle()
                        }
                    }
                Button(action: onComment) {
                    count(icon: "TablerMessageCircle", text: commentDisplayText)
                }
                .accessibilityLabel("\(commentDisplayText) comments")
                .optionalAccessibilityIdentifier(commentID)
                Button(action: onLike) {
                    count(icon: isLiked ? "TablerHeartFilled" : "TablerHeart", text: "\(likeCount)")
                }
                .disabled(!isLikeEnabled)
                .accessibilityLabel(likeLabel ?? "\(likeCount) likes")
                .accessibilityValue(likeLabel == nil ? "" : "\(likeCount) likes")
                .accessibilityAddTraits(isLiked ? .isSelected : [])
                .optionalAccessibilityIdentifier(likeID)
            }
            .buttonStyle(.plain)
            .font(DSFont.bodyEmphasis)
            .foregroundStyle(DSColor.textPrimary)
            .padding(.leading, DSSpacing.lg)
            .padding(.trailing, DSSpacing.md)
            .padding(.vertical, isCaptionExpanded ? DSSpacing.sm : 0)
            .frame(minHeight: 56)

            if let errorMessage {
                HStack(spacing: DSSpacing.sm) {
                    Text(errorMessage)
                        .font(DSFont.search)
                        .foregroundStyle(DSColor.destructive)
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if let onRetryLike {
                        Button("Try Again", action: onRetryLike)
                            .buttonStyle(.ds(.text))
                    }
                }
                .padding(.horizontal, DSSpacing.md)
                .padding(.bottom, DSSpacing.sm)
            }
        }
        .background {
            RoundedRectangle(cornerRadius: DSRadius.lg, style: .continuous)
                .fill(DSColor.background)
                .dsShadow(isFront ? .postCard : .none)
        }
    }

    @ViewBuilder private var photoBox: some View {
        let shape = RoundedRectangle(cornerRadius: isPhotoInset ? DSRadius.md : DSRadius.xs, style: .continuous)
        if photoSizesItself {
            photo()
                .frame(maxWidth: .infinity)
                .clipShape(shape)
        } else {
            // Overlay keeps a scaledToFill photo from widening the card.
            Color.clear
                .optionalAspectRatio(photoAspectRatio)
                .overlay { photo() }
                .clipShape(shape)
        }
    }

    private func count(icon: String, text: String) -> some View {
        HStack(spacing: DSSpacing.xs) {
            Image(icon).resizable().frame(width: 22, height: 22)
            Text(text).monospacedDigit()
        }
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }
}

private extension View {
    @ViewBuilder
    func optionalAspectRatio(_ ratio: CGFloat?) -> some View {
        if let ratio {
            aspectRatio(ratio, contentMode: .fit)
        } else {
            self
        }
    }

    @ViewBuilder
    func optionalAccessibilityIdentifier(_ id: String?) -> some View {
        if let id {
            accessibilityIdentifier(id)
        } else {
            self
        }
    }
}

#Preview {
    @Previewable @State var liked = false
    VStack(spacing: DSSpacing.lg) {
        DSPostCard(
            handle: "@janedoe123",
            date: "11.21.26",
            caption: "Lorem Ipsum sit amet",
            commentCount: 2,
            likeCount: liked ? 22 : 21,
            isLiked: liked,
            onLike: { liked.toggle() }
        ) {
            Image("OutfitPostPlaceholder").resizable().scaledToFill()
        }
        DSPageIndicator(count: 7, current: 0)
    }
    .padding(DSSpacing.lg)
    .background(DSColor.background)
}
