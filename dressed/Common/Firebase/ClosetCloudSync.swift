import FirebaseAuth
import FirebaseStorage
import Foundation
import UIKit

/// Pushes local closet saves to Firestore + Storage, then triggers Supabase parallel prefetch.
enum ClosetCloudSync {
    static func canSync(ownerId: String) -> Bool {
        guard Auth.auth().currentUser?.uid == ownerId else { return false }
        return true
    }

    static func syncSavedItem(_ item: ClothingItem, imageData: Data) async {
        guard canSync(ownerId: item.ownerId) else { return }
        guard let jpeg = jpegData(from: imageData) else { return }
        let storagePath = "users/\(item.ownerId)/items/\(item.id)/original.jpg"
        do {
            let ref = Storage.storage().reference(withPath: storagePath)
            let metadata = StorageMetadata()
            metadata.contentType = "image/jpeg"
            _ = try await ref.putDataAsync(jpeg, metadata: metadata)
            var cloudItem = item
            cloudItem.imagePath = storagePath
            let sync = FirebaseClothingFunctions()
            try await sync.saveClothingItem(cloudItem)
            if OutfitPrefetchSupabase.isConfigured {
                await OutfitPrefetchSupabase.triggerPrefetch(ownerId: item.ownerId, itemId: item.id)
            }
        } catch {
            #if DEBUG
            NSLog("[ClosetCloudSync] sync failed item=%@ %@", item.id, error.localizedDescription)
            #endif
        }
    }

    private static func jpegData(from data: Data) -> Data? {
        if data.starts(with: [0xFF, 0xD8]) { return data }
        guard let image = UIImage(data: data),
              let jpeg = image.jpegData(compressionQuality: 0.88) else { return nil }
        return jpeg
    }
}

private struct FirebaseClothingFunctions: ClothingFunctions {}