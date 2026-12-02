import Combine
import FirebaseFirestore
import Foundation

enum FollowFunctionsError: LocalizedError, Equatable {
    case invalidIdentifier
    case cannotFollowSelf

    var errorDescription: String? {
        switch self {
        case .invalidIdentifier:
            "Invalid user identifier."
        case .cannotFollowSelf:
            "You cannot follow yourself."
        }
    }
}

protocol FollowFunctions {
    func fetchFollowingIds(ownerId: String) async throws -> Set<String>
    func fetchFollowerIds(userId: String) async throws -> Set<String>
    func fetchFollowerCount(userId: String) async throws -> Int
    func fetchFollowingCount(userId: String) async throws -> Int
    func setFollowing(ownerId: String, targetUserId: String, isFollowing: Bool) async throws
    func removeFollower(ownerId: String, followerUserId: String) async throws
}

extension FollowFunctions {
    func fetchFollowerIds(userId: String) async throws -> Set<String> { [] }
    func removeFollower(ownerId: String, followerUserId: String) async throws {}
}

struct FirebaseFollowFunctions: FollowFunctions {
    private let db = Firestore.firestore()

    func fetchFollowingIds(ownerId: String) async throws -> Set<String> {
        guard isValidFirestoreDocumentId(ownerId) else {
            throw FollowFunctionsError.invalidIdentifier
        }
        let snapshot = try await db
            .collection("users")
            .document(ownerId)
            .collection("following")
            .getDocuments(source: .server)
        return Set(snapshot.documents.map(\.documentID))
    }

    func fetchFollowerIds(userId: String) async throws -> Set<String> {
        guard isValidFirestoreDocumentId(userId) else {
            throw FollowFunctionsError.invalidIdentifier
        }
        let snapshot = try await db
            .collection("users")
            .document(userId)
            .collection("followers")
            .getDocuments(source: .server)
        return Set(snapshot.documents.map(\.documentID))
    }

    func fetchFollowerCount(userId: String) async throws -> Int {
        guard isValidFirestoreDocumentId(userId) else {
            throw FollowFunctionsError.invalidIdentifier
        }
        let snapshot = try await db
            .collection("users")
            .document(userId)
            .collection("followers")
            .count
            .getAggregation(source: .server)
        return max(Int(truncating: snapshot.count), 0)
    }

    func fetchFollowingCount(userId: String) async throws -> Int {
        guard isValidFirestoreDocumentId(userId) else {
            throw FollowFunctionsError.invalidIdentifier
        }
        let snapshot = try await db
            .collection("users")
            .document(userId)
            .collection("following")
            .count
            .getAggregation(source: .server)
        return max(Int(truncating: snapshot.count), 0)
    }

    func setFollowing(ownerId: String, targetUserId: String, isFollowing: Bool) async throws {
        guard isValidFirestoreDocumentId(ownerId), isValidFirestoreDocumentId(targetUserId) else {
            throw FollowFunctionsError.invalidIdentifier
        }
        guard ownerId != targetUserId else {
            throw FollowFunctionsError.cannotFollowSelf
        }

        let followingRef = db
            .collection("users")
            .document(ownerId)
            .collection("following")
            .document(targetUserId)
        let followerRef = db
            .collection("users")
            .document(targetUserId)
            .collection("followers")
            .document(ownerId)

        let batch = db.batch()
        if isFollowing {
            let timestamp = FieldValue.serverTimestamp()
            batch.setData([
                "id": targetUserId,
                "schemaVersion": 1,
                "ownerId": ownerId,
                "targetUserId": targetUserId,
                "createdAt": timestamp
            ], forDocument: followingRef)
            batch.setData([
                "id": ownerId,
                "schemaVersion": 1,
                "ownerId": ownerId,
                "targetUserId": targetUserId,
                "createdAt": timestamp
            ], forDocument: followerRef)
        } else {
            batch.deleteDocument(followingRef)
            batch.deleteDocument(followerRef)
        }
        try await batch.commit()
    }

    func removeFollower(ownerId: String, followerUserId: String) async throws {
        guard isValidFirestoreDocumentId(ownerId), isValidFirestoreDocumentId(followerUserId) else {
            throw FollowFunctionsError.invalidIdentifier
        }
        guard ownerId != followerUserId else {
            throw FollowFunctionsError.cannotFollowSelf
        }

        let followerRef = db
            .collection("users")
            .document(ownerId)
            .collection("followers")
            .document(followerUserId)
        let followingRef = db
            .collection("users")
            .document(followerUserId)
            .collection("following")
            .document(ownerId)

        let batch = db.batch()
        batch.deleteDocument(followerRef)
        batch.deleteDocument(followingRef)
        try await batch.commit()
    }
}

final class DemoFollowFunctions: FollowFunctions {
    private let defaults: UserDefaults
    private static let seededOwnerId = "preview_user"
    private static let seededFollowing = ["jane", "alex", "riley"]
    private static let seededFollowers = ["jane", "sam"]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        seedIfNeeded()
    }

    func fetchFollowingIds(ownerId: String) async throws -> Set<String> {
        try Task.checkCancellation()
        guard isValidFirestoreDocumentId(ownerId) else {
            throw FollowFunctionsError.invalidIdentifier
        }
        seedIfNeeded()
        return loadSet(forKey: followingKey(ownerId: ownerId))
    }

    func fetchFollowerIds(userId: String) async throws -> Set<String> {
        try Task.checkCancellation()
        guard isValidFirestoreDocumentId(userId) else {
            throw FollowFunctionsError.invalidIdentifier
        }
        seedIfNeeded()
        return loadSet(forKey: followersKey(userId: userId))
    }

    func fetchFollowerCount(userId: String) async throws -> Int {
        try Task.checkCancellation()
        guard isValidFirestoreDocumentId(userId) else {
            throw FollowFunctionsError.invalidIdentifier
        }
        seedIfNeeded()
        return loadSet(forKey: followersKey(userId: userId)).count
    }

    func fetchFollowingCount(userId: String) async throws -> Int {
        try Task.checkCancellation()
        guard isValidFirestoreDocumentId(userId) else {
            throw FollowFunctionsError.invalidIdentifier
        }
        seedIfNeeded()
        return loadSet(forKey: followingKey(ownerId: userId)).count
    }

    func setFollowing(ownerId: String, targetUserId: String, isFollowing: Bool) async throws {
        try Task.checkCancellation()
        guard isValidFirestoreDocumentId(ownerId), isValidFirestoreDocumentId(targetUserId) else {
            throw FollowFunctionsError.invalidIdentifier
        }
        guard ownerId != targetUserId else {
            throw FollowFunctionsError.cannotFollowSelf
        }
        seedIfNeeded()

        var following = loadSet(forKey: followingKey(ownerId: ownerId))
        var followers = loadSet(forKey: followersKey(userId: targetUserId))
        if isFollowing {
            following.insert(targetUserId)
            followers.insert(ownerId)
        } else {
            following.remove(targetUserId)
            followers.remove(ownerId)
        }
        saveSet(following, forKey: followingKey(ownerId: ownerId))
        saveSet(followers, forKey: followersKey(userId: targetUserId))
    }

    func removeFollower(ownerId: String, followerUserId: String) async throws {
        try Task.checkCancellation()
        guard isValidFirestoreDocumentId(ownerId), isValidFirestoreDocumentId(followerUserId) else {
            throw FollowFunctionsError.invalidIdentifier
        }
        guard ownerId != followerUserId else {
            throw FollowFunctionsError.cannotFollowSelf
        }
        seedIfNeeded()

        var followers = loadSet(forKey: followersKey(userId: ownerId))
        var theirFollowing = loadSet(forKey: followingKey(ownerId: followerUserId))
        followers.remove(followerUserId)
        theirFollowing.remove(ownerId)
        saveSet(followers, forKey: followersKey(userId: ownerId))
        saveSet(theirFollowing, forKey: followingKey(ownerId: followerUserId))
    }

    private func seedIfNeeded() {
        let seededKey = "demoFollows.seeded.v1"
        if !defaults.bool(forKey: seededKey) {
            defaults.set(true, forKey: seededKey)
            saveSet(Set(Self.seededFollowing), forKey: followingKey(ownerId: Self.seededOwnerId))
            for target in Self.seededFollowing {
                var followers = loadSet(forKey: followersKey(userId: target))
                followers.insert(Self.seededOwnerId)
                saveSet(followers, forKey: followersKey(userId: target))
            }
        }
        let followersSeededKey = "demoFollows.followersSeeded.v1"
        if !defaults.bool(forKey: followersSeededKey) {
            defaults.set(true, forKey: followersSeededKey)
            var existingFollowers = loadSet(forKey: followersKey(userId: Self.seededOwnerId))
            existingFollowers.formUnion(Self.seededFollowers)
            saveSet(existingFollowers, forKey: followersKey(userId: Self.seededOwnerId))
            for follower in Self.seededFollowers {
                var theirFollowing = loadSet(forKey: followingKey(ownerId: follower))
                theirFollowing.insert(Self.seededOwnerId)
                saveSet(theirFollowing, forKey: followingKey(ownerId: follower))
            }
        }
    }

    private func followingKey(ownerId: String) -> String {
        "demoFollows.following.\(ownerId)"
    }

    private func followersKey(userId: String) -> String {
        "demoFollows.followers.\(userId)"
    }

    private func loadSet(forKey key: String) -> Set<String> {
        Set(defaults.stringArray(forKey: key) ?? [])
    }

    private func saveSet(_ set: Set<String>, forKey key: String) {
        defaults.set(Array(set).sorted(), forKey: key)
    }
}

extension DiscoveryPostSource {
    static var currentFollows: any FollowFunctions {
        if isDemo { return DemoFollowFunctions() }
        return FirebaseFollowFunctions()
    }
}

@MainActor
final class FollowViewModel: ObservableObject {
    @Published private(set) var followingIds: Set<String> = []
    @Published private(set) var followerIds: Set<String> = []
    @Published private(set) var followerCounts: [String: Int] = [:]
    @Published private(set) var followingCounts: [String: Int] = [:]
    @Published private(set) var pendingTargetIds: Set<String> = []
    @Published private(set) var isLoadingFollowing = false
    @Published private(set) var hasLoadedFollowing = false
    @Published private(set) var hasLoadedFollowers = false
    @Published private(set) var errorMessage: String?

    private let ownerId: String
    private let service: any FollowFunctions

    init(ownerId: String, service: any FollowFunctions) {
        self.ownerId = ownerId
        self.service = service
    }

    var currentOwnerId: String { ownerId }

    var mutualFriendIds: Set<String> {
        followingIds.intersection(followerIds)
    }

    func isFollowing(_ targetUserId: String) -> Bool {
        followingIds.contains(targetUserId)
    }

    func isFollower(_ userId: String) -> Bool {
        followerIds.contains(userId)
    }

    func isMutualFriend(_ userId: String) -> Bool {
        followingIds.contains(userId) && followerIds.contains(userId)
    }

    func clearError() {
        errorMessage = nil
    }

    func loadFollowing() async {
        isLoadingFollowing = true
        errorMessage = nil
        defer { isLoadingFollowing = false }
        do {
            async let fetchedFollowing = service.fetchFollowingIds(ownerId: ownerId)
            async let fetchedFollowers = service.fetchFollowerIds(userId: ownerId)
            let (following, followers) = try await (fetchedFollowing, fetchedFollowers)
            guard !Task.isCancelled else { return }
            followingIds = following
            followerIds = followers
            followingCounts[ownerId] = following.count
            followerCounts[ownerId] = followers.count
            hasLoadedFollowing = true
            hasLoadedFollowers = true
        } catch {
            guard !Task.isCancelled, !(error is CancellationError) else { return }
            errorMessage = error.localizedDescription
        }
    }

    func fetchFollowingList(for userId: String) async throws -> [String] {
        let ids = try await service.fetchFollowingIds(ownerId: userId)
        try Task.checkCancellation()
        followingCounts[userId] = ids.count
        if userId == ownerId {
            followingIds = ids
            hasLoadedFollowing = true
        }
        return ids.sorted()
    }

    func fetchFollowersList(for userId: String) async throws -> [String] {
        let ids = try await service.fetchFollowerIds(userId: userId)
        try Task.checkCancellation()
        followerCounts[userId] = ids.count
        if userId == ownerId {
            followerIds = ids
            hasLoadedFollowers = true
        }
        return ids.sorted()
    }

    func loadCounts(for userId: String) async {
        errorMessage = nil
        do {
            async let followers = service.fetchFollowerCount(userId: userId)
            async let following = service.fetchFollowingCount(userId: userId)
            let (followerCount, followingCount) = try await (followers, following)
            guard !Task.isCancelled else { return }
            followerCounts[userId] = followerCount
            followingCounts[userId] = followingCount
        } catch {
            guard !Task.isCancelled, !(error is CancellationError) else { return }
            errorMessage = error.localizedDescription
        }
    }

    func unfollow(targetUserId: String) async {
        guard isFollowing(targetUserId) else { return }
        await toggleFollow(targetUserId: targetUserId)
    }

    func removeFollower(userId followerUserId: String) async {
        guard followerUserId != ownerId,
              isValidFirestoreDocumentId(followerUserId),
              !pendingTargetIds.contains(followerUserId) else { return }

        let wasFollower = followerIds.contains(followerUserId)
        let previousFollowerCount = followerCounts[ownerId]
        let previousTheirFollowingCount = followingCounts[followerUserId]

        pendingTargetIds.insert(followerUserId)
        errorMessage = nil
        followerIds.remove(followerUserId)
        if let previousFollowerCount, wasFollower {
            followerCounts[ownerId] = max(0, previousFollowerCount - 1)
        }
        if let previousTheirFollowingCount, wasFollower {
            followingCounts[followerUserId] = max(0, previousTheirFollowingCount - 1)
        }

        defer { pendingTargetIds.remove(followerUserId) }

        do {
            try await service.removeFollower(ownerId: ownerId, followerUserId: followerUserId)
        } catch {
            if wasFollower {
                followerIds.insert(followerUserId)
            }
            if let previousFollowerCount {
                followerCounts[ownerId] = previousFollowerCount
            }
            if let previousTheirFollowingCount {
                followingCounts[followerUserId] = previousTheirFollowingCount
            }
            guard !Task.isCancelled, !(error is CancellationError) else { return }
            errorMessage = error.localizedDescription
        }
    }

    func toggleFollow(targetUserId: String) async {
        guard targetUserId != ownerId,
              isValidFirestoreDocumentId(targetUserId),
              !pendingTargetIds.contains(targetUserId) else { return }

        let wasFollowing = followingIds.contains(targetUserId)
        let desired = !wasFollowing
        let previousFollowerCount = followerCounts[targetUserId]
        let previousFollowingCount = followingCounts[ownerId]

        pendingTargetIds.insert(targetUserId)
        errorMessage = nil
        if desired {
            followingIds.insert(targetUserId)
        } else {
            followingIds.remove(targetUserId)
        }
        if let previousFollowerCount {
            followerCounts[targetUserId] = max(0, previousFollowerCount + (desired ? 1 : -1))
        }
        if let previousFollowingCount {
            followingCounts[ownerId] = max(0, previousFollowingCount + (desired ? 1 : -1))
        }

        defer { pendingTargetIds.remove(targetUserId) }

        do {
            try await service.setFollowing(
                ownerId: ownerId,
                targetUserId: targetUserId,
                isFollowing: desired
            )
        } catch {
            if wasFollowing {
                followingIds.insert(targetUserId)
            } else {
                followingIds.remove(targetUserId)
            }
            if let previousFollowerCount {
                followerCounts[targetUserId] = previousFollowerCount
            }
            if let previousFollowingCount {
                followingCounts[ownerId] = previousFollowingCount
            }
            guard !Task.isCancelled, !(error is CancellationError) else { return }
            errorMessage = error.localizedDescription
        }
    }
}
