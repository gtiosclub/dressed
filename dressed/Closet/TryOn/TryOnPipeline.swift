import CryptoKit
import UIKit

struct TryOnPreparedGarment {
    var asset: TryOnGarmentAsset
    var keptPreviousReadyFit: Bool
}

actor TryOnPipeline {
    private let library: TryOnLibrary
    private let client: TryOnImageClient
    private let ownerId: String

    init(library: TryOnLibrary, ownerId: String, client: TryOnImageClient = TryOnImageClient()) {
        self.library = library
        self.ownerId = ownerId
        self.client = client
    }

    func prepareAvatar(from photo: UIImage, key: String, progress: @escaping (String) -> Void) async throws -> TryOnAvatar {
        progress("Preparing the avatar")
        guard let source = TryOnBitmap.aspectFit(photo, canvas: .canonical) else {
            throw TryOnImageError.emptyImage
        }
        let isolated = TryOnVision.isolatedSubject(source) ?? source
        try Task.checkCancellation()
        progress("Generating the stylized avatar")
        let generated = try await generatedImage(key: key, prompt: TryOnPrompts.avatar(), images: [try png(isolated)], quality: "high")
        progress("Reading the fitting map")
        let keyed = TryOnBitmap.keyedIfNeeded(generated).image
        let analysis = TryOnVision.analyze(keyed)
        let image = maskedAvatar(keyed, silhouette: analysis.silhouette) ?? keyed
        let report = TryOnValidator.avatar(image: image, canvas: .canonical, landmarks: analysis.landmarks)
        guard report.status != "failed" else {
            throw TryOnImageError.provider(notes(from: report).joined(separator: " "))
        }
        let now = Date()
        let avatar = TryOnAvatar(
            id: UUID().uuidString,
            version: 1,
            canvas: .canonical,
            canonicalImagePath: "",
            layers: TryOnAvatarLayers(
                bodyBasePath: nil, backHairPath: nil, backArmsPath: nil,
                frontArmsPath: nil, frontHairPath: nil, faceForegroundPath: nil
            ),
            fittingMap: TryOnFittingMap(landmarks: analysis.landmarks, masks: TryOnSemanticMasks(silhouettePath: nil)),
            styleVersion: TryOnVersions.style,
            promptVersion: TryOnVersions.prompt,
            providerVersion: TryOnVersions.provider,
            status: report.status == "passed" ? .ready : .needsReview,
            validation: report,
            createdAt: now,
            updatedAt: now
        )
        return try await library.saveAvatar(avatar, image: image, silhouette: analysis.silhouette)
    }

    /// Saves the closet cutout as the garment reference for a one-shot aligned outfit render (no source-fit landmarks).
    func ensureClosetReference(
        item: ClothingItem,
        template: TryOnTemplateID,
        photo: UIImage,
        avatar: TryOnAvatar
    ) async throws -> TryOnGarmentAsset {
        guard let source = TryOnBitmap.aspectFit(photo, canvas: .canonical) else {
            throw TryOnImageError.emptyImage
        }
        let original = try await library.saveOriginalIfNeeded(garmentID: item.id, image: source)
        let existing = await library.snapshot().garments.first { $0.id == item.id }
        let now = Date()
        let asset = TryOnGarmentAsset(
            id: item.id,
            userID: ownerId,
            avatarID: avatar.id,
            avatarVersion: avatar.version,
            originalImagePath: original,
            fittedReferencePath: existing?.fittedReferencePath,
            bodyPartImagePath: existing?.bodyPartImagePath,
            bodyPartGenerationVersion: existing?.bodyPartGenerationVersion,
            components: [],
            anchors: existing?.anchors ?? [:],
            contentBounds: existing?.contentBounds ?? TryOnRect(x: 0, y: 0, width: 1, height: 1),
            fit: existing?.fit ?? TryOnGarmentFit(
                templateId: template.rawValue,
                fitStyle: template.fitStyle,
                preserveSilhouette: template.preserveSilhouette,
                ease: TryOnEase(maxLocalDisplacement: TryOnVersions.maxLocalDisplacement, shoulderDrop: 0),
                upperTemplateId: nil,
                bypassedUpperTemplate: false
            ),
            meshPath: nil,
            occlusionPath: nil,
            sourceCategory: item.category.rawValue,
            sourceName: item.name,
            processingVersion: TryOnVersions.closetReferenceProcessing,
            styleVersion: TryOnVersions.style,
            promptVersion: TryOnVersions.prompt,
            providerVersion: TryOnVersions.provider,
            attemptCount: existing?.attemptCount ?? 0,
            status: .ready,
            validation: .empty,
            createdAt: existing?.createdAt ?? now,
            updatedAt: now
        )
        return try await library.saveGarment(asset, fitted: nil, mask: nil, components: [])
    }

    func prepareGarment(
        item: ClothingItem,
        template: TryOnTemplateID,
        photo: UIImage,
        avatar: TryOnAvatar,
        key: String,
        progress: @escaping (String) -> Void
    ) async throws -> TryOnPreparedGarment {
        progress("Preparing the garment")
        guard let source = TryOnBitmap.aspectFit(photo, canvas: .canonical) else {
            throw TryOnImageError.emptyImage
        }
        let original = try await library.saveOriginalIfNeeded(garmentID: item.id, image: source)
        let existing = await library.snapshot().garments.first { $0.id == item.id }
        guard await image(at: avatar.canonicalImagePath) != nil else {
            throw TryOnImageError.emptyImage
        }
        try Task.checkCancellation()
        guard let sourceFit = TryOnSourceFitStore.load(ownerId: ownerId, itemID: item.id) else {
            throw TryOnImageError.provider(
                TryOnSourceFitStore.failureReason(ownerId: ownerId, itemID: item.id)
                    ?? "This piece has no shoulder, waist, hip, knee, or foot coordinates. Add the photo of the person wearing it again."
            )
        }
        let hemText = TryOnSourceFitStore.upright(photo).map {
            TryOnSourceFit.placementHemDescription(fit: sourceFit, category: item.category, photo: $0)
        } ?? sourceFit.hemDescription
        let landmarks = avatar.fittingMap.landmarks
        var keyed: CGImage
        var alignmentNote: String?
        let apiReady = TryOnAPIKey.isConfigured && !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        var aiFitted = false
        if apiReady {
            progress("Fitting the garment to your avatar")
            do {
                keyed = try await aiFittedGarment(
                    item: item,
                    template: template,
                    source: source,
                    avatar: avatar,
                    sourceFit: sourceFit,
                    hemText: hemText,
                    key: key
                )
                guard TryOnBitmap.stats(of: keyed)?.opaqueCount ?? 0 > 64 else {
                    throw TryOnImageError.provider("The avatar-conditioned fit came back empty.")
                }
                aiFitted = true
                alignmentNote = "Avatar-conditioned AI fit for overlay compositing."
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                progress("AI fit unavailable, placing on landmarks (hem at the \(hemText))")
                keyed = try localFittedGarment(
                    cutout: photo,
                    sourceFit: sourceFit,
                    avatar: landmarks,
                    category: item.category
                )
                alignmentNote = nil
            }
        } else {
            progress("Placing on landmarks, hem at the \(hemText)")
            keyed = try localFittedGarment(
                cutout: photo,
                sourceFit: sourceFit,
                avatar: landmarks,
                category: item.category
            )
        }
        _ = try await library.saveAttempt(keyed, garmentID: item.id, attempt: (existing?.attemptCount ?? 0) + 1)
        progress("Segmenting and validating")
        guard let stats = TryOnBitmap.stats(of: keyed) else { throw TryOnImageError.emptyImage }
        let initialAnchors = TryOnFit.anchors(for: template, stats: stats, canvas: .canonical)
        let alignment: (shift: TryOnPoint, note: String?) = (.zero, alignmentNote)
        let shift = TryOnFit.clamp(alignment.shift, stats: stats, canvas: .canonical)
        let fitted: CGImage
        if abs(shift.x) > 0.01 || abs(shift.y) > 0.01 {
            fitted = TryOnBitmap.translated(
                keyed,
                dx: shift.x * Double(TryOnCanvas.canonical.width),
                dy: shift.y * Double(TryOnCanvas.canonical.height),
                canvas: .canonical
            ) ?? keyed
        } else {
            fitted = keyed
        }
        let silhouette: CGImage?
        if let silhouettePath = avatar.fittingMap.masks.silhouettePath {
            silhouette = await image(at: silhouettePath)
        } else {
            silhouette = nil
        }
        let wornImage = TryOnBitmap.applyWearHoles(
            fitted,
            landmarks: landmarks,
            template: template,
            canvas: .canonical,
            silhouette: silhouette
        ) ?? fitted
        guard let fittedStats = TryOnBitmap.stats(of: wornImage) else { throw TryOnImageError.emptyImage }
        let anchors = TryOnFit.anchors(for: template, stats: fittedStats, canvas: .canonical)
        let bounds = normalized(fittedStats.bounds, canvas: .canonical)
        let mesh = TryOnFit.mesh(
            template: template,
            bounds: bounds,
            anchors: anchors,
            landmarks: avatar.fittingMap.landmarks,
            appliedShift: shift
        )
        let split = TryOnFit.split(template: template, image: wornImage, anchors: anchors, canvas: .canonical)
        var report = TryOnValidator.garment(
            image: wornImage,
            canvas: .canonical,
            template: template,
            anchors: anchors,
            mesh: mesh,
            components: split.components,
            landmarks: avatar.fittingMap.landmarks,
            alignmentNote: alignment.note
        )
        report.checks.append(TryOnCheck(
            id: "source-hem",
            level: .review,
            passed: true,
            message: aiFitted
                ? "AI fit targeted hem at the \(hemText) from the worn photo."
                : "Hem placed at the \(hemText) from the worn photo."
        ))
        // Placed fabric still gets worn when a review check or the mesh limit fails.
        // The failed checks stay on the asset and are shown after this step.
        let containsFabric = fittedStats.opaqueCount > 64
        if !containsFabric,
           report.status != "passed",
           existing?.status == .ready,
           existing?.processingVersion ?? 0 >= TryOnVersions.processing {
            throw TryOnImageError.provider(
                "The previous ready fit was kept. " + notes(from: report).joined(separator: " ")
            )
        }
        let meshPath = try await library.saveMesh(mesh, garmentID: item.id)
        let now = Date()
        let asset = TryOnGarmentAsset(
            id: item.id,
            userID: ownerId,
            avatarID: avatar.id,
            avatarVersion: avatar.version,
            originalImagePath: original,
            fittedReferencePath: nil,
            bodyPartImagePath: nil,
            bodyPartGenerationVersion: nil,
            components: [],
            anchors: anchors,
            contentBounds: bounds,
            fit: TryOnGarmentFit(
                templateId: template.rawValue,
                fitStyle: template.fitStyle,
                preserveSilhouette: template.preserveSilhouette,
                ease: TryOnEase(
                    maxLocalDisplacement: TryOnVersions.maxLocalDisplacement,
                    shoulderDrop: template == .oversizedHoodie ? 0.04 : 0
                ),
                upperTemplateId: template == .oversizedHoodie ? "hoodie_upper_v1" : nil,
                bypassedUpperTemplate: split.bypassedHoodTemplate
            ),
            meshPath: meshPath,
            occlusionPath: nil,
            sourceCategory: item.category.rawValue,
            sourceName: item.name,
            processingVersion: TryOnVersions.processing,
            styleVersion: TryOnVersions.style,
            promptVersion: TryOnVersions.prompt,
            providerVersion: TryOnVersions.provider,
            attemptCount: (existing?.attemptCount ?? 0) + 1,
            status: containsFabric ? .ready : status(for: report),
            validation: report,
            createdAt: existing?.createdAt ?? now,
            updatedAt: now
        )
        let stored = try await library.saveGarment(
            asset,
            fitted: wornImage,
            mask: TryOnBitmap.mask(from: wornImage),
            components: split.components
        )
        return TryOnPreparedGarment(asset: stored, keptPreviousReadyFit: false)
    }

    /// OpenAI edit: avatar wearing `item` like the source photo, keeping other worn body slots.
    func composeWornLook(
        item: ClothingItem,
        template: TryOnTemplateID,
        sourcePhoto: CGImage,
        garmentCutout: CGImage?,
        avatar: TryOnAvatar,
        outfit: TryOnOutfit,
        garments: [TryOnGarmentAsset],
        key: String,
        progress: @escaping (String) -> Void
    ) async throws -> CGImage {
        try await wearGarmentOnAvatarComposite(
            item: item,
            template: template,
            sourcePhoto: sourcePhoto,
            garmentCutout: garmentCutout,
            avatar: avatar,
            outfit: outfit,
            garments: garments,
            key: key,
            progress: progress
        )
    }

    /// Generates a full-body avatar image wearing `item`, preserving other worn slots on the current composite or avatar.
    func wearGarmentOnAvatarComposite(
        item: ClothingItem,
        template: TryOnTemplateID,
        sourcePhoto: CGImage,
        garmentCutout: CGImage?,
        avatar: TryOnAvatar,
        outfit: TryOnOutfit,
        garments: [TryOnGarmentAsset],
        key: String,
        progress: @escaping (String) -> Void
    ) async throws -> CGImage {
        guard let slot = TryOnBodySlot.slot(for: item) else {
            throw TryOnImageError.provider("This category does not map to a try-on body slot.")
        }
        guard let sourceFit = TryOnSourceFitStore.load(ownerId: ownerId, itemID: item.id) else {
            throw TryOnImageError.provider(
                TryOnSourceFitStore.failureReason(ownerId: ownerId, itemID: item.id)
                    ?? "This piece has no worn-photo fit metadata."
            )
        }
        let hemText = TryOnSourceFitStore.upright(UIImage(cgImage: sourcePhoto)).map {
            TryOnSourceFit.placementHemDescription(fit: sourceFit, category: item.category, photo: $0)
        } ?? sourceFit.hemDescription
        progress("Dressing avatar in \(item.name)")
        let base: CGImage
        if let compositePath = outfit.compositeImagePath, outfit.compositeDisplayActive,
           let composite = await image(at: compositePath) {
            base = composite
        } else if let canonical = await image(at: avatar.canonicalImagePath) {
            base = canonical
        } else {
            throw TryOnImageError.emptyImage
        }
        var preserveCategories: [ClothingCategory] = []
        var preserveNames: [String] = []
        var referencePayloads: [Data] = []
        for id in outfit.selectedGarmentIDs where id != item.id {
            guard let garment = garments.first(where: { $0.id == id }),
                  outfit.placement(for: id).visible,
                  garment.status == .ready || garment.status == .needsReview,
                  let category = ClothingCategory(rawValue: garment.sourceCategory),
                  let otherSlot = garment.tryOnBodySlot,
                  otherSlot != slot else { continue }
            if !preserveCategories.contains(category) { preserveCategories.append(category) }
            preserveNames.append(category.rawValue.capitalized)
            if referencePayloads.count < 2,
               let path = garment.fittedReferencePath,
               let refImage = await image(at: path) {
                referencePayloads.append(try png(refImage))
            }
        }
        var payloads = [try png(base), try png(sourcePhoto)]
        if let garmentCutout, payloads.count < 4 {
            payloads.append(try png(garmentCutout))
        }
        for ref in referencePayloads where payloads.count < 4 {
            payloads.append(ref)
        }
        let prompt = TryOnPrompts.wearSlot(
            slot: slot,
            category: item.category,
            preserveCategories: preserveCategories,
            preserveGarmentNames: preserveNames,
            hemDescription: hemText,
            template: template,
            sourceFit: sourceFit
        )
        let generated = try await generatedImage(key: key, prompt: prompt, images: payloads, quality: "high")
        let keyed = TryOnBitmap.keyedIfNeeded(generated).image
        guard TryOnBitmap.stats(of: keyed)?.opaqueFraction ?? 0 > 0.04 else {
            throw TryOnImageError.provider("The worn-avatar image came back nearly empty.")
        }
        return keyed
    }

    func exportPoses(
        avatar: TryOnAvatar,
        garments: [TryOnGarmentAsset],
        outfit: TryOnOutfit,
        meshes: [String: TryOnMesh],
        key: String,
        progress: @escaping (String) -> Void
    ) async throws -> [TryOnPose: URL] {
        let scene = TryOnRenderGraph.scene(
            avatar: avatar,
            garments: garments,
            outfit: outfit,
            meshes: meshes,
            root: await library.root,
            textureEpoch: 0
        )
        guard let flat = TryOnFlatten.image(scene: scene, canvas: .canonical) else {
            throw TryOnImageError.emptyImage
        }
        let references = try await referenceImages(garments: garments, outfit: outfit)
        var images = [try png(flat)] + references
        if images.count > 4 { images = Array(images.prefix(4)) }
        let hash = fingerprint(avatar: avatar, garments: garments, outfit: outfit)
        var saved: [TryOnPose: URL] = [:]
        for pose in TryOnPose.allCases {
            try Task.checkCancellation()
            let destination = await library.exportURL(hash: hash, pose: pose)
            if FileManager.default.fileExists(atPath: destination.path),
               UIImage(contentsOfFile: destination.path) != nil {
                saved[pose] = destination
                continue
            }
            progress("Exporting the \(pose.title.lowercased()) pose")
            let generated = try await generatedImage(
                key: key,
                prompt: TryOnPrompts.pose(pose, referenceCount: images.count),
                images: images,
                quality: "medium"
            )
            guard TryOnBitmap.stats(of: generated)?.opaqueFraction ?? 0 > 0.01 else {
                throw TryOnImageError.provider("The \(pose.title) pose came back empty.")
            }
            saved[pose] = try await library.saveExport(generated, hash: hash, pose: pose)
        }
        return saved
    }

    func generateBodyPartRegion(
        item: ClothingItem,
        slot: TryOnBodySlot,
        template: TryOnTemplateID,
        photo: UIImage,
        avatar: TryOnAvatar,
        key: String,
        progress: @escaping (String) -> Void
    ) async throws -> CGImage {
        progress("Generating \(slot.displayName) body region")
        guard let source = TryOnBitmap.aspectFit(photo, canvas: .canonical) else {
            throw TryOnImageError.emptyImage
        }
        guard let avatarImage = await image(at: avatar.canonicalImagePath) else {
            throw TryOnImageError.emptyImage
        }
        let sourceFit = TryOnSourceFitStore.load(ownerId: ownerId, itemID: item.id)
        let hemText = sourceFit.map {
            TryOnSourceFit.placementHemDescription(fit: $0, category: item.category, photo: source)
        }
        let prompt = TryOnPrompts.bodyPartRegion(
            slot: slot,
            category: item.category,
            template: template,
            sourceFit: sourceFit,
            hemDescription: hemText
        )
        let generated = try await generatedImage(
            key: key,
            prompt: prompt,
            images: [try png(source), try png(avatarImage)],
            quality: "high"
        )
        let keyed = TryOnBitmap.keyedIfNeeded(generated).image
        guard TryOnBitmap.stats(of: keyed)?.opaqueFraction ?? 0 > 0.02 else {
            throw TryOnImageError.provider("The body-region layer came back nearly empty.")
        }
        return keyed
    }

    func compositeFromBodyParts(base: CGImage, parts: [CGImage]) -> CGImage? {
        TryOnBitmap.compositeLayers(base: base, overlays: parts)
    }

    /// One images-API call: avatar plus worn-item sources → full-body dressed figure.
    func composeAlignedOutfit(
        avatar: TryOnAvatar,
        outfit: TryOnOutfit,
        garments: [TryOnGarmentAsset],
        key: String,
        progress: @escaping (String) -> Void
    ) async throws -> CGImage {
        guard let avatarImage = await image(at: avatar.canonicalImagePath) else {
            throw TryOnImageError.emptyImage
        }
        struct WornPiece {
            var slot: TryOnBodySlot
            var category: ClothingCategory
            var label: String
            var garment: TryOnGarmentAsset
        }
        var worn: [WornPiece] = []
        for id in outfit.selectedGarmentIDs.sorted() {
            guard outfit.placement(for: id).visible,
                  let garment = garments.first(where: { $0.id == id }),
                  garment.status == .ready || garment.status == .needsReview,
                  let category = ClothingCategory(rawValue: garment.sourceCategory),
                  let slot = garment.tryOnBodySlot else { continue }
            let name = garment.sourceName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            worn.append(WornPiece(
                slot: slot,
                category: category,
                label: name.isEmpty ? category.rawValue.capitalized : name,
                garment: garment
            ))
        }
        guard !worn.isEmpty else { throw TryOnImageError.emptyImage }
        progress("Rendering aligned outfit on avatar")
        var payloads = [try referencePayloadPNG(avatarImage, stripBackground: false)]
        // Only pieces whose photo was attached are listed, so each image number names the right piece.
        var promptPieces: [(slot: TryOnBodySlot, category: ClothingCategory, label: String)] = []
        for piece in worn where payloads.count < 5 {
            let reference: CGImage?
            if let original = await image(at: piece.garment.originalImagePath) {
                reference = original
            } else if let bodyPartPath = piece.garment.bodyPartImagePath,
                      let bodyPart = await image(at: bodyPartPath) {
                reference = bodyPart
            } else if let fittedPath = piece.garment.fittedReferencePath,
                      let fitted = await image(at: fittedPath) {
                reference = fitted
            } else {
                reference = nil
            }
            guard let reference else { continue }
            payloads.append(try referencePayloadPNG(reference, stripBackground: true))
            promptPieces.append((slot: piece.slot, category: piece.category, label: piece.label))
        }
        guard !promptPieces.isEmpty else { throw TryOnImageError.emptyImage }
        let prompt = TryOnPrompts.alignedOutfit(worn: promptPieces, avatarVersion: avatar.version)
        let generated = try await generatedImage(key: key, prompt: prompt, images: payloads, quality: "high")
        let keyed = TryOnBitmap.keyedIfNeeded(generated).image
        guard TryOnBitmap.stats(of: keyed)?.opaqueFraction ?? 0 > 0.08 else {
            throw TryOnImageError.provider("The aligned outfit image came back nearly empty.")
        }
        return keyed
    }

    /// Swaps one or more pieces on an outfit image that is already on the avatar.
    /// Sends the current outfit plus only the new pieces (and the bare avatar when a piece comes off),
    /// with a mask over the changing body regions so the rest of the outfit stays as it is.
    /// Returns nil, before calling OpenAI, when the base or a new piece's photo is missing.
    func composeAlignedOutfitSwap(
        avatar: TryOnAvatar,
        baseImagePath: String,
        changed: [TryOnGarmentAsset],
        removed: [TryOnBodySlot],
        kept: [TryOnGarmentAsset],
        key: String
    ) async throws -> CGImage? {
        guard let base = await image(at: baseImagePath) else { return nil }
        func piece(_ garment: TryOnGarmentAsset) -> (slot: TryOnBodySlot, category: ClothingCategory, label: String)? {
            guard let slot = garment.tryOnBodySlot,
                  let category = ClothingCategory(rawValue: garment.sourceCategory) else { return nil }
            let name = garment.sourceName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return (slot, category, name.isEmpty ? category.rawValue.capitalized : name)
        }
        let changedPieces = changed.compactMap(piece)
        let keptPieces = kept.compactMap(piece)

        var payloads = [try referencePayloadPNG(base, stripBackground: false)]
        for garment in changed {
            guard let original = await image(at: garment.originalImagePath) else { return nil }
            payloads.append(try referencePayloadPNG(original, stripBackground: true))
        }
        var avatarImageIndex: Int?
        if !removed.isEmpty, let avatarImage = await image(at: avatar.canonicalImagePath) {
            payloads.append(try referencePayloadPNG(avatarImage, stripBackground: false))
            avatarImageIndex = payloads.count
        }

        let regions = changedPieces.map(\.slot) + removed
        let mask = swapMask(width: base.width, height: base.height, slots: regions, landmarks: avatar.fittingMap.landmarks)
        let prompt = TryOnPrompts.alignedOutfitSwap(
            changed: changedPieces,
            removed: removed,
            kept: keptPieces,
            avatarImageIndex: avatarImageIndex
        )
        let generated = try await generatedImage(
            key: key,
            prompt: prompt,
            images: payloads,
            quality: "high",
            mask: mask.flatMap { TryOnBitmap.pngData(from: $0) }
        )
        let keyed = TryOnBitmap.keyedIfNeeded(generated).image
        guard TryOnBitmap.stats(of: keyed)?.opaqueFraction ?? 0 > 0.08 else {
            throw TryOnImageError.provider("The outfit image came back nearly empty.")
        }
        // OpenAI masks are guidance only, so pixels outside the changed slots come from the base.
        return keepBaseOutside(slots: regions, base: base, edited: keyed, landmarks: avatar.fittingMap.landmarks)
            ?? keyed
    }

    /// `edited` inside the slots' regions (feathered edges), `base` everywhere else.
    private func keepBaseOutside(
        slots: [TryOnBodySlot],
        base: CGImage,
        edited: CGImage,
        landmarks: TryOnLandmarks
    ) -> CGImage? {
        guard !slots.isEmpty,
              let basePixels = TryOnBitmap.rgba(from: base),
              let editedPixels = TryOnBitmap.rgba(from: resized(edited, width: base.width, height: base.height))
        else { return nil }
        let width = basePixels.width
        let height = basePixels.height
        let pad = 0.03
        let feather = max(1.0, Double(height) * 0.012)
        var weights = [Double](repeating: 0, count: width * height)
        for slot in Set(slots) {
            let frame = slot.figureFrame(landmarks: landmarks)
            let minX = (frame.x - pad) * Double(width)
            let maxX = (frame.x + frame.width + pad) * Double(width)
            let minY = (frame.y - pad) * Double(height)
            let maxY = (frame.y + frame.height + pad) * Double(height)
            let startX = max(0, Int(minX)), endX = min(width, Int(maxX.rounded(.up)))
            let startY = max(0, Int(minY)), endY = min(height, Int(maxY.rounded(.up)))
            guard startX < endX, startY < endY else { continue }
            for y in startY..<endY {
                let dy = min(Double(y) - minY, maxY - Double(y))
                for x in startX..<endX {
                    let inside = min(dy, min(Double(x) - minX, maxX - Double(x)))
                    let weight = min(1, max(0, inside / feather))
                    let index = y * width + x
                    if weight > weights[index] { weights[index] = weight }
                }
            }
        }
        var bytes = basePixels.bytes
        for index in 0..<(width * height) where weights[index] > 0 {
            let weight = weights[index]
            for channel in 0..<4 {
                let offset = index * 4 + channel
                let mixed = Double(editedPixels.bytes[offset]) * weight + Double(bytes[offset]) * (1 - weight)
                bytes[offset] = UInt8(min(255, max(0, mixed.rounded())))
            }
        }
        return TryOnBitmap.cgImage(width: width, height: height, bytes: bytes)
    }

    private func resized(_ image: CGImage, width: Int, height: Int) -> CGImage {
        guard image.width != width || image.height != height,
              let context = CGContext(
                  data: nil,
                  width: width,
                  height: height,
                  bitsPerComponent: 8,
                  bytesPerRow: width * 4,
                  space: CGColorSpaceCreateDeviceRGB(),
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else { return image }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage() ?? image
    }

    /// Opaque everywhere except the body regions that are allowed to change.
    private func swapMask(width: Int, height: Int, slots: [TryOnBodySlot], landmarks: TryOnLandmarks) -> CGImage? {
        guard width > 0, height > 0, !slots.isEmpty else { return nil }
        var bytes = [UInt8](repeating: 255, count: width * height * 4)
        let pad = 0.03
        for slot in Set(slots) {
            let frame = slot.figureFrame(landmarks: landmarks)
            let minX = max(0, Int((frame.x - pad) * Double(width)))
            let maxX = min(width, Int((frame.x + frame.width + pad) * Double(width)))
            let minY = max(0, Int((frame.y - pad) * Double(height)))
            let maxY = min(height, Int((frame.y + frame.height + pad) * Double(height)))
            guard minX < maxX, minY < maxY else { continue }
            for y in minY..<maxY {
                for x in minX..<maxX {
                    bytes[(y * width + x) * 4 + 3] = 0
                }
            }
        }
        return TryOnBitmap.cgImage(width: width, height: height, bytes: bytes)
    }

    private func aiFittedGarment(
        item: ClothingItem,
        template: TryOnTemplateID,
        source: CGImage,
        avatar: TryOnAvatar,
        sourceFit: TryOnSourceFit,
        hemText: String,
        key: String
    ) async throws -> CGImage {
        var payloads = [try png(source)]
        guard let avatarImage = await image(at: avatar.canonicalImagePath) else {
            throw TryOnImageError.emptyImage
        }
        payloads.append(try png(avatarImage))
        if let silhouettePath = avatar.fittingMap.masks.silhouettePath,
           let silhouette = await image(at: silhouettePath) {
            payloads.append(try png(silhouette))
        }
        let prompt = TryOnPrompts.garment(
            template: template,
            landmarks: avatar.fittingMap.landmarks,
            category: item.category.rawValue,
            sourceFit: sourceFit,
            hemDescription: hemText,
            retryNotes: []
        )
        let generated = try await generatedImage(key: key, prompt: prompt, images: payloads, quality: "high")
        return TryOnBitmap.keyedIfNeeded(generated).image
    }

    private func localFittedGarment(
        cutout: UIImage,
        sourceFit: TryOnSourceFit,
        avatar: TryOnLandmarks,
        category: ClothingCategory
    ) throws -> CGImage {
        guard let placed = TryOnSourceFit.place(
            cutout: cutout,
            fit: sourceFit,
            avatar: avatar,
            canvas: .canonical,
            category: category
        ) else {
            throw TryOnImageError.provider(TryOnSourceFit.placementFailure(fit: sourceFit, avatar: avatar))
        }
        return TryOnSourceFit.widenToShoulderSpan(image: placed.image, avatar: avatar)
    }

    private func generatedImage(
        key: String,
        prompt: String,
        images: [Data],
        quality: String,
        mask: Data? = nil
    ) async throws -> CGImage {
        let data = try await client.edit(
            key: key,
            prompt: prompt,
            images: images,
            quality: quality,
            ownerId: ownerId,
            mask: mask
        )
        guard let image = UIImage(data: data), let placed = TryOnBitmap.aspectFit(image, canvas: .canonical) else {
            throw TryOnImageError.emptyImage
        }
        return placed
    }

    private func referenceImages(garments: [TryOnGarmentAsset], outfit: TryOnOutfit) async throws -> [Data] {
        var images: [Data] = []
        for id in outfit.selectedGarmentIDs {
            guard let garment = garments.first(where: { $0.id == id }),
                  garment.status == .ready,
                  outfit.placement(for: id).visible,
                  let path = garment.fittedReferencePath,
                  let image = await image(at: path) else { continue }
            images.append(try png(image))
        }
        return images
    }

    private func image(at relative: String) async -> CGImage? {
        let root = await library.root
        return UIImage(contentsOfFile: root.appendingPathComponent(relative).path)?.cgImage
    }

    private func png(_ image: CGImage) throws -> Data {
        guard let data = TryOnBitmap.pngData(from: image) else { throw TryOnImageError.emptyImage }
        return data
    }

  private func referencePayloadPNG(_ image: CGImage, stripBackground: Bool) throws -> Data {
    let prepared: CGImage
    if stripBackground {
      prepared = TryOnVision.isolatedSubject(image) ?? image
    } else {
      prepared = image
    }
    return try png(prepared)
  }

    private func maskedAvatar(_ image: CGImage, silhouette: CGImage?) -> CGImage? {
        guard let silhouette, let mask = TryOnBitmap.rgba(from: silhouette), let source = TryOnBitmap.rgba(from: image) else {
            return nil
        }
        guard mask.width == source.width, mask.height == source.height else { return nil }
        var white = 0
        for index in stride(from: 0, to: mask.bytes.count, by: 4) where mask.bytes[index] > 128 {
            white += 1
        }
        let coverage = Double(white) / Double(max(mask.width * mask.height, 1))
        guard coverage > 0.05, coverage < 0.75 else { return nil }
        var bytes = source.bytes
        for index in stride(from: 0, to: bytes.count, by: 4) where mask.bytes[index] < 128 {
            bytes[index] = 0
            bytes[index + 1] = 0
            bytes[index + 2] = 0
            bytes[index + 3] = 0
        }
        return TryOnBitmap.cgImage(width: source.width, height: source.height, bytes: bytes)
    }

    private func normalized(_ bounds: CGRect, canvas: TryOnCanvas) -> TryOnRect {
        guard bounds.width > 1, bounds.height > 1 else {
            return TryOnRect(x: 0.2, y: 0.2, width: 0.6, height: 0.6)
        }
        return TryOnRect(
            x: Double(bounds.minX) / Double(canvas.width),
            y: Double(bounds.minY) / Double(canvas.height),
            width: Double(bounds.width) / Double(canvas.width),
            height: Double(bounds.height) / Double(canvas.height)
        )
    }

    private func status(for report: TryOnValidationReport) -> TryOnJobStatus {
        switch report.status {
        case "passed": return .ready
        case "needs_review": return .needsReview
        default: return .failed
        }
    }

    private func notes(from report: TryOnValidationReport) -> [String] {
        let failed = report.checks.filter { !$0.passed }.map(\.message)
        return failed.isEmpty ? ["The image failed validation."] : failed
    }

    private func fingerprint(avatar: TryOnAvatar, garments: [TryOnGarmentAsset], outfit: TryOnOutfit) -> String {
        struct Key: Encodable {
            struct Placement: Encodable {
                var id: String
                var x: Double
                var y: Double
                var scaleX: Double
                var scaleY: Double
                var rotation: Double
                var visible: Bool
            }
            var avatarID: String
            var avatarVersion: Int
            var garments: [String]
            var placements: [Placement]
            var poseSet: String
            var prompt: String
            var provider: String
            var style: String
        }
        func quantize(_ value: Double) -> Double { (value * 10_000).rounded() / 10_000 }
        let worn = outfit.selectedGarmentIDs.filter { id in
            garments.contains { $0.id == id && $0.status == .ready } && outfit.placement(for: id).visible
        }
        let placements = worn.map { id in
            let placement = outfit.placement(for: id)
            return Key.Placement(
                id: id,
                x: quantize(placement.translation.x),
                y: quantize(placement.translation.y),
                scaleX: quantize(placement.scaleX),
                scaleY: quantize(placement.scaleY),
                rotation: quantize(placement.rotationDegrees),
                visible: placement.visible
            )
        }
        let versions = worn.map { id in
            let garment = garments.first { $0.id == id }
            return "\(id)#\(garment?.processingVersion ?? 0)#\(garment?.avatarVersion ?? 0)"
        }
        let key = Key(
            avatarID: avatar.id,
            avatarVersion: avatar.version,
            garments: versions,
            placements: placements,
            poseSet: TryOnVersions.poseSet,
            prompt: TryOnVersions.prompt,
            provider: TryOnVersions.provider,
            style: TryOnVersions.style
        )
        let data = (try? JSONEncoder().encode(key)) ?? Data()
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}
