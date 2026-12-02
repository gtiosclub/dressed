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

    /// Removes one outfit render from the phone (L1) and Firebase (L2).
    /// The phone entry is removed even if Firebase fails; the error says what is left.
    static func clearOne(ownerId: String, cacheKey: String) async throws {
        let key = ownerId.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmed = cacheKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty, !trimmed.isEmpty else { return }
        if let inFlight = hydrateInFlight[key] { _ = await inFlight.value }
        let library = TryOnLibrary(ownerId: key)
        let meta = await library.alignedOutfitCacheMeta(cacheKey: trimmed)
        await library.deleteAlignedOutfitCache(cacheKey: trimmed)
        AlignedOutfitCacheRequest.postReady(ownerId: key, garmentIds: meta?.normalizedGarmentIds ?? [])
        DebugLog.log("[AlignedOutfitCloudCache] deleted L1 cacheKey=\(trimmed)")
        do {
            try await OutfitCompositeFunctions.deleteOne(ownerId: key, cacheKey: trimmed)
            DebugLog.log("[AlignedOutfitCloudCache] deleted L2 cacheKey=\(trimmed)")
        } catch {
            throw NSError(domain: "AlignedOutfitCloudCache", code: 2, userInfo: [
                NSLocalizedDescriptionKey: "Removed this outfit image from this phone, but Firebase "
                    + "could not be cleared: \(error.localizedDescription)"
            ])
        }
    }

    /// Clears this owner's outfit renders on the phone (L1), then in Firebase (L2).
    /// The phone is cleared even if Firebase fails; the error says what is left.
    static func clearAll(ownerId: String) async throws -> (local: Int, remote: Int) {
        let key = ownerId.trimmingCharacters(in: .whitespacesAndNewlines)
        if let inFlight = hydrateInFlight[key] { _ = await inFlight.value }
        let local = await TryOnLibrary(ownerId: key).deleteAllAlignedOutfitCaches()
        // The avatar shows the bare figure until a render is requested again.
        AlignedOutfitCacheRequest.postReady(ownerId: key, garmentIds: [])
        do {
            let remote = try await OutfitCompositeFunctions.deleteAll(ownerId: key)
            return (local, remote)
        } catch {
            throw NSError(domain: "AlignedOutfitCloudCache", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "Removed \(local) outfit image(s) from this phone, but the Firebase cache "
                    + "could not be cleared: \(error.localizedDescription)"
            ])
        }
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
        let remote: [OutfitCompositeRecord]
        do {
            remote = try await OutfitCompositeFunctions.fetchAllRecords(ownerId: ownerId)
        } catch {
            #if DEBUG
            NSLog("[AlignedOutfitCloudCache] L2 list failed %@", error.localizedDescription)
            #endif
            return 0
        }
        var hydrated = 0
        if let avatar = await TryOnCloudSync.resolveAvatarForCache(ownerId: ownerId) {
            hydrated = await hydrate(
                records: remote,
                ownerId: ownerId,
                avatarVersion: avatar.version,
                avatarId: avatar.id
            )
        } else {
            #if DEBUG
            NSLog("[AlignedOutfitCloudCache] reinstall hydrate skipped — no avatar version owner=%@", ownerId)
            #endif
        }
        let uploaded = await backupL1ToL2(ownerId: ownerId, remote: remote)
        #if DEBUG
        let after = localAlignedOutfitPNGCount(ownerId: ownerId)
        NSLog(
            "[AlignedOutfitCloudCache] sync done reason=%@ owner=%@ hydrated=%ld uploaded=%ld l1PngCount=%ld",
            reason,
            ownerId,
            hydrated,
            uploaded,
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
        do {
            let records = try await OutfitCompositeFunctions.fetchAllRecords(ownerId: ownerId)
            return await hydrate(
                records: records,
                ownerId: ownerId,
                avatarVersion: avatarVersion,
                avatarId: avatarId,
                maxCount: maxCount
            )
        } catch {
            #if DEBUG
            NSLog("[AlignedOutfitCloudCache] L2→L1 hydrate failed %@", error.localizedDescription)
            #endif
            return 0
        }
    }

    /// Downloads every ready render for this avatar that L1 lacks, a few at a time.
    private static func hydrate(
        records: [OutfitCompositeRecord],
        ownerId: String,
        avatarVersion: Int,
        avatarId: String?,
        maxCount: Int = .max
    ) async -> Int {
        let library = TryOnLibrary(ownerId: ownerId)
        let root = library.root
        var wanted: [(record: OutfitCompositeRecord, garmentIds: [String])] = []
        var seen = Set<String>()
        for record in records where wanted.count < maxCount {
            guard record.status == .ready,
                  record.storagePath != nil,
                  AlignedOutfitAvatarMatch.accepts(
                      entryAvatarId: record.avatarId,
                      currentAvatarId: avatarId,
                      root: root
                  ) else { continue }
            let sorted = Array(Set(record.garmentIds)).sorted()
            guard sorted.count >= 2, seen.insert(sorted.joined(separator: ",")).inserted else { continue }
            if await library.findAlignedOutfitCacheRelative(
                garmentIds: sorted,
                avatarVersion: avatarVersion,
                avatarId: avatarId
            ) != nil {
                continue
            }
            wanted.append((record, sorted))
        }
        var hydrated = 0
        await withTaskGroup(of: Bool.self) { group in
            var queue = wanted.makeIterator()
            func addNext() {
                guard let next = queue.next() else { return }
                group.addTask {
                    await hydrateFromRemote(
                        library: library,
                        record: next.record,
                        garmentIds: next.garmentIds,
                        avatarVersion: avatarVersion,
                        avatarId: avatarId
                    )
                }
            }
            for _ in 0..<syncParallelLimit { addNext() }
            for await succeeded in group {
                if succeeded { hydrated += 1 }
                addNext()
            }
        }
        #if DEBUG
        NSLog(
            "[AlignedOutfitCloudCache] L2→L1 hydrate count=%ld wanted=%ld remote=%ld",
            hydrated,
            wanted.count,
            records.count
        )
        #endif
        return hydrated
    }

    private static let syncParallelLimit = 4

    /// Uploads every L1 render that Firebase does not already hold, so a new phone can restore it.
    /// A remote copy counts when it is ready and drawn on the same avatar (untagged entries match any).
    @discardableResult
    static func backupL1ToL2(ownerId: String, remote: [OutfitCompositeRecord]) async -> Int {
        guard OutfitCompositeFunctions.isOwnerSignedIn(ownerId) else { return 0 }
        let library = TryOnLibrary(ownerId: ownerId)
        let root = library.root
        var remoteAvatars: [String: [String?]] = [:]
        for record in remote where record.status == .ready && record.storagePath != nil {
            remoteAvatars[Array(Set(record.garmentIds)).sorted().joined(separator: ","), default: []]
                .append(record.avatarId)
        }
        var pending: [(record: OutfitCompositeRecord, file: URL)] = []
        for entry in await library.listAlignedOutfitCaches() {
            let metaURL = root.appendingPathComponent(AlignedOutfitCacheMeta.relativePath(cacheKey: entry.cacheKey))
            guard let data = try? Data(contentsOf: metaURL),
                  let meta = try? TryOnCoding.decoder.decode(AlignedOutfitCacheMeta.self, from: data) else { continue }
            let garmentIds = meta.normalizedGarmentIds
            guard (1...20).contains(garmentIds.count) else { continue }
            let backedUp = remoteAvatars[garmentIds.joined(separator: ",")]?.contains { remoteAvatar in
                remoteAvatar == nil || meta.avatarId == nil || remoteAvatar == meta.avatarId
            } ?? false
            guard !backedUp else { continue }
            let record = OutfitCompositeRecord(
                id: entry.cacheKey,
                cacheKey: entry.cacheKey,
                ownerId: ownerId,
                garmentIds: garmentIds,
                avatarId: meta.avatarId,
                avatarVersion: meta.avatarVersion,
                processingVersion: meta.processingVersion,
                storagePath: OutfitCompositeRecord.storagePath(ownerId: ownerId, cacheKey: entry.cacheKey),
                status: .ready,
                createdAt: entry.modifiedAt,
                updatedAt: Date()
            )
            pending.append((record, root.appendingPathComponent(entry.relativePath)))
        }
        var uploaded = 0
        await withTaskGroup(of: Bool.self) { group in
            var queue = pending.makeIterator()
            func addNext() {
                guard let next = queue.next() else { return }
                group.addTask {
                    guard let png = try? Data(contentsOf: next.file) else { return false }
                    return await OutfitCompositeFunctions.upload(record: next.record, pngData: png)
                }
            }
            for _ in 0..<syncParallelLimit { addNext() }
            for await succeeded in group {
                if succeeded { uploaded += 1 }
                addNext()
            }
        }
        #if DEBUG
        NSLog("[AlignedOutfitCloudCache] L1→L2 backup uploaded=%ld of %ld missing", uploaded, pending.count)
        #endif
        return uploaded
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

    /// Metadata only: Storage `data(maxSize:)` fails outright when the file is larger than the cap.
    private static func remotePNGExists(path: String?) async -> Bool {
        guard let path, let size = await OutfitCompositeFunctions.storedPNGSize(storagePath: path) else { return false }
        return size > 128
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