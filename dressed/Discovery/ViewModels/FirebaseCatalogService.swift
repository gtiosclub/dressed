import Foundation
import FirebaseFirestore

struct FirestoreCatalogPage {
    let records: [RetailCatalogRecord]
    let nextDocumentID: String?
}

/// Firestore defines catalog membership and metadata. The bundle only caches cutout pixels.
struct FirebaseCatalogService: CatalogSearching {
    private actor RecordCache {
        private var records: [RetailCatalogRecord]?
        private var inFlight: Task<[RetailCatalogRecord], Error>?

        func load(using loadPage: @escaping (String?) async throws -> FirestoreCatalogPage) async throws -> [RetailCatalogRecord] {
            if let records { return records }
            if let inFlight { return try await inFlight.value }
            let task = Task {
                var loaded: [RetailCatalogRecord] = []
                var cursor: String?
                var seenCursors: Set<String> = []
                repeat {
                    try Task.checkCancellation()
                    let page = try await loadPage(cursor)
                    loaded += page.records
                    cursor = page.nextDocumentID
                    if let cursor, !seenCursors.insert(cursor).inserted { throw CatalogServiceError.invalidResponse }
                } while cursor != nil
                return loaded
            }
            inFlight = task
            do {
                let loaded = try await task.value
                records = loaded
                inFlight = nil
                return loaded
            } catch {
                inFlight = nil
                throw error
            }
        }

        func clear() {
            records = nil
            inFlight?.cancel()
            inFlight = nil
        }
    }

    private static let sharedCache = RecordCache()

    private let loadPage: (String?) async throws -> FirestoreCatalogPage
    private let resolveCutout: (RetailCatalogRecord) -> URL?
    private let cache: RecordCache

    init() {
        self.loadPage = { try await Self.fetchPage(after: $0) }
        self.resolveCutout = { Self.cachedCutout($0) }
        self.cache = Self.sharedCache
    }

    init(loadPage: @escaping (String?) async throws -> FirestoreCatalogPage,
         resolveCutout: @escaping (RetailCatalogRecord) -> URL? = { Self.cachedCutout($0) }) {
        self.loadPage = loadPage
        self.resolveCutout = resolveCutout
        self.cache = RecordCache()
    }

    static func invalidateCache() async {
        await sharedCache.clear()
    }

    func search(query: String, category: ClothingCategory?) async throws -> CatalogSearchResponse {
        let records = try await cache.load(using: loadPage)
        try Task.checkCancellation()
        let terms = query.split(whereSeparator: \.isWhitespace).map(String.init)
        var seenIDs: Set<String> = []
        let active: [RetailCatalogRecord] = records.filter { $0.status == "active" && seenIDs.insert($0.id).inserted }
        let resolved: [CatalogProduct] = active.map { record in
            var product = record.catalogProduct
            product.cutoutImageURL = resolveCutout(record)
            return product
        }
        let matching: [CatalogProduct] = resolved.filter { product in
            guard category == nil || category == product.category else { return false }
            let fields: [String] = [product.title, product.sourceName, product.brand ?? "", product.category.rawValue]
            return terms.allSatisfy { term in fields.contains { $0.localizedCaseInsensitiveContains(term) } }
        }
        let products = matching.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        return CatalogSearchResponse(products: products, total: products.count, nextOffset: nil)
    }

    private static func fetchPage(after documentID: String?) async throws -> FirestoreCatalogPage {
        let pageSize = 200 // Every request respects the existing Firestore rules limit.
        var query: Query = Firestore.firestore().collection("catalogProducts")
            .order(by: FieldPath.documentID()).limit(to: pageSize)
        if let documentID { query = query.start(after: [documentID]) }
        let snapshot = try await query.getDocuments(source: .server)
        let records = snapshot.documents.compactMap { document -> RetailCatalogRecord? in
            guard let record = try? document.data(as: RetailCatalogRecord.self), record.id == document.documentID else { return nil }
            return record
        }
        return FirestoreCatalogPage(records: records,
                                    nextDocumentID: snapshot.documents.count == pageSize ? snapshot.documents.last?.documentID : nil)
    }

    static func cachedCutout(_ record: RetailCatalogRecord, directory: URL? = Bundle.main.url(forResource: "CatalogPack", withExtension: "bundle")) -> URL? {
        guard let value = record.cutoutImageURL else { return nil }
        if let url = URL(string: value), url.scheme == "https", url.host != nil { return url }
        guard !record.id.contains("/"), !record.id.contains(".."),
              value == "cutouts/\(record.id).webp" || value == "cutouts/\(record.id).png",
              let directory else { return nil }
        let file = directory.appendingPathComponent(value)
        return FileManager.default.fileExists(atPath: file.path) ? file : nil
    }
}
