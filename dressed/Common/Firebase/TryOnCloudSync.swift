import FirebaseAuth
import FirebaseFirestore
import FirebaseStorage
import Foundation
import UIKit

/// Canonical avatar metadata + PNG for server prefetch and cross-device restore.
enum TryOnCloudSync {
    private static let profileDoc = "profile"
    private static let canonicalStoragePath = "tryOn/canonical.png"
    private static let avatarJSONStoragePath = "tryOn/avatar.json"

    /// Blaze server prefetch reads `users/{uid}/tryOn/canonical.png` from Storage (scheme env `FIREBASE_BLAZE_PREFETCH=1`).
    private static var useFirebaseStorageAvatar: Bool {
        if ProcessInfo.processInfo.environment["FIREBASE_BLAZE_PREFETCH"] == "1" { return true }
        return !ImgBBAPIKey.isConfigured
    }

    static func hasCloudAvatar(ownerId: String) async -> Bool {
        guard Auth.auth().currentUser?.uid == ownerId else { return false }
        do {
            let doc = try await Firestore.firestore()
                .collection("users").document(ownerId)
                .collection("tryOn").document(profileDoc)
                .getDocument()
            return doc.exists && doc.data()?["canonicalStoragePath"] != nil
        } catch {
            return false
        }
    }

    /// When this device has no local avatar, pulls Firestore metadata + Storage bundle into `TryOnLibrary`.
    @discardableResult
    static func restoreLocalAvatarIfNeeded(ownerId: String) async -> Bool {
        guard Auth.auth().currentUser?.uid == ownerId else { return false }
        let library = TryOnLibrary(ownerId: ownerId)
        let snapshot = await library.snapshot()
        guard snapshot.avatar == nil else { return false }
        do {
            let doc = try await Firestore.firestore()
                .collection("users").document(ownerId)
                .collection("tryOn").document(profileDoc)
                .getDocument()
            guard doc.exists, let data = doc.data() else { return false }
            let canonicalField = data["canonicalStoragePath"] as? String ?? ""
            let (png, json): (Data, Data)
            if canonicalField.hasPrefix("https://") || canonicalField.hasPrefix("http://") {
                guard let url = URL(string: canonicalField) else { return false }
                let (pngBytes, pngResp) = try await URLSession.shared.data(from: url)
                guard let http = pngResp as? HTTPURLResponse, http.statusCode < 400 else { return false }
                png = pngBytes
                if let embedded = data["avatarJSON"] as? String, let jsonBytes = embedded.data(using: .utf8) {
                    json = jsonBytes
                } else {
                    return false
                }
            } else {
                let storage = Storage.storage()
                let pngRef = storage.reference(withPath: "users/\(ownerId)/\(canonicalStoragePath)")
                let jsonRef = storage.reference(withPath: "users/\(ownerId)/\(avatarJSONStoragePath)")
                let maxBytes = 12 * 1024 * 1024
                async let pngData = pngRef.data(maxSize: Int64(maxBytes))
                async let jsonData = jsonRef.data(maxSize: Int64(maxBytes))
                (png, json) = try await (pngData, jsonData)
            }
            let avatar = try TryOnCoding.decoder.decode(TryOnAvatar.self, from: json)
            try await library.restoreAvatarFromCloud(avatar, canonicalPNG: png)
            #if DEBUG
            NSLog("[TryOnCloudSync] restored avatar v%i for %@", avatar.version, ownerId)
            #endif
            return true
        } catch {
            #if DEBUG
            NSLog("[TryOnCloudSync] restore failed %@", error.localizedDescription)
            #endif
            return false
        }
    }

    /// Avatar version for outfit cache keys (local library, restore from cloud, or Firestore profile).
    static func resolveAvatarVersionForCache(ownerId: String) async -> Int? {
        await resolveAvatarForCache(ownerId: ownerId)?.version
    }

    /// Avatar identity that outfit cache entries are keyed against (local avatar first, then the cloud profile).
    static func resolveAvatarForCache(ownerId: String) async -> (id: String?, version: Int)? {
        guard Auth.auth().currentUser?.uid == ownerId else { return nil }
        await restoreLocalAvatarIfNeeded(ownerId: ownerId)
        let library = TryOnLibrary(ownerId: ownerId)
        let snapshot = await library.snapshot()
        if let avatar = snapshot.avatar { return (avatar.id, avatar.version) }
        do {
            let doc = try await Firestore.firestore()
                .collection("users").document(ownerId)
                .collection("tryOn").document(profileDoc)
                .getDocument(source: .server)
            guard let version = doc.data()?["avatarVersion"] as? Int else { return nil }
            return (doc.data()?["avatarId"] as? String, version)
        } catch {
            return nil
        }
    }

    /// Uploads the current on-disk avatar after onboarding or avatar refresh.
    static func syncCurrentLocalAvatar(ownerId: String) async {
        guard Auth.auth().currentUser?.uid == ownerId else { return }
        let library = TryOnLibrary(ownerId: ownerId)
        let snapshot = await library.snapshot()
        guard let avatar = snapshot.avatar else { return }
        let file = snapshot.root.appendingPathComponent(avatar.canonicalImagePath)
        await syncAvatar(ownerId: ownerId, avatar: avatar, canonicalFileURL: file, libraryRoot: snapshot.root)
    }

    static func syncAvatar(ownerId: String, avatar: TryOnAvatar, canonicalFileURL: URL) async {
        let library = TryOnLibrary(ownerId: ownerId)
        let root = await library.root
        await syncAvatar(ownerId: ownerId, avatar: avatar, canonicalFileURL: canonicalFileURL, libraryRoot: root)
    }

    private static func syncAvatar(
        ownerId: String,
        avatar: TryOnAvatar,
        canonicalFileURL: URL,
        libraryRoot: URL
    ) async {
        guard Auth.auth().currentUser?.uid == ownerId else { return }
        guard let png = try? Data(contentsOf: canonicalFileURL), !png.isEmpty else { return }
        let jsonRelative = "avatars/\(avatar.id)/avatar.json"
        let jsonURL = libraryRoot.appendingPathComponent(jsonRelative)
        guard let json = try? Data(contentsOf: jsonURL), !json.isEmpty else { return }
        let storagePath = "users/\(ownerId)/\(canonicalStoragePath)"
        let jsonStoragePath = "users/\(ownerId)/\(avatarJSONStoragePath)"
        do {
            let db = Firestore.firestore()
            if ImgBBAPIKey.isConfigured, !useFirebaseStorageAvatar {
                let publicURL = try await ImgBBClient.uploadPNG(png)
                let jsonText = String(data: json, encoding: .utf8) ?? ""
                try await db.collection("users").document(ownerId).collection("tryOn").document(profileDoc).setData([
                    "avatarId": avatar.id,
                    "avatarVersion": avatar.version,
                    "canonicalStoragePath": publicURL,
                    "avatarJSON": jsonText,
                    "updatedAt": FieldValue.serverTimestamp()
                ], merge: true)
                #if DEBUG
                NSLog("[TryOnCloudSync] avatar synced to ImgBB v%i", avatar.version)
                #endif
            } else {
                let bucket = Storage.storage()
                let pngRef = bucket.reference(withPath: storagePath)
                let pngMeta = StorageMetadata()
                pngMeta.contentType = "image/png"
                _ = try await pngRef.putDataAsync(png, metadata: pngMeta)
                let jsonRef = bucket.reference(withPath: jsonStoragePath)
                let jsonMeta = StorageMetadata()
                jsonMeta.contentType = "application/json"
                _ = try await jsonRef.putDataAsync(json, metadata: jsonMeta)
                try await db.collection("users").document(ownerId).collection("tryOn").document(profileDoc).setData([
                    "avatarId": avatar.id,
                    "avatarVersion": avatar.version,
                    "canonicalStoragePath": storagePath,
                    "avatarJSONStoragePath": jsonStoragePath,
                    "updatedAt": FieldValue.serverTimestamp()
                ], merge: true)
            }
        } catch {
            #if DEBUG
            NSLog("[TryOnCloudSync] avatar sync failed %@", error.localizedDescription)
            #endif
        }
    }
}