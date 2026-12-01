import UIKit
import XCTest
@testable import dressed

final class CatalogIndexTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: directory)
    }

    private func writePack(_ items: [(id: String, category: String, vector: [Float])],
                           model: String = CatalogEmbedding.model,
                           imagePath: String? = nil,
                           colors: [[Float]]? = nil) throws {
        let products = items.map { item -> [String: Any] in
            ["id": item.id, "category": item.category, "retailer": "Fixture", "title": "Item \(item.id)",
             "productURL": "https://shop.example/\(item.id)", "source": "fixture", "status": "needsReview",
             "cutoutImageURL": imagePath ?? "cutouts/\(item.id).png",
             "retailProduct": [
                "id": item.id, "schemaVersion": 1, "sourceURL": "https://shop.example/\(item.id)",
                "identifiers": [String: String](), "attributes": [String: String](), "photos": [Any](),
                "variants": [Any](), "variantOptions": [String: Any](), "offers": [Any](),
                "evidence": [String: Any](), "warnings": [String](), "observedAt": "2026-11-27T00:00:00Z",
                "requiresReview": true,
             ]]
        }
        var index: [String: Any] = ["model": model, "dimension": 2, "products": products]
        if let colors { index["colors"] = colors }
        try JSONSerialization.data(withJSONObject: index)
            .write(to: directory.appendingPathComponent("index.json"))
        let vectors = items.flatMap(\.vector)
        try vectors.withUnsafeBufferPointer { Data(buffer: $0) }
            .write(to: directory.appendingPathComponent("vectors.bin"))
    }

    @MainActor
    func testMatcherUsesCloudMembershipAndMetadata() async throws {
        try writePack([("removed", "tops", [1, 0]), ("active", "tops", [0, 1])])
        let index = try CatalogIndex(directory: directory)
        let cached = try XCTUnwrap(index.entries.last?.product)
        let active = CatalogProduct(id: cached.id, sourceId: cached.sourceId, sourceName: cached.sourceName,
            externalId: cached.externalId, title: "Updated cloud title", productURL: cached.productURL,
            category: cached.category, brand: nil, imageURL: nil, priceCents: nil, currency: nil,
            availability: "unknown", status: "active", lastCheckedAt: "", cutoutImageURL: cached.cutoutImageURL)
        let catalog = CatalogFixture(products: [active])
        let matcher = CatalogIndexMatcher(index: index, embedding: EmbeddingFixture(), catalog: catalog)
        let matches = try await matcher.matches(for: Data(), category: .tops)
        XCTAssertEqual(matches.map(\.id), ["active"])
        XCTAssertEqual(matches.first?.product.title, "Updated cloud title")
        let emptyMatcher = CatalogIndexMatcher(index: index, embedding: EmbeddingFixture(),
                                               catalog: CatalogFixture(products: []))
        let empty = try await emptyMatcher.matches(for: Data(), category: .tops)
        XCTAssertTrue(empty.isEmpty, "A local vector must not resurrect an absent cloud product")
    }

    private struct EmbeddingFixture: PieceEmbedding {
        func vector(for cutout: Data) async throws -> [Float] { [1, 0] }
    }

    private struct CatalogFixture: CatalogSearching {
        let products: [CatalogProduct]
        func search(query: String, category: ClothingCategory?) async throws -> CatalogSearchResponse {
            CatalogSearchResponse(products: products, total: products.count, nextOffset: nil)
        }
    }

    func testNearestSearchesCategoryFirstThenFillsFromOthers() throws {
        try writePack([("far", "tops", [0, 1]), ("shoe", "shoes", [1, 0]),
                       ("near", "tops", [0.9, 0.436]), ("hat", "accessories", [0.8, 0.6])])
        let index = try CatalogIndex(directory: directory)
        XCTAssertEqual(index.nearest(to: [1, 0], category: .tops).map(\.product.id), ["near", "far", "shoe"])
        XCTAssertEqual(index.nearest(to: [1, 0], category: .other).first?.product.id, "shoe")
        XCTAssertTrue(index.nearest(to: [1, 0, 0], category: .tops).isEmpty, "Wrong vector size")
        XCTAssertEqual(index.search("item hat").map(\.product.id), ["hat"])
        let product = try XCTUnwrap(index.entries.first?.product)
        XCTAssertEqual(product.displayImageURL, directory.appendingPathComponent("cutouts/far.png"))
    }

    func testRejectsOtherModelsBadSizesAndEscapingImagePaths() throws {
        try writePack([("a", "tops", [1, 0])], model: "other-model")
        XCTAssertThrowsError(try CatalogIndex(directory: directory))
        try writePack([("a", "tops", [1])])
        XCTAssertThrowsError(try CatalogIndex(directory: directory))
        try writePack([("a", "tops", [1, 0])], imagePath: "../secret.png")
        XCTAssertThrowsError(try CatalogIndex(directory: directory))
    }

    func testHostedRecordsOnlyUseSecureCutoutURLs() throws {
        try writePack([("a", "tops", [1, 0])])
        let data = try Data(contentsOf: directory.appendingPathComponent("index.json"))
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        var record = try XCTUnwrap((json["products"] as? [[String: Any]])?.first)
        for (value, expected) in [("https://img.example/a.png", "https://img.example/a.png"),
                                  ("http://img.example/a.png", nil), ("cutouts/a.png", nil)] {
            record["cutoutImageURL"] = value
            let decoded = try JSONDecoder().decode(
                RetailCatalogRecord.self, from: JSONSerialization.data(withJSONObject: record))
            XCTAssertEqual(decoded.catalogProduct.cutoutImageURL?.absoluteString, expected)
        }
    }

    /// A visually close product in the wrong colour ranks below a slightly less similar one in the right colour.
    func testColourAgreementOutranksSmallVisualDifferences() throws {
        let cream: [Float] = [90, 0, 8], green: [Float] = [30, -20, 5]
        try writePack([("cream-knit", "tops", [1, 0]), ("green-crew", "tops", [0.95, 0.312])],
                      colors: [cream, green])
        let index = try CatalogIndex(directory: directory)
        XCTAssertEqual(index.nearest(to: [1, 0], category: .tops).first?.product.id, "cream-knit")
        XCTAssertEqual(index.nearest(to: [1, 0], category: .tops, color: GarmentColor.Lab(32, -18, 4))
            .first?.product.id, "green-crew")
    }

    /// A worn shoe's crop is mostly trouser hem, so its colour must not reorder shoes.
    func testShoesRankOnLooksNotCropColour() throws {
        try writePack([("white-trainer", "shoes", [1, 0]), ("navy-flat", "shoes", [0.95, 0.312])],
                      colors: [[85, 0, 0], [15, 2, -10]])
        let index = try CatalogIndex(directory: directory)
        XCTAssertEqual(index.nearest(to: [1, 0], category: .shoes, color: GarmentColor.Lab(15, 2, -10))
            .first?.product.id, "white-trainer")
    }

    func testPackAcceptsWebPCutoutsAndProductsShowOnlyCutouts() throws {
        try writePack([("a", "tops", [1, 0])], imagePath: "cutouts/a.webp")
        let product = try XCTUnwrap(CatalogIndex(directory: directory).entries.first?.product)
        XCTAssertEqual(product.displayImageURL, directory.appendingPathComponent("cutouts/a.webp"))
        var withoutCutout = product
        withoutCutout.cutoutImageURL = nil
        XCTAssertNil(withoutCutout.displayImageURL, "A retailer photo must never stand in for a cutout")
    }

    func testGarmentColourReadsOpaquePixelsOfACutout() throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        let png = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 40), format: format).pngData { context in
            UIColor(red: 0.1, green: 0.4, blue: 0.2, alpha: 1).setFill()
            context.fill(CGRect(x: 10, y: 10, width: 20, height: 20))
        }
        let lab = try XCTUnwrap(GarmentColor.lab(from: png))
        XCTAssertLessThan(lab.y, -15, "green, not the transparent background")
        XCTAssertEqual(GarmentColor.similarity(lab, lab), 1)
    }

    /// Canonical preparation hides the background, so only the cutout is compared.
    func testCanonicalImageCentersTheCutoutOnWhite() throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let tall = UIGraphicsImageRenderer(size: CGSize(width: 20, height: 80), format: format).image { context in
            UIColor.black.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 20, height: 80))
        }
        let canonical = try XCTUnwrap(CatalogEmbedding.canonicalImage(XCTUnwrap(tall.cgImage), side: 100))
        XCTAssertEqual(canonical.width, 100)
        XCTAssertEqual(canonical.height, 100)
        XCTAssertEqual(CatalogEmbedding.normalized([3, 4]), [0.6, 0.8])
        XCTAssertNil(CatalogEmbedding.normalized([0, 0]))
    }
}
