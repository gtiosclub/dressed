import UIKit

/// After a closet save, enqueues on-device OpenAI renders into L1 (worn-outfit combos first).
@MainActor
final class AlignedOutfitPrefetchCoordinator {
  private static var instances: [String: AlignedOutfitPrefetchCoordinator] = [:]

  static func shared(for ownerId: String) -> AlignedOutfitPrefetchCoordinator {
    let key = ownerId.trimmingCharacters(in: .whitespacesAndNewlines)
    if let existing = instances[key] { return existing }
    let created = AlignedOutfitPrefetchCoordinator(ownerId: key)
    instances[key] = created
    return created
  }

  private let ownerId: String
  private let service: AlignedOutfitPrefetchService
  /// Serializes prefetch work so in-flight avatar combos are not dropped when another save lands.
  private var prefetchChain: Task<Void, Never>?
  private var backfillQueued = false

  private init(ownerId: String) {
    self.ownerId = ownerId
    service = AlignedOutfitPrefetchService(ownerId: ownerId)
  }

  func itemSaved(
    _ item: ClothingItem,
    closet: [ClothingItem],
    image: UIImage,
    resolvePhoto: ((String) -> UIImage?)? = nil
  ) {
    let apiKey = TryOnAPIKey.openAI.trimmingCharacters(in: .whitespacesAndNewlines)
    guard TryOnAPIKey.isConfigured, !apiKey.isEmpty else {
      #if DEBUG
      NSLog("[TryOn] client prefetch skipped — OPENAI_API_KEY not set in scheme")
      #endif
      return
    }

    enqueue {
      let wornIds = await Self.currentVisibleWornIds(ownerId: self.ownerId, closet: closet)
      let combos = OutfitCombinationPlanner.combinationsIncluding(
        newItem: item,
        closet: closet,
        wornGarmentIds: wornIds
      )
      guard !combos.isEmpty else {
        #if DEBUG
        NSLog("[TryOn] client prefetch skipped — no outfit combos for item %@", item.id)
        #endif
        return
      }
      #if DEBUG
      NSLog(
        "[TryOn] client prefetch start item=%@ combos=%ld first=%@",
        item.id,
        combos.count,
        combos.first?.joined(separator: ",") ?? ""
      )
      #endif
      let photo = self.makePhotoResolver(
        closet: closet,
        primaryItem: item,
        primaryImage: image,
        resolvePhoto: resolvePhoto
      )
      await self.service.prefetchCombos(
        combos: combos,
        closet: closet,
        photo: photo,
        apiKey: apiKey
      )
    }
  }

  /// Queues uncached aligned outfits for pieces already in the closet (avatar-worn combos first).
  func backfillUncachedCombos(
    closet: [ClothingItem],
    resolvePhoto: ((String) -> UIImage?)?
  ) {
    let apiKey = TryOnAPIKey.openAI.trimmingCharacters(in: .whitespacesAndNewlines)
    guard TryOnAPIKey.isConfigured, !apiKey.isEmpty else { return }
    guard !backfillQueued else { return }
    backfillQueued = true

    enqueue {
      defer { self.backfillQueued = false }
      let wornIds = await Self.currentVisibleWornIds(ownerId: self.ownerId, closet: closet)
      var seen = Set<String>()
      var combos: [[String]] = []

      func add(_ ids: [String]) {
        let key = ids.sorted().joined(separator: ",")
        guard seen.insert(key).inserted, ids.count >= 2 else { return }
        combos.append(ids.sorted())
      }

      if let wornIds, wornIds.count >= 2 {
        add(wornIds)
      }
      for ids in OutfitCombinationPlanner.combinationsPrioritizingWorn(
        closet: closet,
        wornGarmentIds: wornIds
      ) {
        add(ids)
      }
      if combos.count < TryOnVersions.outfitBackfillMaxCombos {
        for ids in OutfitCombinationPlanner.combinationsForExistingPieces(
          closet: closet,
          wornGarmentIds: wornIds
        ) {
          add(ids)
          if combos.count >= TryOnVersions.outfitBackfillMaxCombos { break }
        }
      }

      guard !combos.isEmpty else { return }
      #if DEBUG
      NSLog(
        "[TryOn] closet backfill start combos=%ld first=%@",
        combos.count,
        combos.first?.joined(separator: ",") ?? ""
      )
      #endif

      let photo = self.makePhotoResolver(
        closet: closet,
        primaryItem: nil,
        primaryImage: nil,
        resolvePhoto: resolvePhoto
      )
      await self.service.prefetchCombos(
        combos: combos,
        closet: closet,
        photo: photo,
        apiKey: apiKey
      )
    }
  }

  /// Ensures one garment-id set is cached (e.g. user tapped a blocked studio combo).
  func prefetchGarmentCombo(
    garmentIds: [String],
    closet: [ClothingItem],
    resolvePhoto: ((String) -> UIImage?)?
  ) {
    let apiKey = TryOnAPIKey.openAI.trimmingCharacters(in: .whitespacesAndNewlines)
    guard TryOnAPIKey.isConfigured, !apiKey.isEmpty else { return }
    let sorted = Array(Set(garmentIds)).sorted()
    guard sorted.count >= 2 else { return }

    enqueue {
      await self.service.prefetch(
        garmentIds: sorted,
        closet: closet,
        photo: self.makePhotoResolver(
          closet: closet,
          primaryItem: nil,
          primaryImage: nil,
          resolvePhoto: resolvePhoto
        ),
        apiKey: apiKey
      )
    }
  }

  /// Renders a combo the user is waiting on, ahead of any queued background work. The render finishes
  /// and is cached even if the caller stops waiting. Returns nil on success, otherwise a message.
  func generate(
    garmentIds: [String],
    closet: [ClothingItem],
    resolvePhoto: ((String) -> UIImage?)?
  ) async -> String? {
    let apiKey = TryOnAPIKey.openAI.trimmingCharacters(in: .whitespacesAndNewlines)
    guard TryOnAPIKey.isConfigured, !apiKey.isEmpty else {
      return "Outfit generation isn’t set up on this build."
    }
    let photo = makePhotoResolver(closet: closet, primaryItem: nil, primaryImage: nil, resolvePhoto: resolvePhoto)
    let service = service
    return await Task {
      await service.prefetch(garmentIds: garmentIds, closet: closet, photo: photo, apiKey: apiKey)
    }.value
  }

  /// Ensures the combo currently worn in try-on is cached (e.g. after changing slots on stage).
  func prefetchVisibleWornIfNeeded(
    closet: [ClothingItem],
    resolvePhoto: ((String) -> UIImage?)?
  ) {
    let apiKey = TryOnAPIKey.openAI.trimmingCharacters(in: .whitespacesAndNewlines)
    guard TryOnAPIKey.isConfigured, !apiKey.isEmpty else { return }

    enqueue {
      guard let wornIds = await Self.currentVisibleWornIds(ownerId: self.ownerId, closet: closet),
            wornIds.count >= 2 else { return }
      let sorted = wornIds.sorted()
      await self.service.prefetch(
        garmentIds: sorted,
        closet: closet,
        photo: self.makePhotoResolver(
          closet: closet,
          primaryItem: nil,
          primaryImage: nil,
          resolvePhoto: resolvePhoto
        ),
        apiKey: apiKey
      )
    }
  }

  private func enqueue(_ operation: @escaping () async -> Void) {
    let prior = prefetchChain
    prefetchChain = Task {
      await prior?.value
      await operation()
    }
  }

  private func makePhotoResolver(
    closet: [ClothingItem],
    primaryItem: ClothingItem?,
    primaryImage: UIImage?,
    resolvePhoto: ((String) -> UIImage?)?
  ) -> (String) -> UIImage? {
    let closetRoot = Self.closetDirectory(ownerId: ownerId)
    return { id in
      if let resolved = resolvePhoto?(id) { return resolved }
      if let primaryItem, id == primaryItem.id, let primaryImage { return primaryImage }
      guard let closetItem = closet.first(where: { $0.id == id }) else {
        #if DEBUG
        NSLog("[TryOn] prefetch photo missing closet item id=%@", id)
        #endif
        return nil
      }
      let path = closetItem.imagePath
      if path.hasPrefix("/") { return UIImage(contentsOfFile: path) }
      if path.hasPrefix("http://") || path.hasPrefix("https://") {
        return nil
      }
      guard path == "images/\(id).jpg" || path == "images/\(id).png" else {
        #if DEBUG
        NSLog("[TryOn] prefetch photo unsupported path=%@ id=%@", path, id)
        #endif
        return nil
      }
      return UIImage(contentsOfFile: closetRoot.appendingPathComponent(path).path)
    }
  }

  private static func currentVisibleWornIds(ownerId: String, closet: [ClothingItem]) async -> [String]? {
    let library = TryOnLibrary(ownerId: ownerId)
    let snap = await library.snapshot()
    guard let draft = snap.draft else { return nil }
    let closetIds = Set(closet.map(\.id))
    return draft.selectedGarmentIDs.filter { id in
      closetIds.contains(id) && draft.placement(for: id).visible
    }
  }

  private static func closetDirectory(ownerId: String) -> URL {
    FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("PrototypeCloset", isDirectory: true)
      .appendingPathComponent(ownerId, isDirectory: true)
  }
}