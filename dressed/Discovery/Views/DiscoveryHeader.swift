import SwiftUI

/// Discovery tab header from the "for u" mockup (915:933): profile, For You / Friends, new post.
/// For You shows the ranked outfit grid; Friends shows chronological outfit cards.
struct DiscoveryHeader: View {
    @Binding var section: Int
    /// First letter of the signed-in user's name (see `profileInitial`).
    var profileInitial = "?"
    var profilePhotoPath: String? = nil
    let onProfile: () -> Void
    let onCreatePost: () -> Void

    var body: some View {
        HStack {
            DSCircleButton(content: .initial(profileInitial), accessibilityLabel: "Profile", action: onProfile)
                .overlay {
                    if let profilePhotoPath {
                        GeometryReader { geometry in
                            ProfilePhotoView(path: profilePhotoPath, name: profileInitial, size: geometry.size.width)
                        }
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                    }
                }
                .accessibilityIdentifier("app.profileButton")
            Spacer(minLength: DSSpacing.sm)
            DSSegmentedControl(options: [0, 1], selection: $section) { $0 == 0 ? "For You" : "Friends" }
                .accessibilityIdentifier("discovery.sectionPicker")
            Spacer(minLength: DSSpacing.sm)
            DSCircleButton(content: .icon("TablerPlus"), accessibilityLabel: "Create Post", action: onCreatePost)
                .accessibilityIdentifier("ootd.createPost")
        }
        .padding(.horizontal, DSSpacing.lg)
        .padding(.top, DSSpacing.sm)
        .padding(.bottom, DSSpacing.lg)
    }
}

#Preview {
    @Previewable @State var section = 0
    DiscoveryHeader(section: $section, profileInitial: "E", onProfile: {}, onCreatePost: { section = 1 })
}
