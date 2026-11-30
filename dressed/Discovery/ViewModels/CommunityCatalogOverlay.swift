import FirebaseAuth
import Foundation

/// Keep the curated catalog when enabling submissions. Server revocations also
/// shadow bundled records, so a rejected/revoked override cannot reappear offline.
@MainActor
struct CommunityCatalogOverlay: CatalogSearching {
    let curated: any CatalogSearching

    func search(query: String, category: ClothingCategory?) async throws -> CatalogSearchResponse {
        guard let owner = Auth.auth().currentUser?.uid else { throw ContributionError.authentication }
        struct Page: Decodable {
            let products: [RetailCatalogRecord]
            let total: Int
            let nextOffset: Int?
            let suppressedIds: [String]?
        }
        var parameters = [URLQueryItem(name: "q", value: query), URLQueryItem(name: "limit", value: "100")]
        if let category { parameters.append(URLQueryItem(name: "category", value: category.rawValue)) }
        let bytes = try await HTTPProductContributionService(ownerId: owner).request("v1/products", query: parameters)
        let page = try JSONDecoder().decode(Page.self, from: bytes)
        let base = try await curated.search(query: query, category: category)
        try Task.checkCancellation()
        let hidden = Set(page.suppressedIds ?? [])
        var products = Dictionary(base.products.filter { !hidden.contains($0.id) }.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
        for record in page.products {
            let product = record.catalogProduct
            if product.cutoutImageURL != nil { products[product.id] = product }
        }
        let sorted = products.values.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        return CatalogSearchResponse(products: sorted, total: sorted.count, nextOffset: page.nextOffset)
    }
}
