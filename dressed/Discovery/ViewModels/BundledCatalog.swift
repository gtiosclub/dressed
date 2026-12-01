import Foundation
import ImageIO
import UIKit

/// The curated catalog shipped in the app: studio cutouts plus matching vectors, built and reviewed by
/// `backend/catalog/cutouts`. Every signed-in user sees the same products; nothing is downloaded.
enum BundledCatalog {
    /// `CatalogPack.bundle` in the app, or in Debug the folder at `-catalogPackPath <folder>`.
    static let index: CatalogIndex? = {
        var directory = Bundle.main.url(forResource: "CatalogPack", withExtension: "bundle")
        #if DEBUG
        if let path = UserDefaults.standard.string(forKey: "catalogPackPath") {
            directory = URL(fileURLWithPath: path, isDirectory: true)
        }
        #endif
        guard let directory else { return nil }
        do {
            return try CatalogIndex(directory: directory)
        } catch {
            print("Catalog pack could not be loaded: \(error)")
            return nil
        }
    }()
}

/// Discovery's product catalog read from the bundled pack. Only products with a cutout exist in it.
struct BundledCatalogService: CatalogSearching {
    let index: CatalogIndex

    func search(query: String, category: ClothingCategory?) async throws -> CatalogSearchResponse {
        try Task.checkCancellation()
        let terms = query.split(whereSeparator: \.isWhitespace).map(String.init)
        let products = index.entries.map(\.product).filter { product in
            (category == nil || category == product.category) && terms.allSatisfy { term in
                [product.title, product.sourceName, product.brand ?? "", product.category.rawValue]
                    .contains { $0.localizedCaseInsensitiveContains(term) }
            }
        }
        return CatalogSearchResponse(products: products, total: products.count, nextOffset: nil)
    }
}

/// Decoded, downsampled cutouts for grid tiles, cached so scrolling never re-decodes.
enum CatalogCutoutCache {
    private static let cache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.totalCostLimit = 48 * 1024 * 1024
        return cache
    }()

    static func cached(_ url: URL, maxPixel: Int) -> UIImage? {
        cache.object(forKey: key(url, maxPixel))
    }

    static func load(_ url: URL, maxPixel: Int) async -> UIImage? {
        if let image = cached(url, maxPixel: maxPixel) { return image }
        let image = await Task.detached(priority: .userInitiated) { () -> UIImage? in
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                      kCGImageSourceCreateThumbnailFromImageAlways: true,
                      kCGImageSourceThumbnailMaxPixelSize: maxPixel,
                      kCGImageSourceCreateThumbnailWithTransform: true,
                      kCGImageSourceShouldCacheImmediately: true,
                  ] as CFDictionary) else { return nil }
            return UIImage(cgImage: cgImage)
        }.value
        if let image {
            cache.setObject(image, forKey: key(url, maxPixel), cost: image.cgImage.map { $0.bytesPerRow * $0.height } ?? 0)
        }
        return image
    }

    private static func key(_ url: URL, _ maxPixel: Int) -> NSString {
        "\(url.path)#\(maxPixel)" as NSString
    }
}
