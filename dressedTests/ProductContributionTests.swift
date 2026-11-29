import XCTest
@testable import dressed

@MainActor
final class ProductContributionTests: XCTestCase {
    func testPhotoOnlyProductDecodesWithoutInventingShoppingURL() throws {
        let json = #"{"id":"p","category":"tops","retailer":"Community","productURL":null,"title":"Tee","imageURL":"/v1/contribution-photos/photo","source":"community","status":"active","retailProduct":{"id":"p","schemaVersion":1,"sourceURL":null,"productURL":null,"title":"Tee","brand":null,"description":null,"sourceCategory":"tops","identifiers":{},"attributes":{},"photos":[],"variants":[],"variantOptions":{},"offers":[],"evidence":{},"warnings":[],"observedAt":"2026-11-29","requiresReview":false},"verification":{"state":"community_submitted"},"contributions":[{"id":"c","kind":"added","userId":null,"createdAt":0}]}"#
        let record = try JSONDecoder().decode(RetailCatalogRecord.self, from: Data(json.utf8))
        XCTAssertNil(record.catalogProduct.productURL)
        XCTAssertEqual(record.catalogProduct.verification?.label, "Community submitted")
        XCTAssertNil(record.catalogProduct.contributions?.first?.userId)
    }
    func testExpiredEvidenceDoesNotDisplayAsChecked() {
        let expired = ProductVerification(state: "retailer_link_checked", url: nil, checkedAt: 0, expiresAt: 1)
        XCTAssertEqual(expired.label, "Retailer link needs recheck")
        let stale = ProductVerification(state: "needs_recheck", url: nil, checkedAt: 0, expiresAt: 1)
        XCTAssertEqual(stale.label, "Retailer link needs recheck")
    }
    func testPayloadKeepsStableRequestAndOrderedPhotosWithoutClientPoints() throws {
        var draft = ContributionDraft()
        draft.photos = [ContributionPhoto(data: Data(), role: "back", mediaId: "one"), ContributionPhoto(data: Data(), role: "front", mediaId: "two")]
        draft.choice = "same"; draft.targetId = "product"
        let data = try JSONEncoder().encode(ContributionPayload(draft))
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(json["clientRequestId"] as? String, draft.id)
        XCTAssertNil(json["ownerId"])
        XCTAssertNil(json["points"])
        let photos = try XCTUnwrap(json["photos"] as? [[String: String]])
        XCTAssertEqual(photos.map { $0["id"] }, ["one", "two"])
    }
}
