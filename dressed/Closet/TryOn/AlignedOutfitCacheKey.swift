import Foundation

/// Sidecar written beside each L1 aligned-outfit PNG so wear lookups can match garment sets without reversing the hash.
struct AlignedOutfitCacheMeta: Codable, Equatable {
    var garmentIds: [String]
    var avatarVersion: Int
    var processingVersion: Int

    static func relativePath(cacheKey: String) -> String {
        "outfits/\(cacheKey).meta.json"
    }

    var normalizedGarmentIds: [String] {
        Array(Set(garmentIds)).sorted()
    }
}

/// Shared cache-key inputs for prefetch, studio wear gates, and L1 lookup.
enum AlignedOutfitCacheKey {
    /// Sorted unique ids for aligned-outfit cache keys — one id per body slot from studio `worn`.
    static func garmentIds(from worn: [ClothingCategory: ClothingItem]) -> [String] {
        var ids: [String] = []
        if let hat = worn[.accessories], hat.isHeadwearLike {
            ids.append(hat.id)
        }
        if let scarf = worn[.accessories], scarf.isScarfLike {
            ids.append(scarf.id)
        } else if let jewelry = worn[.accessories], jewelry.isTorsoAccessoryLike {
            ids.append(jewelry.id)
        } else if let top = [ClothingCategory.tops, .outerwear].compactMap({ worn[$0] }).first {
            ids.append(top.id)
        }
        if let bottom = [ClothingCategory.pants, .skirts, .dresses].compactMap({ worn[$0] }).first {
            ids.append(bottom.id)
        }
        if let shoes = worn[.shoes] {
            ids.append(shoes.id)
        }
        return ids
    }

    /// One id per `TryOnBodySlot` from a try-on draft selection (any visibility / fit status).
    static func garmentIds(
        selectedGarmentIDs: [String],
        garments: [TryOnGarmentAsset]
    ) -> [String] {
        var bySlot: [TryOnBodySlot: String] = [:]
        for id in selectedGarmentIDs {
            guard let garment = garments.first(where: { $0.id == id }),
                  let slot = garment.tryOnBodySlot else { continue }
            bySlot[slot] = id
        }
        return bySlot.values.sorted()
    }

    static func cacheKey(garmentIds: [String], avatarVersion: Int) -> String {
        OutfitCompositeRecord.cacheKey(garmentIds: garmentIds, avatarVersion: avatarVersion)
    }
}