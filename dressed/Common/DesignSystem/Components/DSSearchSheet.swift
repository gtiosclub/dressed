import SwiftUI

// Search mode from the closet mockup (976:162): dimmed backdrop, close button top-left, white suggestion
// sheet with the pill field pinned below it (the keyboard sits under the field). The caller owns the query,
// suggestions and results, and presents this over the screen. `accessory` sits above the suggestions,
// e.g. Discovery's People results.
struct DSSearchSheet<Accessory: View>: View {
    let prompt: String
    @Binding var query: String
    let suggestions: [String]
    let onSelect: (String) -> Void
    let onSubmit: () -> Void
    let onClose: () -> Void
    @ViewBuilder var accessory: () -> Accessory

    @FocusState private var focused: Bool
    @State private var appeared = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack(alignment: .topLeading) {
            DSColor.scrim.ignoresSafeArea().opacity(appeared ? 1 : 0)

            Button(action: onClose) {
                DSIcon("TablerX", size: 24)
                    .foregroundStyle(DSColor.textPrimary)
                    .frame(width: 50, height: 50)
                    .background(RoundedRectangle(cornerRadius: DSRadius.md, style: .continuous).fill(DSColor.background))
            }
            .buttonStyle(.dsPress)
            .padding(.leading, 9)
            .padding(.top, DSSpacing.sm)
            .accessibilityLabel("Close search")

            VStack(spacing: 0) {
                Spacer()
                VStack(spacing: 0) {
                    VStack(alignment: .leading, spacing: 16) {
                        accessory()
                        ForEach(suggestions, id: \.self) { suggestion in
                            Button { onSelect(suggestion) } label: {
                                HStack(spacing: DSSpacing.md) {
                                    DSIcon("TablerSearch", size: 13)
                                    Text(suggestion).font(DSFont.button)
                                }
                                .foregroundStyle(DSColor.textPrimary)
                            }
                            .buttonStyle(.dsPress(0.98))
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 23)
                    .padding(.top, 23)
                    .padding(.bottom, DSSpacing.lg)

                    DSSearchField(prompt: prompt, query: $query, onSubmit: onSubmit)
                        .focused($focused)
                        .padding(.horizontal, 9)
                        .padding(.bottom, DSSpacing.sm)
                }
                .background(
                    // Fills down to the screen edge; the keyboard still pushes the field up.
                    UnevenRoundedRectangle(topLeadingRadius: DSRadius.lg, topTrailingRadius: DSRadius.lg)
                        .fill(DSColor.background)
                        .ignoresSafeArea(.container, edges: .bottom)
                )
                .offset(y: appeared || reduceMotion ? 0 : 48)
                .opacity(appeared ? 1 : 0)
            }
        }
        .onAppear {
            focused = true
            withAnimation(.spring(response: 0.42, dampingFraction: 0.86)) { appeared = true }
        }
    }
}

extension DSSearchSheet where Accessory == EmptyView {
    init(prompt: String, query: Binding<String>, suggestions: [String],
         onSelect: @escaping (String) -> Void, onSubmit: @escaping () -> Void, onClose: @escaping () -> Void) {
        self.init(prompt: prompt, query: query, suggestions: suggestions,
                  onSelect: onSelect, onSubmit: onSubmit, onClose: onClose) { EmptyView() }
    }
}

/// One person in a search sheet's People section: avatar or initial circle, display name, @handle, and optional follow action.
struct DSPersonRow: View {
    let displayName: String
    let handle: String
    var avatarPath: String? = nil
    var relationshipLabel: String? = nil
    var isFollowing: Bool = false
    var followsYou: Bool = false
    var isFollowPending: Bool = false
    var rowIdentifier: String? = nil
    var followIdentifier: String? = nil
    var onToggleFollow: (() -> Void)? = nil
    let action: () -> Void

    var body: some View {
        HStack(spacing: DSSpacing.sm) {
            Button(action: action) {
                HStack(spacing: DSSpacing.md) {
                    if let avatarPath {
                        StoredAvatarCircle(path: avatarPath, name: displayName, size: 36)
                    } else {
                        Text(String(displayName.prefix(1)).uppercased())
                            .font(DSFont.button)
                            .foregroundStyle(DSColor.textMuted)
                            .frame(width: 36, height: 36)
                            .background(Circle().fill(DSColor.tile))
                    }
                    VStack(alignment: .leading, spacing: 0) {
                        HStack(spacing: DSSpacing.xs) {
                            Text(displayName).font(DSFont.button).foregroundStyle(DSColor.textPrimary)
                            if let relationshipLabel {
                                Text("· \(relationshipLabel)")
                                    .font(DSFont.search)
                                    .foregroundStyle(DSColor.brand)
                            }
                        }
                        Text(handle).font(DSFont.search).foregroundStyle(DSColor.textMuted)
                    }
                    .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.dsPress(0.98))
            .accessibilityElement(children: .combine)
            .accessibilityLabel("\(displayName), \(handle)")
            .accessibilityHint("Opens profile")
            .accessibilityIdentifier(rowIdentifier ?? "")

            if let onToggleFollow {
                CompactFollowButton(
                    isFollowing: isFollowing,
                    followsYou: followsYou,
                    isPending: isFollowPending,
                    action: onToggleFollow
                )
                .accessibilityIdentifier(followIdentifier ?? "")
            }
        }
    }
}

#Preview("People") {
    @Previewable @State var query = "ja"
    DSSearchSheet(prompt: "Search styles or @people", query: $query,
                  suggestions: ["ja", "Jacket"], onSelect: { _ in }, onSubmit: {}, onClose: {}) {
        Text("People").font(DSFont.search).foregroundStyle(DSColor.textMuted)
        DSPersonRow(displayName: "Jane", handle: "@jane") {}
        Text("Styles").font(DSFont.search).foregroundStyle(DSColor.textMuted)
    }
}

#Preview {
    @Previewable @State var query = ""
    DSSearchSheet(prompt: "Search Your Closet", query: $query,
                  suggestions: ["Lorem Ipsum", "Lorem Ipsum", "Lorem Ipsum", "Lorem Ipsum"],
                  onSelect: { _ in }, onSubmit: {}, onClose: {})
}
