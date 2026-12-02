import FirebaseAuth
import FirebaseStorage
import Foundation
import UIKit

/// Push/pull closet rows + private images for signed-in users (owner-only Storage + Firestore).
enum ClosetCloudSync {
    private static var uploadReferenceCutouts: Bool {
        ProcessInfo.processInfo.environment["FIREBASE_BLAZE_PREFETCH"] == "1"
    }

    static func canSync(ownerId: String) -> Bool {
        Auth.auth().currentUser?.uid == ownerId
    }

    static func syncSavedItem(_ item: ClothingItem, imageData: Data) async {
        guard canSync(ownerId: item.ownerId) else { return }
        guard let jpeg = jpegData(from: imageData) else { return }
        await syncSavedItemToStorage(item, jpeg: jpeg)
    }

    /// Uploads JPEG at `users/{uid}/items/{id}/original.jpg` and saves the Firestore item row.
    static func syncSavedItemToStorage(_ item: ClothingItem, jpeg: Data) async {
        guard canSync(ownerId: item.ownerId), !jpeg.isEmpty else { return }
        let storagePath = "users/\(item.ownerId)/items/\(item.id)/original.jpg"
        do {
            let ref = Storage.storage().reference(withPath: storagePath)
            let metadata = StorageMetadata()
            metadata.contentType = "image/jpeg"
            _ = try await ref.putDataAsync(jpeg, metadata: metadata)
            await uploadReferenceCutoutIfNeeded(item: item, sourceJPEG: jpeg)
            var cloudItem = item
            cloudItem.imagePath = storagePath
            let sync = FirebaseClothingFunctions()
            try await sync.saveClothingItem(cloudItem)
            #if DEBUG
            NSLog("[ClosetCloudSync] synced item=%@ to Storage", item.id)
            #endif
        } catch {
            #if DEBUG
            NSLog("[ClosetCloudSync] Storage sync failed item=%@ %@", item.id, error.localizedDescription)
            #endif
        }
    }

    static func updateItemDetails(ownerId: String, itemId: String, name: String, category: ClothingCategory) async {
        guard canSync(ownerId: ownerId) else { return }
        do {
            try await FirebaseClothingFunctions().updateClothingDetails(
                ownerId: ownerId,
                itemId: itemId,
                name: name,
                category: category
            )
        } catch {
            #if DEBUG
            NSLog("[ClosetCloudSync] update failed item=%@ %@", itemId, error.localizedDescription)
            #endif
        }
    }

    static func deleteItem(ownerId: String, itemId: String) async {
        guard canSync(ownerId: ownerId) else { return }
        do {
            try await FirebaseClothingFunctions().deleteClothingItem(ownerId: ownerId, itemId: itemId)
        } catch {
            #if DEBUG
            NSLog("[ClosetCloudSync] delete doc failed item=%@ %@", itemId, error.localizedDescription)
            #endif
        }
        let storage = Storage.storage()
        for suffix in ["original.jpg", "reference-cutout.png"] {
            let path = "users/\(ownerId)/items/\(itemId)/\(suffix)"
            do {
                try await storage.reference(withPath: path).delete()
            } catch let error as NSError where error.domain == StorageErrorDomain
                && error.code == StorageErrorCode.objectNotFound.rawValue {
                continue
            } catch {
                #if DEBUG
                NSLog("[ClosetCloudSync] delete media failed path=%@ %@", path, error.localizedDescription)
                #endif
            }
        }
    }

    /// Merges Firestore closet rows + missing images into local `items.json` (after reinstall or new device).
    static func restoreClosetFromCloudIfNeeded(closet: PrototypeClosetStore, ownerId: String) async {
        guard canSync(ownerId: ownerId) else { return }
        do {
            let cloud = try await FirebaseClothingFunctions().fetchClothingItems(ownerId: ownerId)
            guard !cloud.isEmpty else {
                #if DEBUG
                NSLog("[ClosetCloudSync] cloud restore — no Firestore items")
                #endif
                return
            }
            let localImageIds = await MainActor.run { closet.itemIdsWithLocalImages() }
            let missingImages = cloud.filter { !localImageIds.contains($0.id) }
            var imageBytes: [String: Data] = [:]
            if !missingImages.isEmpty {
                await withTaskGroup(of: (String, Data?).self) { group in
                    var queue = missingImages.makeIterator()
                    func enqueueNext() {
                        guard let item = queue.next() else { return }
                        group.addTask { (item.id, try? await downloadItemImage(for: item)) }
                    }
                    for _ in 0..<4 { enqueueNext() }
                    for await (id, data) in group {
                        if let data, !data.isEmpty { imageBytes[id] = data }
                        enqueueNext()
                    }
                }
            }
            try await MainActor.run {
                try closet.mergeRestoredCloudItems(cloud, imageBytes: imageBytes)
            }
            #if DEBUG
            NSLog("[ClosetCloudSync] cloud restore merged %ld items (%ld downloaded)", cloud.count, imageBytes.count)
            #endif
        } catch {
            #if DEBUG
            NSLog("[ClosetCloudSync] cloud restore failed %@", error.localizedDescription)
            #endif
        }
    }

    private static func downloadItemImage(for item: ClothingItem) async throws -> Data {
        let path = item.imagePath.trimmingCharacters(in: .whitespacesAndNewlines)
        if path.hasPrefix("users/\(item.ownerId)/") {
            return try await Storage.storage().reference(withPath: path).data(maxSize: 10 * 1024 * 1024)
        }
        throw NSError(domain: "ClosetCloudSync", code: 2, userInfo: [NSLocalizedDescriptionKey: "Unsupported imagePath"])
    }

    /// Ensures Firestore rows exist for server prefetch (e.g. after local demo seed).
    static func ensureCloudItemsForPrefetch(items: [ClothingItem], imageData: (ClothingItem) -> Data?) async {
        guard uploadReferenceCutouts else { return }
        for item in items {
            guard let data = imageData(item), let jpeg = jpegData(from: data) else { continue }
            await syncSavedItemToStorage(item, jpeg: jpeg)
        }
    }

    private static func jpegData(from data: Data) -> Data? {
        if data.starts(with: [0xFF, 0xD8]) { return data }
        guard let image = UIImage(data: data),
              let jpeg = image.jpegData(compressionQuality: 0.88) else { return nil }
        return jpeg
    }

    /// Person cutout for server OpenAI refs (`reference-cutout.png` beside `original.jpg`).
    private static func uploadReferenceCutoutIfNeeded(item: ClothingItem, sourceJPEG: Data) async {
        guard uploadReferenceCutouts else { return }
        guard let ui = UIImage(data: sourceJPEG), let cg = ui.cgImage,
              let isolated = TryOnVision.isolatedSubject(cg),
              let png = TryOnBitmap.pngData(from: isolated) else { return }
        let path = "users/\(item.ownerId)/items/\(item.id)/reference-cutout.png"
        do {
            let ref = Storage.storage().reference(withPath: path)
            let metadata = StorageMetadata()
            metadata.contentType = "image/png"
            _ = try await ref.putDataAsync(png, metadata: metadata)
            #if DEBUG
            NSLog("[ClosetCloudSync] reference cutout %@", path)
            #endif
        } catch {
            #if DEBUG
            NSLog("[ClosetCloudSync] cutout upload failed item=%@ %@", item.id, error.localizedDescription)
            #endif
        }
    }
}

private struct FirebaseClothingFunctions: ClothingFunctions {}