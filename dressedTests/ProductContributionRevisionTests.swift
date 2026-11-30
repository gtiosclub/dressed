import XCTest
@testable import dressed

@MainActor
final class ProductContributionRevisionTests: XCTestCase {
    private func detail(state: String = "changes_requested") throws -> ContributionSubmissionDetail {
        let value = """
        {"submission":{"id":"submission-1","title":"Jacket","category":"outerwear","brand":"Brand","styleCode":"J123","color":"blue","url":"","photos":[{"id":"photo-1","role":"front","imageURL":"/v1/contribution-photos/photo-1"}],"choice":"same","targetId":"product-1","publicCredit":true,"shareGallery":true,"ownershipConfirmed":true,"revision":2},"receipt":{"id":"submission-1","state":"\(state)","productId":null,"points":0,"reason":"Please add a label photo","title":"Jacket","revision":2}}
        """
        return try JSONDecoder().decode(ContributionSubmissionDetail.self, from: Data(value.utf8))
    }

    func testRevisionUsesFreshRequestIdentityButRetainsExistingMedia() throws {
        let response = try detail()
        let first = try response.revisionDraft()
        let second = try response.revisionDraft()
        XCTAssertNotEqual(first.id, second.id)
        XCTAssertNotEqual(first.id, response.submission.id)
        XCTAssertEqual(first.submissionId, "submission-1")
        XCTAssertEqual(first.expectedRevision, 2)
        XCTAssertEqual(first.photos.first?.mediaId, "photo-1")
        XCTAssertNil(first.photos.first?.data)
        XCTAssertEqual(first.photos.first?.imageURL, "/v1/contribution-photos/photo-1")
        XCTAssertFalse(first.submissionLocked)
        XCTAssertNil(first.receipt)
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(ContributionPayload(first))) as? [String: Any])
        XCTAssertEqual(payload["expectedRevision"] as? Int, 2)
        XCTAssertEqual(payload["clientRequestId"] as? String, first.id)
        XCTAssertEqual((payload["photos"] as? [[String: String]])?.first?["id"], "photo-1")
    }

    func testMatchingPayloadOmitsRevisionPreconditionAndRevokedGalleryClearsOwnership() throws {
        var draft = try detail().revisionDraft()
        draft.shareGallery = false
        draft.ownershipConfirmed = true
        let matching = ContributionPayload(draft, includingRevision: false)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(matching)) as? [String: Any])
        XCTAssertNil(json["expectedRevision"])
        XCTAssertEqual(json["ownershipConfirmed"] as? Bool, false)
        XCTAssertEqual(json["shareGallery"] as? Bool, false)
        XCTAssertEqual(ContributionPayload(draft).expectedRevision, 2)
    }

    func testAcceptedSubmissionCannotBecomeEditableRevision() throws {
        XCTAssertThrowsError(try detail(state: "accepted").revisionDraft())
        XCTAssertThrowsError(try detail(state: "pending_review").revisionDraft())
    }

    func testOldDraftWithoutGalleryConsentRemainsPrivateByDefault() throws {
        let old = #"{"id":"draft-1","title":"Tee","category":"tops","brand":"","styleCode":"","color":"","url":"https://shop.example/tee","photos":[],"choice":"new","targetId":"","publicCredit":false,"submissionLocked":false}"#
        let draft = try JSONDecoder().decode(ContributionDraft.self, from: Data(old.utf8))
        let payload = ContributionPayload(draft)
        XCTAssertFalse(payload.shareGallery)
        XCTAssertFalse(payload.ownershipConfirmed)
        XCTAssertNil(payload.expectedRevision)
    }

    func testMediaTokenRoutingIsLimitedToConfiguredAPIOriginAndPrefix() throws {
        let base = try XCTUnwrap(URL(string: "https://example.cloudfunctions.net/contributionApi"))
        let media = HTTPProductContributionService.authenticatedMediaURL("/v1/community-photos/photo-1", baseURL: base)
        XCTAssertEqual(media?.absoluteString, "https://example.cloudfunctions.net/contributionApi/v1/community-photos/photo-1")
        XCTAssertNotNil(HTTPProductContributionService.authenticatedMediaURL(media!.absoluteString, baseURL: base))
        XCTAssertNil(HTTPProductContributionService.authenticatedMediaURL("https://retailer.example/v1/photo", baseURL: base))
        XCTAssertNil(HTTPProductContributionService.authenticatedMediaURL("https://example.cloudfunctions.net/otherApi/v1/photo", baseURL: base))
        XCTAssertNil(HTTPProductContributionService.authenticatedMediaURL("https://example.cloudfunctions.net/contributionApi/v1/../outside", baseURL: base))
        XCTAssertNil(HTTPProductContributionService.authenticatedMediaURL("https://example.cloudfunctions.net/contributionApi/v1/%2e%2e/outside", baseURL: base))
        XCTAssertNil(HTTPProductContributionService.authenticatedMediaURL("https://user@example.cloudfunctions.net/contributionApi/v1/photo", baseURL: base))
    }

    func testCoverPendingIsNotReportedAsPublished() {
        let receipt = ContributionReceipt(id: "one", state: "awaiting_cover", productId: "product-1", points: 0, reason: nil)
        XCTAssertEqual(receipt.statusTitle, "Accepted, Awaiting Cover")
        XCTAssertTrue(receipt.statusDetail.contains("still needed"))
    }
}
