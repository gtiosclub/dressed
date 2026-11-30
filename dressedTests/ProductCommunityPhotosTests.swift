import XCTest
@testable import dressed

@MainActor
final class ProductCommunityPhotosTests: XCTestCase {
    private func photo(_ id: String, product: String = "product-1") -> ProductCommunityPhoto {
        ProductCommunityPhoto(id: id, productId: product, ownerId: "owner", imageURL: "/v1/community-photos/\(id)", ownershipConfirmed: true, createdAt: 0)
    }
    private func model(_ service: GalleryService) -> ProductCommunityPhotosModel {
        ProductCommunityPhotosModel(service: service, profiles: GalleryProfiles())
    }

    func testOnlyRequestedProductPhotosAppear() async {
        let service = GalleryService()
        service.result = [photo("correct"), photo("wrong", product: "product-2")]
        let model = model(service)
        await model.load(productId: "product-1")
        XCTAssertEqual(model.photos.map(\.id), ["correct"])
    }

    func testFailedProductSwitchDoesNotShowPreviousProductPhotos() async {
        let service = GalleryService()
        service.result = [photo("old")]
        let model = model(service)
        await model.load(productId: "product-1")
        service.failLoad = true
        await model.load(productId: "product-2")
        XCTAssertTrue(model.photos.isEmpty)
        XCTAssertTrue(model.handles.isEmpty)
        XCTAssertNotNil(model.error)
        XCTAssertFalse(model.loading)
    }

    func testFailedRemovalRetainsPhotoAndDoesNotShowSuccess() async {
        let service = GalleryService()
        let record = photo("one")
        service.result = [record]
        let model = model(service)
        await model.load(productId: "product-1")
        service.failRemove = true
        let result = await model.remove(record)
        XCTAssertFalse(result)
        XCTAssertEqual(model.photos.map(\.id), ["one"])
        XCTAssertNil(model.feedback)
        XCTAssertNotNil(model.error)
    }

    func testReportFailureClearsPreviousSuccessFeedback() async {
        let service = GalleryService()
        let model = model(service)
        let record = photo("one")
        await model.report(record, reason: "wrong_product")
        XCTAssertNotNil(model.feedback)
        service.failReport = true
        await model.report(record, reason: "photo_rights")
        XCTAssertNil(model.feedback)
        XCTAssertNotNil(model.error)
    }

    func testLateResponseCannotReplaceCurrentProduct() async {
        let service = GalleryService()
        service.deferLoads = true
        let model = model(service)
        let first = Task { await model.load(productId: "product-1") }
        for _ in 0..<100 where service.pending["product-1"] == nil { await Task.yield() }
        let second = Task { await model.load(productId: "product-2") }
        for _ in 0..<100 where service.pending["product-2"] == nil { await Task.yield() }
        guard let firstResponse = service.pending.removeValue(forKey: "product-1"),
              let secondResponse = service.pending.removeValue(forKey: "product-2") else {
            XCTFail("Both gallery requests should start")
            first.cancel(); second.cancel()
            return
        }
        secondResponse.resume(returning: [photo("new", product: "product-2")])
        await second.value
        firstResponse.resume(returning: [photo("old")])
        await first.value
        XCTAssertEqual(model.photos.map(\.id), ["new"])
        XCTAssertFalse(model.loading)
    }
}

@MainActor
private final class GalleryService: ProductCommunityPhotoService {
    var result: [ProductCommunityPhoto] = []
    var failLoad = false
    var failRemove = false
    var failReport = false
    var deferLoads = false
    var pending: [String: CheckedContinuation<[ProductCommunityPhoto], Error>] = [:]
    func photos(productId: String) async throws -> [ProductCommunityPhoto] {
        if failLoad { throw URLError(.notConnectedToInternet) }
        if deferLoads {
            return try await withCheckedThrowingContinuation { pending[productId] = $0 }
        }
        return result
    }
    func remove(id: String) async throws {
        if failRemove { throw URLError(.notConnectedToInternet) }
    }
    func report(id: String, reason: String) async throws {
        if failReport { throw URLError(.notConnectedToInternet) }
    }
    func image(path: String) async throws -> Data { Data() }
}

private struct GalleryProfiles: UserProfileFunctions {
    func fetch(userId: String) async throws -> UserProfile? { nil }
    func fetch(userIds: [String]) async throws -> [String: UserProfile] { [:] }
    func upsert(_ profile: UserProfile) async throws {}
    func setAvatarPath(userId: String, path: String?) async throws -> UserProfile {
        throw UserProfileError.invalidUserId
    }
}
