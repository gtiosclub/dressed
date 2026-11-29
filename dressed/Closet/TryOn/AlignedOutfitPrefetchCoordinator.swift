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

  func itemSaved(_ item: ClothingItem, closet: [ClothingItem], image: UIImage) {
    let apiKey = TryOnAPIKey.openAI.trimmingCharacters(in: .whitespacesAndNewlines)
    guard TryOnAPIKey.isConfigured, !apiKey.isEmpty else { return }

    let combos = OutfitCombinationPlanner.combinationsIncluding(newItem: item, closet: closet)
    guard !combos.isEmpty else { return }

    let closetRoot = Self.closetDirectory(ownerId: ownerId)
    func photo(id: String) -> UIImage? {
      if id == item.id { return image }
      guard let path = closet.first(where: { $0.id == id })?.imagePath else { return nil }
      if path.hasPrefix("/") { return UIImage(contentsOfFile: path) }
      guard path == "images/\(id).jpg" || path == "images/\(id).png" else { return nil }
      return UIImage(contentsOfFile: closetRoot.appendingPathComponent(path).path)
    }

    task?.cancel()
    task = Task {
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
  }

  private static func closetDirectory(ownerId: String) -> URL {
    FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("PrototypeCloset", isDirectory: true)
      .appendingPathComponent(ownerId, isDirectory: true)
  }
}