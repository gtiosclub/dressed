import SwiftUI

struct ContentView: View {
    @StateObject private var session: SessionViewModel

    init(session: SessionViewModel) {
        _session = StateObject(wrappedValue: session)
    }

    var body: some View {
        Group {
            switch session.state {
            case .checking:
                ProgressView("Signing you in…")

            case .signedOut:
                Authentication(session: session)

            case .signedIn(let userId):
                SignedInRoot(session: session, userId: userId)
                    .id(userId)
            }
        }
    }
}

/// Shows avatar onboarding once per account on this device, then the tabs.
private struct SignedInRoot: View {
    @ObservedObject var session: SessionViewModel
    let userId: String

    @State private var showsOnboarding: Bool
    @State private var isSignInBootstrapComplete = false

    init(session: SessionViewModel, userId: String) {
        self.session = session
        self.userId = userId
        _showsOnboarding = State(initialValue: AvatarOnboardingStore.needsOnboarding(ownerId: userId))
    }

    var body: some View {
        Group {
            if showsOnboarding {
                if isSignInBootstrapComplete {
                    AvatarOnboardingView(
                        ownerId: userId,
                        creator: AvatarOnboardingStore.creator(ownerId: userId),
                        onFinish: {
                            withAnimation(.easeOut(duration: 0.25)) { showsOnboarding = false }
                        }
                    )
                    .transition(.opacity)
                } else {
                    ProgressView("Syncing your avatar and outfits…")
                }
            } else {
                AppTabs(session: session, userId: userId)
                    .transition(.opacity)
            }
        }
        .task(id: userId) {
            isSignInBootstrapComplete = false
            defer { isSignInBootstrapComplete = true }
            AlignedOutfitCloudCache.resetSessionHydrateGate(ownerId: userId)
            _ = await TryOnCloudSync.restoreLocalAvatarIfNeeded(ownerId: userId)
            let hasLocalAvatar = await TryOnLibrary(ownerId: userId).snapshot().avatar != nil
            if hasLocalAvatar {
                AvatarOnboardingStore(ownerId: userId).markComplete()
                withAnimation(.easeOut(duration: 0.25)) { showsOnboarding = false }
            }
            _ = await AlignedOutfitCloudCache.reinstallHydrateFromL2(ownerId: userId, reason: "sign-in")
        }
    }
}

private struct AppTabs: View {
    @ObservedObject var session: SessionViewModel
    let userId: String

    @StateObject private var closet: PrototypeClosetStore
    @StateObject private var postLikes: PostLikesViewModel
    @StateObject private var profile: MyProfileModel
    @StateObject private var userProfiles: UserProfileStore
    @StateObject private var follows: FollowViewModel
    @StateObject private var moderation: ModerationViewModel

    @Environment(\.scenePhase) private var scenePhase

    @State private var selectedTab: Int
    @State private var tabBeforeCamera = 0
    @State private var isKeyboardVisible = false
    @State private var isCreatingPost = false
    @State private var discoverySection = 0
    @State private var discoveryFilter = DiscoveryContentFilter.posts
    @State private var isSearchingDiscovery = false
    @State private var discoveryPath: [DiscoveryRoute] = []
    @State private var deletedPostIds: Set<String> = []
    @State private var isSearchingCloset = false
    @State private var closetSearchText = ""
    /// Goes up with each outfit import; the closet restarts on its Outfits chip.
    @State private var outfitImports = 0
    /// Set when an import is saved; applied once the review cover has closed, because a tab
    /// change made while the full-screen cover is still up doesn't stick.
    @State private var closetReturnAfterImport: ClosetReturn?
    @State private var signOutError: String?
    @State private var pendingSharedImage: ReviewImage?
    @State private var presentedSharedId: String?
    @State private var deferredSharedId: String?
    @State private var sharedImageError: String?

    @State private var pendingSharedLink: ReviewProductLink?
    @State private var presentedSharedLinkId: String?
    @State private var deferredSharedLinkId: String?

    @StateObject private var studio: OutfitStudioModel
    @StateObject private var outfits: PrototypeOutfitStore

    init(session: SessionViewModel, userId: String) {
        self.session = session
        self.userId = userId
        _studio = StateObject(wrappedValue: OutfitStudioModel(ownerId: userId))
        _outfits = StateObject(wrappedValue: PrototypeOutfitStore(ownerId: userId))

        _closet = StateObject(
            wrappedValue: PrototypeClosetStore(ownerId: userId)
        )
        _postLikes = StateObject(wrappedValue: PostLikesViewModel(
            ownerId: userId,
            service: DiscoveryPostSource.currentPostLikes
        ))
        _profile = StateObject(wrappedValue: MyProfileModel(ownerId: userId, service: DiscoveryPostSource.current))
        _userProfiles = StateObject(wrappedValue: UserProfileStore(service: DiscoveryPostSource.currentUserProfiles))
        _follows = StateObject(wrappedValue: FollowViewModel(ownerId: userId, service: DiscoveryPostSource.currentFollows))
        _moderation = StateObject(wrappedValue: ModerationViewModel(ownerId: userId, service: DiscoveryPostSource.currentModeration))

        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        _selectedTab = State(initialValue: arguments.contains("-showCamera") ? 2 :
            (arguments.contains("-showCatalog") || arguments.contains("-showDiscovery") ? 1 : 0))
        _discoverySection = State(initialValue: arguments.contains("-showOOTD") ? 1 : 0)
        #else
        _selectedTab = State(initialValue: 0)
        #endif
    }

    private var postCompositionSource: any PostCompositionSource {
        LocalPostCompositionSource(ownerId: userId, closet: closet, outfits: outfits)
    }

    private func openProfile(_ authorId: String) {
        let route: DiscoveryRoute = authorId == userId ? .myProfile : .authorProfile(authorId)
        if discoveryPath.last != route {
            discoveryPath.append(route)
        }
    }

    @ViewBuilder private var ootdFeed: some View {
        let categories = closet.items.map(\.category)
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        if DiscoveryPostSource.isDemo {
            InfiniteDiscoveryFeed.demo(
                failSecondPage: arguments.contains("-failDiscoveryPage"),
                authorId: userId,
                section: $discoverySection,
                contentFilter: discoveryFilter,
                showingCreate: $isCreatingPost,
                isSearching: $isSearchingDiscovery,
                compositionSource: postCompositionSource,
                postLikes: postLikes,
                userProfiles: userProfiles,
                follows: follows,
                moderation: moderation,
                closetCategories: categories,
                deletedPostIds: $deletedPostIds,
                onOpenProfile: openProfile
            )
        } else {
            InfiniteDiscoveryFeed.live(
                authorId: userId,
                section: $discoverySection,
                contentFilter: discoveryFilter,
                showingCreate: $isCreatingPost,
                isSearching: $isSearchingDiscovery,
                compositionSource: postCompositionSource,
                postLikes: postLikes,
                userProfiles: userProfiles,
                follows: follows,
                moderation: moderation,
                closetCategories: categories,
                deletedPostIds: $deletedPostIds,
                onOpenProfile: openProfile
            )
        }
        #else
        InfiniteDiscoveryFeed.live(
            authorId: userId,
            section: $discoverySection,
            contentFilter: discoveryFilter,
            showingCreate: $isCreatingPost,
            isSearching: $isSearchingDiscovery,
            compositionSource: postCompositionSource,
            postLikes: postLikes,
            userProfiles: userProfiles,
            follows: follows,
            moderation: moderation,
            closetCategories: categories,
            deletedPostIds: $deletedPostIds,
            onOpenProfile: openProfile
        )
        #endif
    }

    var body: some View {
        // The system tab bar is hidden; DSTabBar sits below the tabs so their content ends above it.
        VStack(spacing: 0) {
            TabView(selection: $selectedTab) {

                // MARK: - My Closet

                NavigationStack {
                    PrototypeClosetView(
                        closet: closet,
                        outfits: outfits,
                        ownerId: userId,
                        isSearching: $isSearchingCloset,
                        searchText: $closetSearchText,
                        startsOnOutfits: outfitImports > 0,
                        onTryOn: { item in
                            studio.worn[item.category] = item
                            selectedTab = 3
                        },
                        onTryOutfit: { outfit in
                            var worn: [ClothingCategory: ClothingItem] = [:]
                            for placement in outfit.placements {
                                if let item = closet.item(id: placement.itemId) { worn[item.category] = item }
                            }
                            studio.replaceWornFromClosetTryOn(worn)
                            selectedTab = 3
                        }
                    )
                }
                // A new identity also pops any pushed closet screen.
                .id(outfitImports)
                .toolbar(.hidden, for: .tabBar)
                .tag(0)

                // MARK: - Discovery

                NavigationStack(path: $discoveryPath) {
                    VStack(spacing: 0) {
                        DiscoveryHeader(
                            section: $discoverySection,
                            filter: $discoveryFilter,
                            profileInitial: profileInitial(userProfiles.profile(for: userId)?.displayName ?? session.accountName),
                            onProfile: { openProfile(userId) },
                            onCreatePost: {
                                discoverySection = 1
                                isCreatingPost = true
                            }
                        )

                        ootdFeed
                    }
                    .toolbar(.hidden, for: .navigationBar)
                    // Hide on the navigation content too, so the system bar cannot intercept feed taps.
                    .toolbar(.hidden, for: .tabBar)
                    .navigationDestination(for: DiscoveryRoute.self) { route in
                        switch route {
                        case .searchIdeas(let query):
                            DiscoveryIdeasView(initialQuery: query)
                        case .myProfile:
                            MyProfileView(
                                name: session.accountName,
                                pieceCount: closet.items.count,
                                outfitCount: outfits.outfits.count,
                                model: profile,
                                onSignOut: signOut,
                                ownerId: userId,
                                userProfiles: userProfiles,
                                follows: follows,
                                onDeletePost: { post in
                                    try await DiscoveryPostSource.current.deletePost(id: post.id)
                                    deletedPostIds.insert(post.id)
                                },
                                onOpenConnections: { tab in
                                    discoveryPath.append(.connections(userId: userId, tab: tab))
                                },
                                onFindPeople: { isSearchingDiscovery = true }
                            )
                        case .authorProfile(let authorId):
                            AuthorProfileView(
                                authorId: authorId,
                                currentUserId: userId,
                                userProfiles: userProfiles,
                                follows: follows,
                                moderation: moderation,
                                onOpenConnections: { tab in
                                    discoveryPath.append(.connections(userId: authorId, tab: tab))
                                }
                            )
                        case .connections(let targetUserId, let tab):
                            FollowListView(
                                userId: targetUserId,
                                initialTab: tab,
                                currentUserId: userId,
                                userProfiles: userProfiles,
                                follows: follows,
                                moderation: moderation,
                                onOpenProfile: openProfile,
                                onFindPeople: targetUserId == userId ? { isSearchingDiscovery = true } : nil
                            )
                        }
                    }
                }
                .toolbar(.hidden, for: .tabBar)
                .tag(1)

                // MARK: - Camera

                NavigationStack {
                    PrototypeImportView(
                        closet: closet,
                        ownerId: userId,
                        onClose: { selectedTab = tabBeforeCamera },
                        onReviewShare: deferredSharedId != nil || deferredSharedLinkId != nil ? {
                            deferredSharedId = nil
                            deferredSharedLinkId = nil
                            presentNextShare()
                        } : nil,
                        onReviewImage: { image in
                            guard pendingSharedImage == nil, pendingSharedLink == nil else { return }
                            presentedSharedId = image.id
                            pendingSharedImage = image
                        }
                    )
                }
                .toolbar(.hidden, for: .tabBar)
                .tag(2)

                // MARK: - Avatar

                NavigationStack {
                    ProfileView(
                        username: userId,
                        items: closet.items,
                        model: studio,
                        closet: closet,
                        outfits: outfits,
                        onSignOut: signOut,
                        image: { photo(for: $0) },
                        uiImage: { closet.image(for: $0) }
                    )
                }
                .toolbar(.hidden, for: .tabBar)
                .tag(3)
            }
            // Hidden while typing, like the system tab bar.
            // The camera is full screen: its close button returns to the previous tab.
            // The avatar tab keeps it: its only keyboard is the picker sheet's, which covers the bar,
            // and removing it would resize the avatar behind the sheet.
            if (!isKeyboardVisible || selectedTab == 3) && selectedTab != 2 {
                DSTabBar(
                    items: [
                        .init(tag: 0, title: "Closet", icon: "TablerHanger2", accessibilityIdentifier: "tab.closet"),
                        .init(tag: 1, title: "Discovery", icon: "TablerCompass", accessibilityIdentifier: "tab.discovery"),
                        .init(tag: 3, title: "Avatar", icon: "TablerUser", accessibilityIdentifier: "tab.avatar"),
                        .init(tag: 2, title: "Camera", icon: "TablerCamera", accessibilityIdentifier: "tab.camera")
                    ],
                    selection: $selectedTab
                )
            }
        }
        .overlay {
            // Covers the whole screen, header and tab bar included, like the Figma open state.
            if isSearchingDiscovery {
                DiscoverySearchOverlay(
                    userProfiles: userProfiles,
                    currentUserId: userId,
                    follows: follows,
                    moderation: moderation,
                    onSearch: { query in
                        isSearchingDiscovery = false
                        discoveryPath.append(.searchIdeas(query))
                    },
                    onOpenProfile: { authorId in
                        isSearchingDiscovery = false
                        openProfile(authorId)
                    },
                    onClose: { isSearchingDiscovery = false }
                )
                .transition(.opacity)
            }
        }
        .overlay {
            if isSearchingCloset {
                ClosetSearchOverlay(
                    initialQuery: closetSearchText,
                    names: closet.items.map(\.name) + outfits.outfits.compactMap(\.name),
                    onSearch: { query in
                        closetSearchText = query
                        isSearchingCloset = false
                    },
                    onClose: { isSearchingCloset = false }
                )
                .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.2), value: isSearchingDiscovery)
        .animation(.easeOut(duration: 0.2), value: isSearchingCloset)
        #if DEBUG
        .task {
            if DemoDataPolicy.allows("-seedClosetFixture") {
                try? ClosetFixture.seed(into: closet)
            }
            DemoClosetSeeder.seedIfNeeded(closet: closet, outfits: outfits)
        }
        #endif
        .task {
            await userProfiles.ensureOwnProfile(userId: userId, accountName: session.accountName)
            await follows.loadFollowing()
            await moderation.loadBlockedUsers()
        }
        .task(id: userId) {
            studio.beginRemoteWornRestore()
            defer { studio.finishRemoteWornRestore(closet: closet.items) }
            studio.receiveRemoteWorn(await StudioWornCloudSync.fetch(ownerId: userId))
            await ClosetCloudSync.restoreClosetFromCloudIfNeeded(closet: closet, ownerId: userId)
            _ = await AlignedOutfitCloudCache.reinstallHydrateFromL2OncePerSession(ownerId: userId, reason: "sign-in")
        }
        .onChange(of: selectedTab) { old, new in
            if new == 2 && old != 2 { tabBeforeCamera = old }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
            isKeyboardVisible = true
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            isKeyboardVisible = false
        }

        // MARK: - Sign Out Error

        .alert(
            "Couldn’t sign out",
            isPresented: Binding(
                get: { signOutError != nil },
                set: {
                    if !$0 {
                        signOutError = nil
                    }
                }
            )
        ) {
            Button("OK", role: .cancel) {
                signOutError = nil
            }
        } message: {
            Text(signOutError ?? "Please try again.")
        }

        // MARK: - Shared Image Error

        .alert(
            "Shared image unavailable",
            isPresented: Binding(
                get: { sharedImageError != nil },
                set: {
                    if !$0 {
                        sharedImageError = nil
                    }
                }
            )
        ) {
            Button("OK") {
                sharedImageError = nil
                presentNextShare()
            }
        } message: {
            Text(sharedImageError ?? "Please share the image again.")
        }

        // MARK: - Shared Image Review

        .fullScreenCover(
            item: $pendingSharedImage,
            onDismiss: {
                if let destination = closetReturnAfterImport {
                    closetReturnAfterImport = nil
                    closetSearchText = ""
                    if destination == .outfits { outfitImports += 1 }
                    selectedTab = 0
                }
                if let presentedSharedId {
                    deferredSharedId = presentedSharedId
                    self.presentedSharedId = nil
                } else {
                    presentNextShare()
                }
            }
        ) { image in
            SharedImportReviewView(
                image: image,
                ownerId: userId,
                closet: closet,
                recognizer: sharedRecognitionService,
                matcher: productMatcher,
                onDiscard: {
                    SharedImageInbox.remove(id: image.id)
                    presentedSharedId = nil
                    deferredSharedId = nil
                    pendingSharedImage = nil
                },
                onSaved: {
                    SharedImageInbox.remove(id: image.id)
                    presentedSharedId = nil
                    deferredSharedId = nil
                    if closetReturnAfterImport == nil { closetReturnAfterImport = .pieces }
                    pendingSharedImage = nil
                },
                onSavedOutfit: {
                    closetReturnAfterImport = .outfits
                }
            )
        }

        // MARK: - Shared Product Link Review

        .sheet(
            item: $pendingSharedLink,
            onDismiss: {
                if let presentedSharedLinkId {
                    deferredSharedLinkId = presentedSharedLinkId
                    self.presentedSharedLinkId = nil
                } else {
                    presentNextShare()
                }
            }
        ) { link in
            ProductLinkReviewView(
                link: link,
                ownerId: userId,
                onLater: {
                    deferredSharedLinkId = link.id
                    pendingSharedLink = nil
                },
                onSaved: {
                    SharedProductLinkInbox.remove(id: link.id)
                    presentedSharedLinkId = nil
                    deferredSharedLinkId = nil
                    pendingSharedLink = nil
                }
            )
        }

        // MARK: - Lifecycle

        .onAppear {
            SharedImageInbox.setActiveOwner(userId)

            #if DEBUG
            let arguments = ProcessInfo.processInfo.arguments

            if arguments.contains("-importDemo") {
                do { try SharedImageInbox.seedDemoPhoto(ownerId: userId) }
                catch { sharedImageError = error.localizedDescription }
            }

            // Reviews a photo from this Mac, for simulator checks with real images.
            if let marker = arguments.firstIndex(of: "-importPhoto"),
               arguments.indices.contains(marker + 1) {
                do {
                    let data = try Data(contentsOf: URL(fileURLWithPath: arguments[marker + 1]))
                    _ = try SharedImageInbox.enqueue(imageData: data, ownerId: userId, source: "Debug photo")
                } catch {
                    sharedImageError = error.localizedDescription
                }
            }

            if let marker = arguments.firstIndex(
                of: "-seedShareFixture"
            ),
               arguments.indices.contains(marker + 1) {
                do {
                    try SharedImageInbox.seedFixture(
                        id: arguments[marker + 1],
                        ownerId: userId,
                        withCandidates: arguments.contains(
                            "-seedTwoCandidates"
                        ),
                        interruptedManual: arguments.contains("-seedInterruptedManual")
                    )
                } catch {
                    sharedImageError = error.localizedDescription
                }
            }
            #endif

            presentNextShare()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                presentNextShare()
            }
        }
    }

    // MARK: - Sign Out

    private var sharedRecognitionService: any GarmentRecognitionService {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-delaySharedRecognition") {
            return DelayedImportRecognitionTestService()
        }
        #endif
        return OnDeviceImportRecognitionService()
    }


    private var productMatcher: any ProductMatching {
        #if DEBUG
        // Fixture-backed import tests isolate review behavior from catalog matches unless they opt in.
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("-mockSignedIn") && !arguments.contains("-demoMatches") {
            return NoProductMatches()
        }
        #endif
        if let indexed = CatalogIndexMatcher.configured { return indexed }
        return CatalogVisualMatcher.shared
    }

    private func signOut() {
        do {
            try session.signOut()
            SharedImageInbox.setActiveOwner(nil)
        } catch {
            signOutError = error.localizedDescription
        }
    }

    // MARK: - Clothing Image

    private func photo(for item: ClothingItem) -> Image {
        closet.image(for: item).map {
            Image(uiImage: $0)
        } ?? Image("TablerPhoto")
    }

    // MARK: - Shared Content Presentation

    private func presentNextShare() {
        guard
            pendingSharedImage == nil,
            presentedSharedId == nil,
            deferredSharedId == nil,
            sharedImageError == nil,
            pendingSharedLink == nil,
            presentedSharedLinkId == nil,
            deferredSharedLinkId == nil
        else {
            return
        }

        switch SharedImageInbox.next(for: userId) {
        case .image(let image):
            presentedSharedId = image.id
            selectedTab = 2
            pendingSharedImage = image

        case .discarded(let message):
            selectedTab = 2
            sharedImageError = message

        case .none:
            switch SharedProductLinkInbox.next(for: userId) {
            case .link(let link):
                presentedSharedLinkId = link.id
                selectedTab = 2
                pendingSharedLink = link

            case .discarded(let message):
                selectedTab = 2
                sharedImageError = message

            case .none:
                break
            }
        }
    }
}

/// Which closet view a saved import lands on.
private enum ClosetReturn {
    case pieces, outfits
}

private enum DiscoveryRoute: Hashable {
    case myProfile
    case authorProfile(String)
    case connections(userId: String, tab: FollowListTab)
    case searchIdeas(String)
}

// MARK: - Previews

#Preview("Signed out") {
    ContentView(
        session: SessionViewModel(
            service: PreviewSessionService(userId: nil)
        )
    )
}

#Preview("Signed in") {
    ContentView(
        session: SessionViewModel(
            service: PreviewSessionService(userId: "preview_user")
        )
    )
}
