import UIKit

/// After a closet save, enqueues bounded AI renders for outfits that include the new piece.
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
  private var task: Task<Void, Never>?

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
    if OutfitPrefetchSupabase.isConfigured {
      #if DEBUG
      NSLog("[TryOn] client prefetch skipped — Supabase prefetch-outfits is configured")
      #endif
      return
    }

    let apiKey = TryOnAPIKey.openAI.trimmingCharacters(in: .whitespacesAndNewlines)
    guard TryOnAPIKey.isConfigured, !apiKey.isEmpty else {
      #if DEBUG
      NSLog("[TryOn] client prefetch skipped — OPENAI_API_KEY not set in scheme")
      #endif
      return
    }

    task?.cancel()
    task = Task {
      let wornIds = await Self.currentVisibleWornIds(ownerId: ownerId, closet: closet)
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

      await runPrefetchLoop(
        combos: combos,
        item: item,
        closet: closet,
        image: image,
        resolvePhoto: resolvePhoto,
        apiKey: apiKey
      )
    }
  }

  private func runPrefetchLoop(
    combos: [[String]],
    item: ClothingItem,
    closet: [ClothingItem],
    image: UIImage,
    resolvePhoto: ((String) -> UIImage?)?,
    apiKey: String
  ) async {
    let closetRoot = Self.closetDirectory(ownerId: ownerId)
    func photo(id: String) -> UIImage? {
      if let resolved = resolvePhoto?(id) { return resolved }
      if id == item.id { return image }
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

    for ids in combos {
      if Task.isCancelled { break }
      await service.prefetch(
        garmentIds: ids,
        closet: closet,
        photo: photo,
        apiKey: apiKey
      )
      try? await Task.sleep(for: .milliseconds(250))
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