import XCTest
import UIKit
@testable import dressed

@MainActor
final class ProfilePhotoSaveTests: XCTestCase {
    private func imageData() throws -> Data {
        try XCTUnwrap(UIGraphicsImageRenderer(size: CGSize(width: 32, height: 32)).image { context in
            UIColor.blue.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 32, height: 32))
        }.pngData())
    }

    func testAmbiguousProfileWriteKeepsNewUploadAndReusesItOnRetry() async throws {
        let profiles = PhotoProfiles()
        let store = UserProfileStore(service: profiles)
        await store.ensureOwnProfile(userId: "owner", accountName: "Owner")
        let photos = PhotoStorage()
        let model = ProfilePhotoModel(ownerId: "owner", service: photos)
        model.preparePhoto(try imageData())
        profiles.failWrite = true
        let failedSave = await model.save(userProfiles: store)
        XCTAssertFalse(failedSave)
        XCTAssertEqual(photos.uploadCount, 1)
        XCTAssertTrue(photos.deleted.isEmpty)
        XCTAssertEqual(store.profile(for: "owner")?.avatarPath, profiles.originalPath)
        profiles.failWrite = false
        let saved = await model.save(userProfiles: store)
        XCTAssertTrue(saved)
        XCTAssertEqual(photos.uploadCount, 1)
        XCTAssertEqual(photos.deleted, [profiles.originalPath])
        XCTAssertEqual(store.profile(for: "owner")?.avatarPath, photos.uploadedPath)
    }

    func testSelectingAndMarkingRemovalDoNotMutateRemoteProfileUntilSave() async throws {
        let profiles = PhotoProfiles()
        let store = UserProfileStore(service: profiles)
        await store.ensureOwnProfile(userId: "owner", accountName: "Owner")
        let photos = PhotoStorage()
        let model = ProfilePhotoModel(ownerId: "owner", service: photos)
        model.preparePhoto(try imageData())
        model.markForRemoval()
        XCTAssertEqual(photos.uploadCount, 0)
        XCTAssertTrue(photos.deleted.isEmpty)
        XCTAssertEqual(store.profile(for: "owner")?.avatarPath, profiles.originalPath)
        let saved = await model.save(userProfiles: store)
        XCTAssertTrue(saved)
        XCTAssertNil(store.profile(for: "owner")?.avatarPath)
        XCTAssertEqual(photos.deleted, [profiles.originalPath])
    }
}

@MainActor
private final class PhotoStorage: ProfilePhotoService {
    let uploadedPath = "profilePhotos/owner/11111111-1111-4111-8111-111111111111.jpg"
    var uploadCount = 0
    var deleted: [String] = []
    func upload(ownerId: String, jpeg: Data) async throws -> String {
        uploadCount += 1
        return uploadedPath
    }
    func read(path: String) async throws -> Data { Data() }
    func delete(path: String) async throws { deleted.append(path) }
}

private final class PhotoProfiles: UserProfileFunctions {
    let originalPath = "profilePhotos/owner/22222222-2222-4222-8222-222222222222.jpg"
    var failWrite = false
    private var stored: UserProfile?
    func fetch(userId: String) async throws -> UserProfile? {
        if let stored { return stored }
        return UserProfile(id: "owner", schemaVersion: 1, username: "owner", displayName: "Owner", avatarPath: originalPath, createdAt: Date(), updatedAt: Date())
    }
    func fetch(userIds: [String]) async throws -> [String: UserProfile] { [:] }
    func upsert(_ profile: UserProfile) async throws { stored = profile }
    func setAvatarPath(userId: String, path: String?) async throws -> UserProfile {
        if failWrite { throw URLError(.networkConnectionLost) }
        var value = try await fetch(userId: userId)!
        value.avatarPath = path
        stored = value
        return value
    }
}
