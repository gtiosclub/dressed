import Foundation
import UIKit

/// L2 outfit composites in Firestore/Storage — hydrate L1 after reinstall and avoid redundant OpenAI.
@MainActor
enum AlignedOutfitCloudCache {
    private static let processingLookback = TryOnVersions.alignedOutfitProcessingLookback
    private static var hydrateInFlight: [String: Task<Int, Never>] = [:]
    private static var sessionHydrateFinished: Set<String> = []

    /// Clears per-session hydrate gate (e.g. new Firebase sign-in).
    static func resetSessionHydrateGate(ownerId: String) {
        let key = ownerId.trimmingCharacters(in: .whitespacesAndNewlines)
        sessionHydrateFinished.remove(key)
    }

    /// Download ready L2 PNGs into L1 (no OpenAI). Coalesces concurrent callers per owner.
    @discardableResult
    static func reinstallHydrateFromL2(ownerId: String, reason: String) async -> Int {
        let key = ownerId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty, OutfitCompositeFunctions.isOwnerSignedIn(key) else { return 0 }

        if let inFlight = hydrateInFlight[key] {
            return await inFlight.value
        }

        let task = Task { @MainActor in
            await performReinstallHydrate(ownerId: key, reason: reason)
        }
        hydrateInFlight[key] = task
        let count = await task.value
        hydrateInFlight[key] = nil
        sessionHydrateFinished.insert(key)
        return count
    }

    /// At most one L2→L1 scan per app session per owner; used when opening Avatar if L1 is still empty.
    @discardableResult
    static func reinstallHydrateFromL2OncePerSession(ownerId: String, reason: String) async -> Int {
        let key = ownerId.trimmingCharacters(in: .whitespacesAndNewlines)
        if sessionHydrateFinished.contains(key), localAlignedOutfitPNGCount(ownerId: key) >= 2 {
            return 0
        }
        if sessionHydrateFinished.contains(key), localAlignedOutfitPNGCount(ownerId: key) < 2 {
            #if DEBUG
            NSLog(
                "[AlignedOutfitCloudCache] reinstall hydrate retry sparse L1 reason=%@ owner=%@ count=%ld",
                reason,
                key,
                localAlignedOutfitPNGCount(ownerId: key)
            )
            #endif
            sessionHydrateFinished.remove(key)
        }
        return await reinstallHydrateFromL2(ownerId: key, reason: reason)
    }

    static func localAlignedOutfitPNGCount(ownerId: String) -> Int {
        let trimmed = ownerId.trimmingCharacters(in: .whitespacesAndNewlines)
        let safe = trimmed.isEmpty ? "local" : trimmed.replacingOccurrences(of: "/", with: "_")
        let outfits = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("PrototypeCloset", isDirectory: true)
            .appendingPathComponent(safe, isDirectory: true)
            .appendingPathComponent("tryon", isDirectory: true)
            .appendingPathComponent("outfits", isDirectory: true)
        guard let files = try? FileManager.default.contentsOfDirectory(atPath: outfits.path) else { return 0 }
        return files.filter { $0.hasSuffix(".png") }.count
    }

    private static func performReinstallHydrate(ownerId: String, reason: String) async -> Int {
        #if DEBUG
        let before = localAlignedOutfitPNGCount(ownerId: ownerId)
        NSLog(
            "[AlignedOutfitCloudCache] reinstall hydrate start reason=%@ owner=%@ l1PngCount=%ld",
            reason,
            ownerId,
            before
        )
        #endif
        await TryOnCloudSync.restoreLocalAvatarIfNeeded(ownerId: ownerId)
        guard let avatar = await TryOnCloudSync.resolveAvatarForCache(ownerId: ownerId) else {
            #if DEBUG
            NSLog("[AlignedOutfitCloudCache] reinstall hydrate skipped — no avatar version owner=%@", ownerId)
            #endif
            return 0
        }
        let hydrated = await hydrateAllFromL2(ownerId: ownerId, avatarVersion: avatar.version, avatarId: avatar.id)
        #if DEBUG
        let after = localAlignedOutfitPNGCount(ownerId: ownerId)
        NSLog(
            "[AlignedOutfitCloudCache] reinstall hydrate done reason=%@ owner=%@ hydrated=%ld l1PngCount=%ld",
            reason,
            ownerId,
            hydrated,
            after
        )
        #endif
        return hydrated
    }

    /// After reinstall: pull ready outfit PNGs from Storage into L1 before any OpenAI or wear gates.
    @discardableResult
    static func hydrateAllFromL2(
        ownerId: String,
        avatarVersion: Int,
        avatarId: String?,
        maxCount: Int = .max
    ) async -> Int {
        guard OutfitCompositeFunctions.isOwnerSignedIn(ownerId) else { return 0 }
        let library = TryOnLibrary(ownerId: ownerId)
        let root = library.root
        var hydrated = 0
        do {
            let keys = try await OutfitCompositeFunctions.fetchCachedOutfitKeys(ownerId: ownerId)
            let scan = maxCount == .max ? keys : Array(keys.prefix(maxCount))
            for key in scan {
                guard let record = try await OutfitCompositeFunctions.downloadMetadata(ownerId: ownerId, cacheKey: key),
                      record.status == .ready,
                      record.storagePath != nil,
                      AlignedOutfitAvatarMatch.accepts(
                          entryAvatarId: record.avatarId,
                          currentAvatarId: avatarId,
                          root: root
                      ) else { continue }
                let sorted = record.garmentIds.sorted()
                guard sorted.count >= 2 else { continue }
                if await library.findAlignedOutfitCacheRelative(
                    garmentIds: sorted,
                    avatarVersion: avatarVersion,
                    avatarId: avatarId
                ) != nil {
                    continue
                }
                if await hydrateFromRemote(
                    library: library,
                    record: record,
                    garmentIds: sorted,
                    avatarVersion: avatarVersion,
                    avatarId: avatarId
                ) {
                    hydrated += 1
                }
            }
            #if DEBUG
            NSLog("[AlignedOutfitCloudCache] L2→L1 hydrate count=%ld keysScanned=%ld", hydrated, scan.count)
            #endif
        } catch {
            #if DEBUG
            NSLog("[AlignedOutfitCloudCache] L2→L1 hydrate failed %@", error.localizedDescription)
            #endif
        }
        return hydrated
    }

    /// Drops combos that already exist locally or in Firebase; pulls remote PNGs into L1 when missing on disk.
    static func filterCombosNeedingServerRender(
        ownerId: String,
        avatarVersion: Int,
        avatarId: String?,
        combos: [[String]]
    ) async -> [[String]] {
        let library = TryOnLibrary(ownerId: ownerId)
        var missing: [[String]] = []
        for combo in combos {
            let sorted = Array(Set(combo)).sorted()
            guard sorted.count >= 2 else { continue }
            if await localWearableCache(
                library: library,
                garmentIds: sorted,
                avatarVersion: avatarVersion,
                avatarId: avatarId
            ) != nil {
                continue
            }
            if let record = await readyRemoteRecordWithPNG(
                ownerId: ownerId,
                garmentIds: sorted,
                avatarVersion: avatarVersion,
                avatarId: avatarId,
                root: library.root
            ) {
                let hydrated = await hydrateFromRemote(
                    library: library,
                    record: record,
                    garmentIds: sorted,
                    avatarVersion: avatarVersion,
                    avatarId: avatarId
                )
                if hydrated,
                   await localWearableCache(
                       library: library,
                       garmentIds: sorted,
                       avatarVersion: avatarVersion,
                       avatarId: avatarId
                   ) != nil {
                    continue
                }
                #if DEBUG
                NSLog(
                    "[AlignedOutfitCloudCache] L2 record present but L1 missing/failed — will request render ids=%@",
                    sorted.joined(separator: ",")
                )
                #endif
            }
            missing.append(sorted)
        }
        #if DEBUG
        if missing.count < combos.count {
            let missingKeys = Set(missing.map { $0.joined(separator: ",") })
            let satisfied = combos.compactMap { combo -> String? in
                let sorted = Array(Set(combo)).sorted()
                guard sorted.count >= 2 else { return nil }
                let key = sorted.joined(separator: ",")
                return missingKeys.contains(key) ? nil : key
            }
            NSLog(
                "[AlignedOutfitCloudCache] server prefetch skipped %ld combo(s) already in L1/L2: %@",
                combos.count - missing.count,
                satisfied.prefix(4).joined(separator: " | ")
            )
        }
        #endif
        return missing
    }

    /// L2 metadata only counts when Storage PNG is readable — avoids ghost “ready” skips without OpenAI.
    private static func readyRemoteRecordWithPNG(
        ownerId: String,
        garmentIds: [String],
        avatarVersion: Int,
        avatarId: String?,
        root: URL
    ) async -> OutfitCompositeRecord? {
        let target = Set(garmentIds)
        let currentPV = TryOnVersions.alignedOutfitProcessing
        let floor = max(1, currentPV - processingLookback)
        for version in stride(from: avatarVersion, through: max(1, avatarVersion - 8), by: -1) {
            for pv in stride(from: currentPV, through: floor, by: -1) {
                let key = OutfitCompositeRecord.cacheKey(
                    garmentIds: garmentIds,
                    avatarVersion: version,
                    processingVersion: pv
                )
                guard let record = try? await OutfitCompositeFunctions.downloadMetadata(ownerId: ownerId, cacheKey: key),
                      record.status == .ready,
                      Set(record.garmentIds) == target,
                      record.storagePath != nil,
                      AlignedOutfitAvatarMatch.accepts(
                          entryAvatarId: record.avatarId,
                          currentAvatarId: avatarId,
                          root: root
                      ) else { continue }
                if await remotePNGExists(path: record.storagePath) { return record }
            }
        }
        return nil
    }

    private static func remotePNGExists(path: String?) async -> Bool {
        guard let path else { return false }
        do {
            let data = try await OutfitCompositeFunctions.downloadPNG(storagePath: path, maxBytes: 256 * 1024)
            return data.count > 128
        } catch {
            return false
        }
    }

    private static func localWearableCache(
        library: TryOnLibrary,
        garmentIds: [String],
        avatarVersion: Int,
        avatarId: String?
    ) async -> String? {
        await library.findAlignedOutfitCacheRelative(
            garmentIds: garmentIds,
            avatarVersion: avatarVersion,
            avatarId: avatarId
        )
    }

    @discardableResult
    private static func hydrateFromRemote(
        library: TryOnLibrary,
        record: OutfitCompositeRecord,
        garmentIds: [String],
        avatarVersion: Int,
        avatarId: String?
    ) async -> Bool {
        guard let path = record.storagePath else { return false }
        do {
            let data = try await OutfitCompositeFunctions.downloadPNG(storagePath: path)
            guard data.count > 128,
                  let image = UIImage(data: data)?.cgImage,
                  image.width > 8,
                  image.height > 8 else { return false }
            let cacheKey = OutfitCompositeRecord.cacheKey(
                garmentIds: garmentIds,
                avatarVersion: avatarVersion
            )
            _ = try await library.saveAlignedOutfitCache(
                image,
                cacheKey: cacheKey,
                meta: AlignedOutfitCacheMeta(
                    garmentIds: garmentIds,
                    avatarVersion: avatarVersion,
                    processingVersion: TryOnVersions.alignedOutfitProcessing,
                    avatarId: record.avatarId ?? avatarId
                )
            )
            #if DEBUG
            NSLog("[AlignedOutfitCloudCache] hydrated L1 from L2 cacheKey=%@", cacheKey)
            #endif
            return true
        } catch {
            #if DEBUG
            NSLog("[AlignedOutfitCloudCache] hydrate failed %@", error.localizedDescription)
            #endif
            return false
        }
    }
}