import SwiftUI

enum FollowListTab: Int, CaseIterable, Hashable {
    case followers = 0
    case following = 1

    var title: String {
        switch self {
        case .followers: "Followers"
        case .following: "Following"
        }
    }
}

/// Compact pill button for inline Follow / Follow Back / Following actions in rows and card headers.
struct CompactFollowButton: View {
    let isFollowing: Bool
    var followsYou: Bool = false
    var isPending: Bool = false
    let action: () -> Void

    private var title: String {
        if isFollowing { return "Following" }
        return followsYou ? "Follow Back" : "Follow"
    }

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(DSFont.search.weight(.semibold))
                .foregroundStyle(isFollowing ? DSColor.textPrimary : Color.white)
                .padding(.horizontal, DSSpacing.md)
                .frame(height: 34)
                .background(
                    RoundedRectangle(cornerRadius: DSRadius.md, style: .continuous)
                        .fill(isFollowing ? DSColor.secondaryFill : DSColor.brand)
                )
                .opacity(isPending ? 0.6 : 1)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.dsPress(0.97))
        .disabled(isPending)
        .accessibilityLabel(title)
    }
}

struct FollowListView: View {
    private enum LoadState: Equatable {
        case loading
        case loaded
        case failed(String)
    }

    let userId: String
    let currentUserId: String
    @ObservedObject var userProfiles: UserProfileStore
    @ObservedObject var follows: FollowViewModel
    @ObservedObject var moderation: ModerationViewModel
    let onOpenProfile: (String) -> Void
    var onFindPeople: (() -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @State private var selectedTab: FollowListTab
    @State private var loadState: LoadState = .loading
    @State private var followerIds: [String] = []
    @State private var followingIds: [String] = []
    @State private var filterText = ""
    @State private var pendingRemoveFollowerId: String?

    init(
        userId: String,
        initialTab: FollowListTab,
        currentUserId: String,
        userProfiles: UserProfileStore,
        follows: FollowViewModel,
        moderation: ModerationViewModel,
        onOpenProfile: @escaping (String) -> Void,
        onFindPeople: (() -> Void)? = nil
    ) {
        self.userId = userId
        self.currentUserId = currentUserId
        self.userProfiles = userProfiles
        self.follows = follows
        self.moderation = moderation
        self.onOpenProfile = onOpenProfile
        self.onFindPeople = onFindPeople
        _selectedTab = State(initialValue: initialTab)
    }

    private var isOwnList: Bool {
        userId == currentUserId
    }

    private var headerTitle: String {
        isOwnList ? "Friends" : userProfiles.displayName(for: userId)
    }

    private var activeIds: [String] {
        let raw = selectedTab == .followers ? followerIds : followingIds
        return raw.filter { !moderation.isBlocked($0) }
    }

    private var filteredIds: [String] {
        let query = filterText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let cleaned = query.hasPrefix("@") ? String(query.dropFirst()) : query
        guard !cleaned.isEmpty else { return activeIds }
        return activeIds.filter { id in
            let displayName = userProfiles.displayName(for: id).lowercased()
            let username = (userProfiles.profile(for: id)?.username ?? id).lowercased()
            return displayName.contains(cleaned) || username.contains(cleaned)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            DSBackHeader(title: headerTitle) { dismiss() }
                .padding(.horizontal, DSSpacing.lg)
                .padding(.top, DSSpacing.sm)
                .padding(.bottom, DSSpacing.md)

            DSSegmentedControl(
                options: FollowListTab.allCases,
                selection: $selectedTab,
                title: \.title
            )
            .accessibilityIdentifier("followList.tabPicker")
            .padding(.bottom, DSSpacing.md)

            if case .loaded = loadState, !activeIds.isEmpty {
                DSSearchField(prompt: "Filter \(selectedTab.title.lowercased())", query: $filterText, onSubmit: {})
                    .padding(.horizontal, DSSpacing.lg)
                    .padding(.bottom, DSSpacing.sm)
                    .accessibilityIdentifier("followList.search")
            }

            if let errorMessage = follows.errorMessage {
                HStack(spacing: DSSpacing.sm) {
                    Text(errorMessage)
                        .font(DSFont.search)
                        .foregroundStyle(DSColor.destructive)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button("Dismiss") { follows.clearError() }
                        .buttonStyle(.ds(.text))
                }
                .padding(.horizontal, DSSpacing.lg)
                .padding(.bottom, DSSpacing.xs)
            }

            content
        }
        .background(DSColor.background)
        .foregroundStyle(DSColor.textPrimary)
        .toolbar(.hidden, for: .navigationBar)
        .task(id: userId) { await load() }
        .confirmationDialog(
            pendingRemoveFollowerId.map { "Remove \(userProfiles.displayName(for: $0))?" } ?? "Remove follower?",
            isPresented: Binding(
                get: { pendingRemoveFollowerId != nil },
                set: { if !$0 { pendingRemoveFollowerId = nil } }
            ),
            titleVisibility: .visible,
            presenting: pendingRemoveFollowerId
        ) { targetId in
            Button("Remove Follower", role: .destructive) {
                pendingRemoveFollowerId = nil
                Task {
                    await follows.removeFollower(userId: targetId)
                    if !follows.isFollower(targetId) {
                        followerIds.removeAll { $0 == targetId }
                    }
                }
            }
            Button("Cancel", role: .cancel) {
                pendingRemoveFollowerId = nil
            }
        } message: { _ in
            Text("They won’t be notified and will no longer see your posts in their Friends feed.")
        }
    }

    @ViewBuilder private var content: some View {
        switch loadState {
        case .loading:
            ProgressView("Loading \(selectedTab.title.lowercased())…")
                .font(DSFont.search)
                .foregroundStyle(DSColor.textMuted)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .failed(let message):
            DSEmptyState(
                icon: "TablerAlertTriangle",
                title: "Couldn’t load \(selectedTab.title.lowercased())",
                message: message,
                actionTitle: "Try Again"
            ) {
                Task { await load() }
            }
            .accessibilityIdentifier("followList.error")
        case .loaded:
            if activeIds.isEmpty {
                emptyState
            } else if filteredIds.isEmpty {
                DSEmptyState(
                    icon: "TablerSearch",
                    title: "No matches",
                    message: "No one in this list matches \"\(filterText.trimmingCharacters(in: .whitespacesAndNewlines))\"."
                )
                .accessibilityIdentifier("followList.noMatches")
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(filteredIds, id: \.self) { personId in
                            personRow(personId)
                            if personId != filteredIds.last {
                                Divider()
                                    .overlay(DSColor.divider)
                                    .padding(.leading, DSSpacing.lg + 44 + DSSpacing.md)
                            }
                        }
                    }
                    .padding(.bottom, DSSpacing.lg)
                }
                .refreshable { await load(showSpinner: false) }
            }
        }
    }

    @ViewBuilder private var emptyState: some View {
        if isOwnList, selectedTab == .following {
            DSEmptyState(
                icon: "TablerUsers",
                title: "Not following anyone yet",
                message: "Find people to follow and see their outfits in Friends.",
                actionTitle: onFindPeople != nil ? "Find People" : nil,
                action: onFindPeople
            )
            .accessibilityIdentifier("followList.empty")
        } else if selectedTab == .followers {
            DSEmptyState(
                icon: "TablerUsers",
                title: "No followers yet",
                message: isOwnList
                    ? "People who follow you will appear here."
                    : "No one follows this account yet."
            )
            .accessibilityIdentifier("followList.empty")
        } else {
            DSEmptyState(
                icon: "TablerUsers",
                title: "Not following anyone yet",
                message: "Accounts they follow will appear here."
            )
            .accessibilityIdentifier("followList.empty")
        }
    }

    private func personRow(_ personId: String) -> some View {
        let profile = userProfiles.profile(for: personId)
        let displayName = userProfiles.displayName(for: personId)
        let handle = userProfiles.handle(for: personId)
        let isSelf = personId == currentUserId
        let isFollowing = follows.isFollowing(personId)
        let followsYou = follows.isFollower(personId)
        let relationshipLabel: String? = {
            guard !isSelf else { return nil }
            if isFollowing && followsYou { return "Friends" }
            if followsYou { return "Follows you" }
            return nil
        }()

        return HStack(spacing: DSSpacing.md) {
            Button {
                onOpenProfile(personId)
            } label: {
                HStack(spacing: DSSpacing.md) {
                    StoredAvatarCircle(path: profile?.avatarPath, name: displayName, size: 44)
                    VStack(alignment: .leading, spacing: DSSpacing.xxs) {
                        HStack(spacing: DSSpacing.xs) {
                            Text(displayName)
                                .font(DSFont.bodyEmphasis)
                                .foregroundStyle(DSColor.textPrimary)
                                .lineLimit(1)
                            if let relationshipLabel {
                                Text("· \(relationshipLabel)")
                                    .font(DSFont.search)
                                    .foregroundStyle(DSColor.brand)
                                    .lineLimit(1)
                            }
                        }
                        Text(handle)
                            .font(DSFont.search)
                            .foregroundStyle(DSColor.textMuted)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("\(displayName), \(handle)")
            .accessibilityHint("Opens profile")
            .accessibilityIdentifier("followList.row.\(personId)")

            if !isSelf {
                CompactFollowButton(
                    isFollowing: isFollowing,
                    followsYou: followsYou,
                    isPending: follows.pendingTargetIds.contains(personId)
                ) {
                    Task { await follows.toggleFollow(targetUserId: personId) }
                }
                .accessibilityIdentifier("followList.follow.\(personId)")
            }

            if isOwnList, selectedTab == .followers, !isSelf {
                DSMoreMenu(accessibilityLabel: "Follower options") {
                    Button("Remove Follower", role: .destructive) {
                        pendingRemoveFollowerId = personId
                    }
                }
                .accessibilityIdentifier("followList.more.\(personId)")
            }
        }
        .padding(.horizontal, DSSpacing.lg)
        .padding(.vertical, DSSpacing.sm)
    }

    private func load(showSpinner: Bool = true) async {
        if showSpinner {
            loadState = .loading
        }
        do {
            async let loadedFollowers = follows.fetchFollowersList(for: userId)
            async let loadedFollowing = follows.fetchFollowingList(for: userId)
            let (followers, following) = try await (loadedFollowers, loadedFollowing)
            try Task.checkCancellation()
            followerIds = followers
            followingIds = following
            loadState = .loaded
            await userProfiles.loadIfNeeded(userIds: Array(Set(followers + following)))
        } catch is CancellationError {
            return
        } catch {
            loadState = .failed("Check your connection and try again.")
        }
    }
}

#Preview("Own friends") {
    NavigationStack {
        FollowListView(
            userId: "preview_user",
            initialTab: .following,
            currentUserId: "preview_user",
            userProfiles: UserProfileStore(service: DemoUserProfileFunctions()),
            follows: FollowViewModel(ownerId: "preview_user", service: DemoFollowFunctions()),
            moderation: ModerationViewModel(ownerId: "preview_user", service: DemoModerationFunctions()),
            onOpenProfile: { _ in },
            onFindPeople: {}
        )
    }
}
