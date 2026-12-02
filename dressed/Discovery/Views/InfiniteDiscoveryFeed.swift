import Combine
import SwiftUI

private final class FeedExposureTracker {
    var postCounts: [String: Int] = [:]
    var authorCounts: [String: Int] = [:]

    func record(post: Post) {
        postCounts[post.id, default: 0] += 1
        authorCounts[post.authorId, default: 0] += 1
    }
}

/// Paginates supplied Post snapshots and displays artwork supplied by the caller.
struct InfiniteDiscoveryFeed<Artwork: View>: View {
    @StateObject private var model: ChronologicalFeedModel
    @Binding private var section: Int
    @State private var nearBottom = false
    @State private var frontFriendPostID: String?
    @State private var pageTask: Task<Void, Never>?
    @State private var itemsPost: Post?
    /// A sheet asked for from inside the preview. The preview closes first and the feed shows
    /// the sheet: a sheet stacked on the clear full-screen preview was torn down and presented
    /// again in a loop.
    @State private var pendingPreviewSheet: PreviewSheet?
    /// The preview to reopen when that sheet closes.
    @State private var previewToReopen: Post?
    @State private var selectedPost: Post?
    @State private var commentsPost: Post?
    @State private var lastCommentsPost: Post?
    @State private var commentService: any CommentService
    @State private var commentCounts: [String: Int] = [:]
    /// Likes on Debug sample friend posts stay on the device.
    @State private var sampleLikedIds: Set<String> = []
    @State private var sampleCommentService = DemoCommentService()
    @State private var previewPosts: [Post] = []
    @State private var localDeletedPostIds: Set<String> = []
    /// Posts whose photo could not be loaded. They leave the feed instead of showing a placeholder.
    @State private var unavailablePostIds: Set<String> = []
    private let externalDeletedPostIds: Binding<Set<String>>?
    @State private var refreshGeneration = 0
    @State private var dedicatedFriendsPosts: [Post] = []
    @State private var isLoadingFriendsPosts = false
    @State private var hasLoadedFriendsPosts = false
    @State private var friendsPostsError: String?
    @State private var friendsRefreshGeneration = 0
    @State private var exposureTracker = FeedExposureTracker()
    @State private var appliedPostExposureCounts: [String: Int] = [:]
    @State private var appliedAuthorExposureCounts: [String: Int] = [:]
    @State private var postPendingDelete: Post?
    @State private var previewPostPendingDelete: Post?
    @State private var postPendingReport: Post?
    @State private var previewPostPendingReport: Post?
    @State private var authorPendingBlock: String?
    @State private var previewAuthorPendingBlock: String?
    @State private var actionFeedback: String?
    @Binding private var showingCreate: Bool
    /// Set when the floating Search Styles button is tapped; the app shell presents the search sheet.
    @Binding private var isSearching: Bool
    @StateObject private var catalog = CatalogViewModel(service: DiscoveryCatalogSource.current)
    @ObservedObject private var postLikes: PostLikesViewModel
    @ObservedObject private var userProfiles: UserProfileStore
    @ObservedObject private var follows: FollowViewModel
    @ObservedObject private var moderation: ModerationViewModel
    private let hasFollowsFilter: Bool
    private let moderationEnabled: Bool
    private let postService: (any PostFunctions)?
    private let closetCategories: [ClothingCategory]
    private let onOpenProfile: ((String) -> Void)?
    private let canSharePreview: Bool
    private let authorId: String?
    private let publisher: (any PostPublishing)?
    private let compositionSource: (any PostCompositionSource)?
    private let artwork: (Post) -> Artwork
    private let ranker: FeedRanker
    private let contentFilter: DiscoveryContentFilter
    private let rankingContext: FeedRankingContext
    private let accent = DSColor.brand
    private let columns = [GridItem(.flexible(), spacing: DSSpacing.md), GridItem(.flexible(), spacing: DSSpacing.md)]

    init(
        loadPage: @escaping ChronologicalFeedModel.PageLoader,
        ranker: FeedRanker = FeedRanker(),
        rankingContext: FeedRankingContext = .chronological(),
        section: Binding<Int> = .constant(0),
        contentFilter: DiscoveryContentFilter = .all,
        showingCreate: Binding<Bool> = .constant(false),
        isSearching: Binding<Bool> = .constant(false),
        canSharePreview: Bool = false,
        commentService: (any CommentService)? = nil,
        authorId: String? = nil,
        publisher: (any PostPublishing)? = nil,
        compositionSource: (any PostCompositionSource)? = nil,
        postLikes: PostLikesViewModel,
        userProfiles: UserProfileStore? = nil,
        follows: FollowViewModel? = nil,
        moderation: ModerationViewModel? = nil,
        postService: (any PostFunctions)? = nil,
        closetCategories: [ClothingCategory] = [],
        externalDeletedPostIds: Binding<Set<String>>? = nil,
        onOpenProfile: ((String) -> Void)? = nil,
        @ViewBuilder artwork: @escaping (Post) -> Artwork
    ) {
        _model = StateObject(wrappedValue: ChronologicalFeedModel(loadPage: loadPage))
        self.ranker = ranker
        self.rankingContext = rankingContext
        self.artwork = artwork
        _section = section
        self.contentFilter = contentFilter
        _showingCreate = showingCreate
        _isSearching = isSearching
        self.canSharePreview = canSharePreview
        _commentService = State(initialValue: commentService ?? FirebaseCommentService())
        self.authorId = authorId
        self.publisher = publisher
        self.compositionSource = compositionSource
        self.postLikes = postLikes
        self.userProfiles = userProfiles ?? UserProfileStore(service: DiscoveryPostSource.currentUserProfiles)
        self.hasFollowsFilter = follows != nil
        self.follows = follows ?? FollowViewModel(ownerId: authorId ?? "preview_user", service: DemoFollowFunctions())
        self.moderationEnabled = moderation != nil
        self.moderation = moderation ?? ModerationViewModel(ownerId: authorId ?? "preview_user", service: DemoModerationFunctions())
        self.postService = postService
        self.closetCategories = closetCategories
        self.externalDeletedPostIds = externalDeletedPostIds
        self.onOpenProfile = onOpenProfile
    }

    private var allDeletedPostIds: Set<String> {
        localDeletedPostIds.union(externalDeletedPostIds?.wrappedValue ?? [])
    }

    private var visiblePreviewPosts: [Post] {
        let deleted = allDeletedPostIds
        return previewPosts.filter { !deleted.contains($0.id) && !(moderationEnabled && moderation.isBlocked($0.authorId)) }
    }

    private var remainingPosts: [Post] {
        let insertedIds = Set(previewPosts.map(\.id))
        let deleted = allDeletedPostIds
        return model.posts.filter {
            !insertedIds.contains($0.id)
                && !deleted.contains($0.id)
                && !unavailablePostIds.contains($0.id)
                && !(moderationEnabled && moderation.isBlocked($0.authorId))
        }
    }

    private var categoryAffinity: [ClothingCategory: Double] {
        guard !closetCategories.isEmpty else { return [:] }
        var counts: [ClothingCategory: Int] = [:]
        for category in closetCategories {
            counts[category, default: 0] += 1
        }
        guard let maxCount = counts.values.max(), maxCount > 0 else { return [:] }
        var affinity: [ClothingCategory: Double] = [:]
        for (category, count) in counts {
            affinity[category] = Double(count) / Double(maxCount)
        }
        return affinity
    }

    private var effectiveRankingContext: FeedRankingContext {
        var context = rankingContext
        if context.followedAuthorIDs.isEmpty, hasFollowsFilter {
            context.followedAuthorIDs = follows.followingIds
        }
        if context.categoryAffinity.isEmpty {
            context.categoryAffinity = categoryAffinity
        }
        if context.postExposureCounts.isEmpty {
            context.postExposureCounts = appliedPostExposureCounts
        }
        if context.authorExposureCounts.isEmpty {
            context.authorExposureCounts = appliedAuthorExposureCounts
        }
        return context
    }

    private var forYouPosts: [Post] {
        visiblePreviewPosts + ranker.rank(remainingPosts, context: effectiveRankingContext).map(\.post)
    }

    private var friendsAuthorIds: [String] {
        var ids = follows.followingIds
        if let authorId { ids.insert(authorId) }
        if moderationEnabled {
            ids = ids.filter { !moderation.isBlocked($0) }
        }
        return ids.sorted()
    }

    private var friendsQueryKey: String {
        "\(hasFollowsFilter)|\(follows.hasLoadedFollowing)|\(friendsAuthorIds.joined(separator: ","))|\(friendsRefreshGeneration)"
    }

    private var realFriendsPosts: [Post] {
        guard hasFollowsFilter else {
            return visiblePreviewPosts + remainingPosts
        }
        guard follows.hasLoadedFollowing else { return [] }
        let allowedAuthors = Set(friendsAuthorIds)
        let deleted = allDeletedPostIds
        var byId: [String: Post] = [:]
        for post in remainingPosts + dedicatedFriendsPosts + visiblePreviewPosts {
            guard allowedAuthors.contains(post.authorId),
                  !deleted.contains(post.id),
                  !unavailablePostIds.contains(post.id),
                  !(moderationEnabled && moderation.isBlocked(post.authorId)) else { continue }
            byId[post.id] = post
        }
        return byId.values.sorted {
            if $0.createdAt == $1.createdAt { return $0.id < $1.id }
            return $0.createdAt > $1.createdAt
        }
    }

    private var friendsPosts: [Post] {
        let real = realFriendsPosts
        #if DEBUG
        let postsSettled = postService != nil
            ? (hasLoadedFriendsPosts && !isLoadingFriendsPosts && friendsPostsError == nil)
            : (model.hasLoaded && !model.isLoading && model.errorMessage == nil)
        // Explicit mocked-session fixture only; real accounts keep an honest empty state.
        if DemoDataPolicy.allows("-seedFriendsFixture"), real.isEmpty, postsSettled,
           !hasFollowsFilter || follows.hasLoadedFollowing {
            return FriendsSampleFixtures.posts
        }
        #endif
        return real
    }

    private func isSample(_ post: Post) -> Bool {
        #if DEBUG
        FriendsSampleFixtures.isSample(post)
        #else
        false
        #endif
    }

    /// Sample posts use bundled photos; everything else uses the caller's artwork.
    @ViewBuilder private func postArtwork(_ post: Post) -> some View {
        if isSample(post) {
            DemoOutfitPhoto(post: post)
        } else {
            artwork(post)
        }
    }

    private func comments(for post: Post) -> any CommentService {
        isSample(post) ? sampleCommentService : commentService
    }

    private var loadedAuthorIds: [String] {
        (previewPosts + model.posts + dedicatedFriendsPosts).map(\.authorId)
    }

    private var showFriendsEmptyState: Bool {
        let postsSettled = postService != nil
            ? (hasLoadedFriendsPosts && !isLoadingFriendsPosts && friendsPostsError == nil)
            : (model.hasLoaded && !model.isLoading && model.errorMessage == nil)
        return section == 1
            && friendsPosts.isEmpty
            && postsSettled
            && hasFollowsFilter
            && follows.hasLoadedFollowing
    }

    private var frontFriendIndex: Int {
        friendsPosts.firstIndex { $0.id == frontFriendPostID } ?? 0
    }

    var body: some View {
        GeometryReader { viewport in
            if section == 0 {
                forYouGrid
            } else {
                friendsPage(viewport: viewport.size)
            }
        }
        .background(DSColor.background)
        .environment(\.postArtworkUnavailable, PostArtworkUnavailableAction { id in
            unavailablePostIds.insert(id)
        })
        .tint(accent)
        .preferredColorScheme(.light)
        .navigationTitle("Discovery")
        .navigationBarTitleDisplayMode(.inline)
        .task { await model.loadInitial() }
        .task { catalog.search(query: "", category: nil) }
        .task(id: friendsQueryKey) { await loadFriendsPosts() }
        .task(id: loadedAuthorIds) {
            await userProfiles.loadIfNeeded(userIds: loadedAuthorIds)
        }
        .onChange(of: section) { _, newSection in
            if newSection == 0 {
                appliedPostExposureCounts = exposureTracker.postCounts
                appliedAuthorExposureCounts = exposureTracker.authorCounts
            } else if newSection == 1, hasFollowsFilter {
                if !follows.hasLoadedFollowing, !follows.isLoadingFollowing {
                    Task { await follows.loadFollowing() }
                } else if friendsPostsError != nil {
                    friendsRefreshGeneration += 1
                }
            }
        }
        .overlay(alignment: .bottom) {
            // Same pill on both sections; the Friends rail is shortened to end above it.
            DSFloatingSearchButton(title: DiscoverySearchOverlay.buttonTitle) { isSearching = true }
                .accessibilityIdentifier("discovery.searchButton")
                .padding(.horizontal, DSSpacing.lg)
                .padding(.bottom, DSSpacing.sm)
        }
        .onAppear { loadNextPageIfNeeded() }
        // The Friends rail pages sideways, so vertical scrolling alone cannot request more posts.
        .onChange(of: frontFriendPostID) { loadNextPageIfNeeded() }
        .onChange(of: model.isLoading) { loadNextPageIfNeeded() }
        .onDisappear { pageTask?.cancel() }
        .navigationDestination(isPresented: $showingCreate) {
            OOTDCreatePostView(canShare: canSharePreview || (publisher != nil && authorId != nil), isDemo: canSharePreview, source: compositionSource) { draft in
                let post: Post
                if let publisher, let authorId {
                    post = try await publisher.publish(draft: draft, authorId: authorId)
                } else {
                    post = draft.post(authorId: authorId ?? "preview_user")
                }
                FirebasePublishedPostImageLoader.cache(draft: draft, post: post)
                previewPosts.removeAll { $0.id == post.id }
                previewPosts.insert(post, at: 0)
                frontFriendPostID = post.id
                section = 1
                showingCreate = false
            }
        }
        .sheet(item: $itemsPost, onDismiss: reopenPreviewIfNeeded) { post in
            PublishedOutfitDetailsView(post: post)
        }
        .sheet(item: $commentsPost, onDismiss: {
            refreshDismissedCommentCount()
            reopenPreviewIfNeeded()
        }) { post in
            PostCommentsSheet(
                postId: post.id,
                service: comments(for: post),
                userProfiles: userProfiles,
                moderation: moderationEnabled ? moderation : nil,
                follows: hasFollowsFilter ? follows : nil,
                onOpenProfile: onOpenProfile.map { cb in
                    { userId in
                        previewToReopen = nil
                        cb(userId)
                    }
                }
            )
        }
        .fullScreenCover(item: $selectedPost, onDismiss: showPendingPreviewSheet) { post in
            OutfitPreviewOverlay(onClose: closePreview) {
                friendCard(post, inPreview: true)
                    .environment(\.postArtworkShowsWholePhoto, true)
            }
            .modifier(
                postActionDialogs(
                    deletePost: $previewPostPendingDelete,
                    reportPost: $previewPostPendingReport,
                    blockAuthor: $previewAuthorPendingBlock
                )
            )
            .tint(accent)
            .presentationBackground(.clear)
        }
        .modifier(
            postActionDialogs(
                deletePost: $postPendingDelete,
                reportPost: $postPendingReport,
                blockAuthor: $authorPendingBlock
            )
        )
        .alert(
            "Notice",
            isPresented: Binding(
                get: { actionFeedback != nil },
                set: { if !$0 { actionFeedback = nil } }
            )
        ) {
            Button("OK", role: .cancel) { actionFeedback = nil }
        } message: {
            Text(actionFeedback ?? "")
        }
    }

    /// The preview animates itself, so its cover appears and disappears without the system slide.
    private func openPreview(_ post: Post) {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { selectedPost = post }
    }

    private enum PreviewSheet {
        case items(Post)
        case comments(Post)
    }

    private func openFromPreview(_ sheet: PreviewSheet) {
        pendingPreviewSheet = sheet
        closePreview()
    }

    private func showPendingPreviewSheet() {
        guard let sheet = pendingPreviewSheet else { return }
        pendingPreviewSheet = nil
        switch sheet {
        case .items(let post):
            previewToReopen = post
            itemsPost = post
        case .comments(let post):
            previewToReopen = post
            commentsPost = post
        }
    }

    private func reopenPreviewIfNeeded() {
        guard let post = previewToReopen else { return }
        previewToReopen = nil
        openPreview(post)
    }

    private func closePreview() {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { selectedPost = nil }
    }

    private var forYouGrid: some View {
        ScrollView {
            LazyVStack(spacing: DSSpacing.lg) {
                LazyVGrid(columns: columns, spacing: DSSpacing.md) {
                    ForEach(forYouEntries) { entry in
                        switch entry {
                        case .post(let post):
                            Button { openPreview(post) } label: {
                                // Fixed square first, photo filling it, so every tile is the same size
                                // whatever the photo's own proportions.
                                Color.clear
                                    .aspectRatio(1, contentMode: .fit)
                                    .overlay { postArtwork(post) }
                                    .clipShape(RoundedRectangle(cornerRadius: DSRadius.lg, style: .continuous))
                            }
                            .buttonStyle(.dsPress(0.98))
                            .accessibilityLabel("\(post.caption), by \(userProfiles.displayName(for: post.authorId))")
                            .accessibilityIdentifier("infinite.post.\(post.id)")
                            .onAppear { exposureTracker.record(post: post) }
                        case .product(let product):
                            DiscoveryRetailPhotoTile(product: product)
                        }
                    }
                }
                filteredEmptyState
                footer
            }
            .padding(.horizontal, DSSpacing.lg)
            .padding(.top, DSSpacing.md)
            .padding(.bottom, DSFloatingSearchButton.height + 2 * DSSpacing.lg)
        }
        .accessibilityIdentifier("infinite.scroll")
        .onScrollGeometryChange(for: CGFloat?.self) { geometry in
            geometry.visibleRect.maxY >= geometry.contentSize.height - 240
                ? geometry.contentSize.height
                : nil
        } action: { _, nearBottomContentHeight in
            nearBottom = nearBottomContentHeight != nil
            loadNextPageIfNeeded()
        }
        .refreshable {
            // Await a separately owned task, as in the working manual preview.
            let refreshTask = Task { @MainActor in
                appliedPostExposureCounts = exposureTracker.postCounts
                appliedAuthorExposureCounts = exposureTracker.authorCounts
                postLikes.reset()
                commentCounts = [:]
                refreshGeneration += 1
                await model.refresh()
            }
            await refreshTask.value
        }
    }

    /// Friends only swipes sideways, so there is no vertical scroll view around the rail.
    @ViewBuilder
    private func friendsPage(viewport: CGSize) -> some View {
        if hasFollowsFilter, !follows.hasLoadedFollowing {
            if let error = follows.errorMessage, !follows.isLoadingFollowing {
                DSEmptyState(
                    icon: "TablerAlertTriangle",
                    title: "Couldn’t load friends",
                    message: error,
                    actionTitle: "Try Again"
                ) {
                    Task { await follows.loadFollowing() }
                }
                .accessibilityIdentifier("friends.error")
                .padding(DSSpacing.lg)
            } else {
                ProgressView("Loading friends…")
                    .font(DSFont.search)
                    .foregroundStyle(DSColor.textMuted)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityIdentifier("friends.loading")
            }
        } else if isLoadingFriendsPosts, friendsPosts.isEmpty {
            ProgressView("Loading outfits…")
                .font(DSFont.search)
                .foregroundStyle(DSColor.textMuted)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityIdentifier("friends.loading")
        } else if let error = friendsPostsError, friendsPosts.isEmpty {
            DSEmptyState(
                icon: "TablerAlertTriangle",
                title: "Couldn’t load friends’ posts",
                message: error,
                actionTitle: "Try Again"
            ) {
                friendsRefreshGeneration += 1
            }
            .accessibilityIdentifier("friends.error")
            .padding(DSSpacing.lg)
        } else if showFriendsEmptyState {
            if follows.followingIds.isEmpty {
                DSEmptyState(
                    icon: "TablerUsers",
                    title: "No friends yet",
                    message: "Follow people to see their outfits here.",
                    actionTitle: "Find People"
                ) {
                    isSearching = true
                }
                .accessibilityIdentifier("friends.empty")
                .padding(DSSpacing.lg)
            } else {
                DSEmptyState(
                    icon: "TablerUsers",
                    title: "No friends’ posts yet",
                    message: "When people you follow share outfits, they’ll appear here.",
                    actionTitle: "Refresh"
                ) {
                    friendsRefreshGeneration += 1
                }
                .accessibilityIdentifier("friends.empty")
                .padding(DSSpacing.lg)
            }
        } else if !friendsPosts.isEmpty {
            friendsRail(viewport: viewport)
                .padding(.top, DSSpacing.xs)
                .frame(maxHeight: .infinity, alignment: .top)
                .overlay(alignment: .bottom) {
                    if model.errorMessage != nil {
                        footer.background(DSColor.background)
                    }
                }
        } else {
            footer
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    /// A filter that leaves nothing to show says so instead of leaving a blank grid.
    @ViewBuilder private var filteredEmptyState: some View {
        let catalogSettled: Bool = {
            switch catalog.state {
            case .loaded, .failed: true
            default: false
            }
        }()
        if contentFilter == .products, catalogSettled, forYouEntries.isEmpty {
            DSEmptyState(icon: "TablerHanger2", title: "No products yet", message: "Check back soon for new pieces.")
                .accessibilityIdentifier("infinite.filter.empty")
        } else if contentFilter == .posts, model.hasLoaded, !model.isLoading, model.errorMessage == nil, forYouEntries.isEmpty {
            DSEmptyState(icon: "TablerPhoto", title: "No posts yet", message: "Post an outfit or check back later.")
                .accessibilityIdentifier("infinite.filter.empty")
        }
    }

    @ViewBuilder private var footer: some View {
        if model.isLoading {
            ProgressView(model.isRefreshing ? "Refreshing…" : "Loading outfits…")
                .font(DSFont.search)
                .foregroundStyle(DSColor.textMuted)
                .padding(DSSpacing.lg)
                .accessibilityIdentifier("infinite.loading")
        } else if let message = model.errorMessage {
            VStack(spacing: DSSpacing.md) {
                Text(message)
                    .font(DSFont.body)
                    .foregroundStyle(DSColor.textMuted)
                    .multilineTextAlignment(.center)
                Button("Try Again") { Task { await model.retry() } }
                    .buttonStyle(.ds(.primary))
                    .accessibilityIdentifier("infinite.retry")
            }
            .padding(DSSpacing.lg)
        } else if contentFilter != .products,
                  model.hasLoaded && !model.hasMore && remainingPosts.isEmpty && visiblePreviewPosts.isEmpty {
            DSEmptyState(
                icon: "TablerHanger2",
                title: "No outfits yet",
                message: "Post an outfit or check back later."
            )
            .accessibilityIdentifier("infinite.end")
        }
    }

    private enum GridEntry: Identifiable {
        case post(Post)
        case product(CatalogProduct)

        var id: String {
            switch self {
            case .post(let post): "post.\(post.id)"
            case .product(let product): "product.\(product.id)"
            }
        }
    }

    /// Outfit photos with a retailer photo after every two outfits, while retailer products last.
    /// The header's filter can narrow this to outfit photos (posts) or catalog cutouts (products) only.
    private var forYouEntries: [GridEntry] {
        var loadedProducts: [CatalogProduct] = []
        if case .loaded(let loaded) = catalog.state { loadedProducts = loaded }
        switch contentFilter {
        case .posts: return forYouPosts.map(GridEntry.post)
        case .products: return DiscoveryRetailPhotos.browse(loadedProducts).map(GridEntry.product)
        case .all: break
        }
        var products = DiscoveryRetailPhotos.featured(loadedProducts)
        var entries: [GridEntry] = []
        for (index, post) in forYouPosts.enumerated() {
            entries.append(.post(post))
            if index % 2 == 1, !products.isEmpty { entries.append(.product(products.removeFirst())) }
        }
        return entries + products.map(GridEntry.product)
    }

    private func refreshDismissedCommentCount() {
        guard let post = lastCommentsPost else { return }
        lastCommentsPost = nil
        Task { await refreshCommentCount(post, force: true) }
    }

    private func loadNextPageIfNeeded() {
        let wantsMore = section == 0 ? nearBottom : frontFriendIndex >= friendsPosts.count - 3
        guard wantsMore, model.hasMore, !model.isLoading, model.errorMessage == nil else { return }
        pageTask = Task { @MainActor in await model.loadMore() }
    }

    /// Friends posts as a swipeable closet rail.
    private func friendsRail(viewport: CGSize) -> some View {
        // Fill the screen apart from the padding above the rail and the floating search pill below it.
        let height = max(380, viewport.height - DSSpacing.xs - Self.searchPillClearance)
        return ClosetRail(items: friendsPosts, currentID: $frontFriendPostID, width: viewport.width, height: height) { post, isFront in
            friendCard(post, isFront: isFront)
        }
    }

    /// Room under the Friends rail for the floating search pill and the gaps around it.
    private static var searchPillClearance: CGFloat {
        DSFloatingSearchButton.height + DSSpacing.sm + DSSpacing.lg
    }

    private func friendCard(_ post: Post, inPreview: Bool = false, isFront: Bool = true) -> some View {
        let sample = isSample(post)
        let like = postLikes.state(for: post)
        let sampleLiked = sampleLikedIds.contains(post.id)
        let likeCount = sample ? Self.sampleLikeBase(post) + (sampleLiked ? 1 : 0) : like.likeCount
        let isLiked = sample ? sampleLiked : like.isLiked
        let commentCount = commentCounts[post.id] ?? 0
        let isOwnPost = authorId != nil && post.authorId == authorId
        let canModerate = !isOwnPost && moderationEnabled && !sample
        let canFollow = !isOwnPost && hasFollowsFilter && !sample
        return DSPostCard(
            handle: userProfiles.handle(for: post.authorId),
            date: Self.dateLabel(post.createdAt),
            caption: post.caption,
            commentCount: commentCount,
            commentCountText: commentCount >= 50 ? "50+" : nil,
            likeCount: likeCount,
            isLiked: isLiked,
            isLikeEnabled: sample || (like.isLoaded && !like.isPending && !like.isRemoved),
            likeLabel: isLiked ? "Unlike outfit" : "Like outfit",
            shopID: "infinite.items.\(post.id)",
            commentID: "infinite.comments.\(post.id)",
            likeID: "ootd.like.\(post.id)",
            errorMessage: sample ? nil : like.errorMessage,
            onShop: { if inPreview { openFromPreview(.items(post)) } else { itemsPost = post } },
            onComment: {
                lastCommentsPost = post
                if inPreview { openFromPreview(.comments(post)) } else { commentsPost = post }
            },
            onLike: {
                if sample {
                    if sampleLiked { sampleLikedIds.remove(post.id) } else { sampleLikedIds.insert(post.id) }
                } else {
                    postLikes.toggle(post: post)
                }
            },
            onRetryLike: like.isRemoved || sample ? nil : { postLikes.retry(post: post) },
            // Sample friends have no real profile to open.
            onAuthorTap: sample ? nil : onOpenProfile.map { cb in
                {
                    if inPreview { selectedPost = nil }
                    cb(post.authorId)
                }
            },
            isOwnPost: isOwnPost,
            isFront: isFront,
            photoAspectRatio: nil,
            isPhotoInset: true,
            photoSizesItself: inPreview,
            onDelete: isOwnPost ? {
                if inPreview { previewPostPendingDelete = post } else { postPendingDelete = post }
            } : nil,
            onReport: canModerate ? {
                if inPreview { previewPostPendingReport = post } else { postPendingReport = post }
            } : nil,
            onBlockAuthor: canModerate ? {
                if inPreview { previewAuthorPendingBlock = post.authorId } else { authorPendingBlock = post.authorId }
            } : nil,
            isFollowingAuthor: follows.isFollowing(post.authorId),
            followsYou: follows.isFollower(post.authorId),
            isFollowPending: follows.pendingTargetIds.contains(post.authorId),
            showInlineFollow: inPreview && canFollow,
            onToggleFollow: canFollow ? {
                Task { await toggleFollowFromCard(authorId: post.authorId) }
            } : nil
        ) {
            postArtwork(post)
        }
        .task(id: "\(post.id)|\(refreshGeneration)") { await refreshCommentCount(post) }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("infinite.card.\(post.id)")
        .task(id: "\(post.id)|\(refreshGeneration)") {
            if !sample { await postLikes.loadIfNeeded(post: post) }
        }
    }

    private func postActionDialogs(
        deletePost: Binding<Post?>,
        reportPost: Binding<Post?>,
        blockAuthor: Binding<String?>
    ) -> PostActionDialogsModifier {
        PostActionDialogsModifier(
            deletePost: deletePost,
            reportPost: reportPost,
            blockAuthor: blockAuthor,
            handleForAuthor: { userProfiles.handle(for: $0) },
            onConfirmDelete: { post in
                Task { await delete(post: post) }
            },
            onConfirmReport: { post, reason in
                Task { await report(post: post, reason: reason) }
            },
            onConfirmBlock: { targetUserId in
                Task { await block(userId: targetUserId) }
            }
        )
    }

    private func delete(post: Post) async {
        do {
            if let postService {
                try await postService.deletePost(id: post.id)
            }
            localDeletedPostIds.insert(post.id)
            externalDeletedPostIds?.wrappedValue.insert(post.id)
            previewPosts.removeAll { $0.id == post.id }
            if selectedPost?.id == post.id {
                selectedPost = nil
            }
        } catch {
            actionFeedback = error.localizedDescription
        }
    }

    private func report(post: Post, reason: String) async {
        guard moderationEnabled else { return }
        let succeeded = await moderation.report(
            targetType: .post,
            targetId: post.id,
            postId: post.id,
            reason: reason
        )
        if succeeded {
            actionFeedback = "Thanks for letting us know. We've received your report."
        } else if let error = moderation.errorMessage {
            actionFeedback = error
        }
    }

    private func loadFriendsPosts() async {
        guard hasFollowsFilter, follows.hasLoadedFollowing, let postService else { return }
        let authorIds = friendsAuthorIds
        guard !authorIds.isEmpty else {
            dedicatedFriendsPosts = []
            friendsPostsError = nil
            hasLoadedFriendsPosts = true
            return
        }
        isLoadingFriendsPosts = true
        friendsPostsError = nil
        defer { isLoadingFriendsPosts = false }
        do {
            let fetched = try await postService.fetchPosts(authorIds: authorIds)
            guard !Task.isCancelled else { return }
            dedicatedFriendsPosts = fetched
            hasLoadedFriendsPosts = true
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled else { return }
            friendsPostsError = "Friends’ posts couldn’t load. Check your connection and try again."
        }
    }

    private func toggleFollowFromCard(authorId targetUserId: String) async {
        guard hasFollowsFilter else { return }
        await follows.toggleFollow(targetUserId: targetUserId)
        if let error = follows.errorMessage {
            actionFeedback = error
        }
    }

    private func block(userId targetUserId: String) async {
        guard moderationEnabled else { return }
        await moderation.block(userId: targetUserId)
        if moderation.isBlocked(targetUserId), hasFollowsFilter {
            if follows.isFollowing(targetUserId) {
                await follows.unfollow(targetUserId: targetUserId)
            }
            if follows.isFollower(targetUserId) {
                await follows.removeFollower(userId: targetUserId)
            }
        }
        if selectedPost?.authorId == targetUserId {
            selectedPost = nil
        }
        if let error = moderation.errorMessage {
            actionFeedback = error
        }
    }

    private static func dateLabel(_ date: Date) -> String {
        let c = Calendar.current.dateComponents([.month, .day, .year], from: date)
        return String(format: "%02d.%02d.%02d", c.month ?? 0, c.day ?? 0, (c.year ?? 0) % 100)
    }

    // shortcut: counts via bounded fetch(postId:); upgrade to count() or denormalized commentCount when feed grows.
    private func refreshCommentCount(_ post: Post, force: Bool = false) async {
        guard force || commentCounts[post.id] == nil else { return }
        if let fetched = try? await comments(for: post).fetch(postId: post.id) { commentCounts[post.id] = fetched.count }
    }

    /// A stable, believable like count for a sample post.
    private static func sampleLikeBase(_ post: Post) -> Int {
        post.id.unicodeScalars.reduce(0) { ($0 * 31 + Int($1.value)) % 97 } % 40 + 4
    }
}

private struct PostActionDialogsModifier: ViewModifier {
    @Binding var deletePost: Post?
    @Binding var reportPost: Post?
    @Binding var blockAuthor: String?
    let handleForAuthor: (String) -> String
    let onConfirmDelete: (Post) -> Void
    let onConfirmReport: (Post, String) -> Void
    let onConfirmBlock: (String) -> Void

    private static let reportReasons = [
        "Spam or misleading",
        "Inappropriate content",
        "Harassment or hate",
        "Copyright or impersonation"
    ]

    func body(content: Content) -> some View {
        content
            .confirmationDialog(
                "Delete post?",
                isPresented: Binding(
                    get: { deletePost != nil },
                    set: { if !$0 { deletePost = nil } }
                ),
                titleVisibility: .visible,
                presenting: deletePost
            ) { post in
                Button("Delete Post", role: .destructive) {
                    deletePost = nil
                    onConfirmDelete(post)
                }
                Button("Cancel", role: .cancel) {
                    deletePost = nil
                }
            } message: { _ in
                Text("This permanently removes the post from Discovery.")
            }
            .confirmationDialog(
                "Report post",
                isPresented: Binding(
                    get: { reportPost != nil },
                    set: { if !$0 { reportPost = nil } }
                ),
                titleVisibility: .visible,
                presenting: reportPost
            ) { post in
                ForEach(Self.reportReasons, id: \.self) { reason in
                    Button(reason) {
                        reportPost = nil
                        onConfirmReport(post, reason)
                    }
                }
                Button("Cancel", role: .cancel) {
                    reportPost = nil
                }
            } message: { _ in
                Text("Choose a reason for reporting this post.")
            }
            .confirmationDialog(
                blockAuthor.map { "Block \(handleForAuthor($0))?" } ?? "Block user?",
                isPresented: Binding(
                    get: { blockAuthor != nil },
                    set: { if !$0 { blockAuthor = nil } }
                ),
                titleVisibility: .visible,
                presenting: blockAuthor
            ) { targetUserId in
                Button("Block User", role: .destructive) {
                    blockAuthor = nil
                    onConfirmBlock(targetUserId)
                }
                Button("Cancel", role: .cancel) {
                    blockAuthor = nil
                }
            } message: { _ in
                Text("You won’t see their posts or comments.")
            }
    }
}

extension InfiniteDiscoveryFeed where Artwork == DemoOutfitPhoto {
    static func demo(
        failSecondPage: Bool = false,
        authorId: String? = "preview_user",
        section: Binding<Int> = .constant(0),
        contentFilter: DiscoveryContentFilter = .all,
        showingCreate: Binding<Bool> = .constant(false),
        isSearching: Binding<Bool> = .constant(false),
        compositionSource: (any PostCompositionSource)? = nil,
        postLikes: PostLikesViewModel,
        userProfiles: UserProfileStore? = nil,
        follows: FollowViewModel? = nil,
        moderation: ModerationViewModel? = nil,
        closetCategories: [ClothingCategory] = [],
        deletedPostIds: Binding<Set<String>>? = nil,
        onOpenProfile: ((String) -> Void)? = nil
    ) -> Self {
        let fixtures = InfiniteFeedFixtures(failSecondPage: failSecondPage)
        return Self(
            loadPage: fixtures.loadPage,
            section: section,
            contentFilter: contentFilter,
            showingCreate: showingCreate,
            isSearching: isSearching,
            canSharePreview: true,
            commentService: DemoCommentService(),
            authorId: authorId,
            compositionSource: compositionSource,
            postLikes: postLikes,
            userProfiles: userProfiles,
            follows: follows,
            moderation: moderation,
            closetCategories: closetCategories,
            externalDeletedPostIds: deletedPostIds,
            onOpenProfile: onOpenProfile
        ) { post in
            DemoOutfitPhoto(post: post)
        }
    }
}

extension InfiniteDiscoveryFeed where Artwork == PostArtwork {
    static func live(
        service: any PostFunctions = DiscoveryPostSource.current,
        publisher: (any PostPublishing)? = nil,
        authorId: String,
        section: Binding<Int> = .constant(0),
        contentFilter: DiscoveryContentFilter = .all,
        showingCreate: Binding<Bool> = .constant(false),
        isSearching: Binding<Bool> = .constant(false),
        compositionSource: (any PostCompositionSource)? = nil,
        postLikes: PostLikesViewModel,
        userProfiles: UserProfileStore? = nil,
        follows: FollowViewModel? = nil,
        moderation: ModerationViewModel? = nil,
        closetCategories: [ClothingCategory] = [],
        deletedPostIds: Binding<Set<String>>? = nil,
        onOpenProfile: ((String) -> Void)? = nil
    ) -> Self {
        Self(
            loadPage: { cursor in
                let decodedCursor = cursor.flatMap(Self.decodeCursor)
                let page = try await service.fetchPostPage(after: decodedCursor)
                return FeedPage(posts: page.posts, nextCursor: page.nextCursor.map(Self.encodeCursor), removedPostIDs: [])
            },
            section: section,
            contentFilter: contentFilter,
            showingCreate: showingCreate,
            isSearching: isSearching,
            authorId: authorId,
            publisher: publisher ?? FirebasePostPublisher(),
            compositionSource: compositionSource,
            postLikes: postLikes,
            userProfiles: userProfiles,
            follows: follows,
            moderation: moderation,
            postService: service,
            closetCategories: closetCategories,
            externalDeletedPostIds: deletedPostIds,
            onOpenProfile: onOpenProfile
        ) { post in
            PostArtwork(post: post)
        }
    }

    nonisolated private static func encodeCursor(_ cursor: PostPageCursor) -> String {
        "\(cursor.createdAt.timeIntervalSince1970)|\(cursor.id)"
    }

    nonisolated private static func decodeCursor(_ value: String) -> PostPageCursor? {
        guard let separator = value.firstIndex(of: "|"),
              let seconds = TimeInterval(value[..<separator]) else { return nil }
        let id = String(value[value.index(after: separator)...])
        guard isValidFirestoreDocumentId(id) else { return nil }
        return PostPageCursor(createdAt: Date(timeIntervalSince1970: seconds), id: id)
    }
}

#Preview("Infinite scroll · For You & Friends") {
    NavigationStack {
        InfiniteDiscoveryFeed.demo(
            postLikes: PostLikesViewModel(ownerId: "preview", service: DemoPostLikeFunctions())
        )
    }
}

#Preview("Infinite scroll · Retry scenario") {
    NavigationStack {
        InfiniteDiscoveryFeed.demo(
            failSecondPage: true,
            postLikes: PostLikesViewModel(ownerId: "preview", service: DemoPostLikeFunctions())
        )
    }
}
