import XCTest
import UIKit
import FirebaseFirestore
@testable import dressed

@MainActor
final class SocialFullFeaturesTests: XCTestCase {
    private enum StubError: LocalizedError {
        case failed

        var errorDescription: String? {
            "Request failed."
        }
    }

    private final class MockUserProfileService: UserProfileFunctions {
        var stored: [String: UserProfile] = [:]
        private(set) var fetchedBatches: [[String]] = []
        private(set) var upsertedProfiles: [UserProfile] = []
        var upsertError: Error?

        func fetch(userId: String) async throws -> UserProfile? {
            stored[userId]
        }

        func fetch(userIds: [String]) async throws -> [String: UserProfile] {
            fetchedBatches.append(userIds.sorted())
            var result: [String: UserProfile] = [:]
            for id in userIds {
                if let profile = stored[id] {
                    result[id] = profile
                }
            }
            return result
        }

        func upsert(_ profile: UserProfile) async throws {
            if let upsertError { throw upsertError }
            upsertedProfiles.append(profile)
            stored[profile.id] = profile
        }
    }

    func testProfileUpdatePreservesExactFirestoreCreationTimestamp() throws {
        let original = Timestamp(seconds: 1_795_811_863, nanoseconds: 595_295_000)
        let roundTripped = Timestamp(date: original.dateValue())
        XCTAssertNotEqual(original, roundTripped, "Fixture must reproduce Date precision loss")
        let update = FirebaseUserProfileFunctions.preservingCreationTimestamp(
            ["createdAt": roundTripped, "avatarPath": "profilePhotos/alice/new.jpg"],
            existing: ["createdAt": original]
        )
        XCTAssertEqual(update["createdAt"] as? Timestamp, original)
        XCTAssertEqual(update["avatarPath"] as? String, "profilePhotos/alice/new.jpg")
    }

    private final class MockProfilePhotos: ProfilePhotoFunctions {
        var uploaded: [String] = []
        var deleted: [String] = []
        func upload(_ jpeg: Data, ownerId: String, photoId: String) async throws -> String {
            let path = "profilePhotos/\(ownerId)/\(photoId).jpg"
            uploaded.append(path)
            return path
        }
        func delete(path: String) async throws { deleted.append(path) }
        func load(path: String) async throws -> UIImage? { nil }
    }

    func testProfilePhotoSavePersistsReferenceAndDeletesPreviousPhoto() async throws {
        let service = MockUserProfileService()
        let photos = MockProfilePhotos()
        let store = UserProfileStore(service: service, photos: photos)
        try await store.saveOwnProfile(userId: "alice", username: "alice", displayName: "Alice", photoJPEG: Data([1]))
        let first = try XCTUnwrap(store.profile(for: "alice")?.avatarPath)
        XCTAssertEqual(first, photos.uploaded.first)
        try await store.saveOwnProfile(userId: "alice", username: "alice", displayName: "Alice", photoJPEG: Data([2]))
        XCTAssertEqual(photos.deleted, [first])
        XCTAssertEqual(service.stored["alice"]?.avatarPath, photos.uploaded.last)
        XCTAssertNotEqual(first, photos.uploaded.last)
    }

    func testProfilePhotoFailedSaveCleansUploadAndPreservesProfile() async throws {
        let service = MockUserProfileService()
        let photos = MockProfilePhotos()
        let store = UserProfileStore(service: service, photos: photos)
        try await store.saveOwnProfile(userId: "alice", username: "alice", displayName: "Alice", photoJPEG: Data([1]))
        let original = store.profile(for: "alice")?.avatarPath
        service.upsertError = StubError.failed
        do {
            try await store.saveOwnProfile(userId: "alice", username: "alice", displayName: "Changed", photoJPEG: Data([2]))
            XCTFail("Expected failed save")
        } catch {}
        XCTAssertEqual(store.profile(for: "alice")?.avatarPath, original)
        XCTAssertEqual(store.profile(for: "alice")?.displayName, "Alice")
        XCTAssertEqual(photos.deleted, [try XCTUnwrap(photos.uploaded.last)])
    }

    private final class MockFollowService: FollowFunctions {
        var following: Set<String> = []
        var followingByUser: [String: Set<String>] = [:]
        var followersByUser: [String: Set<String>] = [:]
        var followerCounts: [String: Int] = [:]
        var followingCounts: [String: Int] = [:]
        var setFollowingError: Error?
        var removeFollowerError: Error?
        private(set) var setCalls: [(ownerId: String, targetUserId: String, isFollowing: Bool)] = []
        private(set) var removeFollowerCalls: [(ownerId: String, followerUserId: String)] = []

        func fetchFollowingIds(ownerId: String) async throws -> Set<String> {
            followingByUser[ownerId] ?? following
        }

        func fetchFollowerIds(userId: String) async throws -> Set<String> {
            followersByUser[userId] ?? []
        }

        func fetchFollowerCount(userId: String) async throws -> Int {
            followerCounts[userId] ?? (followersByUser[userId]?.count ?? 0)
        }

        func fetchFollowingCount(userId: String) async throws -> Int {
            followingCounts[userId] ?? (followingByUser[userId]?.count ?? following.count)
        }

        func setFollowing(ownerId: String, targetUserId: String, isFollowing: Bool) async throws {
            setCalls.append((ownerId, targetUserId, isFollowing))
            if let setFollowingError { throw setFollowingError }
            if isFollowing {
                following.insert(targetUserId)
                followingByUser[ownerId, default: following].insert(targetUserId)
                followersByUser[targetUserId, default: []].insert(ownerId)
            } else {
                following.remove(targetUserId)
                followingByUser[ownerId, default: following].remove(targetUserId)
                followersByUser[targetUserId, default: []].remove(ownerId)
            }
        }

        func removeFollower(ownerId: String, followerUserId: String) async throws {
            removeFollowerCalls.append((ownerId, followerUserId))
            if let removeFollowerError { throw removeFollowerError }
            followersByUser[ownerId, default: []].remove(followerUserId)
            followingByUser[followerUserId, default: []].remove(ownerId)
        }
    }

    private final class MockModerationService: ModerationFunctions {
        var blocked: Set<String> = []
        var setBlockedError: Error?
        var submitReportError: Error?
        private(set) var submittedReports: [(String, ReportTargetType, String, String?, String)] = []

        func fetchBlockedUserIds(ownerId: String) async throws -> Set<String> {
            blocked
        }

        func setBlocked(ownerId: String, targetUserId: String, isBlocked: Bool) async throws {
            if let setBlockedError { throw setBlockedError }
            if isBlocked {
                blocked.insert(targetUserId)
            } else {
                blocked.remove(targetUserId)
            }
        }

        func submitReport(
            reporterId: String,
            targetType: ReportTargetType,
            targetId: String,
            postId: String?,
            reason: String
        ) async throws {
            if let submitReportError { throw submitReportError }
            submittedReports.append((reporterId, targetType, targetId, postId, reason))
        }
    }

    @MainActor
    private final class MockCommentService: CommentService {
        var currentUserId: String? = "owner_1"
        let isDemo = true
        var comments: [PostComment] = []
        var deleteError: Error?
        private(set) var deletedIds: [(postId: String, commentId: String)] = []

        func fetch(postId: String) async throws -> [PostComment] {
            comments
        }

        func submit(postId: String, id: String, text: String) async throws {
            comments.insert(PostComment(id: id, authorId: currentUserId ?? "anon", text: text, createdAt: .now), at: 0)
        }

        func delete(postId: String, commentId: String) async throws {
            deletedIds.append((postId, commentId))
            if let deleteError { throw deleteError }
            comments.removeAll { $0.id == commentId }
        }
    }

    // MARK: - UserProfileStore

    func testUserProfileStoreLoadIfNeededCachesAndSkipsInvalidOrCachedIds() async {
        let service = MockUserProfileService()
        let now = Date(timeIntervalSince1970: 1_790_000_000)
        service.stored["u1"] = UserProfile(
            id: "u1",
            schemaVersion: 1,
            username: "jane.doe",
            displayName: "Jane Doe",
            avatarPath: nil,
            createdAt: now,
            updatedAt: now
        )
        let store = UserProfileStore(service: service)

        XCTAssertEqual(store.handle(for: "u1"), "@u1")
        XCTAssertEqual(store.displayName(for: "u1"), "u1")

        await store.loadIfNeeded(userIds: ["u1", "u1", "", "bad/id", "missing"])
        XCTAssertEqual(service.fetchedBatches, [["missing", "u1"]])
        XCTAssertEqual(store.handle(for: "u1"), "@jane.doe")
        XCTAssertEqual(store.displayName(for: "u1"), "Jane Doe")
        XCTAssertNil(store.profile(for: "missing"))

        await store.loadIfNeeded(userIds: ["u1"])
        XCTAssertEqual(service.fetchedBatches.count, 1)
    }

    func testUserProfileStoreEnsureOwnProfileCreatesDefaultWhenMissingAndPreservesExisting() async {
        let service = MockUserProfileService()
        let store = UserProfileStore(service: service)

        await store.ensureOwnProfile(userId: "uid_123", accountName: "Alex Rivera!")
        let created = store.profile(for: "uid_123")
        XCTAssertNotNil(created)
        XCTAssertEqual(created?.username, "alex_rivera")
        XCTAssertEqual(created?.displayName, "Alex Rivera!")
        XCTAssertEqual(service.upsertedProfiles.count, 1)

        await store.ensureOwnProfile(userId: "uid_123", accountName: "Different Name")
        XCTAssertEqual(store.profile(for: "uid_123")?.displayName, "Alex Rivera!")
        XCTAssertEqual(service.upsertedProfiles.count, 1)
    }

    func testUserProfileStoreSaveOwnProfileValidatesAndUpdatesCache() async throws {
        let service = MockUserProfileService()
        let store = UserProfileStore(service: service)

        do {
            try await store.saveOwnProfile(userId: "u1", username: "a", displayName: "Valid")
            XCTFail("Expected invalidUsername error")
        } catch let error as UserProfileError {
            XCTAssertEqual(error, .invalidUsername)
        }

        do {
            try await store.saveOwnProfile(userId: "u1", username: "bad name!", displayName: "Valid")
            XCTFail("Expected invalidUsername error")
        } catch let error as UserProfileError {
            XCTAssertEqual(error, .invalidUsername)
        }

        do {
            try await store.saveOwnProfile(userId: "u1", username: "valid_name", displayName: "   ")
            XCTFail("Expected invalidDisplayName error")
        } catch let error as UserProfileError {
            XCTAssertEqual(error, .invalidDisplayName)
        }

        try await store.saveOwnProfile(userId: "u1", username: "  Jane_99.ok ", displayName: "  Jane  ")
        XCTAssertEqual(store.profile(for: "u1")?.username, "jane_99.ok")
        XCTAssertEqual(store.profile(for: "u1")?.displayName, "Jane")
        XCTAssertEqual(store.handle(for: "u1"), "@jane_99.ok")
    }

    func testUserProfileStoreSaveOwnProfilePreservesStoredCreatedAtWhenCacheEmpty() async throws {
        let service = MockUserProfileService()
        let originalCreatedAt = Date(timeIntervalSince1970: 1_780_000_000)
        service.stored["u1"] = UserProfile(
            id: "u1",
            schemaVersion: 1,
            username: "old.name",
            displayName: "Old Name",
            avatarPath: "users/u1/avatar.jpg",
            createdAt: originalCreatedAt,
            updatedAt: originalCreatedAt
        )
        let store = UserProfileStore(service: service)
        XCTAssertNil(store.profile(for: "u1"))

        try await store.saveOwnProfile(userId: "u1", username: "new.name", displayName: "New Name")

        let saved = try XCTUnwrap(service.upsertedProfiles.last)
        XCTAssertEqual(saved.createdAt, originalCreatedAt)
        XCTAssertEqual(saved.avatarPath, "users/u1/avatar.jpg")
        XCTAssertEqual(saved.username, "new.name")
        XCTAssertEqual(saved.displayName, "New Name")
        XCTAssertEqual(store.profile(for: "u1")?.createdAt, originalCreatedAt)
    }

    func testDemoUserProfileFunctionsSeedsAndPersistsEdits() async throws {
        let suiteName = "SocialFullFeaturesTests.UserProfile.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let service = DemoUserProfileFunctions(defaults: defaults)
        let jane = try await service.fetch(userId: "jane")
        XCTAssertEqual(jane?.username, "jane")

        let now = Date()
        let updated = UserProfile(
            id: "preview_user",
            schemaVersion: 1,
            username: "preview.custom",
            displayName: "Custom Preview",
            avatarPath: nil,
            createdAt: now,
            updatedAt: now
        )
        try await service.upsert(updated)
        let reloaded = try await service.fetch(userId: "preview_user")
        XCTAssertEqual(reloaded?.username, "preview.custom")
        XCTAssertEqual(reloaded?.displayName, "Custom Preview")
    }

    // MARK: - FollowViewModel

    func testFollowViewModelLoadsFollowsCountsAndTogglesWithRevertOnError() async {
        let service = MockFollowService()
        service.following = ["jane"]
        service.followerCounts["alex"] = 4
        service.followingCounts["alex"] = 2

        let viewModel = FollowViewModel(ownerId: "me", service: service)
        await viewModel.loadFollowing()
        XCTAssertTrue(viewModel.hasLoadedFollowing)
        XCTAssertTrue(viewModel.isFollowing("jane"))
        XCTAssertFalse(viewModel.isFollowing("alex"))
        XCTAssertEqual(viewModel.followingCounts["me"], 1)

        await viewModel.loadCounts(for: "alex")
        XCTAssertEqual(viewModel.followerCounts["alex"], 4)
        XCTAssertEqual(viewModel.followingCounts["alex"], 2)

        await viewModel.toggleFollow(targetUserId: "me")
        XCTAssertTrue(service.setCalls.isEmpty)

        await viewModel.toggleFollow(targetUserId: "alex")
        XCTAssertTrue(viewModel.isFollowing("alex"))
        XCTAssertEqual(viewModel.followerCounts["alex"], 5)
        XCTAssertEqual(viewModel.followingCounts["me"], 2)
        XCTAssertTrue(viewModel.pendingTargetIds.isEmpty)

        service.setFollowingError = StubError.failed
        await viewModel.toggleFollow(targetUserId: "alex")
        XCTAssertTrue(viewModel.isFollowing("alex"))
        XCTAssertEqual(viewModel.followerCounts["alex"], 5)
        XCTAssertEqual(viewModel.followingCounts["me"], 2)
        XCTAssertEqual(viewModel.errorMessage, StubError.failed.localizedDescription)
    }

    func testDemoFollowFunctionsSeedsPreviewUserAndPersistsChanges() async throws {
        let suiteName = "SocialFullFeaturesTests.Follows.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let service = DemoFollowFunctions(defaults: defaults)
        let initial = try await service.fetchFollowingIds(ownerId: "preview_user")
        XCTAssertEqual(initial, Set(["jane", "alex", "riley"]))

        let janeFollowers = try await service.fetchFollowerCount(userId: "jane")
        XCTAssertEqual(janeFollowers, 1)

        try await service.setFollowing(ownerId: "preview_user", targetUserId: "jane", isFollowing: false)
        let afterUnfollow = try await service.fetchFollowingIds(ownerId: "preview_user")
        XCTAssertEqual(afterUnfollow, Set(["alex", "riley"]))
        let janeFollowersAfter = try await service.fetchFollowerCount(userId: "jane")
        XCTAssertEqual(janeFollowersAfter, 0)

        let followers = try await service.fetchFollowerIds(userId: "preview_user")
        XCTAssertEqual(followers, Set(["jane", "sam"]))

        try await service.removeFollower(ownerId: "preview_user", followerUserId: "sam")
        let followersAfterRemove = try await service.fetchFollowerIds(userId: "preview_user")
        XCTAssertEqual(followersAfterRemove, Set(["jane"]))
        let samFollowing = try await service.fetchFollowingIds(ownerId: "sam")
        XCTAssertFalse(samFollowing.contains("preview_user"))
    }

    func testFollowViewModelTracksMutualFriendsFetchesListsAndRemovesFollowerWithRevert() async throws {
        let service = MockFollowService()
        service.followingByUser["me"] = ["jane", "alex"]
        service.followersByUser["me"] = ["jane", "sam"]
        service.followingByUser["sam"] = ["me", "riley"]
        service.followingCounts["sam"] = 2

        let viewModel = FollowViewModel(ownerId: "me", service: service)
        await viewModel.loadFollowing()

        XCTAssertTrue(viewModel.hasLoadedFollowing)
        XCTAssertTrue(viewModel.hasLoadedFollowers)
        XCTAssertTrue(viewModel.isMutualFriend("jane"))
        XCTAssertFalse(viewModel.isMutualFriend("alex"))
        XCTAssertTrue(viewModel.isFollower("sam"))
        XCTAssertEqual(viewModel.mutualFriendIds, Set(["jane"]))
        XCTAssertEqual(viewModel.followerCounts["me"], 2)

        let fetchedFollowers = try await viewModel.fetchFollowersList(for: "me")
        XCTAssertEqual(fetchedFollowers, ["jane", "sam"])

        await viewModel.loadCounts(for: "sam")
        XCTAssertEqual(viewModel.followingCounts["sam"], 2)

        await viewModel.removeFollower(userId: "sam")
        XCTAssertFalse(viewModel.isFollower("sam"))
        XCTAssertEqual(viewModel.followerCounts["me"], 1)
        XCTAssertEqual(viewModel.followingCounts["sam"], 1)

        service.removeFollowerError = StubError.failed
        await viewModel.removeFollower(userId: "jane")
        XCTAssertTrue(viewModel.isFollower("jane"))
        XCTAssertEqual(viewModel.followerCounts["me"], 1)
        XCTAssertEqual(viewModel.errorMessage, StubError.failed.localizedDescription)

        viewModel.clearError()
        XCTAssertNil(viewModel.errorMessage)

        await viewModel.unfollow(targetUserId: "nobody")
        XCTAssertTrue(service.setCalls.isEmpty)
        await viewModel.unfollow(targetUserId: "alex")
        XCTAssertFalse(viewModel.isFollowing("alex"))
        XCTAssertEqual(service.setCalls.count, 1)
    }

    func testDemoPostFunctionsFetchPostsByAuthorIdsFiltersAuthors() async throws {
        let posts = try await DemoPostFunctions().fetchPosts(authorIds: ["alex", "riley"])
        XCTAssertFalse(posts.isEmpty)
        XCTAssertTrue(posts.allSatisfy { $0.authorId == "alex" || $0.authorId == "riley" })
        let empty = try await DemoPostFunctions().fetchPosts(authorIds: [])
        XCTAssertTrue(empty.isEmpty)
    }

    // MARK: - ModerationViewModel

    func testModerationViewModelBlockUnblockAndReport() async {
        let service = MockModerationService()
        service.blocked = ["spammer"]
        let viewModel = ModerationViewModel(ownerId: "me", service: service)

        await viewModel.loadBlockedUsers()
        XCTAssertTrue(viewModel.isBlocked("spammer"))

        await viewModel.block(userId: "me")
        XCTAssertFalse(viewModel.isBlocked("me"))

        await viewModel.block(userId: "troll")
        XCTAssertTrue(viewModel.isBlocked("troll"))

        await viewModel.unblock(userId: "spammer")
        XCTAssertFalse(viewModel.isBlocked("spammer"))

        let reported = await viewModel.report(
            targetType: .comment,
            targetId: "c1",
            postId: "p1",
            reason: "Harassment"
        )
        XCTAssertTrue(reported)
        XCTAssertEqual(service.submittedReports.count, 1)

        service.submitReportError = StubError.failed
        let failedReport = await viewModel.report(targetType: .post, targetId: "p2", reason: "Spam")
        XCTAssertFalse(failedReport)
        XCTAssertEqual(viewModel.errorMessage, StubError.failed.localizedDescription)
    }

    // MARK: - CommentsViewModel.delete

    func testCommentsViewModelDeleteRemovesOnSuccessAndSurfacesErrorOnFailure() async {
        let service = MockCommentService()
        service.comments = [
            PostComment(id: "c1", authorId: "owner_1", text: "First", createdAt: .now),
            PostComment(id: "c2", authorId: "owner_1", text: "Second", createdAt: .now)
        ]
        let viewModel = CommentsViewModel(postId: "post_1", service: service)
        await viewModel.load()
        XCTAssertEqual(viewModel.comments.map(\.id), ["c1", "c2"])

        await viewModel.delete(commentId: "c1")
        XCTAssertEqual(viewModel.comments.map(\.id), ["c2"])
        XCTAssertNil(viewModel.errorMessage)

        service.deleteError = StubError.failed
        await viewModel.delete(commentId: "c2")
        XCTAssertEqual(viewModel.comments.map(\.id), ["c2"])
        XCTAssertEqual(viewModel.errorMessage, StubError.failed.localizedDescription)
    }

    func testCommentsViewModelEditedDraftAfterFailureSubmitsNewTextWithNewId() async {
        final class RecordingCommentService: CommentService {
            var currentUserId: String? = "owner_1"
            let isDemo = false
            var shouldFail = true
            var submitted: [(id: String, text: String)] = []

            func fetch(postId: String) async throws -> [PostComment] { [] }
            func submit(postId: String, id: String, text: String) async throws {
                submitted.append((id, text))
                if shouldFail { throw StubError.failed }
            }
            func delete(postId: String, commentId: String) async throws {}
        }

        let service = RecordingCommentService()
        let viewModel = CommentsViewModel(postId: "post_1", service: service)
        await viewModel.load()

        viewModel.draft = "Original typo"
        await viewModel.send()
        XCTAssertEqual(service.submitted.count, 1)
        let firstId = service.submitted[0].id

        // Retrying the unchanged draft reuses the same idempotent ID.
        await viewModel.send()
        XCTAssertEqual(service.submitted.count, 2)
        XCTAssertEqual(service.submitted[1].id, firstId)

        // Editing the draft after failure must submit the new text with a fresh ID.
        service.shouldFail = false
        viewModel.draft = "Fixed comment"
        await viewModel.send()
        XCTAssertEqual(service.submitted.count, 3)
        XCTAssertNotEqual(service.submitted[2].id, firstId)
        XCTAssertEqual(service.submitted[2].text, "Fixed comment")
    }
}
