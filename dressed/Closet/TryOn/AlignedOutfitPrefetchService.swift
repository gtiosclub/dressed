import UIKit

/// Renders aligned outfit PNGs into L1 (and optional Firebase L2) without mutating the active try-on draft.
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

  /// Renders multiple combos with bounded parallelism; each row still skips L1 hits and dedupes in-flight keys.
  func prefetchCombos(
    combos: [[String]],
    closet: [ClothingItem],
    photo: @escaping (String) -> UIImage?,
    apiKey: String,
    parallelLimit: Int = TryOnVersions.outfitPrefetchParallelLimit
  ) async {
    var seen = Set<String>()
    let unique = combos.compactMap { ids -> [String]? in
      let sorted = Array(Set(ids)).sorted()
      guard sorted.count >= 2 else { return nil }
      let key = sorted.joined(separator: ",")
      guard seen.insert(key).inserted else { return nil }
      return sorted
    }
    guard !unique.isEmpty else { return }
    let limit = max(1, parallelLimit)
    await withTaskGroup(of: Void.self) { group in
      var iterator = unique.makeIterator()
      for _ in 0..<min(limit, unique.count) {
        guard let ids = iterator.next() else { break }
        group.addTask {
          _ = await self.prefetch(garmentIds: ids, closet: closet, photo: photo, apiKey: apiKey)
        }
      }
      for await _ in group {
        guard let ids = iterator.next() else { continue }
        group.addTask {
          _ = await self.prefetch(garmentIds: ids, closet: closet, photo: photo, apiKey: apiKey)
        }
      }
    }
  }

  /// Writes cache when missing; skips combos that already have a valid local PNG.
  /// Returns nil once the combo is cached, otherwise a message the user can read.
  @discardableResult
  func prefetch(
    garmentIds: [String],
    closet: [ClothingItem],
    photo: (String) -> UIImage?,
    apiKey: String
  ) async -> String? {
    let snapshot = await library.snapshot()
    guard let avatar = snapshot.avatar else { return "Create your avatar before trying on outfits." }
    let sortedIds = Array(Set(garmentIds)).sorted()
    let cacheKey = OutfitCompositeRecord.cacheKey(
      garmentIds: sortedIds,
      avatarVersion: avatar.version
    )
    guard !cacheKey.isEmpty else { return "Pick at least one piece to try on." }
    // Another caller is already rendering this combo: wait for it, then read the cache.
    while inFlight.contains(cacheKey) {
      try? await Task.sleep(for: .milliseconds(300))
    }
    inFlight.insert(cacheKey)
    defer { inFlight.remove(cacheKey) }

    if await library.findAlignedOutfitCacheRelative(
      garmentIds: sortedIds,
      avatarVersion: avatar.version
    ) != nil {
      #if DEBUG
      await MainActor.run {
        NSLog("[TryOn] prefetch hit L1 cacheKey=%@", cacheKey)
      }
      #endif
      return nil
    }

    if OutfitCompositeFunctions.isOwnerSignedIn(ownerId),
       let remoteMissing = await missingAfterCloudCacheCheck(
         avatarVersion: avatar.version,
         sortedIds: sortedIds
       ),
       remoteMissing.isEmpty {
      return nil
    }

    var garments = snapshot.garments
    for id in sortedIds {
      if let existing = garments.first(where: { $0.id == id }),
         existing.avatarID == avatar.id,
         existing.status == .ready || existing.status == .needsReview {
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

    let readyIds = sortedIds.filter { id in
      garments.contains {
        $0.id == id
          && $0.avatarID == avatar.id
          && ($0.status == .ready || $0.status == .needsReview)
      }
    }
    guard readyIds.count == sortedIds.count else {
      #if DEBUG
      await MainActor.run {
        NSLog(
          "[TryOn] prefetch skipped cacheKey=%@ — garments not ready (%d/%d)",
          cacheKey,
          readyIds.count,
          sortedIds.count
        )
      }
      #endif
      return "Couldn’t prepare one of these pieces. Check its photo and try again."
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
    outfit.selectedGarmentIDs = readyIds
    outfit.placements = readyIds.map { TryOnGarmentPlacement.identity(garmentID: $0) }

    do {
      let composite = try await pipeline.composeAlignedOutfit(
        avatar: avatar,
        outfit: outfit,
        garments: garments,
        key: apiKey,
        progress: { _ in }
      )
      let relative = try await library.saveAlignedOutfitCache(
        composite,
        cacheKey: cacheKey,
        meta: AlignedOutfitCacheMeta(
          garmentIds: readyIds,
          avatarVersion: avatar.version,
          processingVersion: TryOnVersions.alignedOutfitProcessing
        )
      )
      if let pngData = TryOnBitmap.pngData(from: composite),
         OutfitCompositeFunctions.isOwnerSignedIn(ownerId) {
        let record = OutfitCompositeRecord(
          id: cacheKey,
          cacheKey: cacheKey,
          ownerId: ownerId,
          garmentIds: readyIds,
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
        NSLog("[TryOn] prefetch outfit cached cacheKey=%@ path=%@", cacheKey, relative)
      }
      #endif
      return nil
    } catch {
      #if DEBUG
      await MainActor.run {
        NSLog("[TryOn] prefetch outfit failed cacheKey=%@ %@", cacheKey, error.localizedDescription)
      }
      #endif
      return error.localizedDescription
    }
  }

  /// Hydrates from L2 when possible; returns remaining combos (nil when not signed in).
  private func missingAfterCloudCacheCheck(avatarVersion: Int, sortedIds: [String]) async -> [[String]]? {
    guard OutfitCompositeFunctions.isOwnerSignedIn(ownerId) else { return nil }
    return await AlignedOutfitCloudCache.filterCombosNeedingServerRender(
      ownerId: ownerId,
      avatarVersion: avatarVersion,
      combos: [sortedIds]
    )
  }
}