import UIKit
import XCTest
@testable import dressed

@MainActor
final class RemoteCatalogMatcherTests: XCTestCase {
    private struct Catalog: CatalogSearching {
        let products: [CatalogProduct]
        func search(query: String, category: ClothingCategory?) async throws -> CatalogSearchResponse {
            CatalogSearchResponse(products: products, total: products.count, nextOffset: nil)
        }
    }
    private func product(_ id: String, category: ClothingCategory = .tops, status: String = "active") -> CatalogProduct {
        CatalogProduct(id: id, sourceId: "test", sourceName: "Test", externalId: id, title: id,
                       productURL: URL(string: "https://example.com/\(id)")!, category: category,
                       brand: nil, imageURL: nil, priceCents: nil, currency: nil, availability: "unknown",
                       status: status, lastCheckedAt: "", cutoutImageURL: URL(string: "https://example.com/\(id).png"))
    }
    func testProviderOrderSurvivesAndRemovedWrongCategoryAndDuplicatesAreExcluded() async throws {
        let matcher = RemoteCatalogMatcher(query: { _, _ in
            .init(matches: [.init(id: "removed", score: 1), .init(id: "shoe", score: 0.99),
                            .init(id: "b", score: 0.9), .init(id: "a", score: 0.8), .init(id: "b", score: 0.7)], indexTime: "test")
        }, catalog: Catalog(products: [product("a"), product("b"), product("removed", status: "removed"), product("shoe", category: .shoes)]),
        manual: NoProductMatches(), ownerID: { "test-owner" }, loadImage: { _ in UIImage() })
        let result = try await matcher.matches(for: RecognitionDemoImage.make(), category: .tops)
        XCTAssertEqual(result.map(\.id), ["b", "a"])
    }
    func testSameCropUsesShortLivedCacheAndAccountChangeRejectsInFlightReply() async throws {
        var owner: String? = "first"
        var calls = 0
        let matcher = RemoteCatalogMatcher(query: { _, _ in
            calls += 1
            return .init(matches: [], indexTime: "test")
        }, catalog: Catalog(products: []), manual: NoProductMatches(), ownerID: { owner })
        let photo = RecognitionDemoImage.make()
        _ = try await matcher.matches(for: photo, category: .tops)
        _ = try await matcher.matches(for: photo, category: .tops)
        XCTAssertEqual(calls, 1)
        owner = "second"
        _ = try await matcher.matches(for: photo, category: .tops)
        XCTAssertEqual(calls, 2)
        let switching = RemoteCatalogMatcher(query: { _, _ in
            owner = nil
            return .init(matches: [], indexTime: "test")
        }, catalog: Catalog(products: []), manual: NoProductMatches(), ownerID: { owner })
        do {
            _ = try await switching.matches(for: photo, category: .tops)
            XCTFail("An account switch must invalidate the response")
        } catch is CancellationError { }
    }
    func testInvalidPhotoAndProviderFailureDoNotProduceLocalGuesses() async throws {
        let matcher = RemoteCatalogMatcher(query: { _, _ in throw CatalogServiceError.server(503) },
            catalog: Catalog(products: []), manual: NoProductMatches(), ownerID: { "test-owner" })
        XCTAssertThrowsError(try RemoteCatalogMatcher.prepare(Data()))
        do {
            _ = try await matcher.matches(for: RecognitionDemoImage.make(), category: .tops)
            XCTFail("Must preserve failure rather than return arbitrary local matches")
        } catch CatalogServiceError.server(503) { }
    }
    func testQueryImageIsBoundedAndMetadataFreeJPEG() throws {
        let data = try RemoteCatalogMatcher.prepare(RecognitionDemoImage.make())
        let image = try XCTUnwrap(UIImage(data: data)?.cgImage)
        XCTAssertEqual(image.width, 1024)
        XCTAssertEqual(image.height, 1024)
        XCTAssertLessThan(data.count, 2_000_000)
        XCTAssertEqual(Array(data.prefix(2)), [255, 216])
    }
}
