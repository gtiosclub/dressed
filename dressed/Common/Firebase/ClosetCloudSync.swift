import FirebaseAuth
import FirebaseStorage
import Foundation
import UIKit

/// Push/pull closet rows + images for signed-in Blaze users (Storage + Firestore).
enum ClosetCloudSync {
    private static var useFirebaseStorageItems: Bool {
        ProcessInfo.processInfo.environment["FIREBASE_BLAZE_PREFETCH"] == "1"
    }

    static func canSync(ownerId: String) -> Bool {
        guard Auth.auth().currentUser?.uid == ownerId else { return false }
        return true
    }

    static func syncSavedItem(_ item: ClothingItem, imageData: Data) async {
        guard canSync(ownerId: item.ownerId) else { return }
        guard let jpeg = jpegData(from: imageData) else { return }
        if useFirebaseStorageItems {
            await syncSavedItemToStorage(item, jpeg: jpeg)
            return
        }
        guard ImgBBAPIKey.isConfigured else {
            #if DEBUG
            NSLog("[ClosetCloudSync] skipped item=%@ — IMGBB_API_KEY not set in Run scheme", item.id)
            #endif
            return
        }
        do {
            let publicImageURL = try await ImgBBClient.uploadJPEG(jpeg)
            var cloudItem = item
            cloudItem.imagePath = publicImageURL
            let sync = FirebaseClothingFunctions()
            try await sync.saveClothingItem(cloudItem)
            #if DEBUG
            NSLog("[ClosetCloudSync] synced item=%@", item.id)
            #endif
        } catch {
            #if DEBUG
            NSLog("[ClosetCloudSync] sync failed item=%@ %@", item.id, error.localizedDescription)
            #endif
        }
    }

    /// Blaze: JPEG at `users/{uid}/items/{id}/original.jpg` for Cloud Functions prefetch.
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

    /// Merges Firestore closet rows + images into local `items.json` (after reinstall or new device).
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
            var imageBytes: [String: Data] = [:]
            for item in cloud {
                if let data = try? await downloadItemImage(for: item) {
                    imageBytes[item.id] = data
                }
            }
            try await MainActor.run {
                try closet.mergeRestoredCloudItems(cloud, imageBytes: imageBytes)
            }
            #if DEBUG
            NSLog("[ClosetCloudSync] cloud restore merged %ld items (%ld images)", cloud.count, imageBytes.count)
            #endif
        } catch {
            #if DEBUG
            NSLog("[ClosetCloudSync] cloud restore failed %@", error.localizedDescription)
            #endif
        }
    }

    private static func downloadItemImage(for item: ClothingItem) async throws -> Data {
        let path = item.imagePath.trimmingCharacters(in: .whitespacesAndNewlines)
        if path.hasPrefix("users/") {
            return try await Storage.storage().reference(withPath: path).data(maxSize: 10 * 1024 * 1024)
        }
        if path.hasPrefix("http://") || path.hasPrefix("https://"), let url = URL(string: path) {
            let (data, response) = try await URLSession.shared.data(from: url)
            guard let http = response as? HTTPURLResponse, http.statusCode < 400, !data.isEmpty else {
                throw NSError(domain: "ClosetCloudSync", code: 1)
            }
            return data
        }
        throw NSError(domain: "ClosetCloudSync", code: 2, userInfo: [NSLocalizedDescriptionKey: "Unsupported imagePath"])
    }

    /// Ensures Firestore rows exist for server prefetch (e.g. after local demo seed).
    static func ensureCloudItemsForPrefetch(items: [ClothingItem], imageData: (ClothingItem) -> Data?) async {
        guard useFirebaseStorageItems else { return }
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
        guard useFirebaseStorageItems else { return }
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