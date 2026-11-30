import SwiftUI

/// The signed-in user's own profile, opened from the profile photo in the Discovery header.
/// No Figma frame exists yet; it is composed from design-system parts and follows
/// `PublicProfileView` for the post grid.
struct MyProfileView: View {
    let name: String?
    let pieceCount: Int
    let outfitCount: Int
    @ObservedObject var model: MyProfileModel
    let onSignOut: () -> Void
    var onBack: (() -> Void)? = nil
    var showsBackButton: Bool = true
    var ownerId: String? = nil
    var userProfiles: UserProfileStore? = nil
    var follows: FollowViewModel? = nil
    var onDeletePost: ((Post) async throws -> Void)? = nil
    var onCreatePost: (() -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @State private var showsSettings = false
    @State private var editAfterSettings = false
    @State private var isEditingProfile = false
    @State private var selectedPost: Post?

    private let columns = Array(repeating: GridItem(.flexible(), spacing: DSSpacing.xxs), count: 3)

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: DSSpacing.sm) {
                if showsBackButton {
                    Button { (onBack ?? { dismiss() })() } label: {
                        DSIcon("TablerChevronLeft", size: 24).frame(width: 44, height: 44)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Back")
                }
                resolvedIdentity { displayName, username, _ in
                    Text(username.map { "@\($0)" } ?? displayName)
                        .font(DSFont.navTitle)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                Menu {
                    if let onCreatePost {
                        Button("Create Outfit Post", action: onCreatePost)
                    }
                    Button("Settings") { showsSettings = true }
                        .accessibilityIdentifier("profile.settings")
                } label: {
                    DSIcon("TablerDots", size: 24)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("Profile menu")
                .accessibilityIdentifier("profile.menu")
            }
            .padding(.horizontal, DSSpacing.lg)
            .padding(.top, DSSpacing.sm)
            .padding(.bottom, DSSpacing.md)

            ScrollView {
                VStack(alignment: .leading, spacing: DSSpacing.lg) {
                    headerSection

                    postsSection

                }
                .padding(.top, DSSpacing.sm)
                .padding(.bottom, DSSpacing.lg)
            }
            .refreshable { await loadAll() }
        }
        .background(DSColor.background)
        .preferredColorScheme(.light)
        .foregroundStyle(DSColor.textPrimary)
        .toolbar(.hidden, for: .navigationBar)
        .task { await loadAll() }
        .sheet(isPresented: $showsSettings, onDismiss: {
            if editAfterSettings {
                editAfterSettings = false
                isEditingProfile = true
            }
        }) {
            ProfileSettingsView(
                onEditProfile: {
                    editAfterSettings = true
                    showsSettings = false
                },
                onSignOut: {
                    showsSettings = false
                    onSignOut()
                }
            )
        }
        .sheet(isPresented: $isEditingProfile) {
            if let userProfiles, let ownerId {
                EditProfileSheet(
                    ownerId: ownerId,
                    userProfiles: userProfiles,
                    fallbackName: name
                )
            }
        }
        .sheet(item: $selectedPost) { post in
            MyPostPreviewSheet(
                post: post,
                onDeletePost: onDeletePost,
                onDeleted: { deletedId in
                    model.removePost(id: deletedId)
                }
            )
        }
    }

    private func loadAll() async {
        async let postsLoad: Void = model.load()
        async let profileLoad: Void = loadProfileIfNeeded()
        async let countsLoad: Void = loadFollowCountsIfNeeded()
        async let pointsLoad: Void = model.loadPoints()
        _ = await (postsLoad, profileLoad, countsLoad, pointsLoad)
    }

    private func loadProfileIfNeeded() async {
        guard let userProfiles, let ownerId else { return }
        await userProfiles.loadIfNeeded(userIds: [ownerId])
    }

    private func loadFollowCountsIfNeeded() async {
        guard let follows, let ownerId else { return }
        await follows.loadCounts(for: ownerId)
    }

    private var closetSummary: String {
        "\(pieceCount) \(pieceCount == 1 ? "piece" : "pieces") · \(outfitCount) \(outfitCount == 1 ? "outfit" : "outfits")"
    }

    // MARK: - Header

    private var headerSection: some View {
        VStack(alignment: .leading, spacing: DSSpacing.md) {
            resolvedIdentity { displayName, _, avatarPath in
                HStack(alignment: .center, spacing: DSSpacing.md) {
                    ProfilePhotoView(path: avatarPath, name: displayName, size: 76)
                    VStack(alignment: .leading, spacing: DSSpacing.sm) {
                        HStack(alignment: .firstTextBaseline, spacing: DSSpacing.sm) {
                            Text(displayName)
                                .font(DSFont.bodyEmphasis)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            pointsBadge
                        }
                        statsSection
                    }
                }
            }
            HStack(spacing: DSSpacing.md) {
                Label(closetSummary, tabler: "TablerHanger2", size: 18)
                    .font(DSFont.search)
                    .foregroundStyle(DSColor.textMuted)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if userProfiles != nil, ownerId != nil {
                    DSCircleButton(content: .icon("TablerPencil"), accessibilityLabel: "Edit Profile") {
                        isEditingProfile = true
                    }
                    .accessibilityIdentifier("profile.editProfile")
                }
            }
        }
        .padding(.horizontal, DSSpacing.lg)
        .accessibilityIdentifier("profile.header")
    }

    @ViewBuilder private func resolvedIdentity<Content: View>(
        @ViewBuilder content: @escaping (String, String?, String?) -> Content
    ) -> some View {
        if let userProfiles, let ownerId {
            ObservedProfileIdentity(userProfiles: userProfiles, ownerId: ownerId, fallbackName: name, content: content)
        } else {
            content(name ?? "Your profile", nil, nil)
        }
    }

    private var pointsBadge: some View {
        HStack(spacing: DSSpacing.xs) {
            DSIcon("TablerStar", size: 20)
                .foregroundStyle(DSColor.brand)
            Text(model.contributionPoints.map(String.init) ?? "–")
                .font(DSFont.bodyEmphasis)
                .monospacedDigit()
                .foregroundStyle(model.contributionPoints == nil ? DSColor.textMuted : DSColor.textPrimary)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(model.contributionPoints.map { "\($0) contribution points" }
            ?? (model.pointsLoading ? "Loading contribution points" : "Contribution points unavailable"))
        .accessibilityIdentifier("profile.points")
    }

    // MARK: - Stats

    @ViewBuilder private var statsSection: some View {
        if let follows, let ownerId {
            ObservedFollowStats(
                follows: follows,
                ownerId: ownerId,
                postCount: model.postCount
            )
        } else {
            ProfileStatsRow(
                postCount: model.postCount,
                followerCount: nil,
                followingCount: nil,
                compact: true
            )
        }
    }

    // MARK: - Posts

    @ViewBuilder private var postsSection: some View {
        HStack(spacing: DSSpacing.xs) {
            DSIcon("TablerLayoutGrid", size: 20)
            Text("Posts").font(DSFont.bodyEmphasis)
        }
        .foregroundStyle(DSColor.textPrimary)
        .padding(.vertical, DSSpacing.sm)
        .padding(.horizontal, DSSpacing.lg)
        .overlay(alignment: .bottom) { DSColor.brand.frame(height: 2) }
        .frame(maxWidth: .infinity)
        .overlay(alignment: .bottom) { DSColor.divider.frame(height: 0.5) }
        .accessibilityAddTraits(.isHeader)

        switch model.posts {
        case .loading:
            ProgressView()
                .frame(maxWidth: .infinity)
                .padding(.vertical, DSSpacing.lg)
                .accessibilityLabel("Loading your posts")
        case .failed(let message):
            status(icon: "TablerAlertTriangle", title: "Posts unavailable", detail: message) {
                Button("Try Again") { Task { await model.load() } }
                    .buttonStyle(.ds(.secondary))
            }
            .accessibilityIdentifier("profile.posts.error")
        case .loaded(let posts) where posts.isEmpty:
            status(icon: "TablerPhoto", title: "Share your first outfit",
                   detail: "Share an outfit you love. Your posts will appear here and in Discovery.") {
                if let onCreatePost {
                    Button("Create First Outfit Post", action: onCreatePost)
                        .buttonStyle(.ds(.primary))
                        .accessibilityIdentifier("profile.createFirstPost")
                }
            }
            .accessibilityIdentifier("profile.posts.empty")
        case .loaded(let posts):
            LazyVGrid(columns: columns, spacing: DSSpacing.xxs) {
                ForEach(posts) { post in
                    // Square thumbnails form one continuous grid, as on PublicProfileView.
                    Button {
                        selectedPost = post
                    } label: {
                        Color.clear
                            .aspectRatio(1, contentMode: .fit)
                            .overlay { PostArtwork(post: post, cornerRadius: 0) }
                            .clipped()
                    }
                    .buttonStyle(.plain)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(post.caption.isEmpty ? "Your outfit post" : "Your outfit: \(post.caption)")
                    .accessibilityIdentifier("profile.post.\(post.id)")
                }
            }
            .padding(.horizontal, DSSpacing.xxs)
        }
    }

    private func status<Action: View>(
        icon: String, title: String, detail: String,
        @ViewBuilder action: () -> Action
    ) -> some View {
        VStack(spacing: DSSpacing.sm) {
            DSIcon(icon, size: 48).foregroundStyle(DSColor.iconMuted)
            Text(title).font(DSFont.bodyEmphasis)
            Text(detail).font(DSFont.body).foregroundStyle(DSColor.textMuted)
            action().padding(.top, DSSpacing.xs)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, DSSpacing.lg)
        .padding(.vertical, DSSpacing.lg)
    }
}

private struct ObservedProfileIdentity<Content: View>: View {
    @ObservedObject var userProfiles: UserProfileStore
    let ownerId: String
    let fallbackName: String?
    let content: (String, String?, String?) -> Content

    var body: some View {
        let profile = userProfiles.profile(for: ownerId)
        let displayName = profile.map { $0.displayName.isEmpty ? fallbackName ?? "Your profile" : $0.displayName }
            ?? fallbackName ?? "Your profile"
        let username = profile.flatMap { $0.username.isEmpty ? nil : $0.username }
        content(displayName, username, profile?.avatarPath)
    }
}

private struct ObservedFollowStats: View {
    @ObservedObject var follows: FollowViewModel
    let ownerId: String
    let postCount: Int?

    var body: some View {
        ProfileStatsRow(
            postCount: postCount,
            followerCount: follows.followerCounts[ownerId],
            followingCount: follows.followingCounts[ownerId],
            compact: true
        )
    }
}

struct ProfileStatsRow: View {
    let postCount: Int?
    let followerCount: Int?
    let followingCount: Int?
    var idPrefix = "profile"
    var compact = false

    var body: some View {
        HStack(spacing: 0) {
            stat(value: postCount.map(String.init), label: "Posts", id: "posts")
            stat(value: followerCount.map(String.init), label: "Followers", id: "followers")
            stat(value: followingCount.map(String.init), label: "Following", id: "following")
        }
        .padding(.vertical, compact ? 0 : DSSpacing.md)
        .overlay(alignment: .top) { if !compact { DSColor.divider.frame(height: 1) } }
        .overlay(alignment: .bottom) { if !compact { DSColor.divider.frame(height: 1) } }
    }

    private func stat(value: String?, label: String, id: String) -> some View {
        VStack(spacing: DSSpacing.xxs) {
            Text(value ?? "–")
                .font(DSFont.bodyEmphasis)
                .monospacedDigit()
                .foregroundStyle(value == nil ? DSColor.textPlaceholder : DSColor.textPrimary)
            Text(label)
                .font(compact ? DSFont.tab : DSFont.search)
                .foregroundStyle(DSColor.textMuted)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(value.map { "\($0) \(label)" } ?? "\(label), not available yet")
        .accessibilityIdentifier("\(idPrefix).stat.\(id)")
    }
}

private struct EditProfileSheet: View {
    let ownerId: String
    @ObservedObject var userProfiles: UserProfileStore
    let fallbackName: String?

    @Environment(\.dismiss) private var dismiss
    @State private var displayName = ""
    @State private var username = ""
    @State private var errorMessage: String?
    @State private var isSaving = false
    @State private var isEditingPhoto = false

    var body: some View {
        VStack(spacing: 0) {
            DSBackHeader(title: "Edit Profile") { dismiss() }
                .padding(.horizontal, DSSpacing.lg)
                .padding(.top, DSSpacing.lg)
                .padding(.bottom, DSSpacing.md)

            ScrollView {
                VStack(alignment: .leading, spacing: DSSpacing.md) {
                    Button { isEditingPhoto = true } label: {
                        Label("Change Profile Photo", tabler: "TablerPhoto", size: 20)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.ds(.secondary))
                    .accessibilityIdentifier("editProfile.photo")
                    .disabled(isSaving)

                    DSLabeledField(label: "Display Name", prompt: "Your name", text: $displayName)
                        .accessibilityIdentifier("editProfile.displayName")

                    DSLabeledField(label: "Username", prompt: "username", text: $username)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("editProfile.username")

                    if let errorMessage {
                        Text(errorMessage)
                            .font(DSFont.search)
                            .foregroundStyle(DSColor.destructive)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("editProfile.error")
                    }

                    Button {
                        Task { await save() }
                    } label: {
                        if isSaving {
                            ProgressView()
                                .tint(Color.white)
                                .frame(maxWidth: .infinity)
                        } else {
                            Text("Save").frame(maxWidth: .infinity)
                        }
                    }
                    .buttonStyle(.ds(.primary))
                    .disabled(isSaving)
                    .padding(.top, DSSpacing.sm)
                    .accessibilityIdentifier("editProfile.save")
                }
                .padding(.horizontal, DSSpacing.lg)
                .padding(.vertical, DSSpacing.sm)
            }
        }
        .background(DSColor.background)
        .foregroundStyle(DSColor.textPrimary)
        .sheet(isPresented: $isEditingPhoto) {
            ProfilePhotoEditor(ownerId: ownerId, userProfiles: userProfiles)
        }
        .onAppear {
            if let existing = userProfiles.profile(for: ownerId) {
                displayName = existing.displayName
                username = existing.username
            } else {
                displayName = fallbackName ?? ""
                username = ""
            }
        }
    }

    private func save() async {
        isSaving = true
        errorMessage = nil
        defer { isSaving = false }
        do {
            try await userProfiles.saveOwnProfile(
                userId: ownerId,
                username: username,
                displayName: displayName
            )
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

private struct MyPostPreviewSheet: View {
    let post: Post
    let onDeletePost: ((Post) async throws -> Void)?
    let onDeleted: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var confirmingDelete = false
    @State private var isDeleting = false
    @State private var errorMessage: String?

    var body: some View {
        VStack(spacing: 0) {
            DSBackHeader(title: "Post") { dismiss() }
                .padding(.horizontal, DSSpacing.lg)
                .padding(.top, DSSpacing.lg)
                .padding(.bottom, DSSpacing.md)

            ScrollView {
                VStack(alignment: .leading, spacing: DSSpacing.md) {
                    Color.clear
                        .aspectRatio(3 / 4, contentMode: .fit)
                        .overlay { PostArtwork(post: post, cornerRadius: DSRadius.lg) }
                        .clipShape(RoundedRectangle(cornerRadius: DSRadius.lg, style: .continuous))

                    if !post.caption.isEmpty {
                        Text(post.caption)
                            .font(DSFont.body)
                            .foregroundStyle(DSColor.textPrimary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    if let errorMessage {
                        Text(errorMessage)
                            .font(DSFont.search)
                            .foregroundStyle(DSColor.destructive)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    if onDeletePost != nil {
                        Button(role: .destructive) {
                            confirmingDelete = true
                        } label: {
                            if isDeleting {
                                ProgressView()
                                    .frame(maxWidth: .infinity)
                            } else {
                                Text("Delete Post")
                                    .foregroundStyle(DSColor.destructive)
                                    .frame(maxWidth: .infinity)
                            }
                        }
                        .buttonStyle(.ds(.secondary))
                        .disabled(isDeleting)
                        .padding(.top, DSSpacing.sm)
                        .accessibilityIdentifier("profile.postPreview.delete")
                    }
                }
                .padding(.horizontal, DSSpacing.lg)
                .padding(.bottom, DSSpacing.lg)
            }
        }
        .background(DSColor.background)
        .foregroundStyle(DSColor.textPrimary)
        .confirmationDialog("Delete this post?", isPresented: $confirmingDelete, titleVisibility: .visible) {
            Button("Delete Post", role: .destructive) {
                Task { await deletePost() }
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    private func deletePost() async {
        guard let onDeletePost else { return }
        isDeleting = true
        errorMessage = nil
        defer { isDeleting = false }
        do {
            try await onDeletePost(post)
            onDeleted(post.id)
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

#Preview("With posts") {
    NavigationStack {
        MyProfileView(
            name: "eric", pieceCount: 12, outfitCount: 3,
            model: MyProfileModel(ownerId: "user38483", service: DemoPostFunctions()),
            onSignOut: {}, onBack: {}
        )
    }
}

#Preview("Empty") {
    NavigationStack {
        MyProfileView(
            name: "eric", pieceCount: 1, outfitCount: 0,
            model: MyProfileModel(ownerId: "nobody", service: DemoPostFunctions()),
            onSignOut: {}, onBack: {}
        )
    }
}
