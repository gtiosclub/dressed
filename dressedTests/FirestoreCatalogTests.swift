import XCTest
@testable import dressed

@MainActor
final class FirestoreCatalogTests: XCTestCase {
    private func record(_ id: String, status: String = "active", cutout: String? = nil) throws -> RetailCatalogRecord {
        let value: [String: Any] = [
            "id": id, "category": "tops", "retailer": "Test store", "title": "Shirt \(id)",
            "productURL": "https://shop.example/\(id)", "source": "fixture", "status": status,
            "cutoutImageURL": cutout ?? "cutouts/\(id).webp",
            "retailProduct": [
                "id": id, "schemaVersion": 1, "sourceURL": "https://shop.example/\(id)",
                "identifiers": [String: String](), "attributes": [String: String](), "photos": [Any](),
                "variants": [Any](), "variantOptions": [String: Any](), "offers": [Any](),
                "evidence": [String: Any](), "warnings": [String](), "observedAt": "2026-12-01T00:00:00Z",
                "requiresReview": false
            ]
        ]
        return try JSONDecoder().decode(RetailCatalogRecord.self, from: JSONSerialization.data(withJSONObject: value))
    }

    func testReadsPastTwoHundredAndFindsLastPage() async throws {
        let records = try (0..<287).map { try record(String(format: "%03d", $0)) }
        var cursors: [String?] = []
        let service = FirebaseCatalogService(loadPage: { cursor in
            cursors.append(cursor)
            return cursor == nil
                ? FirestoreCatalogPage(records: Array(records.prefix(200)), nextDocumentID: "199")
                : FirestoreCatalogPage(records: Array(records.suffix(87)), nextDocumentID: nil)
        }, resolveCutout: { _ in nil })
        let all = try await service.search(query: "", category: nil)
        XCTAssertEqual(all.total, 287, "Missing cache images must not hide cloud records")
        XCTAssertEqual(cursors.count, 2)
        XCTAssertEqual(cursors[1], "199")
        let last = try await service.search(query: "286", category: .tops)
        XCTAssertEqual(last.products.map(\.id), ["286"])
        XCTAssertEqual(cursors.count, 2, "Subsequent searches must reuse the session catalog cache")
    }

    func testOnlyActiveFirestoreRecordsAppearAndErrorsDoNotFallBackToBundle() async throws {
        let rows = [try record("active"), try record("removed", status: "removed"), try record("pending", status: "needs_review")]
        let service = FirebaseCatalogService(loadPage: { _ in FirestoreCatalogPage(records: rows, nextDocumentID: nil) }, resolveCutout: { _ in nil })
        let result = try await service.search(query: "", category: nil)
        XCTAssertEqual(result.products.map(\.id), ["active"])
        enum Offline: Error { case unavailable }
        let offline = FirebaseCatalogService(loadPage: { _ in throw Offline.unavailable })
        do { _ = try await offline.search(query: "", category: nil); XCTFail("Must surface the cloud error") } catch {}
    }

    func testCutoutCacheRejectsEscapingPathsAndAcceptsExactExistingAsset() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory.appendingPathComponent("cutouts"), withIntermediateDirectories: true)
        let file = directory.appendingPathComponent("cutouts/shirt.webp")
        try Data([1]).write(to: file)
        XCTAssertEqual(FirebaseCatalogService.cachedCutout(try record("shirt"), directory: directory), file)
        XCTAssertNil(FirebaseCatalogService.cachedCutout(try record("missing"), directory: directory))
        XCTAssertNil(FirebaseCatalogService.cachedCutout(try record("shirt", cutout: "../private.jpg"), directory: directory))
        XCTAssertNil(FirebaseCatalogService.cachedCutout(try record("shirt", cutout: "file:///private.jpg"), directory: directory))
    }
}
