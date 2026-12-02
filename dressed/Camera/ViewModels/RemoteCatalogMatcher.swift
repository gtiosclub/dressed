import CryptoKit
import FirebaseAuth
import FirebaseFunctions
import Foundation
import UIKit

/// The configured service searches the entire indexed catalog; Firestore remains authoritative for membership.
/// Only a normalized garment crop leaves the phone. No private media is persisted by the callable.
@MainActor
final class RemoteCatalogMatcher: ProductMatching {
    struct Hit: Codable, Equatable { let id: String; let score: Double }
    struct Reply: Codable { let matches: [Hit]; let indexTime: String }
    typealias Query = (Data, ClothingCategory) async throws -> Reply

    static let shared = RemoteCatalogMatcher()

    private let query: Query
    private let catalog: any CatalogSearching
    private let manual: any ProductMatching
    private let ownerID: () -> String?
    private let loadImage: (URL) async throws -> UIImage?
    // Cache only rankings, scoped by authenticated owner and crop. Always re-read catalog membership.
    private var cache: [String: (date: Date, reply: Reply)] = [:]

    init(query: @escaping Query = RemoteCatalogMatcher.call,
         catalog: (any CatalogSearching)? = nil,
         manual: (any ProductMatching)? = nil,
         ownerID: @escaping () -> String? = { Auth.auth().currentUser?.uid },
         loadImage: @escaping (URL) async throws -> UIImage? = RemoteCatalogMatcher.readImage) {
        self.query = query
        self.catalog = catalog ?? DiscoveryCatalogSource.current
        self.manual = manual ?? CatalogVisualMatcher.shared
        self.ownerID = ownerID
        self.loadImage = loadImage
    }

    func matches(for crop: Data, category: ClothingCategory) async throws -> [ProductMatch] {
        guard let owner = ownerID() else { throw CatalogServiceError.notConfigured }
        let image = try Self.prepare(crop)
        let key = owner + ":" + category.rawValue + ":" + SHA256.hash(data: image).map { String(format: "%02x", $0) }.joined()
        try Task.checkCancellation()
        let reply: Reply
        if let saved = cache[key], Date().timeIntervalSince(saved.date) < 300 {
            reply = saved.reply
        } else {
            reply = try await query(image, category)
            try Task.checkCancellation()
            guard ownerID() == owner else { throw CancellationError() }
            if cache.count >= 30 { cache.removeAll() }
            cache[key] = (Date(), reply)
        }
        guard ownerID() == owner else { throw CancellationError() }
        let products = try await catalog.search(query: "", category: nil).products
        let current = Dictionary(products.filter { $0.status == "active" }.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var matches: [ProductMatch] = []
        var seen: Set<String> = []
        for hit in reply.matches.prefix(50) {
            try Task.checkCancellation()
            guard ownerID() == owner else { throw CancellationError() }
            guard hit.score.isFinite, (0...1).contains(hit.score), seen.insert(hit.id).inserted,
                  let product = current[hit.id], category == .other || product.category == category,
                  let url = product.cutoutImageURL, let image = try await loadImage(url) else { continue }
            guard ownerID() == owner else { throw CancellationError() }
            matches.append(ProductMatch(product: product, image: image))
            if matches.count == 3 { break }
        }
        try Task.checkCancellation()
        return matches
    }

    func search(_ query: String) async throws -> [ProductMatch] { try await manual.search(query) }

    /// White removes transparent RGB noise; a proportional square keeps sleeves and shoes intact.
    static func prepare(_ data: Data) throws -> Data {
        guard let image = GarmentImage.upright(data, maximumSide: 1024),
              let canonical = CatalogEmbedding.canonicalImage(image, side: 1024),
              let jpeg = UIImage(cgImage: canonical).jpegData(compressionQuality: 0.9),
              jpeg.count <= 2_000_000 else { throw PrototypeImportError.invalidImage }
        return jpeg
    }

    private static func call(_ crop: Data, _ category: ClothingCategory) async throws -> Reply {
        let callable = Functions.functions().httpsCallable("matchCatalogProducts")
        callable.timeoutInterval = 90
        let response = try await callable.call(["imageBase64": crop.base64EncodedString(), "category": category.rawValue])
        let data = try JSONSerialization.data(withJSONObject: response.data)
        return try JSONDecoder().decode(Reply.self, from: data)
    }

    private static func readImage(_ url: URL) async throws -> UIImage? {
        if url.isFileURL { return UIImage(contentsOfFile: url.path) }
        guard url.scheme == "https" else { return nil }
        let (data, response) = try await URLSession.shared.data(for: URLRequest(url: url, timeoutInterval: 15))
        guard (response as? HTTPURLResponse)?.statusCode == 200, data.count <= 8_000_000 else { return nil }
        return UIImage(data: data)
    }
}

/// Deployment controls rollout for everyone: teammates do not need local environment flags or keys.
@MainActor
final class ConfiguredProductMatcher: ProductMatching {
    static let shared = ConfiguredProductMatcher()
    private var configuration: (owner: String, date: Date, enabled: Bool)?
    private var local: any ProductMatching {
        if let indexed = CatalogIndexMatcher.configured { return indexed }
        return CatalogVisualMatcher.shared
    }
    func matches(for crop: Data, category: ClothingCategory) async throws -> [ProductMatch] {
        guard let owner = Auth.auth().currentUser?.uid else { return try await local.matches(for: crop, category: category) }
        let enabled: Bool
        if let saved = configuration, saved.owner == owner, Date().timeIntervalSince(saved.date) < 60 {
            enabled = saved.enabled
        } else {
            do {
                let callable = Functions.functions().httpsCallable("catalogMatchingConfiguration")
                callable.timeoutInterval = 10
                let reply = try await callable.call([:])
                guard let data = reply.data as? [String: Any], let value = data["matchingEnabled"] as? Bool else {
                    throw CatalogServiceError.invalidResponse
                }
                enabled = value
                configuration = (owner, Date(), value)
            } catch {
                try Task.checkCancellation()
                enabled = false // Existing local matching survives an undeployed/unavailable control plane.
            }
        }
        try Task.checkCancellation()
        guard Auth.auth().currentUser?.uid == owner else { throw CancellationError() }
        if enabled { return try await RemoteCatalogMatcher.shared.matches(for: crop, category: category) }
        return try await local.matches(for: crop, category: category)
    }
    func search(_ query: String) async throws -> [ProductMatch] { try await local.search(query) }
}
