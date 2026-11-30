import SwiftUI

/// What the For You grid shows: everything, people's outfit photos only, or catalog cutouts only.
enum DiscoveryContentFilter: String, CaseIterable, Identifiable {
    case all, posts, products

    var id: Self { self }

    var title: String {
        switch self {
        case .all: "All"
        case .posts: "Posts"
        case .products: "Products"
        }
    }
}

/// Discovery tab header from the "for u" mockup (915:933): profile, For You / Friends, new post.
/// For You shows the ranked outfit grid; Friends shows chronological outfit cards.
/// Tapping For You again opens a Posts / Products filter. The pill hints at this with a bounce every
/// time For You comes on screen: switching to the Discovery tab, or from Friends back to For You.
struct DiscoveryHeader: View {
    @Binding var section: Int
    @Binding var filter: DiscoveryContentFilter
    /// First letter of the signed-in user's name (see `profileInitial`).
    var profileInitial = "?"
    let onProfile: () -> Void
    let onCreatePost: () -> Void

    @State private var nudge = 0

    private var forYouTitle: String {
        filter == .all ? "For You" : filter.title
    }

    var body: some View {
        HStack {
            DSCircleButton(content: .initial(profileInitial), accessibilityLabel: "Profile", action: onProfile)
                .accessibilityIdentifier("app.profileButton")
            Spacer(minLength: DSSpacing.sm)
            DSSegmentedControl(
                options: [0, 1],
                selection: $section,
                title: { $0 == 0 ? forYouTitle : "Friends" },
                menuOption: 0,
                nudgeTrigger: nudge
            ) {
                Picker("Show", selection: $filter.animation(.easeOut(duration: 0.2))) {
                    ForEach(DiscoveryContentFilter.allCases) { option in
                        Text(option.title).tag(option)
                    }
                }
            }
            .accessibilityIdentifier("discovery.sectionPicker")
            Spacer(minLength: DSSpacing.sm)
            DSCircleButton(content: .icon("TablerPlus"), accessibilityLabel: "Create Post", action: onCreatePost)
                .accessibilityIdentifier("ootd.createPost")
        }
        .padding(.horizontal, DSSpacing.lg)
        .padding(.top, DSSpacing.sm)
        .padding(.bottom, DSSpacing.lg)
        .onAppear {
            if section == 0 { nudge += 1 }
        }
        .onChange(of: section) { _, newSection in
            if newSection == 0 { nudge += 1 }
        }
    }
}

#Preview {
    @Previewable @State var section = 0
    @Previewable @State var filter = DiscoveryContentFilter.all
    DiscoveryHeader(section: $section, filter: $filter, profileInitial: "E", onProfile: {}, onCreatePost: { section = 1 })
}
