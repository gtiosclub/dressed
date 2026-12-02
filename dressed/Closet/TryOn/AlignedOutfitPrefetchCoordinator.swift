import UIKit

/// On-demand aligned-outfit cache: one OpenAI/Blaze job per combo, parallel across combos.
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

  static var canRunRendering: Bool {
    if PrefetchDefaultOutfitsFunctions.isEnabled { return true }
    let apiKey = TryOnAPIKey.openAI.trimmingCharacters(in: .whitespacesAndNewlines)
    return TryOnAPIKey.isConfigured && !apiKey.isEmpty
  }

  /// Environment variables come from the Xcode Run scheme, so a launch from the home screen has neither.
  private static let renderingUnavailableReason =
    "FIREBASE_BLAZE_PREFETCH is not 1 and OPENAI_API_KEY is empty. Both come from the Xcode Run scheme "
    + "and are missing when the app is opened from the home screen instead of run from Xcode."

  private static let generationFailedMessage = "Outfit couldn’t be generated. Check connection or OpenAI credits."

  private let ownerId: String
  private let service: AlignedOutfitPrefetchService
  private let tracker: AlignedOutfitGenerationTracker
  private var cacheTasks: [String: Task<Void, Never>] = [:]
  /// Why the last render of a combo produced no image, keyed by combo; logged by `generate`.
  private var failureReasons: [String: String] = [:]

  private init(ownerId: String) {
    self.ownerId = ownerId
    service = AlignedOutfitPrefetchService(ownerId: ownerId)
    tracker = .shared(for: ownerId)
  }

  /// Closet import: cloud sync only (no bulk combo prefetch).
  func itemSaved(
    _ item: ClothingItem,
    closet: [ClothingItem],
    image: UIImage,
    resolvePhoto: ((String) -> UIImage?)? = nil
  ) {
    _ = closet
    _ = resolvePhoto
    guard PrefetchDefaultOutfitsFunctions.isEnabled else { return }
    Task {
      await ClosetCloudSync.syncSavedItem(
        item,
        imageData: image.pngData() ?? image.jpegData(compressionQuality: 0.88) ?? Data()
      )
    }
  }

  /// Legacy no-op — outfits cache on wear / outfit save only.
  func backfillUncachedCombos(
    closet: [ClothingItem],
    resolvePhoto: ((String) -> UIImage?)?
  ) {
    _ = closet
    _ = resolvePhoto
  }

  /// True while a `requestCache` task exists for this combo (dedupe by sorted garment ids).
  func isCacheRequestInFlight(garmentIds: [String]) -> Bool {
    let sorted = Array(Set(garmentIds)).sorted()
    guard sorted.count >= 2 else { return false }
    let key = AlignedOutfitGenerationTracker.comboKey(sorted)
    return cacheTasks[key] != nil
  }

  /// Renders one garment-id combo when missing from L1/L2 (parallel with other combos).
  /// `base` is the outfit on screen; when set, a miss edits that image instead of rendering from the bare avatar.
  func requestCache(
    garmentIds: [String],
    closet: [ClothingItem],
    resolvePhoto: ((String) -> UIImage?)?,
    base: AlignedOutfitSwapBase? = nil
  ) {
    guard Self.canRunRendering else { return }
    let sorted = Array(Set(garmentIds)).sorted()
    guard sorted.count >= 2 else { return }
    let key = AlignedOutfitGenerationTracker.comboKey(sorted)
    if cacheTasks[key] != nil || tracker.isGenerating(garmentIds: sorted) {
      return
    }

    cacheTasks[key] = Task { [weak self] in
      guard let self else { return }
      defer {
        self.cacheTasks[key] = nil
        self.tracker.end(garmentIds: sorted)
      }

      if await self.isSatisfiedInL1(garmentIds: sorted) {
        AlignedOutfitCacheRequest.postReady(ownerId: self.ownerId, garmentIds: sorted)
        return
      }

      self.tracker.begin(garmentIds: sorted)
      #if DEBUG
      NSLog("[TryOn] requestCache start ids=%@", sorted.joined(separator: ","))
      #endif

      await self.runGarmentComboPrefetch(
        sorted: sorted,
        closet: closet,
        resolvePhoto: resolvePhoto,
        base: base
      )

      if await self.isSatisfiedInL1(garmentIds: sorted) {
        AlignedOutfitCacheRequest.postReady(ownerId: self.ownerId, garmentIds: sorted)
      } else {
        DebugLog.log(
          "[TryOn] requestCache finished without an image ids=\(sorted.joined(separator: ",")). "
            + "Reason: \(self.failureReasons[key] ?? "no error was reported")"
        )
      }
    }
  }

  /// A newly saved outfit is rendered right away so Try On finds it in the cache.
  static func renderSavedOutfit(_ outfit: Outfit, closet: PrototypeClosetStore) {
    var worn: [ClothingCategory: ClothingItem] = [:]
    for placement in outfit.placements {
      guard let item = closet.item(id: placement.itemId) else { continue }
      worn[item.category] = item
    }
    let garmentIds = TryOnEditorModel.alignedCacheGarmentIds(from: worn)
    guard garmentIds.count >= 2 else {
      DebugLog.log("[TryOn] saved outfit \(outfit.id) not rendered: needs at least 2 wearable pieces, has \(garmentIds.count)")
      return
    }
    guard canRunRendering else {
      DebugLog.log("[TryOn] saved outfit \(outfit.id) not rendered. Reason: \(renderingUnavailableReason)")
      return
    }
    DebugLog.log("[TryOn] saved outfit \(outfit.id) render requested ids=\(garmentIds.joined(separator: ","))")
    shared(for: outfit.ownerId).requestCache(
      garmentIds: garmentIds,
      closet: closet.items,
      resolvePhoto: { id in
        guard let item = closet.item(id: id) else { return nil }
        return closet.image(for: item)
      }
    )
  }

  func prefetchGarmentCombo(
    garmentIds: [String],
    closet: [ClothingItem],
    resolvePhoto: ((String) -> UIImage?)?
  ) {
    requestCache(garmentIds: garmentIds, closet: closet, resolvePhoto: resolvePhoto)
  }

  func prefetchGarmentComboAndWait(
    garmentIds: [String],
    closet: [ClothingItem],
    resolvePhoto: ((String) -> UIImage?)?,
    base: AlignedOutfitSwapBase? = nil
  ) async {
    let sorted = Array(Set(garmentIds)).sorted()
    guard sorted.count >= 2 else { return }
    requestCache(garmentIds: sorted, closet: closet, resolvePhoto: resolvePhoto, base: base)
    let key = AlignedOutfitGenerationTracker.comboKey(sorted)
    await cacheTasks[key]?.value
  }

  /// After studio wear changes, cache the visible combo if still missing.
  func cacheVisibleWornComboIfNeeded(
    closet: [ClothingItem],
    resolvePhoto: ((String) -> UIImage?)?
  ) {
    Task {
      guard let wornIds = await Self.currentVisibleWornIds(ownerId: ownerId, closet: closet),
            wornIds.count >= 2 else { return }
      let sorted = wornIds.sorted()
      guard !(await isSatisfiedInL1(garmentIds: sorted)) else { return }
      requestCache(garmentIds: sorted, closet: closet, resolvePhoto: resolvePhoto)
    }
  }

  /// Waits until this combo is cached (Blaze callable or on-device OpenAI). Returns nil on success.
  func generate(
    garmentIds: [String],
    closet: [ClothingItem],
    resolvePhoto: ((String) -> UIImage?)?,
    base: AlignedOutfitSwapBase? = nil
  ) async -> String? {
    guard Self.canRunRendering else {
      DebugLog.log("[TryOn] Outfit generation isn’t available on this build. Reason: \(Self.renderingUnavailableReason)")
      return Self.generationFailedMessage
    }
    let sorted = Array(Set(garmentIds)).sorted()
    guard sorted.count >= 2 else { return nil }
    if await isSatisfiedInL1(garmentIds: sorted) { return nil }
    let key = AlignedOutfitGenerationTracker.comboKey(sorted)
    failureReasons[key] = nil
    await prefetchGarmentComboAndWait(garmentIds: sorted, closet: closet, resolvePhoto: resolvePhoto, base: base)
    let reason = failureReasons.removeValue(forKey: key)
    if await isSatisfiedInL1(garmentIds: sorted) { return nil }
    DebugLog.log(
      "[TryOn] Outfit generation failed ids=\(sorted.joined(separator: ",")). "
        + "Reason: \(reason ?? "no image was cached and no error was reported")"
    )
    return Self.generationFailedMessage
  }

  func prefetchVisibleWornIfNeeded(
    closet: [ClothingItem],
    resolvePhoto: ((String) -> UIImage?)?
  ) {
    cacheVisibleWornComboIfNeeded(closet: closet, resolvePhoto: resolvePhoto)
  }

  private func isSatisfiedInL1(garmentIds: [String]) async -> Bool {
    guard let avatar = await TryOnCloudSync.resolveAvatarForCache(ownerId: ownerId) else {
      return false
    }
    let library = TryOnLibrary(ownerId: ownerId)
    return await library.findAlignedOutfitCacheRelative(
      garmentIds: garmentIds,
      avatarVersion: avatar.version,
      avatarId: avatar.id
    ) != nil
  }

  private func runGarmentComboPrefetch(
    sorted: [String],
    closet: [ClothingItem],
    resolvePhoto: ((String) -> UIImage?)?,
    base: AlignedOutfitSwapBase?
  ) async {
    let key = AlignedOutfitGenerationTracker.comboKey(sorted)
    let deviceKey = TryOnAPIKey.openAI.trimmingCharacters(in: .whitespacesAndNewlines)
    let hasDeviceKey = TryOnAPIKey.isConfigured && !deviceKey.isEmpty
    if PrefetchDefaultOutfitsFunctions.isEnabled {
      guard let avatar = await TryOnCloudSync.resolveAvatarForCache(ownerId: self.ownerId) else {
        failureReasons[key] = "No avatar was found for this account."
        DebugLog.log("[TryOn] requestCache aborted — no avatar version")
        return
      }
      var missing = await AlignedOutfitCloudCache.filterCombosNeedingServerRender(
        ownerId: self.ownerId,
        avatarVersion: avatar.version,
        avatarId: avatar.id,
        combos: [sorted]
      )
      let library = TryOnLibrary(ownerId: self.ownerId)
      if missing.isEmpty,
         await library.findAlignedOutfitCacheRelative(
           garmentIds: sorted,
           avatarVersion: avatar.version,
           avatarId: avatar.id
         ) == nil {
        missing = [sorted]
      }
      guard !missing.isEmpty else { return }

      // Prefer a full render from the original avatar. Editing a previous AI image made quality drift.
      // A `base` is only used when a caller still opts into on-device masked edits.
      if base != nil, hasDeviceKey {
        failureReasons[key] = await service.prefetch(
          garmentIds: sorted,
          closet: closet,
          photo: makePhotoResolver(closet: closet, primaryItem: nil, primaryImage: nil, resolvePhoto: resolvePhoto),
          apiKey: deviceKey,
          base: base
        )
        return
      }

      if ClosetCloudSync.canSync(ownerId: self.ownerId) {
        let needed = Set(missing.flatMap { $0 })
        await ClosetCloudSync.ensureCloudItemsForPrefetch(
          items: closet.filter { needed.contains($0.id) }
        ) { item in
          guard let resolved = resolvePhoto?(item.id) else { return nil }
          return resolved.pngData() ?? resolved.jpegData(compressionQuality: 0.88)
        }
      }

      let stats = await PrefetchDefaultOutfitsFunctions.prefetch(ownerId: self.ownerId, combos: missing)
      _ = await AlignedOutfitCloudCache.filterCombosNeedingServerRender(
        ownerId: self.ownerId,
        avatarVersion: avatar.version,
        avatarId: avatar.id,
        combos: [sorted]
      )
      if await library.findAlignedOutfitCacheRelative(
        garmentIds: sorted,
        avatarVersion: avatar.version,
        avatarId: avatar.id
      ) != nil {
        return
      }
      let serverReason = stats.errorMessages.isEmpty
        ? "The server rendered \(stats.rendered) outfit(s) but none reached this phone."
        : "Server: " + stats.errorMessages.joined(separator: " | ")
      failureReasons[key] = serverReason
      if stats.rendered > 0, !Self.serverOpenAIAuthFailed(stats) { return }
      if let deviceReason = await fallbackDevicePrefetch(
        sorted: sorted,
        closet: closet,
        resolvePhoto: resolvePhoto,
        stats: stats
      ) {
        failureReasons[key] = "\(serverReason) Device fallback: \(deviceReason)"
      }
      return
    }

    guard hasDeviceKey else {
      failureReasons[key] = "OPENAI_API_KEY is empty and FIREBASE_BLAZE_PREFETCH is off."
      return
    }
    failureReasons[key] = await self.service.prefetch(
      garmentIds: sorted,
      closet: closet,
      photo: makePhotoResolver(
        closet: closet,
        primaryItem: nil,
        primaryImage: nil,
        resolvePhoto: resolvePhoto
      ),
      apiKey: deviceKey,
      base: base
    )
  }

  private static func serverOpenAIAuthFailed(_ stats: PrefetchDefaultOutfitsFunctions.PrefetchStats) -> Bool {
    stats.errorMessages.contains { message in
      let lower = message.lowercased()
      return lower.contains("401")
        || lower.contains("token_invalidated")
        || lower.contains("invalid api key")
        || lower.contains("incorrect api key")
    }
  }

  private func fallbackDevicePrefetch(
    sorted: [String],
    closet: [ClothingItem],
    resolvePhoto: ((String) -> UIImage?)?,
    stats: PrefetchDefaultOutfitsFunctions.PrefetchStats
  ) async -> String? {
    let billingBlocked = stats.errorMessages.contains {
      let lower = $0.lowercased()
      return lower.contains("credit") || lower.contains("billing")
    }
    if billingBlocked, !Self.serverOpenAIAuthFailed(stats) { return "skipped because the server reported a billing error" }
    let apiKey = TryOnAPIKey.openAI.trimmingCharacters(in: .whitespacesAndNewlines)
    guard TryOnAPIKey.isConfigured, !apiKey.isEmpty else { return "skipped because OPENAI_API_KEY is empty" }
    return await service.prefetch(
      garmentIds: sorted,
      closet: closet,
      photo: makePhotoResolver(
        closet: closet,
        primaryItem: nil,
        primaryImage: nil,
        resolvePhoto: resolvePhoto
      ),
      apiKey: apiKey
    )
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
      guard let closetItem = closet.first(where: { $0.id == id }) else { return nil }
      let path = closetItem.imagePath
      if path.hasPrefix("/") { return UIImage(contentsOfFile: path) }
      if path.hasPrefix("http://") || path.hasPrefix("https://") { return nil }
      guard path == "images/\(id).jpg" || path == "images/\(id).png" else { return nil }
      return UIImage(contentsOfFile: closetRoot.appendingPathComponent(path).path)
    }
  }

  private static func currentVisibleWornIds(ownerId: String, closet: [ClothingItem]) async -> [String]? {
    let library = TryOnLibrary(ownerId: ownerId)
    let snap = await library.snapshot()
    guard let draft = snap.draft else { return nil }
    let bySlot: [TryOnBodySlot: String] = draft.selectedGarmentIDs.reduce(into: [:]) { slots, id in
      guard draft.placement(for: id).visible,
            let asset = snap.garments.first(where: { $0.id == id }),
            let slot = asset.tryOnBodySlot else { return }
      slots[slot] = id
    }
    let ids = bySlot.values.sorted()
    let closetIds = Set(closet.map(\.id))
    let filtered = ids.filter { closetIds.contains($0) }
    return filtered.count >= 2 ? filtered : nil
  }

  private static func closetDirectory(ownerId: String) -> URL {
    FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("PrototypeCloset", isDirectory: true)
      .appendingPathComponent(ownerId, isDirectory: true)
  }
}