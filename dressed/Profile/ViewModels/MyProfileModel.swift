import Combine
import Foundation

/// Loads the signed-in user's published posts for their own profile.
@MainActor
final class MyProfileModel: ObservableObject {
    enum PostsState: Equatable {
        case loading
        case loaded([Post])
        case failed(String)

        static func == (lhs: Self, rhs: Self) -> Bool {
            switch (lhs, rhs) {
            case (.loading, .loading): true
            case let (.loaded(a), .loaded(b)): a.map(\.id) == b.map(\.id)
            case let (.failed(a), .failed(b)): a == b
            default: false
            }
        }
    }

    @Published private(set) var contributionPoints: Int?
    @Published private(set) var pointsLoading = false

    @Published private(set) var posts: PostsState = .loading

    private let ownerId: String
    private let service: any PostFunctions
    private let contributions: any ProductContributionService

    init(ownerId: String, service: any PostFunctions, contributions: (any ProductContributionService)? = nil) {
        self.ownerId = ownerId
        self.service = service
        self.contributions = contributions ?? HTTPProductContributionService(ownerId: ownerId)
    }

    var postCount: Int? {
        if case .loaded(let posts) = posts { return posts.count }
        return nil
    }

    func load() async {
        posts = .loading
        do {
            let fetched = try await service.fetchPosts(authorId: ownerId)
            try Task.checkCancellation()
            posts = .loaded(fetched)
        } catch is CancellationError {
            return
        } catch {
            posts = .failed("Your posts couldn't load. Check your connection and try again.")
        }
    }

    func loadPoints() async {
        pointsLoading = true
        defer { pointsLoading = false }
        do {
            let history = try await contributions.history()
            try Task.checkCancellation()
            contributionPoints = history.points
        } catch {
            contributionPoints = nil
        }
    }

    func removePost(id: String) {
        if case .loaded(let existing) = posts {
            posts = .loaded(existing.filter { $0.id != id })
        }
    }
}
