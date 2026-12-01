import Foundation

/// Sidecar written beside each L1 aligned-outfit PNG so wear lookups can match garment sets without reversing the hash.
struct AlignedOutfitCacheMeta: Codable, Equatable {
    var garmentIds: [String]
    var avatarVersion: Int
    var processingVersion: Int
    /// Avatar the outfit was rendered on. Nil for entries written before avatars were recorded.
    var avatarId: String? = nil

    static func relativePath(cacheKey: String) -> String {
        "outfits/\(cacheKey).meta.json"
    }

    var normalizedGarmentIds: [String] {
        Array(Set(garmentIds)).sorted()
    }
}

/// Outfit renders belong to the pieces *and* the avatar they were drawn on.
enum AlignedOutfitAvatarMatch {
    nonisolated private static let legacyClaimFile = "legacy-outfit-cache-avatar-id.txt"

    /// Entries without an avatar id predate avatar tagging; the first avatar to read them claims all of them.
    nonisolated static func accepts(entryAvatarId: String?, currentAvatarId: String?, root: URL) -> Bool {
        guard let current = currentAvatarId?.trimmingCharacters(in: .whitespacesAndNewlines),
              !current.isEmpty else { return true }
        if let entry = entryAvatarId?.trimmingCharacters(in: .whitespacesAndNewlines), !entry.isEmpty {
            return entry == current
        }
        let claimURL = root.appendingPathComponent(legacyClaimFile)
        if let data = try? Data(contentsOf: claimURL),
           let claimed = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
           !claimed.isEmpty {
            return claimed == current
        }
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try? Data(current.utf8).write(to: claimURL, options: .atomic)
        return true
    }
}

/// The outfit image currently on the avatar, used as the starting point when one piece changes.
struct AlignedOutfitSwapBase: Sendable, Equatable {
    /// Garment ids painted into `imagePath`.
    var garmentIds: [String]
    /// Relative to the try-on library root.
    var imagePath: String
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