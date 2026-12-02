import CoreGraphics
import Foundation
import UIKit

struct TryOnLibrarySnapshot: Equatable {
    var root: URL
    var avatar: TryOnAvatar?
    var garments: [TryOnGarmentAsset]
    var outfits: [TryOnOutfit]
    var draft: TryOnOutfit?
}

actor TryOnLibrary {
    let root: URL

    init(ownerId: String) {
        root = Self.libraryRoot(for: ownerId)
    }

    /// Synchronous read for first-frame avatar / draft before any actor or network work.
    nonisolated static func localSnapshot(ownerId: String) -> TryOnLibrarySnapshot {
        snapshot(at: libraryRoot(for: ownerId))
    }

    nonisolated private static func libraryRoot(for ownerId: String) -> URL {
        let trimmed = ownerId.trimmingCharacters(in: .whitespacesAndNewlines)
        let safe = trimmed.isEmpty ? "local" : trimmed.replacingOccurrences(of: "/", with: "_")
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("PrototypeCloset", isDirectory: true)
            .appendingPathComponent(safe, isDirectory: true)
            .appendingPathComponent("tryon", isDirectory: true)
    }

    nonisolated private static func snapshot(at root: URL) -> TryOnLibrarySnapshot {
        TryOnLibrarySnapshot(
            root: root,
            avatar: loadCurrentAvatar(at: root),
            garments: loadGarments(at: root),
            outfits: loadOutfits(at: root),
            draft: decode(TryOnOutfit.self, at: root, relative: "draft.json")
        )
    }

    func snapshot() -> TryOnLibrarySnapshot {
        Self.snapshot(at: root)
    }

    /// Writes a cloud-downloaded avatar bundle (PNG + metadata) as the current avatar.
    func restoreAvatarFromCloud(_ avatar: TryOnAvatar, canonicalPNG: Data) throws {
        guard let image = UIImage(data: canonicalPNG)?.cgImage else {
            throw TryOnStoreError.unreadableImage
        }
        _ = try saveAvatar(avatar, image: image, silhouette: nil)
    }

    func saveAvatar(_ avatar: TryOnAvatar, image: CGImage, silhouette: CGImage?) throws -> TryOnAvatar {
        var stored = avatar
        let directory = "avatars/\(avatar.id)"
        stored.canonicalImagePath = try write(image, "\(directory)/canonical.png")
        stored.layers.bodyBasePath = stored.canonicalImagePath
        if let silhouette {
            stored.fittingMap.masks.silhouettePath = try write(silhouette, "\(directory)/silhouette.png")
        }
        try writeJSON(stored, "\(directory)/avatar.json")
        try write(Data(avatar.id.utf8), "current-avatar-id.txt")
        return stored
    }

    func persistAvatarMetadata(_ avatar: TryOnAvatar) throws {
        try writeJSON(avatar, "avatars/\(avatar.id)/avatar.json")
    }

    func saveOriginalIfNeeded(garmentID: String, image: CGImage) throws -> String {
        let relative = "garments/\(garmentID)/original.png"
        if FileManager.default.fileExists(atPath: url(relative).path) { return relative }
        return try write(image, relative)
    }

    func saveMesh(_ mesh: TryOnMesh, garmentID: String) throws -> String {
        let relative = "garments/\(garmentID)/mesh.json"
        try writeJSON(mesh, relative)
        return relative
    }

    func loadMesh(relative: String) -> TryOnMesh? {
        decode(TryOnMesh.self, relative: relative)
    }

    func saveBodyPartGarment(_ asset: TryOnGarmentAsset, closetBodyPartFile: URL) throws -> TryOnGarmentAsset {
        var stored = asset
        let directory = "garments/\(asset.id)"
        let relative = "\(directory)/body-part.png"
        if FileManager.default.fileExists(atPath: closetBodyPartFile.path) {
            let data = try Data(contentsOf: closetBodyPartFile)
            try write(data, relative)
            stored.bodyPartImagePath = relative
            stored.bodyPartGenerationVersion = TryOnVersions.bodyPartGeneration
        }
        stored.updatedAt = Date()
        try writeJSON(stored, "\(directory)/asset.json")
        return stored
    }

    func saveGarment(
        _ asset: TryOnGarmentAsset,
        fitted: CGImage?,
        mask: CGImage?,
        components: [TryOnComponentImage]
    ) throws -> TryOnGarmentAsset {
        var stored = asset
        let directory = "garments/\(asset.id)"
        if let fitted {
            stored.fittedReferencePath = try write(fitted, "\(directory)/fitted.png")
        }
        if let mask {
            stored.occlusionPath = try write(mask, "\(directory)/alpha.png")
        }
        var savedComponents: [TryOnGarmentComponent] = []
        for component in components {
            let imagePath = try write(component.image, "\(directory)/\(component.id).png")
            let maskPath = TryOnBitmap.mask(from: component.image).flatMap { image in
                try? write(image, "\(directory)/\(component.id)-mask.png")
            }
            savedComponents.append(TryOnGarmentComponent(
                id: component.id,
                kind: component.kind,
                imagePath: imagePath,
                alphaMaskPath: maskPath,
                canvas: TryOnCanvas.canonical,
                depthGroup: component.depthGroup,
                defaultRenderOrder: component.renderOrder
            ))
        }
        if !savedComponents.isEmpty {
            stored.components = savedComponents
        }
        stored.updatedAt = Date()
        try writeJSON(stored, "\(directory)/asset.json")
        return stored
    }

    func saveAttempt(_ image: CGImage, garmentID: String, attempt: Int) throws -> String {
        try write(image, "garments/\(garmentID)/attempts/\(attempt).png")
    }

    func saveDraft(_ outfit: TryOnOutfit) throws {
        try writeJSON(outfit, "draft.json")
    }

    func saveOutfit(_ outfit: TryOnOutfit) throws {
        try writeJSON(outfit, "outfits/\(outfit.id).json")
    }

    func saveOutfitComposite(_ image: CGImage, outfitID: String) throws -> String {
        let relative = "outfits/\(outfitID)/composite.png"
        _ = try write(image, relative)
        return relative
    }

    func alignedOutfitCacheRelativePath(_ cacheKey: String) -> String {
        OutfitCompositeRecord.localRelativePath(cacheKey: cacheKey)
    }

    func alignedOutfitCacheExists(_ cacheKey: String) -> Bool {
        FileManager.default.fileExists(atPath: url(OutfitCompositeRecord.localRelativePath(cacheKey: cacheKey)).path)
    }

    /// Validates that a relative composite path points to a readable, non-empty PNG.
    func isValidCompositeImage(relative: String) -> Bool {
        Self.validatePNG(at: url(relative))
    }

    func alignedOutfitCacheIsValid(_ cacheKey: String) -> Bool {
        isValidCompositeImage(relative: OutfitCompositeRecord.localRelativePath(cacheKey: cacheKey))
    }

    /// Finds a valid L1 PNG for this garment set, including keys from recent avatar versions.
    func listAlignedOutfitCaches() -> [AlignedOutfitCacheFile] {
        let directory = url("outfits")
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey]
        ) else { return [] }
        return files.compactMap { fileURL -> AlignedOutfitCacheFile? in
            let name = fileURL.lastPathComponent
            guard name.hasSuffix(".png") else { return nil }
            let cacheKey = String(name.dropLast(4))
            guard cacheKey.count == 64, cacheKey.allSatisfy({ $0.isHexDigit }) else { return nil }
            guard isValidCompositeImage(relative: OutfitCompositeRecord.localRelativePath(cacheKey: cacheKey)) else {
                return nil
            }
            let values = try? fileURL.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            return AlignedOutfitCacheFile(
                cacheKey: cacheKey,
                relativePath: OutfitCompositeRecord.localRelativePath(cacheKey: cacheKey),
                byteCount: values?.fileSize ?? 0,
                modifiedAt: values?.contentModificationDate ?? .distantPast
            )
        }
        .sorted { $0.modifiedAt > $1.modifiedAt }
    }

    func findAlignedOutfitCacheRelative(
        garmentIds: [String],
        avatarVersion: Int,
        avatarId: String?,
        versionLookback: Int = 8
    ) -> String? {
        Self.localAlignedOutfitCacheRelative(
            root: root,
            garmentIds: garmentIds,
            avatarVersion: avatarVersion,
            avatarId: avatarId,
            versionLookback: versionLookback
        )
    }

    /// L1 PNG lookup shared by `TryOnEditorModel` and the library actor (no draft composite required).
    /// Entries rendered on a different avatar are skipped (see `AlignedOutfitAvatarMatch`).
    nonisolated static func localAlignedOutfitCacheRelative(
        root: URL,
        garmentIds: [String],
        avatarVersion: Int,
        avatarId: String?,
        versionLookback: Int = 8
    ) -> String? {
        let sorted = Array(Set(garmentIds)).sorted()
        guard !sorted.isEmpty else { return nil }
        let target = Set(sorted)
        let floor = max(1, avatarVersion - versionLookback)
        let pvFloor = max(1, TryOnVersions.alignedOutfitProcessing - TryOnVersions.alignedOutfitProcessingLookback)
        for version in stride(from: avatarVersion, through: floor, by: -1) {
            for pv in stride(from: TryOnVersions.alignedOutfitProcessing, through: pvFloor, by: -1) {
                let key = OutfitCompositeRecord.cacheKey(
                    garmentIds: sorted,
                    avatarVersion: version,
                    processingVersion: pv
                )
                let relative = OutfitCompositeRecord.localRelativePath(cacheKey: key)
                let fileURL = root.appendingPathComponent(relative)
                guard validatePNG(at: fileURL) else { continue }
                let metaURL = root.appendingPathComponent(AlignedOutfitCacheMeta.relativePath(cacheKey: key))
                let meta = (try? Data(contentsOf: metaURL))
                    .flatMap { try? TryOnCoding.decoder.decode(AlignedOutfitCacheMeta.self, from: $0) }
                if let meta, Set(meta.normalizedGarmentIds) != target { continue }
                guard AlignedOutfitAvatarMatch.accepts(
                    entryAvatarId: meta?.avatarId,
                    currentAvatarId: avatarId,
                    root: root
                ) else { continue }
                if meta?.avatarId == nil {
                    writeMeta(
                        root: root,
                        cacheKey: key,
                        meta: AlignedOutfitCacheMeta(
                            garmentIds: sorted,
                            avatarVersion: version,
                            processingVersion: pv,
                            avatarId: avatarId
                        )
                    )
                }
                return relative
            }
        }
        return relativeByMetaGarmentSet(
            root: root,
            target: target,
            requiredAvatarVersion: avatarVersion,
            avatarId: avatarId
        )
    }

    nonisolated private static func writeMeta(root: URL, cacheKey: String, meta: AlignedOutfitCacheMeta) {
        let metaURL = root.appendingPathComponent(AlignedOutfitCacheMeta.relativePath(cacheKey: cacheKey))
        guard let data = try? TryOnCoding.encoder.encode(meta) else { return }
        try? data.write(to: metaURL, options: .atomic)
    }

    /// Finds a valid L1 PNG when the on-disk hash used a different avatar version than the current lookback window.
    nonisolated private static func relativeByMetaGarmentSet(
        root: URL,
        target: Set<String>,
        requiredAvatarVersion: Int,
        avatarId: String?
    ) -> String? {
        let directory = root.appendingPathComponent("outfits", isDirectory: true)
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil
        ) else { return nil }
        for fileURL in files {
            let name = fileURL.lastPathComponent
            guard name.hasSuffix(".meta.json") else { continue }
            let stem = String(name.dropLast(".meta.json".count))
            guard stem.count == 64, stem.allSatisfy({ $0.isHexDigit }) else { continue }
            guard let data = try? Data(contentsOf: fileURL),
                  let meta = try? TryOnCoding.decoder.decode(AlignedOutfitCacheMeta.self, from: data),
                  meta.avatarVersion == requiredAvatarVersion,
                  Set(meta.normalizedGarmentIds) == target,
                  AlignedOutfitAvatarMatch.accepts(
                      entryAvatarId: meta.avatarId,
                      currentAvatarId: avatarId,
                      root: root
                  ) else { continue }
            let relative = OutfitCompositeRecord.localRelativePath(cacheKey: stem)
            guard validatePNG(at: root.appendingPathComponent(relative)) else { continue }
            return relative
        }
        return nil
    }

    func alignedOutfitCacheMeta(cacheKey: String) -> AlignedOutfitCacheMeta? {
        let metaURL = url(AlignedOutfitCacheMeta.relativePath(cacheKey: cacheKey))
        guard let data = try? Data(contentsOf: metaURL) else { return nil }
        return try? TryOnCoding.decoder.decode(AlignedOutfitCacheMeta.self, from: data)
    }

    func deleteAlignedOutfitCache(cacheKey: String) {
        let relative = OutfitCompositeRecord.localRelativePath(cacheKey: cacheKey)
        let fileURL = url(relative)
        if FileManager.default.fileExists(atPath: fileURL.path) {
            try? FileManager.default.removeItem(at: fileURL)
        }
        let metaURL = url(AlignedOutfitCacheMeta.relativePath(cacheKey: cacheKey))
        if FileManager.default.fileExists(atPath: metaURL.path) {
            try? FileManager.default.removeItem(at: metaURL)
        }
    }

    /// Removes every aligned-outfit render and its sidecar. Saved try-on outfits in the same folder stay.
    /// Returns how many renders were removed.
    @discardableResult
    func deleteAllAlignedOutfitCaches() -> Int {
        let directory = url("outfits")
        guard let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        else { return 0 }
        var removed = 0
        for fileURL in files {
            let name = fileURL.lastPathComponent
            let stem: String
            if name.hasSuffix(".meta.json") {
                stem = String(name.dropLast(".meta.json".count))
            } else if name.hasSuffix(".png") {
                stem = String(name.dropLast(".png".count))
            } else {
                continue
            }
            guard stem.count == 64, stem.allSatisfy({ $0.isHexDigit }) else { continue }
            guard (try? FileManager.default.removeItem(at: fileURL)) != nil else { continue }
            if name.hasSuffix(".png") { removed += 1 }
        }
        return removed
    }

    static func validatePNG(at fileURL: URL) -> Bool {
        let path = fileURL.path
        guard FileManager.default.fileExists(atPath: path) else { return false }
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path),
              let byteCount = attrs[.size] as? Int,
              byteCount > 128 else { return false }
        guard let data = try? Data(contentsOf: fileURL),
              data.count > 128,
              data.starts(with: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]),
              let image = UIImage(data: data)?.cgImage,
              image.width > 8,
              image.height > 8,
              TryOnBitmap.rgba(from: image) != nil else { return false }
        return true
    }

    func saveAlignedOutfitCache(
        _ image: CGImage,
        cacheKey: String,
        meta: AlignedOutfitCacheMeta
    ) throws -> String {
        let relative = OutfitCompositeRecord.localRelativePath(cacheKey: cacheKey)
        _ = try write(image, relative)
        try writeJSON(meta, AlignedOutfitCacheMeta.relativePath(cacheKey: cacheKey))
        return relative
    }

    func deleteOutfit(id: String) throws {
        try FileManager.default.removeItem(at: url("outfits/\(id).json"))
    }

    func exportURL(hash: String, pose: TryOnPose) -> URL {
        url("exports/\(hash)/\(pose.rawValue).png")
    }

    func saveExport(_ image: CGImage, hash: String, pose: TryOnPose) throws -> URL {
        let relative = "exports/\(hash)/\(pose.rawValue).png"
        _ = try write(image, relative)
        return url(relative)
    }

    nonisolated private static func loadCurrentAvatar(at root: URL) -> TryOnAvatar? {
        guard let data = try? Data(contentsOf: root.appendingPathComponent("current-avatar-id.txt")),
              let id = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !id.isEmpty else { return nil }
        return decode(TryOnAvatar.self, at: root, relative: "avatars/\(id)/avatar.json")
    }

    nonisolated private static func loadGarments(at root: URL) -> [TryOnGarmentAsset] {
        let directory = root.appendingPathComponent("garments", isDirectory: true)
        guard let folders = try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: nil
        ) else { return [] }
        return folders.compactMap {
            decode(TryOnGarmentAsset.self, at: root, relative: "garments/\($0.lastPathComponent)/asset.json")
        }
    }

    nonisolated private static func loadOutfits(at root: URL) -> [TryOnOutfit] {
        let directory = root.appendingPathComponent("outfits", isDirectory: true)
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: nil
        ) else { return [] }
        return files.compactMap { decode(TryOnOutfit.self, at: root, relative: "outfits/\($0.lastPathComponent)") }
            .sorted { $0.updatedAt > $1.updatedAt }
    }

    private func write(_ image: CGImage, _ relative: String) throws -> String {
        guard let data = TryOnBitmap.pngData(from: image) else {
            throw TryOnStoreError.unreadableImage
        }
        try write(data, relative)
        return relative
    }

    private func writeJSON<T: Encodable>(_ value: T, _ relative: String) throws {
        try write(try TryOnCoding.encoder.encode(value), relative)
    }

    private func write(_ data: Data, _ relative: String) throws {
        let destination = url(relative)
        try FileManager.default.createDirectory(
            at: destination.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try data.write(to: destination, options: .atomic)
    }

    nonisolated private static func decode<T: Decodable>(_ type: T.Type, at root: URL, relative: String) -> T? {
        guard let data = try? Data(contentsOf: root.appendingPathComponent(relative)) else { return nil }
        return try? TryOnCoding.decoder.decode(type, from: data)
    }

    private func decode<T: Decodable>(_ type: T.Type, relative: String) -> T? {
        Self.decode(type, at: root, relative: relative)
    }

    private func url(_ relative: String) -> URL {
        root.appendingPathComponent(relative)
    }
}

struct AlignedOutfitCacheFile: Identifiable, Equatable {
    var id: String { cacheKey }
    let cacheKey: String
    let relativePath: String
    let byteCount: Int
    let modifiedAt: Date
}

enum TryOnStoreError: LocalizedError {
    case unreadableImage

    var errorDescription: String? {
        switch self {
        case .unreadableImage: return "An image could not be saved."
        }
    }
}
