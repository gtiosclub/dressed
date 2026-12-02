import SwiftUI

/// Search mode for Discovery (Figma 976:162 pattern): the whole screen dims, with suggestions above the field.
/// Typing also looks up people by username; choosing a person opens their profile. Choosing a style
/// suggestion or submitting hands the query to `onSearch`, which opens the catalog search results.
struct DiscoverySearchOverlay: View {
    /// Shared copy for the floating button that opens this search.
    static let buttonTitle = "Search Styles & People"

    @ObservedObject var userProfiles: UserProfileStore
    var currentUserId: String? = nil
    var follows: FollowViewModel? = nil
    var moderation: ModerationViewModel? = nil
    let onSearch: (String) -> Void
    let onOpenProfile: (String) -> Void
    let onClose: () -> Void

    @State private var query = ""
    @State private var people: [UserProfile] = []
    @State private var suggested: [UserProfile] = []
    @State private var peopleState = PeopleState.idle

    private enum PeopleState: Equatable {
        case idle, loading, loaded, failed
    }

    private static let styles = ["Y2K", "Colorful", "Trendy", "Comfortable", "Monotone", "Vintage", "Minimal", "Streetwear"]

    private var typed: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var visiblePeople: [UserProfile] {
        people.filter { !(moderation?.isBlocked($0.id) ?? false) }
    }

    private var visibleSuggested: [UserProfile] {
        suggested.filter { person in
            person.id != currentUserId && !(moderation?.isBlocked(person.id) ?? false)
        }
    }

    private var suggestions: [String] {
        // "@ja" is a people search only.
        guard !typed.hasPrefix("@") else { return [] }
        guard !typed.isEmpty else {
            return Array(Self.styles.prefix(visibleSuggested.isEmpty ? 4 : 2))
        }
        let matches = Self.styles.filter { $0.localizedCaseInsensitiveContains(typed) && $0.caseInsensitiveCompare(typed) != .orderedSame }
        return Array(([typed] + matches).prefix(visiblePeople.isEmpty ? 4 : 2))
    }

    private var showsPeopleSection: Bool {
        UserSearchQuery.usernamePrefix(from: typed) != nil && (peopleState != .idle || !visiblePeople.isEmpty)
    }

    private var showsSuggestedSection: Bool {
        !showsPeopleSection && (typed.isEmpty || typed == "@") && !visibleSuggested.isEmpty
    }

    var body: some View {
        DSSearchSheet(
            prompt: "Search styles or @people",
            query: $query,
            suggestions: suggestions,
            onSelect: submit,
            onSubmit: { submit(query) },
            onClose: onClose
        ) {
            if showsPeopleSection {
                peopleSection
            } else if showsSuggestedSection {
                suggestedSection
            }
        }
        .task(id: typed) { await searchPeople() }
        .task { await loadSuggestedPeople() }
    }

    @ViewBuilder private var suggestedSection: some View {
        VStack(alignment: .leading, spacing: DSSpacing.xs) {
            Text("People to Follow")
                .font(DSFont.search)
                .foregroundStyle(DSColor.textMuted)
            ForEach(visibleSuggested) { person in
                personRow(
                    person,
                    rowIdentifier: "discovery.search.suggested.\(person.id)",
                    followIdentifier: "discovery.search.suggested.follow.\(person.id)"
                )
            }
            if !suggestions.isEmpty {
                Text("Styles")
                    .font(DSFont.search)
                    .foregroundStyle(DSColor.textMuted)
                    .padding(.top, DSSpacing.sm)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var peopleSection: some View {
        VStack(alignment: .leading, spacing: DSSpacing.xs) {
            Text("People")
                .font(DSFont.search)
                .foregroundStyle(DSColor.textMuted)
            if !visiblePeople.isEmpty {
                ForEach(visiblePeople) { person in
                    personRow(
                        person,
                        rowIdentifier: "discovery.search.person.\(person.id)",
                        followIdentifier: "discovery.search.follow.\(person.id)"
                    )
                }
            } else {
                Group {
                    switch peopleState {
                    case .loading: Text("Searching people…")
                    case .failed: Text("Couldn't search people right now.")
                    default: Text("No people match \"\(typed)\".")
                    }
                }
                .font(DSFont.search)
                .foregroundStyle(DSColor.textMuted)
                .frame(minHeight: 32, alignment: .leading)
            }
            if !suggestions.isEmpty {
                Text("Styles")
                    .font(DSFont.search)
                    .foregroundStyle(DSColor.textMuted)
                    .padding(.top, DSSpacing.sm)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func personRow(_ person: UserProfile, rowIdentifier: String, followIdentifier: String) -> some View {
        if let follows, person.id != currentUserId {
            ObservedSearchPersonRow(
                person: person,
                follows: follows,
                rowIdentifier: rowIdentifier,
                followIdentifier: followIdentifier,
                onOpenProfile: { onOpenProfile(person.id) }
            )
        } else {
            DSPersonRow(
                displayName: person.displayName,
                handle: "@\(person.username)",
                avatarPath: person.avatarPath,
                rowIdentifier: rowIdentifier
            ) {
                onOpenProfile(person.id)
            }
        }
    }

    private func loadSuggestedPeople() async {
        var excluded = moderation?.blockedUserIds ?? []
        if let currentUserId { excluded.insert(currentUserId) }
        if let follows { excluded.formUnion(follows.followingIds) }
        if let found = try? await userProfiles.suggestedPeople(excluding: excluded, limit: 4) {
            guard !Task.isCancelled else { return }
            suggested = found
        }
    }

    private func searchPeople() async {
        guard UserSearchQuery.usernamePrefix(from: typed) != nil else {
            people = []
            peopleState = .idle
            return
        }
        peopleState = .loading
        // Debounce: a new keystroke cancels this task before the request is sent.
        try? await Task.sleep(for: .milliseconds(250))
        guard !Task.isCancelled else { return }
        do {
            let found = try await userProfiles.searchPeople(matching: typed)
            guard !Task.isCancelled else { return }
            people = found
            peopleState = .loaded
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled else { return }
            people = []
            peopleState = .failed
        }
    }

    private func submit(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        // Submitting "@handle" opens the first matching person instead of a style search.
        if trimmed.hasPrefix("@") {
            if let first = visiblePeople.first ?? visibleSuggested.first { onOpenProfile(first.id) }
            return
        }
        onSearch(trimmed)
    }
}

private struct ObservedSearchPersonRow: View {
    let person: UserProfile
    @ObservedObject var follows: FollowViewModel
    let rowIdentifier: String
    let followIdentifier: String
    let onOpenProfile: () -> Void

    private var relationshipLabel: String? {
        if follows.isMutualFriend(person.id) { return "Friends" }
        if follows.isFollower(person.id) { return "Follows you" }
        return nil
    }

    var body: some View {
        DSPersonRow(
            displayName: person.displayName,
            handle: "@\(person.username)",
            avatarPath: person.avatarPath,
            relationshipLabel: relationshipLabel,
            isFollowing: follows.isFollowing(person.id),
            followsYou: follows.isFollower(person.id),
            isFollowPending: follows.pendingTargetIds.contains(person.id),
            rowIdentifier: rowIdentifier,
            followIdentifier: followIdentifier,
            onToggleFollow: {
                Task { await follows.toggleFollow(targetUserId: person.id) }
            },
            action: onOpenProfile
        )
    }
}

#Preview {
    DiscoverySearchOverlay(
        userProfiles: UserProfileStore(service: DemoUserProfileFunctions()),
        onSearch: { _ in }, onOpenProfile: { _ in }, onClose: {}
    )
}
