import UIKit

/// Renders aligned outfit PNGs into L1/Firebase without mutating the active try-on draft.
actor AlignedOutfitPrefetchService {
    private let ownerId: String
    private let library: TryOnLibrary
    private let pipeline: TryOnPipeline
    private var inFlight = Set<String>()

    init(ownerId: String) {
        let trimmed = ownerId.trimmingCharacters(in: .whitespacesAndNewlines)
        self.ownerId = trimmed.isEmpty ? "local" : trimmed
        library = TryOnLibrary(ownerId: self.ownerId)
        pipeline = TryOnPipeline(library: library, ownerId: self.ownerId)
    }

  /// Writes cache when missing; skips combos that already have a valid local PNG.
  func prefetch(
    garmentIds: [String],
    closet: [ClothingItem],
    photo: (String) -> UIImage?,
    apiKey: String
  ) async {
    let cacheKey = await cachedKey(garmentIds: garmentIds)
    guard !cacheKey.isEmpty else { return }
    guard inFlight.insert(cacheKey).inserted else { return }
    defer { inFlight.remove(cacheKey) }

    if await library.alignedOutfitCacheExists(cacheKey),
       await library.alignedOutfitCacheIsValid(cacheKey) {
      return
    }

    let snapshot = await library.snapshot()
    guard let avatar = snapshot.avatar else { return }

    var garments = snapshot.garments
    for id in garmentIds {
      if garments.contains(where: { $0.id == id && $0.avatarVersion == avatar.version }) {
        continue
      }
      guard let item = closet.first(where: { $0.id == id }) else {
        #if DEBUG
        await MainActor.run {
          NSLog("[TryOn] prefetch missing closet item id=%@", id)
        }
        #endif
        continue
      }
      guard let template = TryOnTemplateID.suggested(for: item.category),
            let image = photo(id) else {
        #if DEBUG
        await MainActor.run {
          NSLog("[TryOn] prefetch missing photo or template item=%@", id)
        }
        #endif
        continue
      }
      guard let asset = try? await pipeline.ensureClosetReference(
        item: item,
        template: template,
        photo: image,
        avatar: avatar
      ) else {
        #if DEBUG
        await MainActor.run {
          NSLog("[TryOn] prefetch ensureClosetReference failed item=%@", id)
        }
        #endif
        continue
      }
      if let idx = garments.firstIndex(where: { $0.id == id }) {
        garments[idx] = asset
      } else {
        garments.append(asset)
      }
    }

    let readyIds = garmentIds.filter { id in
      garments.contains {
        $0.id == id
          && $0.avatarVersion == avatar.version
          && ($0.status == .ready || $0.status == .needsReview)
      }
    }
    guard readyIds.count == garmentIds.count else {
      #if DEBUG
      await MainActor.run {
        NSLog(
          "[TryOn] prefetch skipped cacheKey=%@ — garments not ready (%d/%d)",
          cacheKey,
          readyIds.count,
          garmentIds.count
        )
      }
      #endif
      return
    }

    var outfit = snapshot.draft ?? TryOnOutfit(
      id: UUID().uuidString,
      userID: ownerId,
      avatarID: avatar.id,
      name: "Prefetch",
      selectedGarmentIDs: [],
      placements: [],
      componentOverrides: [],
      revision: 0,
      createdAt: Date(),
      updatedAt: Date()
    )
    outfit.selectedGarmentIDs = readyIds.sorted()
    outfit.placements = readyIds.map { TryOnGarmentPlacement.identity(garmentID: $0) }

    do {
      let composite = try await pipeline.composeAlignedOutfit(
        avatar: avatar,
        outfit: outfit,
        garments: garments,
        key: apiKey,
        progress: { _ in }
      )
      let relative = try await library.saveAlignedOutfitCache(composite, cacheKey: cacheKey)
      if let pngData = TryOnBitmap.pngData(from: composite),
         OutfitCompositeFunctions.isOwnerSignedIn(ownerId) {
        let record = OutfitCompositeRecord(
          id: cacheKey,
          cacheKey: cacheKey,
          ownerId: ownerId,
          garmentIds: readyIds.sorted(),
          avatarId: avatar.id,
          avatarVersion: avatar.version,
          processingVersion: TryOnVersions.alignedOutfitProcessing,
          storagePath: OutfitCompositeRecord.storagePath(ownerId: ownerId, cacheKey: cacheKey),
          status: .ready,
          createdAt: Date(),
          updatedAt: Date()
        )
        await OutfitCompositeFunctions.upload(record: record, pngData: pngData)
      }
      #if DEBUG
      await MainActor.run {
        NSLog("[TryOn] prefetch outfit cacheKey=%@ path=%@", cacheKey, relative)
      }
      #endif
    } catch {
      #if DEBUG
      await MainActor.run {
        NSLog("[TryOn] prefetch outfit failed cacheKey=%@ %@", cacheKey, error.localizedDescription)
      }
      #endif
    }
  }

  private func cachedKey(garmentIds: [String]) async -> String {
    let snapshot = await library.snapshot()
    guard let avatar = snapshot.avatar else { return "" }
    return OutfitCompositeRecord.cacheKey(garmentIds: garmentIds, avatarVersion: avatar.version)
  }
}