import Foundation

// The bundled catalog pack: products with studio cut-out images and one matching vector each
// (backend/catalog/cutouts). Loaded once through BundledCatalog.
nonisolated struct CatalogIndex: Sendable {
    struct Entry: Sendable {
        let product: CatalogProduct
        /// Local cut-out image inside the pack.
        let cutout: URL
    }

    let model: String
    let entries: [Entry]
    private let dimension: Int
    private let vectors: [Float]
    /// Each product's dominant CIELAB colour, parallel to `entries`, when the pack has them.
    private let colors: [GarmentColor.Lab]?
    /// How much colour agreement counts next to visual similarity when ranking matches.
    static let colorWeight: Float = 0.4

    enum LoadError: Error {
        case unsupportedModel(String)
        case sizeMismatch
        case unsafeImagePath(String)
    }

    private struct File: Decodable {
        let model: String
        let dimension: Int
        let products: [RetailCatalogRecord]
        let colors: [[Float]]?
    }

    init(directory: URL) throws {
        let file = try JSONDecoder().decode(File.self, from:
            Data(contentsOf: directory.appendingPathComponent("index.json")))
        guard file.model == CatalogEmbedding.model else { throw LoadError.unsupportedModel(file.model) }
        let bytes = try Data(contentsOf: directory.appendingPathComponent("vectors.bin"))
        guard file.dimension > 0, file.dimension <= 4096,
              bytes.count == file.products.count * file.dimension * MemoryLayout<Float>.size else {
            throw LoadError.sizeMismatch
        }
        model = file.model
        dimension = file.dimension
        vectors = bytes.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        if let colors = file.colors, colors.count == file.products.count, colors.allSatisfy({ $0.count == 3 }) {
            self.colors = colors.map { GarmentColor.Lab($0[0], $0[1], $0[2]) }
        } else {
            self.colors = nil
        }
        entries = try file.products.map { record in
            let path = record.cutoutImageURL ?? ""
            guard path == "cutouts/\(record.id).png" || path == "cutouts/\(record.id).webp",
                  !record.id.contains("/"), !record.id.contains("..") else {
                throw LoadError.unsafeImagePath(path)
            }
            let cutout = directory.appendingPathComponent(path)
            var product = record.catalogProduct
            product.cutoutImageURL = cutout
            return Entry(product: product, cutout: cutout)
        }
    }

    /// The most similar products to a unit-length query. The piece's category is searched first;
    /// other categories only fill in when it has fewer than `limit` products. With the piece's colour,
    /// products of the same colour rank above visually similar ones in a different colour.
    /// Shoes rank on looks alone: a worn shoe's crop is largely the trouser hem, so its colour misleads.
    func nearest(to query: [Float], category: ClothingCategory, color: GarmentColor.Lab? = nil,
                 limit: Int = 3) -> [Entry] {
        guard query.count == dimension else { return [] }
        let scored = entries.indices.map { index -> (index: Int, sameCategory: Bool, score: Float) in
            var score: Float = 0
            let start = index * dimension
            for offset in 0..<dimension { score += vectors[start + offset] * query[offset] }
            if let color, let colors, category != .shoes {
                score += Self.colorWeight * GarmentColor.similarity(color, colors[index])
            }
            return (index, category == .other || entries[index].product.category == category, score)
        }
        return scored.sorted { lhs, rhs in
            lhs.sameCategory != rhs.sameCategory ? lhs.sameCategory : lhs.score > rhs.score
        }
        .prefix(limit).map { entries[$0.index] }
    }

    func search(_ query: String, limit: Int = 24) -> [Entry] {
        let terms = query.split(whereSeparator: \.isWhitespace).map(String.init)
        return Array(entries.filter { entry in
            terms.allSatisfy { term in
                [entry.product.title, entry.product.sourceName, entry.product.category.rawValue]
                    .contains { $0.localizedCaseInsensitiveContains(term) }
            }
        }.prefix(limit))
    }
}
