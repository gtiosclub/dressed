import FirebaseAuth
import Foundation
import UIKit

/// Pushes local closet saves to Firestore (image on ImgBB) and triggers Supabase parallel prefetch.
enum ClosetCloudSync {
    static func canSync(ownerId: String) -> Bool {
        guard Auth.auth().currentUser?.uid == ownerId else { return false }
        return true
    }

    static func syncSavedItem(_ item: ClothingItem, imageData: Data) async {
        guard canSync(ownerId: item.ownerId) else { return }
        guard let jpeg = jpegData(from: imageData) else { return }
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
            if OutfitPrefetchSupabase.isConfigured {
                OutfitPrefetchSupabase.schedulePrefetch(ownerId: item.ownerId, itemId: item.id)
            } else {
                #if DEBUG
                NSLog("[ClosetCloudSync] prefetch skipped — OUTFIT_PREFETCH_URL not in Run scheme")
                #endif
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