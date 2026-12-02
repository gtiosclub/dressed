import PhotosUI
import SwiftUI
import UIKit

@MainActor
@Observable
final class TryOnEditorModel {
    private let library: TryOnLibrary
    private let pipeline: TryOnPipeline
    private let ownerId: String
    private let bodyPartStore: GarmentBodyPartStore

    private(set) var avatar: TryOnAvatar?
    private(set) var garments: [TryOnGarmentAsset] = []
    private(set) var outfits: [TryOnOutfit] = []
    var draft: TryOnOutfit?
    private(set) var meshes: [String: TryOnMesh] = [:]
    private(set) var root = URL(fileURLWithPath: "/")
    private(set) var textureEpoch = 0
    var activity: String?
    var message: String?
    var selectedGarmentID: String?
    var exportedImages: [TryOnPose: UIImage] = [:]
    private var dragOrigin: TryOnPoint?
    private var pinchBase: Double?
    private var jobs: [(String, (TryOnEditorModel) async throws -> Void)] = []
    private var draining = false
    private var pendingFits: Set<String> = []
    /// True while an outfit composite render is queued or running; suppresses duplicate overlays in the render graph.
    private(set) var awaitingOutfitComposite = false
    var awaitingBodyPartComposite: Bool { awaitingOutfitComposite }
    /// Bumped when a fit starts and again when it finishes. A progress update from
    /// "Segmenting and validating" that lands after the job ends is ignored.
    private var activityGeneration = 0
    private var outfitCompositeReconcileTask: Task<Void, Never>?
    private var outfitCompositeRefreshInFlight = false
    private var outfitCompositeRefreshReschedule = false
    /// Worn+avatar signature where aligned composite failed; overlays are shown until the outfit changes.
    private var outfitCompositeOverlayFallbackKey: String?
    /// Cache key already looked up in L1 and L2 without a hit; reconcile skips repeat cloud reads until it changes.
    private var alignedRemoteMissKey: String?
    private var alignedCacheCloset: [ClothingItem] = []
    private var alignedCachePhoto: ((String) -> UIImage?)?
    private var cacheReadyObserver: NSObjectProtocol?

    #if DEBUG
    private static var debugLogLastEmitted: [String: Date] = [:]
    private static let debugLogThrottleInterval: TimeInterval = 2.5

    private static func debugLogOncePerInterval(key: String, _ message: () -> String) {
        let now = Date()
        if let last = debugLogLastEmitted[key], now.timeIntervalSince(last) < debugLogThrottleInterval {
            return
        }
        debugLogLastEmitted[key] = now
        NSLog("%@", message())
    }
    #endif

    init(ownerId: String) {
        let library = TryOnLibrary(ownerId: ownerId)
        self.library = library
        let resolvedOwner = ownerId.trimmingCharacters(in: .whitespacesAndNewlines)
        self.ownerId = resolvedOwner.isEmpty ? "local" : resolvedOwner
        pipeline = TryOnPipeline(library: library, ownerId: self.ownerId)
        bodyPartStore = GarmentBodyPartStore(ownerId: self.ownerId)
        cacheReadyObserver = NotificationCenter.default.addObserver(
            forName: .alignedOutfitCacheReady,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let self else { return }
            guard let userId = notification.userInfo?[AlignedOutfitCacheRequest.ownerIdKey] as? String,
                  userId == self.ownerId else { return }
            if self.activity == "Generating outfit…" {
                self.activity = nil
            }
            self.reconcileOutfitCompositeIfNeeded()
        }
        // No reconcile here: SwiftUI can build throwaway models in view inits, and reconcile may hit the cloud.
        applyLibrarySnapshot(TryOnLibrary.localSnapshot(ownerId: self.ownerId), reconcile: false)
    }

    var closetOwnerId: String { ownerId }

    func updateAlignedCacheContext(
        closet: [ClothingItem],
        resolvePhoto: @escaping (String) -> UIImage?
    ) {
        alignedCacheCloset = closet
        alignedCachePhoto = resolvePhoto
    }

    /// Blaze/OpenAI cache job in flight for this multi-piece combo (single `cacheTasks` entry per key).
    func isAlignedComboGenerationInFlight(garmentIds: [String]) -> Bool {
        let sorted = Array(Set(garmentIds)).sorted()
        guard sorted.count >= 2 else { return false }
        let tracker = AlignedOutfitGenerationTracker.shared(for: ownerId)
        if tracker.isGenerating(garmentIds: sorted) { return true }
        return AlignedOutfitPrefetchCoordinator.shared(for: ownerId).isCacheRequestInFlight(garmentIds: sorted)
    }

    func requestAlignedOutfitCacheIfNeeded(garmentIds: [String]) {
        let sorted = Array(Set(garmentIds)).sorted()
        guard sorted.count >= 2, !canApplyAlignedCombo(garmentIds: sorted) else { return }
        guard AlignedOutfitPrefetchCoordinator.canRunRendering else { return }
        guard !isAlignedComboGenerationInFlight(garmentIds: sorted) else { return }
        if activity != "Generating outfit…" {
            activity = "Generating outfit…"
        }
        AlignedOutfitPrefetchCoordinator.shared(for: ownerId).requestCache(
            garmentIds: sorted,
            closet: alignedCacheCloset,
            resolvePhoto: alignedCachePhoto
        )
    }

    var scene: TryOnScene {
        let wornBodyPartCount = draft?.selectedGarmentIDs.filter { id in
            garments.contains {
                $0.id == id
                    && $0.bodyPartImagePath != nil
                    && $0.bodyPartGenerationVersion == TryOnVersions.bodyPartGeneration
            }
        }.count ?? 0
        let suppressOverlays = awaitingOutfitComposite
            || draft?.alignedOutfitFittingActive == true
            || (TryOnVersions.bodyPartTileCompositingEnabled && (
                wornBodyPartCount > 0 || hasCachedBodyPartRecords(for: draft?.selectedGarmentIDs ?? [])
            ))
        return TryOnRenderGraph.scene(
            avatar: avatar,
            garments: garments,
            outfit: draft,
            meshes: meshes,
            root: root,
            textureEpoch: textureEpoch,
            suppressGarmentOverlays: suppressOverlays
        )
    }

    var isBusy: Bool {
        draining
    }

    /// True while an on-demand outfit render is in flight (overlay / “Generating”).
    var isGeneratingAlignedOutfit: Bool {
        activity == "Generating outfit…"
            || AlignedOutfitGenerationTracker.shared(for: ownerId).isGeneratingAny
    }

    /// False while a composite refresh is in flight; cached L1 / fallback overlays count as ready.
    var wornBodyPartCompositeReady: Bool {
        guard let draft, avatar != nil else { return true }
        let slotGarmentIDs = draft.selectedGarmentIDs.filter { id in
            guard let garment = garments.first(where: { $0.id == id }),
                  draft.placement(for: id).visible,
                  garment.tryOnBodySlot != nil else { return false }
            return true
        }
        guard !slotGarmentIDs.isEmpty else { return true }
        if awaitingOutfitComposite || outfitCompositeRefreshInFlight { return false }
        if draft.alignedOutfitFittingActive { return true }
        let cacheKey = alignedOutfitCacheKey(for: draft) ?? ""
        if !cacheKey.isEmpty,
           outfitCompositeOverlayFallbackKey == cacheKey
           || FileManager.default.fileExists(
               atPath: root.appendingPathComponent(
                   OutfitCompositeRecord.localRelativePath(cacheKey: cacheKey)
               ).path
           ) {
            return true
        }
        if TryOnVersions.bodyPartTileCompositingEnabled {
            return draft.bodyPartFittingActive
        }
        return true
    }

    func reload() async {
        applyLibrarySnapshot(await library.snapshot())
        meshes = [:]
        for garment in garments {
            if let path = garment.meshPath, let mesh = await library.loadMesh(relative: path) {
                meshes[path] = mesh
            }
        }
        textureEpoch += 1
        let restored = await TryOnCloudSync.restoreLocalAvatarIfNeeded(ownerId: ownerId)
        if restored {
            applyLibrarySnapshot(await library.snapshot())
            meshes = [:]
            for garment in garments {
                if let path = garment.meshPath, let mesh = await library.loadMesh(relative: path) {
                    meshes[path] = mesh
                }
            }
            textureEpoch += 1
        }
    }

    private func applyLibrarySnapshot(_ snapshot: TryOnLibrarySnapshot, reconcile: Bool = true) {
        root = snapshot.root
        avatar = snapshot.avatar
        garments = snapshot.garments
        outfits = snapshot.outfits
        draft = snapshot.draft
        if draft?.avatarID != avatar?.id { draft = nil }
        ensureDraft()
        if reconcile { reconcileOutfitCompositeIfNeeded() }
    }

    /// Loads any saved avatar, then generates the canonical one when this closet has none yet.
    func begin(from avatarSource: UIImage) async {
        await reload()
        guard avatar == nil else { return }
        createAvatar(from: avatarSource)
    }

    /// Fits a closet piece onto the canonical avatar and wears it. Creates the avatar first if needed.
    func garmentFitIsCurrent(_ asset: TryOnGarmentAsset) -> Bool {
        guard canWearClosetAsset(asset) else { return false }
        if !TryOnVersions.bodyPartTileCompositingEnabled {
            guard asset.status == .ready || asset.status == .needsReview else { return false }
            if asset.processingVersion >= TryOnVersions.closetReferenceProcessing {
                return true
            }
            if asset.bodyPartImagePath != nil,
               asset.bodyPartGenerationVersion == TryOnVersions.bodyPartGeneration {
                return true
            }
            return asset.processingVersion >= TryOnVersions.processing
        }
        if let record = bodyPartStore.record(for: asset.id), bodyPartStore.isCurrent(record) {
            return asset.bodyPartImagePath != nil
                && asset.bodyPartGenerationVersion == TryOnVersions.bodyPartGeneration
        }
        if asset.bodyPartImagePath != nil,
           asset.bodyPartGenerationVersion == TryOnVersions.bodyPartGeneration {
            return true
        }
        return asset.processingVersion >= TryOnVersions.processing
    }

    private func hasCachedBodyPartRecords(for garmentIDs: [String]) -> Bool {
        garmentIDs.contains { id in
            guard let record = bodyPartStore.record(for: id) else { return false }
            return bodyPartStore.isCurrent(record) && bodyPartStore.image(for: record) != nil
        }
    }

    /// Copies on-disk body-part PNGs onto try-on garment assets for worn slots (no OpenAI required).
    func hydrateWornBodyPartsFromCache(worn: [ClothingCategory: ClothingItem]) async {
        guard avatar != nil else { return }
        let generation = activityGeneration
        for item in worn.values {
            guard let record = bodyPartStore.record(for: item.id), bodyPartStore.isCurrent(record),
                  let template = TryOnTemplateID.suggested(for: item.category) else { continue }
            if let asset = asset(for: item.id),
               asset.bodyPartImagePath != nil,
               asset.bodyPartGenerationVersion == TryOnVersions.bodyPartGeneration {
                continue
            }
            try? await applyBodyPartFit(
                item: item,
                record: record,
                template: template,
                generation: generation
            )
        }
    }

    func awaitBodyPartCompositeIdle() async {
        outfitCompositeReconcileTask?.cancel()
        outfitCompositeReconcileTask = nil
        reconcileOutfitCompositeNow()
        var spins = 0
        while awaitingOutfitComposite || outfitCompositeRefreshInFlight || isBusy {
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(40))
            spins += 1
            if spins > 500 {
                awaitingOutfitComposite = false
                break
            }
        }
    }

    /// Closet slots that participate in aligned-outfit cache keys (top, bottom, shoes, headwear).
    /// One id per `TryOnBodySlot`, matching `OutfitCombinationPlanner` and the avatar studio picker.
    static func alignedCacheGarmentIds(from worn: [ClothingCategory: ClothingItem]) -> [String] {
        AlignedOutfitCacheKey.garmentIds(from: worn).sorted()
    }

    /// Whether the aligned canvas may switch to this garment set (local L1 or already-active composite).
    func canApplyAlignedCombo(garmentIds: [String]) -> Bool {
        if TryOnVersions.bodyPartTileCompositingEnabled { return true }
        let ids = Array(Set(garmentIds)).sorted()
        guard ids.count >= 2 else { return true }
        if hasLocalOrActiveAlignedComposite(for: ids) { return true }
        #if DEBUG
        if let avatar {
            let resolved = findLocalAlignedOutfitPath(garmentIds: ids, avatarVersion: avatar.version)
            let key = OutfitCompositeRecord.cacheKey(garmentIds: ids, avatarVersion: avatar.version)
            let l1Count = (try? FileManager.default.contentsOfDirectory(
                atPath: root.appendingPathComponent("outfits").path
            ))?.filter { $0.hasSuffix(".png") }.count ?? 0
            Self.debugLogOncePerInterval(key: "canApply|\(key)") {
                "[TryOn] canApplyAlignedCombo miss ids=\(ids.joined(separator: ",")) cacheKey=\(key) resolvedL1=\(resolved ?? "none") l1PngCount=\(l1Count)"
            }
        } else {
            Self.debugLogOncePerInterval(key: "canApply|no-avatar|\(ids.joined(separator: ","))") {
                "[TryOn] canApplyAlignedCombo miss ids=\(ids.joined(separator: ",")) (no avatar)"
            }
        }
        #endif
        return false
    }

    /// The L1 render for these pieces on the current avatar, without putting it on the avatar.
    func alignedOutfitImage(garmentIds: [String]) -> UIImage? {
        guard let avatar,
              let relative = findLocalAlignedOutfitPath(
                  garmentIds: Array(Set(garmentIds)).sorted(),
                  avatarVersion: avatar.version
              ) else { return nil }
        return UIImage(contentsOfFile: root.appendingPathComponent(relative).path)
    }

    func canApplyStudioWorn(_ worn: [ClothingCategory: ClothingItem]) -> Bool {
        canApplyAlignedCombo(garmentIds: Self.alignedCacheGarmentIds(from: worn))
    }

    /// The aligned outfit image on the avatar right now, when it matches what is drawn.
    func alignedOutfitSwapBase() -> AlignedOutfitSwapBase? {
        guard let draft, let avatar, draft.avatarID == avatar.id,
              draft.alignedOutfitFittingActive,
              let path = draft.compositeImagePath,
              let baked = draft.compositeBakedGarmentIDs, !baked.isEmpty,
              TryOnLibrary.validatePNG(at: root.appendingPathComponent(path)) else { return nil }
        return AlignedOutfitSwapBase(garmentIds: Array(Set(baked)).sorted(), imagePath: path)
    }

    /// Slot-ordered garment ids from the try-on draft (for restoring studio picks on launch).
    func studioAlignedGarmentIds() -> [String] {
        guard let draft else { return [] }
        return alignedCacheGarmentIds(for: draft)
    }

    func studioWornItems(from closet: [ClothingItem]) -> [ClothingCategory: ClothingItem] {
        let byID = Dictionary(uniqueKeysWithValues: closet.map { ($0.id, $0) })
        var worn: [ClothingCategory: ClothingItem] = [:]
        for id in studioAlignedGarmentIds() {
            guard let item = byID[id] else { continue }
            worn[item.category] = item
        }
        return worn
    }

    /// Drops a baked composite when studio selection no longer matches, so the avatar cannot show the wrong outfit.
    func clearAlignedCompositeIfMismatchingStudio(garmentIds target: [String]) {
        guard let draft else { return }
        let baked = Set(draft.compositeBakedGarmentIDs ?? [])
        guard !baked.isEmpty, baked != Set(target) else { return }
        var cleared = draft
        cleared.compositeImagePath = nil
        cleared.compositeBakedGarmentIDs = nil
        cleared.compositeProcessingVersion = nil
        self.draft = cleared
        persistDraft()
        textureEpoch += 1
        #if DEBUG
        NSLog(
            "[TryOn] cleared stale aligned composite baked=%@ target=%@",
            baked.sorted().joined(separator: ","),
            target.sorted().joined(separator: ",")
        )
        #endif
    }

  /// Keeps worn slots, body-part assets, and the baked composite aligned with the studio picker.
    func syncWornItems(
        worn: [ClothingCategory: ClothingItem],
        closet: [ClothingItem],
        uiImage: @escaping (ClothingItem) -> UIImage?,
        avatarSource: UIImage
    ) {
        // Without the owner's avatar, fitting would generate one from `avatarSource` instead of their photo.
        guard avatar != nil else { return }
        updateAlignedCacheContext(closet: closet) { id in
            guard let item = closet.first(where: { $0.id == id }) else { return nil }
            return uiImage(item)
        }
        if let draft,
           !TryOnVersions.bodyPartTileCompositingEnabled {
            let target = Self.alignedCacheGarmentIds(from: worn)
            let current = alignedCacheGarmentIds(for: draft)
            if Set(target) != Set(current) {
                clearAlignedCompositeIfMismatchingStudio(garmentIds: target)
            }
        }
        let wornIDs = Set(worn.values.map(\.id))
        for garment in garments where isWorn(garment.id) && !wornIDs.contains(garment.id) {
            if let category = ClothingCategory(rawValue: garment.sourceCategory) {
                takeOff(itemID: garment.id, category: category)
            }
        }
        for item in worn.values {
            guard let template = TryOnTemplateID.suggested(for: item.category),
                  let photo = uiImage(item) else { continue }
            if let asset = asset(for: item.id), garmentFitIsCurrent(asset) {
                if !isWorn(asset.id) {
                    setWorn(asset, category: item.category, on: true)
                }
                continue
            }
            if TryOnVersions.bodyPartTileCompositingEnabled {
                wearFromCloset(
                    item: item,
                    template: template,
                    image: photo,
                    avatarSource: avatarSource
                )
            } else {
                wearForAlignedOutfit(
                    item: item,
                    template: template,
                    image: photo,
                    avatarSource: avatarSource
                )
            }
        }
        let target = Self.alignedCacheGarmentIds(from: worn)
        if target.count >= 2 {
            requestAlignedOutfitCacheIfNeeded(garmentIds: target)
        }
        reconcileOutfitCompositeIfNeeded()
    }

    /// Registers closet cutouts and wears them; per-garment landmark fitting is not required.
    func wearForAlignedOutfit(
        item: ClothingItem,
        template: TryOnTemplateID,
        image: UIImage,
        avatarSource: UIImage
    ) {
        guard pendingFits.insert(item.id).inserted else { return }
        if avatar != nil,
           let existing = asset(for: item.id),
           garmentFitIsCurrent(existing) {
            defer { pendingFits.remove(item.id) }
            setWorn(existing, category: item.category, on: true)
            GarmentBodyPartCoordinator.shared(for: ownerId).itemSaved(item, image: image)
            return
        }
        run("Wearing \(item.name)") { model in
            defer { model.pendingFits.remove(item.id) }
            let generation = model.activityGeneration
            if model.avatar == nil {
                guard TryOnAPIKey.isConfigured else {
                    throw TryOnImageError.missingAPIKey
                }
                let key = try model.key()
                let created = try await model.pipeline.prepareAvatar(from: avatarSource, key: key) { text in
                    model.showActivity(text, generation: generation)
                }
                model.avatar = created
                model.draft = nil
                model.ensureDraft()
                model.textureEpoch += 1
                model.syncAvatarToCloud(created)
            }
            guard let avatar = model.avatar else { return }
            if let existing = model.asset(for: item.id), model.garmentFitIsCurrent(existing) {
                model.setWorn(existing, category: item.category, on: true)
                GarmentBodyPartCoordinator.shared(for: model.ownerId).itemSaved(item, image: image)
                model.reconcileOutfitCompositeIfNeeded()
                return
            }
            let asset = try await model.pipeline.ensureClosetReference(
                item: item,
                template: template,
                photo: image,
                avatar: avatar
            )
            model.replace(asset)
            model.setWorn(asset, category: item.category, on: true)
            GarmentBodyPartCoordinator.shared(for: model.ownerId).itemSaved(item, image: image)
            model.reconcileOutfitCompositeIfNeeded()
            model.textureEpoch += 1
        }
    }

    func wearFromCloset(item: ClothingItem, template: TryOnTemplateID, image: UIImage, avatarSource: UIImage) {
        guard pendingFits.insert(item.id).inserted else { return }
        run("Fitting \(item.name)") { model in
            defer { model.pendingFits.remove(item.id) }
            let generation = model.activityGeneration
            if model.avatar == nil {
                let key = try model.key()
                let created = try await model.pipeline.prepareAvatar(from: avatarSource, key: key) { text in
                    model.showActivity(text, generation: generation)
                }
                model.avatar = created
                model.syncAvatarToCloud(created)
                model.draft = nil
                model.ensureDraft()
                model.textureEpoch += 1
            }
            if let record = model.bodyPartStore.record(for: item.id), model.bodyPartStore.isCurrent(record) {
                model.showActivity("Using saved body-region fit", generation: generation)
                try await model.applyBodyPartFit(
                    item: item,
                    record: record,
                    template: template,
                    generation: generation
                )
                model.reconcileOutfitCompositeIfNeeded()
                return
            }
            if let existing = model.asset(for: item.id), model.matchesAvatar(existing),
               existing.bodyPartImagePath != nil,
               existing.bodyPartGenerationVersion == TryOnVersions.bodyPartGeneration {
                model.showActivity("Using saved body-region fit", generation: generation)
                model.setWorn(existing, category: item.category, on: true)
                model.reconcileOutfitCompositeIfNeeded()
                return
            }
            if let existing = model.asset(for: item.id), model.matchesAvatar(existing) {
                if existing.processingVersion >= TryOnVersions.processing {
                    model.showActivity("Using saved fit", generation: generation)
                    model.setWorn(existing, category: item.category, on: true)
                    model.reconcileOutfitCompositeIfNeeded()
                    return
                }
                model.showActivity("Refitting with updated fitting", generation: generation)
            }
            guard let avatar = model.avatar else { return }
            let key = try model.key()
            let prepared = try await model.pipeline.prepareGarment(
                item: item,
                template: template,
                photo: image,
                avatar: avatar,
                key: key
            ) { text in
                model.showActivity(text, generation: generation)
            }
            model.replace(prepared.asset)
            if prepared.asset.status != .failed {
                model.setWorn(prepared.asset, category: item.category, on: true)
                GarmentBodyPartCoordinator.shared(for: model.ownerId).itemSaved(item, image: image)
                if TryOnAPIKey.isConfigured,
                   let record = model.bodyPartStore.record(for: item.id), model.bodyPartStore.isCurrent(record) {
                    try await model.applyBodyPartFit(item: item, record: record, template: template, generation: generation)
                }
                model.reconcileOutfitCompositeIfNeeded()
            }
            model.textureEpoch += 1
        }
    }

    func takeOff(itemID: String, category: ClothingCategory) {
        guard let asset = asset(for: itemID) else { return }
        setWorn(asset, category: category, on: false)
    }

    func createAvatar(from image: UIImage) {
        run("Generating the stylized avatar") { model in
            let key = try model.key()
            let generation = model.activityGeneration
            let priorVersion = model.avatar?.version ?? 0
            var avatar = try await model.pipeline.prepareAvatar(from: image, key: key) { text in
                model.showActivity(text, generation: generation)
            }
            if priorVersion > 0 {
                avatar.version = priorVersion + 1
                try await model.library.persistAvatarMetadata(avatar)
            }
            model.avatar = avatar
            model.draft = nil
            model.outfitCompositeOverlayFallbackKey = nil
            model.ensureDraft()
            model.textureEpoch += 1
            model.reconcileOutfitCompositeIfNeeded()
            model.syncAvatarToCloud(avatar)
        }
    }

    func prepare(item: ClothingItem, template: TryOnTemplateID, image: UIImage) {
        guard let avatar else {
            return
        }
        run("Fitting \(item.name)") { model in
            let key = try model.key()
            let generation = model.activityGeneration
            let prepared = try await model.pipeline.prepareGarment(
                item: item,
                template: template,
                photo: image,
                avatar: avatar,
                key: key
            ) { text in
                model.showActivity(text, generation: generation)
            }
            model.replace(prepared.asset)
            if prepared.asset.status != .failed {
                model.setWorn(prepared.asset, category: item.category, on: true)
                model.reconcileOutfitCompositeIfNeeded()
            }
            model.textureEpoch += 1
        }
    }

    func exportPoses() {
        guard let avatar, let draft else { return }
        run("Exporting poses") { model in
            let key = try model.key()
            let generation = model.activityGeneration
            let urls = try await model.pipeline.exportPoses(
                avatar: avatar,
                garments: model.garments,
                outfit: draft,
                meshes: model.meshes,
                key: key
            ) { text in
                model.showActivity(text, generation: generation)
            }
            var images: [TryOnPose: UIImage] = [:]
            for (pose, url) in urls {
                if let image = UIImage(contentsOfFile: url.path) { images[pose] = image }
            }
            model.exportedImages = images
        }
    }

    func open(_ outfit: TryOnOutfit) {
        draft = outfit
        selectedGarmentID = outfit.selectedGarmentIDs.last
        persistDraft()
    }

    func saveOutfit(name: String) {
        guard var draft else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        draft.name = trimmed.isEmpty ? "Outfit" : trimmed
        draft.updatedAt = Date()
        draft.revision += 1
        self.draft = draft
        let outfit = draft
        Task {
            try? await library.saveOutfit(outfit)
            await reload()
        }
    }

    func dragBegan(at point: TryOnPoint) {
        guard let hit = TryOnRenderGraph.hitGarment(in: scene, at: point) ?? selectedGarmentID else { return }
        selectedGarmentID = hit
        dragOrigin = draft?.placement(for: hit).translation
    }

    func dragMoved(by translation: CGSize, in viewSize: CGSize) {
        guard let id = selectedGarmentID, let origin = dragOrigin, viewSize.width > 0, viewSize.height > 0 else { return }
        update(id) { placement in
            placement.translation.x = min(max(origin.x + translation.width / viewSize.width, -0.35), 0.35)
            placement.translation.y = min(max(origin.y + translation.height / viewSize.height, -0.35), 0.35)
        }
    }

    func dragEnded() {
        dragOrigin = nil
        persistDraft()
    }

    func pinchBegan() {
        guard let id = selectedGarmentID else { return }
        pinchBase = draft?.placement(for: id).scaleX ?? 1
    }

    func pinchChanged(_ magnification: CGFloat) {
        guard let id = selectedGarmentID, let pinchBase else { return }
        let scale = min(max(pinchBase * magnification, 0.4), 2.5)
        update(id) { placement in
            placement.scaleX = scale
            placement.scaleY = scale
        }
    }

    func pinchEnded() {
        pinchBase = nil
        persistDraft()
    }

    func setRotation(_ degrees: Double) {
        guard let id = selectedGarmentID else { return }
        update(id) { $0.rotationDegrees = degrees }
        persistDraft()
    }

    func resetSelected() {
        guard let id = selectedGarmentID else { return }
        update(id) { placement in
            placement.translation = .zero
            placement.scaleX = 1
            placement.scaleY = 1
            placement.rotationDegrees = 0
            placement.visible = true
        }
        persistDraft()
    }

    func moveSelected(forward: Bool) {
        guard var draft, let id = selectedGarmentID, let index = draft.selectedGarmentIDs.firstIndex(of: id) else { return }
        let target = forward ? index + 1 : index - 1
        guard draft.selectedGarmentIDs.indices.contains(target) else { return }
        draft.selectedGarmentIDs.swapAt(index, target)
        draft.revision += 1
        self.draft = draft
        persistDraft()
    }

    func removeSelected() {
        guard let id = selectedGarmentID, let asset = garments.first(where: { $0.id == id }) else { return }
        toggleWorn(asset, category: ClothingCategory(rawValue: asset.sourceCategory) ?? .tops)
    }

    func setWorn(_ asset: TryOnGarmentAsset, category: ClothingCategory, on: Bool) {
        guard canWearClosetAsset(asset) else {
            #if DEBUG
            NSLog(
                "[TryOn] setWorn skipped id=%@ avatar=%@ assetAv=%i curAv=%i status=%@",
                asset.id,
                avatar?.id ?? "nil",
                asset.avatarVersion,
                avatar?.version ?? -1,
                asset.status.rawValue
            )
            #endif
            return
        }
        if isWorn(asset.id) == on {
            selectedGarmentID = asset.id
            return
        }
        toggleWorn(asset, category: category)
    }

    var pinchIsIdle: Bool { pinchBase == nil }

    func isWorn(_ id: String) -> Bool {
        draft?.selectedGarmentIDs.contains(id) == true
    }

    func asset(for id: String) -> TryOnGarmentAsset? {
        garments.first { $0.id == id }
    }

    func matchesAvatar(_ asset: TryOnGarmentAsset) -> Bool {
        (asset.status == .ready || asset.status == .needsReview)
            && asset.avatarID == avatar?.id
            && asset.avatarVersion == avatar?.version
    }

    /// Closet wear tolerates avatar version drift (cloud sync) without forcing a refit.
    private func canWearClosetAsset(_ asset: TryOnGarmentAsset) -> Bool {
        guard asset.status == .ready || asset.status == .needsReview else { return false }
        guard let avatar, asset.avatarID == avatar.id else { return false }
        return true
    }

    private func alignGarmentAvatarVersion(_ assetID: String) {
        guard let avatar,
              let index = garments.firstIndex(where: { $0.id == assetID }),
              garments[index].avatarVersion != avatar.version else { return }
        garments[index].avatarVersion = avatar.version
    }

    nonisolated fileprivate func showActivity(_ text: String, generation: Int) {
        #if DEBUG
        Task { @MainActor in
            guard activityGeneration == generation else { return }
            NSLog("[TryOn] %@", text)
        }
        #endif
    }

    private func toggleWorn(_ asset: TryOnGarmentAsset, category: ClothingCategory) {
        guard canWearClosetAsset(asset), var draft else { return }
        if let index = draft.selectedGarmentIDs.firstIndex(of: asset.id) {
            draft.selectedGarmentIDs.remove(at: index)
            draft.placements.removeAll { $0.garmentID == asset.id }
            if selectedGarmentID == asset.id { selectedGarmentID = nil }
            invalidateComposite(&draft, removedGarmentID: asset.id)
        } else {
            if let slot = TryOnBodySlot.slot(for: category, name: asset.sourceName) {
                let evicted = draft.selectedGarmentIDs.filter { id in
                    guard id != asset.id, let other = garments.first(where: { $0.id == id }) else { return false }
                    return other.tryOnBodySlot == slot
                }
                for id in evicted {
                    draft.selectedGarmentIDs.removeAll { $0 == id }
                    draft.placements.removeAll { $0.garmentID == id }
                }
            }
            let rank = TryOnStack.rank(for: category)
            let insertAt = draft.selectedGarmentIDs.firstIndex { id in
                guard let other = garments.first(where: { $0.id == id }),
                      let otherCategory = ClothingCategory(rawValue: other.sourceCategory) else { return false }
                return TryOnStack.rank(for: otherCategory) > rank
            } ?? draft.selectedGarmentIDs.endIndex
            draft.selectedGarmentIDs.insert(asset.id, at: insertAt)
            if !draft.placements.contains(where: { $0.garmentID == asset.id }) {
                draft.placements.append(.identity(garmentID: asset.id))
            }
            selectedGarmentID = asset.id
            alignGarmentAvatarVersion(asset.id)
        }
        draft.revision += 1
        draft.updatedAt = Date()
        self.draft = draft
        persistDraft()
        reconcileOutfitCompositeNow()
    }

    private func replace(_ asset: TryOnGarmentAsset) {
        if let index = garments.firstIndex(where: { $0.id == asset.id }) {
            garments[index] = asset
        } else {
            garments.append(asset)
        }
        Task {
            if let path = asset.meshPath, let mesh = await library.loadMesh(relative: path) {
                meshes[path] = mesh
            }
        }
    }

    private func update(_ id: String, change: (inout TryOnGarmentPlacement) -> Void) {
        guard var draft else { return }
        if let index = draft.placements.firstIndex(where: { $0.garmentID == id }) {
            change(&draft.placements[index])
        } else {
            var placement = TryOnGarmentPlacement.identity(garmentID: id)
            change(&placement)
            draft.placements.append(placement)
        }
        draft.revision += 1
        self.draft = draft
    }

    private func ensureDraft() {
        guard let avatar, draft == nil else { return }
        let now = Date()
        draft = TryOnOutfit(
            id: UUID().uuidString,
            userID: ownerId,
            avatarID: avatar.id,
            name: "Outfit",
            selectedGarmentIDs: [],
            placements: [],
            componentOverrides: [],
            revision: 0,
            createdAt: now,
            updatedAt: now
        )
    }

    private func persistDraft() {
        guard let draft else { return }
        Task { try? await library.saveDraft(draft) }
    }

    fileprivate func syncAvatarToCloud(_ avatar: TryOnAvatar) {
        let file = root.appendingPathComponent(avatar.canonicalImagePath)
        Task {
            await TryOnCloudSync.syncAvatar(ownerId: ownerId, avatar: avatar, canonicalFileURL: file)
        }
    }

    private func key() throws -> String {
        let key = TryOnAPIKey.openAI.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { throw TryOnImageError.missingAPIKey }
        return key
    }

    fileprivate func fittedImage(for asset: TryOnGarmentAsset) async -> UIImage? {
        guard let path = asset.fittedReferencePath else { return nil }
        return UIImage(contentsOfFile: root.appendingPathComponent(path).path)
    }

    func registerBodyPart(_ record: GarmentBodyPartRecord) {
        Task {
            guard let avatar else { return }
            guard let template = TryOnTemplateID.suggested(for: record.category) else { return }
            let item = ClothingItem(
                id: record.itemId,
                ownerId: record.ownerId,
                name: record.itemId,
                category: record.category,
                imagePath: record.localImagePath,
                createdAt: record.createdAt
            )
            if let asset = try? await ensureBodyPartAsset(item: item, record: record, avatar: avatar, template: template) {
                replace(asset)
                if isWorn(record.itemId) {
                    reconcileOutfitCompositeIfNeeded()
                } else {
                    textureEpoch += 1
                }
            }
        }
    }

    fileprivate func applyBodyPartFit(
        item: ClothingItem,
        record: GarmentBodyPartRecord,
        template: TryOnTemplateID,
        generation: Int
    ) async throws {
        guard let avatar else { return }
        let asset = try await ensureBodyPartAsset(item: item, record: record, avatar: avatar, template: template)
        replace(asset)
        setWorn(asset, category: item.category, on: true)
        reconcileOutfitCompositeIfNeeded()
        textureEpoch += 1
    }

    private func ensureBodyPartAsset(
        item: ClothingItem,
        record: GarmentBodyPartRecord,
        avatar: TryOnAvatar,
        template: TryOnTemplateID
    ) async throws -> TryOnGarmentAsset {
        let now = Date()
        let existing = asset(for: item.id)
        var asset = TryOnGarmentAsset(
            id: item.id,
            userID: ownerId,
            avatarID: avatar.id,
            avatarVersion: avatar.version,
            originalImagePath: existing?.originalImagePath ?? "garments/\(item.id)/original.png",
            fittedReferencePath: existing?.fittedReferencePath,
            bodyPartImagePath: existing?.bodyPartImagePath,
            bodyPartGenerationVersion: TryOnVersions.bodyPartGeneration,
            components: existing?.components ?? [],
            anchors: existing?.anchors ?? [:],
            contentBounds: TryOnRect(x: 0, y: 0, width: 1, height: 1),
            fit: existing?.fit ?? TryOnGarmentFit(
                templateId: template.rawValue,
                fitStyle: template.fitStyle,
                preserveSilhouette: template.preserveSilhouette,
                ease: TryOnEase(maxLocalDisplacement: TryOnVersions.maxLocalDisplacement, shoulderDrop: 0),
                upperTemplateId: nil,
                bypassedUpperTemplate: false
            ),
            meshPath: existing?.meshPath,
            occlusionPath: existing?.occlusionPath,
            sourceCategory: item.category.rawValue,
            sourceName: item.name,
            processingVersion: TryOnVersions.bodyPartProcessing,
            styleVersion: TryOnVersions.style,
            promptVersion: TryOnVersions.bodyPartPrompt,
            providerVersion: TryOnVersions.provider,
            attemptCount: existing?.attemptCount ?? 0,
            status: .ready,
            validation: .empty,
            createdAt: existing?.createdAt ?? now,
            updatedAt: now
        )
        let closetFile = bodyPartStore.closetRoot.appendingPathComponent(record.localImagePath)
        return try await library.saveBodyPartGarment(asset, closetBodyPartFile: closetFile)
    }

    fileprivate func refreshBodyPartComposite(generation: Int) async throws {
        guard var draft, let avatar else { return }
        let bodyRelative = avatar.layers.bodyBasePath ?? avatar.canonicalImagePath
        let bodyPath = root.appendingPathComponent(bodyRelative)
        guard let avatarBody = UIImage(contentsOfFile: bodyPath.path)?.cgImage else { return }
        let landmarks = avatar.fittingMap.landmarks
        let skinBase: CGImage
        if TryOnVersions.bodyPartTileCompositingEnabled,
           let cleared = TryOnBitmap.skinOnlyBodyPartBase(avatarBody: avatarBody, landmarks: landmarks) {
            skinBase = cleared
        } else {
            skinBase = avatarBody
        }
        var layers: [TryOnBitmap.BodyPartLayer] = []
        for id in draft.selectedGarmentIDs {
            guard draft.placement(for: id).visible,
                  let garment = garments.first(where: { $0.id == id }),
                  garment.bodyPartGenerationVersion == TryOnVersions.bodyPartGeneration,
                  let slot = garment.tryOnBodySlot,
                  let path = garment.bodyPartImagePath,
                  path.contains("/body-part.png"),
                  let image = UIImage(contentsOfFile: root.appendingPathComponent(path).path)?.cgImage else {
                continue
            }
            layers.append(TryOnBitmap.BodyPartLayer(slot: slot, image: image))
        }
        guard !layers.isEmpty else {
            draft.compositeImagePath = nil
            draft.compositeBakedGarmentIDs = nil
            draft.compositeProcessingVersion = nil
            draft.revision += 1
            draft.updatedAt = Date()
            self.draft = draft
            persistDraft()
            textureEpoch += 1
            return
        }
        showActivity("Compositing body-region outfit tiles", generation: generation)
        guard let composite = TryOnBitmap.compositeBodyPartLayers(
            base: skinBase,
            landmarks: landmarks,
            layers: layers,
            clearSlotsBeforePaint: TryOnVersions.bodyPartTileCompositingEnabled
        ) else { return }
        let relative = try await library.saveOutfitComposite(composite, outfitID: draft.id)
        draft.compositeImagePath = relative
        draft.compositeProcessingVersion = TryOnVersions.bodyPartProcessing
        let wornReady = draft.selectedGarmentIDs.filter { id in
            garments.contains {
                $0.id == id
                    && $0.bodyPartImagePath != nil
                    && $0.bodyPartGenerationVersion == TryOnVersions.bodyPartGeneration
            }
        }
        draft.compositeBakedGarmentIDs = wornReady
        draft.revision += 1
        draft.updatedAt = Date()
        self.draft = draft
        persistDraft()
        textureEpoch += 1
    }

    fileprivate func refreshAvatarComposite(
        item: ClothingItem,
        template: TryOnTemplateID,
        sourcePhoto: UIImage,
        garmentCutout: UIImage?,
        key: String,
        generation: Int
    ) async throws {
        guard var draft, let avatar, let source = TryOnBitmap.aspectFit(sourcePhoto, canvas: .canonical) else { return }
        let cutout = garmentCutout.flatMap { TryOnBitmap.aspectFit($0, canvas: .canonical) }
        showActivity("Rendering outfit on avatar", generation: generation)
        do {
            let composite = try await pipeline.composeWornLook(
                item: item,
                template: template,
                sourcePhoto: source,
                garmentCutout: cutout,
                avatar: avatar,
                outfit: draft,
                garments: garments,
                key: key
            ) { text in
                self.showActivity(text, generation: generation)
            }
            let relative = try await library.saveOutfitComposite(composite, outfitID: draft.id)
            draft.compositeImagePath = relative
            draft.compositeProcessingVersion = TryOnVersions.processing
            let wornReady = draft.selectedGarmentIDs.filter { id in
                garments.contains { $0.id == id && ($0.status == .ready || $0.status == .needsReview) }
            }
            draft.compositeBakedGarmentIDs = wornReady
            draft.revision += 1
            draft.updatedAt = Date()
            self.draft = draft
            persistDraft()
            textureEpoch += 1
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            showActivity("AI outfit render unavailable, using overlays", generation: generation)
            draft.compositeImagePath = nil
            draft.compositeBakedGarmentIDs = nil
            draft.compositeProcessingVersion = nil
            self.draft = draft
            persistDraft()
            textureEpoch += 1
        }
    }

    func reconcileOutfitCompositeIfNeeded() {
        reconcileOutfitCompositeNow()
    }

    /// L1 PNG on disk for this garment set (avatar version through version−8), same validation as prefetch.
    private func localAlignedOutfitCacheExists(garmentIds: [String]) -> Bool {
        guard let avatar else { return false }
        let ids = Array(Set(garmentIds)).sorted()
        return findLocalAlignedOutfitPath(garmentIds: ids, avatarVersion: avatar.version) != nil
    }

    /// Resolves L1 PNG path for the worn set, including composites keyed under a prior avatar version.
    private func hasLocalOrActiveAlignedComposite(for garmentIds: [String]) -> Bool {
        if localAlignedOutfitCacheExists(garmentIds: garmentIds) { return true }
        guard let draft, let avatar, draft.avatarID == avatar.id else { return false }
        let ids = Array(Set(garmentIds)).sorted()
        let baked = Set(draft.compositeBakedGarmentIDs ?? [])
        guard baked == Set(ids),
              draft.compositeProcessingVersion == TryOnVersions.alignedOutfitProcessing,
              let path = draft.compositeImagePath else { return false }
        return TryOnLibrary.validatePNG(at: root.appendingPathComponent(path))
    }

    /// Sorted worn garment ids that participate in aligned-outfit cache keys (any status; matches studio / prefetch).
    private func alignedCacheGarmentIds(for draft: TryOnOutfit) -> [String] {
        AlignedOutfitCacheKey.garmentIds(
            selectedGarmentIDs: draft.selectedGarmentIDs,
            garments: garments
        )
    }

    private func proposedAlignedCacheGarmentIds(
        adding asset: TryOnGarmentAsset,
        category: ClothingCategory,
        in draft: TryOnOutfit
    ) -> [String] {
        var ids = draft.selectedGarmentIDs
        if let slot = TryOnBodySlot.slot(for: category, name: asset.sourceName) {
            ids = ids.filter { id in
                guard id != asset.id, let other = garments.first(where: { $0.id == id }) else { return true }
                return other.tryOnBodySlot != slot
            }
        }
        if !ids.contains(asset.id) { ids.append(asset.id) }
        var scratch = draft
        scratch.selectedGarmentIDs = ids
        return alignedCacheGarmentIds(for: scratch)
    }

    /// Canonical on-disk L1 resolve (`TryOnLibrary.localAlignedOutfitCacheRelative` + sidecar meta).
    private func findLocalAlignedOutfitPath(garmentIds: [String], avatarVersion: Int) -> String? {
        TryOnLibrary.localAlignedOutfitCacheRelative(
            root: root,
            garmentIds: garmentIds,
            avatarVersion: avatarVersion,
            avatarId: avatar?.id,
            versionLookback: 0
        )
    }

    private func purgeInvalidAlignedOutfitCaches(garmentIds: [String], avatarVersion: Int) async {
        let sorted = Array(Set(garmentIds)).sorted()
        guard !sorted.isEmpty else { return }
        let floor = max(1, avatarVersion - 8)
        for version in stride(from: avatarVersion, through: floor, by: -1) {
            let versionedKey = OutfitCompositeRecord.cacheKey(garmentIds: sorted, avatarVersion: version)
            guard await library.alignedOutfitCacheExists(versionedKey),
                  !(await library.alignedOutfitCacheIsValid(versionedKey)) else { continue }
            await library.deleteAlignedOutfitCache(cacheKey: versionedKey)
            #if DEBUG
            NSLog("[TryOn] local aligned outfit cache invalid; will regenerate cacheKey=%@", versionedKey)
            #endif
        }
    }

    private func applyLocalAlignedOutfit(
        relative: String,
        visibleWorn: [String],
        draft: inout TryOnOutfit
    ) {
        outfitCompositeOverlayFallbackKey = nil
        let baked = Set(draft.compositeBakedGarmentIDs ?? [])
        let wornSet = Set(visibleWorn)
        let needsDraftPatch = baked != wornSet
            || draft.compositeProcessingVersion != TryOnVersions.alignedOutfitProcessing
            || draft.compositeImagePath != relative
            || !draft.alignedOutfitFittingActive
        if needsDraftPatch {
            draft.compositeImagePath = relative
            draft.compositeBakedGarmentIDs = visibleWorn
            draft.compositeProcessingVersion = TryOnVersions.alignedOutfitProcessing
            draft.revision += 1
            draft.updatedAt = Date()
            self.draft = draft
            persistDraft()
            textureEpoch += 1
        }
        #if DEBUG
        NSLog(
            "[TryOn] L1 aligned outfit applied path=%@ active=%@",
            relative,
            draft.alignedOutfitFittingActive ? "yes" : "no"
        )
        #endif
    }

    /// Same garment set as prefetch / `refreshAlignedOutfitComposite` (visible + ready); must match cache keys on disk.
    private func visibleAlignedGarmentIDs(for draft: TryOnOutfit) -> [String] {
        var bySlot: [TryOnBodySlot: String] = [:]
        for id in draft.selectedGarmentIDs {
            guard draft.placement(for: id).visible,
                  let garment = garments.first(where: { $0.id == id }),
                  garment.status == .ready || garment.status == .needsReview,
                  let slot = garment.tryOnBodySlot else { continue }
            bySlot[slot] = id
        }
        return bySlot.values.sorted()
    }

    private func alignedOutfitCacheKey(for draft: TryOnOutfit) -> String? {
        guard let avatar else { return nil }
        let visible = visibleAlignedGarmentIDs(for: draft)
        guard !visible.isEmpty else { return nil }
        return OutfitCompositeRecord.cacheKey(garmentIds: visible, avatarVersion: avatar.version)
    }

    private func reconcileOutfitCompositeNow() {
        guard var draft, let avatar else { return }
        let visibleWorn = visibleAlignedGarmentIDs(for: draft)
        if visibleWorn.isEmpty {
            outfitCompositeOverlayFallbackKey = nil
            if draft.compositeImagePath != nil {
                var cleared = draft
                cleared.compositeImagePath = nil
                cleared.compositeBakedGarmentIDs = nil
                cleared.compositeProcessingVersion = nil
                self.draft = cleared
                persistDraft()
                textureEpoch += 1
            }
            return
        }
        let baked = Set(draft.compositeBakedGarmentIDs ?? [])
        let wornSet = Set(visibleWorn)
        let cacheKey = OutfitCompositeRecord.cacheKey(
            garmentIds: visibleWorn,
            avatarVersion: avatar.version
        )
        if outfitCompositeOverlayFallbackKey != nil, outfitCompositeOverlayFallbackKey != cacheKey {
            outfitCompositeOverlayFallbackKey = nil
        }

        if draft.avatarID == avatar.id,
           let activePath = draft.compositeImagePath,
           draft.compositeProcessingVersion == TryOnVersions.alignedOutfitProcessing,
           baked == wornSet,
           TryOnLibrary.validatePNG(at: root.appendingPathComponent(activePath)) {
            applyLocalAlignedOutfit(relative: activePath, visibleWorn: visibleWorn, draft: &draft)
            return
        }

        if let l1Relative = findLocalAlignedOutfitPath(
            garmentIds: visibleWorn,
            avatarVersion: avatar.version
        ) {
            applyLocalAlignedOutfit(relative: l1Relative, visibleWorn: visibleWorn, draft: &draft)
            return
        }

        if isAlignedComboGenerationInFlight(garmentIds: visibleWorn) {
            #if DEBUG
            Self.debugLogOncePerInterval(key: "reconcile|inflight|\(cacheKey)") {
                "[TryOn] reconcile skip render — cache in flight cacheKey=\(cacheKey)"
            }
            #endif
            return
        }

        #if DEBUG
        let l1Relative = OutfitCompositeRecord.localRelativePath(cacheKey: cacheKey)
        Self.debugLogOncePerInterval(key: "L1miss|\(cacheKey)") {
            "[TryOn] L1 miss cacheKey=\(cacheKey) path=\(l1Relative) visibleSlots=\(visibleWorn.count)"
        }
        #endif

        if let activePath = draft.compositeImagePath,
           draft.compositeProcessingVersion == TryOnVersions.alignedOutfitProcessing,
           !TryOnLibrary.validatePNG(at: root.appendingPathComponent(activePath)) {
            var cleared = draft
            cleared.compositeImagePath = nil
            cleared.compositeBakedGarmentIDs = nil
            cleared.compositeProcessingVersion = nil
            self.draft = cleared
            persistDraft()
            textureEpoch += 1
            draft = cleared
        }

        if alignedRemoteMissKey == cacheKey { return }

        let staleBodyPart = draft.compositeProcessingVersion == TryOnVersions.bodyPartProcessing
        let needsRefresh = draft.avatarID != avatar.id
            || staleBodyPart
            || draft.compositeProcessingVersion != TryOnVersions.alignedOutfitProcessing
            || !draft.alignedOutfitFittingActive
            || baked != wornSet

        if needsRefresh {
            scheduleAlignedOutfitCompositeRefresh()
            return
        }

        if TryOnVersions.bodyPartTileCompositingEnabled {
            reconcileBodyPartTileCompositeIfNeeded()
        } else if draft.bodyPartFittingActive || draft.compositeProcessingVersion == TryOnVersions.bodyPartProcessing {
            var cleared = draft
            cleared.compositeImagePath = nil
            cleared.compositeBakedGarmentIDs = nil
            cleared.compositeProcessingVersion = nil
            self.draft = cleared
            persistDraft()
            textureEpoch += 1
        }
    }

    func reconcileBodyPartCompositeIfNeeded() {
        reconcileOutfitCompositeIfNeeded()
    }

    private func reconcileBodyPartTileCompositeIfNeeded() {
        guard let draft, avatar != nil else { return }
        let wornBodyParts = draft.selectedGarmentIDs.filter { id in
            garments.contains {
                $0.id == id
                    && $0.bodyPartImagePath != nil
                    && $0.bodyPartGenerationVersion == TryOnVersions.bodyPartGeneration
            }
        }
        guard !wornBodyParts.isEmpty else { return }
        let baked = Set(draft.compositeBakedGarmentIDs ?? [])
        let wornSet = Set(wornBodyParts)
        let needsRefresh = draft.compositeProcessingVersion != TryOnVersions.bodyPartProcessing
            || !draft.bodyPartFittingActive
            || baked != wornSet
        guard needsRefresh else { return }
        scheduleBodyPartTileCompositeRefresh()
    }

    private func scheduleAlignedOutfitCompositeRefresh() {
        guard !outfitCompositeRefreshInFlight else {
            outfitCompositeRefreshReschedule = true
            return
        }
        if var draft, let avatar {
            let visibleWorn = visibleAlignedGarmentIDs(for: draft)
            if let l1Relative = findLocalAlignedOutfitPath(
                garmentIds: visibleWorn,
                avatarVersion: avatar.version
            ) {
                applyLocalAlignedOutfit(relative: l1Relative, visibleWorn: visibleWorn, draft: &draft)
                return
            }
            if isAlignedComboGenerationInFlight(garmentIds: visibleWorn) {
                outfitCompositeRefreshReschedule = false
                return
            }
        }
        outfitCompositeRefreshInFlight = true
        awaitingOutfitComposite = true
        textureEpoch += 1
        run("Rendering aligned outfit") { model in
            let generation = model.activityGeneration
            defer {
                model.awaitingOutfitComposite = false
                model.outfitCompositeRefreshInFlight = false
                model.textureEpoch += 1
                if model.outfitCompositeRefreshReschedule {
                    model.outfitCompositeRefreshReschedule = false
                    model.reconcileOutfitCompositeNow()
                }
            }
            try await model.refreshAlignedOutfitComposite(generation: generation)
        }
    }

    private func scheduleBodyPartTileCompositeRefresh() {
        guard !outfitCompositeRefreshInFlight else {
            outfitCompositeRefreshReschedule = true
            return
        }
        outfitCompositeRefreshInFlight = true
        awaitingOutfitComposite = true
        textureEpoch += 1
        run("Compositing body-region outfit") { model in
            let generation = model.activityGeneration
            defer {
                model.awaitingOutfitComposite = false
                model.outfitCompositeRefreshInFlight = false
                model.textureEpoch += 1
                if model.outfitCompositeRefreshReschedule {
                    model.outfitCompositeRefreshReschedule = false
                    model.reconcileOutfitCompositeNow()
                }
            }
            try await model.refreshBodyPartComposite(generation: generation)
        }
    }

    fileprivate func refreshAlignedOutfitComposite(generation: Int) async throws {
        guard var draft, let avatar else { return }
        let wornReady = visibleAlignedGarmentIDs(for: draft)
        guard !wornReady.isEmpty else {
            draft.compositeImagePath = nil
            draft.compositeBakedGarmentIDs = nil
            draft.compositeProcessingVersion = nil
            self.draft = draft
            persistDraft()
            textureEpoch += 1
            return
        }
        let cacheKey = OutfitCompositeRecord.cacheKey(
            garmentIds: wornReady,
            avatarVersion: avatar.version
        )
        let wornSet = Set(wornReady)

        if let l1Relative = findLocalAlignedOutfitPath(
            garmentIds: wornReady,
            avatarVersion: avatar.version
        ) {
            applyAlignedOutfitComposite(relative: l1Relative, wornReady: wornReady, draft: &draft)
            self.draft = draft
            persistDraft()
            textureEpoch += 1
            #if DEBUG
            NSLog("[TryOn] L1 aligned outfit (refresh) path=%@", l1Relative)
            #endif
            return
        }

        await purgeInvalidAlignedOutfitCaches(garmentIds: wornReady, avatarVersion: avatar.version)

        if OutfitCompositeFunctions.isOwnerSignedIn(ownerId) {
            showActivity("Loading cached aligned outfit", generation: generation)
            do {
                for version in stride(from: avatar.version, through: max(1, avatar.version - 8), by: -1) {
                    let versionedKey = OutfitCompositeRecord.cacheKey(
                        garmentIds: wornReady,
                        avatarVersion: version
                    )
                    guard let remote = try await OutfitCompositeFunctions.downloadMetadata(
                        ownerId: ownerId,
                        cacheKey: versionedKey
                    ),
                    remote.processingVersion == TryOnVersions.alignedOutfitProcessing,
                    AlignedOutfitAvatarMatch.accepts(
                        entryAvatarId: remote.avatarId,
                        currentAvatarId: avatar.id,
                        root: root
                    ),
                    Set(remote.garmentIds) == wornSet,
                    remote.status == .ready,
                    let storagePath = remote.storagePath else { continue }

                    let pngData = try await OutfitCompositeFunctions.downloadPNG(storagePath: storagePath)
                    guard pngData.count > 128,
                          pngData.starts(with: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]),
                          let image = UIImage(data: pngData)?.cgImage,
                          image.width > 8,
                          image.height > 8,
                          TryOnBitmap.rgba(from: image) != nil else {
                        continue
                    }
                    let relative = try await library.saveAlignedOutfitCache(
                        image,
                        cacheKey: cacheKey,
                        meta: AlignedOutfitCacheMeta(
                            garmentIds: wornReady,
                            avatarVersion: avatar.version,
                            processingVersion: TryOnVersions.alignedOutfitProcessing,
                            avatarId: avatar.id
                        )
                    )
                    applyAlignedOutfitComposite(relative: relative, wornReady: wornReady, draft: &draft)
                    self.draft = draft
                    persistDraft()
                    textureEpoch += 1
                    #if DEBUG
                    NSLog("[TryOn] remote aligned outfit → L1 cacheKey=%@", cacheKey)
                    #endif
                    return
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                logCompositeError(error, context: "remote aligned outfit cache")
            }
        }

        // Generation is only started by an explicit request (studio pick / outfit save), never by reconcile.
        alignedRemoteMissKey = cacheKey
        #if DEBUG
        NSLog("[TryOn] aligned composite cache miss (L1+L2) cacheKey=%@", cacheKey)
        #endif
    }

    private func abandonAlignedOutfitComposite(
        cacheKey: String,
        draft: inout TryOnOutfit,
        generation: Int,
        error: Error?,
        userMessage: String
    ) {
        if let error {
            logCompositeError(error, context: "aligned outfit composite")
        }
        outfitCompositeOverlayFallbackKey = cacheKey
        #if DEBUG
        if !userMessage.isEmpty {
            NSLog("[TryOn] aligned outfit fallback: %@", userMessage)
        }
        #endif
        if let baked = draft.compositeBakedGarmentIDs,
           !baked.isEmpty,
           let path = draft.compositeImagePath,
           TryOnLibrary.validatePNG(at: root.appendingPathComponent(path)) {
            draft.selectedGarmentIDs = baked
            draft.placements = baked.map { .identity(garmentID: $0) }
            draft.compositeBakedGarmentIDs = baked
            draft.compositeProcessingVersion = TryOnVersions.alignedOutfitProcessing
            outfitCompositeOverlayFallbackKey = nil
            self.draft = draft
            persistDraft()
            textureEpoch += 1
            return
        }
        draft.compositeImagePath = nil
        draft.compositeBakedGarmentIDs = nil
        draft.compositeProcessingVersion = nil
        self.draft = draft
        persistDraft()
        textureEpoch += 1
    }

    private func logCompositeError(_ error: Error, context: String) {
        #if DEBUG
        let ns = error as NSError
        NSLog(
            "[TryOn] %@ failed: %@ (domain=%@ code=%ld)",
            context,
            ns.localizedDescription,
            ns.domain,
            ns.code
        )
        #endif
    }

    private func applyAlignedOutfitComposite(
        relative: String,
        wornReady: [String],
        draft: inout TryOnOutfit
    ) {
        let fileURL = root.appendingPathComponent(relative)
        guard TryOnLibrary.validatePNG(at: fileURL) else {
            #if DEBUG
            NSLog("[TryOn] refusing invalid composite path=%@", relative)
            #endif
            outfitCompositeOverlayFallbackKey = OutfitCompositeRecord.cacheKey(
                garmentIds: wornReady,
                avatarVersion: avatar?.version ?? 0
            )
            #if DEBUG
            NSLog("[TryOn] saved outfit image was corrupt; using garment overlays")
            #endif
            draft.compositeImagePath = nil
            draft.compositeBakedGarmentIDs = nil
            draft.compositeProcessingVersion = nil
            return
        }
        outfitCompositeOverlayFallbackKey = nil
        draft.compositeImagePath = relative
        draft.compositeProcessingVersion = TryOnVersions.alignedOutfitProcessing
        draft.compositeBakedGarmentIDs = wornReady
        draft.revision += 1
        draft.updatedAt = Date()
        #if DEBUG
        NSLog(
            "[TryOn] composite saved path=%@ active=%@ display=%@",
            relative,
            draft.alignedOutfitFittingActive ? "yes" : "no",
            draft.compositeDisplayActive ? "yes" : "no"
        )
        #endif
    }

    private func invalidateComposite(_ draft: inout TryOnOutfit, removedGarmentID: String) {
        guard draft.compositeDisplayActive else { return }
        var baked = draft.compositeBakedGarmentIDs ?? []
        baked.removeAll { $0 == removedGarmentID }
        if baked.isEmpty || baked.count != draft.selectedGarmentIDs.count {
            draft.compositeImagePath = nil
            draft.compositeBakedGarmentIDs = nil
            draft.compositeProcessingVersion = nil
        } else {
            draft.compositeBakedGarmentIDs = baked
        }
    }

    private func run(_ label: String, _ work: @escaping (TryOnEditorModel) async throws -> Void) {
        jobs.append((label, work))
        guard !draining else { return }
        draining = true
        Task { @MainActor in
            activityGeneration += 1
            let generation = activityGeneration
            while !jobs.isEmpty {
                let (label, work) = jobs.removeFirst()
                #if DEBUG
                NSLog("[TryOn] job: %@", label)
                #endif
                message = nil
                do {
                    try await work(self)
                } catch is CancellationError {
                    jobs.removeAll()
                    break
                } catch {
                    message = error.localizedDescription
                    #if DEBUG
                    let ns = error as NSError
                    NSLog(
                        "[TryOn] job failed: %@ (domain=%@ code=%ld)",
                        ns.localizedDescription,
                        ns.domain,
                        ns.code
                    )
                    #endif
                }
            }
            if activityGeneration == generation {
                activity = nil
                activityGeneration += 1
            }
            draining = false
        }
    }
}

/// The generated avatar and fitted garments. Placement gestures stay off when another control
/// needs the taps, such as the body-part picker.
struct TryOnFittedFigure: View {
    @Bindable var model: TryOnEditorModel
    var allowsPlacementGestures = false
    /// Lets a background grid show through empty canvas pixels on the avatar tab.
    var transparentCanvasBackground = false

    var body: some View {
        GeometryReader { geo in
            TryOnMetalCanvas(scene: model.scene, transparentBackground: transparentCanvasBackground)
                .accessibilityIdentifier("tryon.canvas")
                .allowsHitTesting(allowsPlacementGestures)
                .modifier(PlacementGestures(enabled: allowsPlacementGestures, model: model, size: geo.size))
        }
        // The renderer fills its view with the canvas, so the view has the canvas's shape.
        .aspectRatio(TryOnCanvas.canonical.aspectRatio, contentMode: .fit)
    }
}

private struct PlacementGestures: ViewModifier {
    var enabled: Bool
    var model: TryOnEditorModel
    var size: CGSize

    func body(content: Content) -> some View {
        if enabled {
            content
                .gesture(drag)
                .simultaneousGesture(pinch)
        } else {
            content
        }
    }

    private var drag: some Gesture {
        DragGesture(minimumDistance: 8)
            .onChanged { value in
                if model.selectedGarmentID == nil || value.translation == .zero {
                    let point = TryOnPoint(
                        x: value.startLocation.x / max(size.width, 1),
                        y: value.startLocation.y / max(size.height, 1)
                    )
                    model.dragBegan(at: point)
                }
                model.dragMoved(by: value.translation, in: size)
            }
            .onEnded { _ in model.dragEnded() }
    }

    private var pinch: some Gesture {
        MagnificationGesture()
            .onChanged { value in
                if model.pinchIsIdle { model.pinchBegan() }
                model.pinchChanged(value)
            }
            .onEnded { _ in model.pinchEnded() }
    }
}

struct TryOnEditorView: View {
    let items: [ClothingItem]
    var uiImage: ((ClothingItem) -> UIImage?)?
    @State private var model: TryOnEditorModel
    @State private var outfitName = ""
    @State private var photoItem: PhotosPickerItem?
    @State private var templates: [String: TryOnTemplateID] = [:]

    init(ownerId: String, items: [ClothingItem], uiImage: ((ClothingItem) -> UIImage?)? = nil) {
        self.items = items
        self.uiImage = uiImage
        _model = State(initialValue: TryOnEditorModel(ownerId: ownerId))
    }

    var body: some View {
        VStack(spacing: 8) {
            canvas
            controls
            wardrobe
        }
        .task { await model.reload() }
        .onChange(of: photoItem) { _, item in
            guard let item else { return }
            Task {
                if let data = try? await item.loadTransferable(type: Data.self), let image = UIImage(data: data) {
                    model.createAvatar(from: image)
                }
            }
        }
    }

    private var canvas: some View {
        GeometryReader { geo in
            TryOnMetalCanvas(scene: model.scene)
                .accessibilityIdentifier("tryon.canvas")
                .gesture(drag(in: geo.size))
                .simultaneousGesture(pinch)
        }
        .aspectRatio(TryOnCanvas.canonical.aspectRatio, contentMode: .fit)
        .frame(height: 360)
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                PhotosPicker(selection: $photoItem, matching: .images) {
                    Text(model.avatar == nil ? "Choose avatar photo" : "New avatar photo")
                }
                .disabled(model.isBusy || !TryOnAPIKey.isConfigured)
                Button("Export five poses") { model.exportPoses() }
                    .disabled(model.isBusy || !TryOnAPIKey.isConfigured || model.draft?.selectedGarmentIDs.isEmpty != false)
            }
            if model.selectedGarmentID != nil {
                HStack {
                    Button("Back") { model.moveSelected(forward: false) }
                    Button("Forward") { model.moveSelected(forward: true) }
                    Button("Reset") { model.resetSelected() }
                    Button("Remove") { model.removeSelected() }
                }
                .buttonStyle(.bordered)
                if let placement = selectedPlacement {
                    Slider(
                        value: Binding(
                            get: { placement.rotationDegrees },
                            set: { model.setRotation($0) }
                        ),
                        in: -45...45
                    ) { Text("Rotation") }
                }
            }
            HStack {
                TextField("Outfit name", text: $outfitName)
                    .textFieldStyle(.roundedBorder)
                Button("Save outfit") { model.saveOutfit(name: outfitName) }
            }
            if !model.outfits.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack {
                        ForEach(model.outfits) { outfit in
                            Button(outfit.name) { model.open(outfit) }
                                .buttonStyle(.bordered)
                        }
                    }
                }
            }
            if !model.exportedImages.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack {
                        ForEach(TryOnPose.allCases) { pose in
                            if let image = model.exportedImages[pose] {
                                VStack {
                                    Image(uiImage: image).resizable().scaledToFit().frame(height: 90)
                                    Text(pose.title).font(.caption2)
                                }
                            }
                        }
                    }
                }
            }
            Text("Dragging, scaling, and switching outfits stays on this device. Image generation runs only for a new avatar, a garment fit, or an export.")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal)
    }

    private var wardrobe: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(items) { item in
                    garmentRow(item)
                }
            }
            .padding(.horizontal)
            .padding(.bottom, 12)
        }
    }

    private func garmentRow(_ item: ClothingItem) -> some View {
        let template = templates[item.id] ?? TryOnTemplateID.suggested(for: item.category)
        let asset = model.asset(for: item.id)
        return VStack(alignment: .leading, spacing: 6) {
            Text(item.name).font(.subheadline.weight(.semibold))
            Text(item.category.rawValue.capitalized).font(.caption).foregroundStyle(.secondary)
            Picker("Fitting template", selection: Binding(
                get: { template ?? .tShirt },
                set: { templates[item.id] = $0 }
            )) {
                ForEach(TryOnTemplateID.allCases) { candidate in
                    Text(candidate.displayName).tag(candidate)
                }
            }
            .pickerStyle(.menu)
            if let asset, model.matchesAvatar(asset) {
                Button(model.isWorn(asset.id) ? "Remove from outfit" : "Wear") {
                    model.setWorn(asset, category: item.category, on: !model.isWorn(asset.id))
                }
            }
            Button(asset?.status == .ready ? "Refit" : "Prepare") {
                guard let active = template, let image = sourceImage(for: item) else { return }
                model.prepare(item: item, template: active, image: image)
            }
            .disabled(model.isBusy || !TryOnAPIKey.isConfigured || template == nil || sourceImage(for: item) == nil)
            if let asset, asset.status != .ready {
                Text(asset.status == .needsReview ? "Needs review" : "Not ready")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var selectedPlacement: TryOnGarmentPlacement? {
        guard let id = model.selectedGarmentID else { return nil }
        return model.draft?.placement(for: id)
    }

    private func sourceImage(for item: ClothingItem) -> UIImage? {
        if let image = uiImage?(item) { return image }
        if item.imagePath.hasPrefix("/") { return UIImage(contentsOfFile: item.imagePath) }
        return nil
    }

    private func drag(in size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                if model.selectedGarmentID == nil || value.translation == .zero {
                    let point = TryOnPoint(
                        x: value.startLocation.x / max(size.width, 1),
                        y: value.startLocation.y / max(size.height, 1)
                    )
                    model.dragBegan(at: point)
                }
                model.dragMoved(by: value.translation, in: size)
            }
            .onEnded { _ in model.dragEnded() }
    }

    private var pinch: some Gesture {
        MagnificationGesture()
            .onChanged { value in
                if model.pinchIsIdle { model.pinchBegan() }
                model.pinchChanged(value)
            }
            .onEnded { _ in model.pinchEnded() }
    }
}
