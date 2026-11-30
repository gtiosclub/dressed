import SwiftUI

/// Search mode for Discovery (Figma 976:162 pattern): the whole screen dims, with suggestions above the field.
/// Typing also looks up people by username; choosing a person opens their profile. Choosing a style
/// suggestion or submitting hands the query to `onSearch`, which opens the catalog search results.
struct DiscoverySearchOverlay: View {
    /// Shared copy for the floating button that opens this search.
    static let buttonTitle = "Search Styles & People"

    @ObservedObject var userProfiles: UserProfileStore
    let onSearch: (String) -> Void
    let onOpenProfile: (String) -> Void
    let onClose: () -> Void

    @State private var query = ""
    @State private var people: [UserProfile] = []
    @State private var peopleState = PeopleState.idle

    private enum PeopleState: Equatable {
        case idle, loading, loaded, failed
    }

    private static let styles = ["Y2K", "Colorful", "Trendy", "Comfortable", "Monotone", "Vintage", "Minimal", "Streetwear"]

    private var typed: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var suggestions: [String] {
        // "@ja" is a people search only.
        guard !typed.hasPrefix("@") else { return [] }
        guard !typed.isEmpty else { return Array(Self.styles.prefix(4)) }
        let matches = Self.styles.filter { $0.localizedCaseInsensitiveContains(typed) && $0.caseInsensitiveCompare(typed) != .orderedSame }
        return Array(([typed] + matches).prefix(people.isEmpty ? 4 : 2))
    }

    private var showsPeopleSection: Bool {
        UserSearchQuery.usernamePrefix(from: typed) != nil && (peopleState != .idle || !people.isEmpty)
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
            }
        }
        .task(id: typed) { await searchPeople() }
    }

    @ViewBuilder private var peopleSection: some View {
        VStack(alignment: .leading, spacing: DSSpacing.xs) {
            Text("People")
                .font(DSFont.search)
                .foregroundStyle(DSColor.textMuted)
            if !people.isEmpty {
                ForEach(people) { person in
                    DSPersonRow(displayName: person.displayName, handle: "@\(person.username)") {
                        onOpenProfile(person.id)
                    }
                    .accessibilityIdentifier("discovery.search.person.\(person.id)")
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
            if let first = people.first { onOpenProfile(first.id) }
            return
        }
        onSearch(trimmed)
    }
}

#Preview {
    DiscoverySearchOverlay(
        userProfiles: UserProfileStore(service: DemoUserProfileFunctions()),
        onSearch: { _ in }, onOpenProfile: { _ in }, onClose: {}
    )
}
