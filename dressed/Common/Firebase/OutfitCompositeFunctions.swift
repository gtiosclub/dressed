import FirebaseAuth
import FirebaseFirestore
import FirebaseStorage
import Foundation

enum OutfitCompositeFunctions {
    static func isOwnerSignedIn(_ ownerId: String) -> Bool {
        Auth.auth().currentUser?.uid == ownerId
    }

    /// Writes the PNG before its metadata, so a ready record always has an image behind it.
    /// Returns whether the PNG and record were both saved; the key index is best effort.
    @discardableResult
    static func upload(record: OutfitCompositeRecord, pngData: Data) async -> Bool {
        let uid = Auth.auth().currentUser?.uid
        guard uid == record.ownerId, !pngData.isEmpty, !record.cacheKey.isEmpty else { return false }
        let db = Firestore.firestore()
        let metadata: [String: Any] = [
            "id": record.cacheKey,
            "cacheKey": record.cacheKey,
            "ownerId": record.ownerId,
            "garmentIds": record.garmentIds,
            "avatarId": record.avatarId as Any,
            "avatarVersion": record.avatarVersion,
            "processingVersion": record.processingVersion,
            "storagePath": record.storagePath as Any,
            "status": record.status.rawValue,
            "updatedAt": FieldValue.serverTimestamp()
        ]
        do {
            if let path = record.storagePath {
                let ref = Storage.storage().reference(withPath: path)
                let objectMetadata = StorageMetadata()
                objectMetadata.contentType = "image/png"
                _ = try await ref.putDataAsync(pngData, metadata: objectMetadata)
            }
            let doc = db.collection("users").document(record.ownerId)
                .collection("outfitComposites").document(record.cacheKey)
            let existing = try await doc.getDocument(source: .server)
            if existing.exists {
                var patch = metadata
                patch.removeValue(forKey: "id")
                try await doc.updateData(patch)
            } else {
                var create = metadata
                create["createdAt"] = FieldValue.serverTimestamp()
                try await doc.setData(create)
            }
        } catch {
            // Local cache remains authoritative; the sign-in backup retries anything missing.
            return false
        }
        do {
            let indexRef = db.collection("users").document(record.ownerId)
                .collection("outfitCacheIndex").document(OutfitCacheIndexRecord.documentId)
            try await indexRef.setData([
                "id": OutfitCacheIndexRecord.documentId,
                "schemaVersion": 1,
                "ownerId": record.ownerId,
                "cachedKeys": FieldValue.arrayUnion([record.cacheKey]),
                "updatedAt": FieldValue.serverTimestamp()
            ], merge: true)
        } catch {
            // The index is capped by the rules; restores list the collection itself.
        }
        return true
    }

    /// Deletes every outfit render this owner has in Firebase: Storage PNGs, their records and the key index.
    /// PNGs left without a record are removed too when Storage allows listing the folder.
    /// Returns how many records were removed.
    static func deleteAll(ownerId: String) async throws -> Int {
        guard isOwnerSignedIn(ownerId) else {
            throw NSError(domain: "OutfitComposite", code: 401, userInfo: [
                NSLocalizedDescriptionKey: "Sign in again to clear the cloud cache."
            ])
        }
        let db = Firestore.firestore()
        let user = db.collection("users").document(ownerId)
        let storage = Storage.storage()
        let records = try await user.collection("outfitComposites").getDocuments(source: .server)
        for document in records.documents {
            let path = (document.data()["storagePath"] as? String)
                ?? OutfitCompositeRecord.storagePath(ownerId: ownerId, cacheKey: document.documentID)
            if !path.hasPrefix("http") {
                try await deleteIgnoringMissing(storage.reference(withPath: path))
            }
            try await document.reference.delete()
        }
        if let orphans = try? await storage.reference(withPath: "users/\(ownerId)/outfits").listAll() {
            for item in orphans.items {
                try await deleteIgnoringMissing(item)
            }
        }
        try await user.collection("outfitCacheIndex").document(OutfitCacheIndexRecord.documentId).delete()
        return records.documents.count
    }

    /// Removes one outfit render from Storage, its Firestore record and the key index.
    /// Missing objects are ignored so a phone-only entry still clears cleanly.
    static func deleteOne(ownerId: String, cacheKey: String) async throws {
        let trimmed = cacheKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isOwnerSignedIn(ownerId), !trimmed.isEmpty else {
            throw NSError(domain: "OutfitComposite", code: 401, userInfo: [
                NSLocalizedDescriptionKey: "Sign in again to clear this cloud cache entry."
            ])
        }
        let db = Firestore.firestore()
        let storage = Storage.storage()
        let doc = db.collection("users").document(ownerId)
            .collection("outfitComposites").document(trimmed)
        let snapshot = try? await doc.getDocument(source: .server)
        let path = (snapshot?.data()?["storagePath"] as? String)
            ?? OutfitCompositeRecord.storagePath(ownerId: ownerId, cacheKey: trimmed)
        if !path.hasPrefix("http") {
            try await deleteIgnoringMissing(storage.reference(withPath: path))
        }
        if snapshot?.exists == true {
            try await doc.delete()
        }
        let indexRef = db.collection("users").document(ownerId)
            .collection("outfitCacheIndex").document(OutfitCacheIndexRecord.documentId)
        try? await indexRef.setData([
            "cachedKeys": FieldValue.arrayRemove([trimmed]),
            "updatedAt": FieldValue.serverTimestamp()
        ], merge: true)
    }

    private static func deleteIgnoringMissing(_ reference: StorageReference) async throws {
        do {
            try await reference.delete()
        } catch let error as NSError where error.domain == StorageErrorDomain
            && error.code == StorageErrorCode.objectNotFound.rawValue {
            return
        }
    }

    /// Every outfit render record this owner has in Firestore, read in one query.
    /// Rows that are missing required fields are skipped rather than failing the whole list.
    static func fetchAllRecords(ownerId: String) async throws -> [OutfitCompositeRecord] {
        let snapshot = try await Firestore.firestore()
            .collection("users").document(ownerId)
            .collection("outfitComposites")
            .getDocuments(source: .server)
        return snapshot.documents.compactMap { document in
            let data = document.data()
            guard let garmentIds = data["garmentIds"] as? [String],
                  let avatarVersion = data["avatarVersion"] as? Int,
                  let processingVersion = data["processingVersion"] as? Int,
                  let rawStatus = data["status"] as? String,
                  let status = TryOnJobStatus(rawValue: rawStatus) else { return nil }
            return OutfitCompositeRecord(
                id: document.documentID,
                cacheKey: document.documentID,
                ownerId: ownerId,
                garmentIds: garmentIds,
                avatarId: data["avatarId"] as? String,
                avatarVersion: avatarVersion,
                processingVersion: processingVersion,
                storagePath: data["storagePath"] as? String,
                status: status,
                createdAt: (data["createdAt"] as? Timestamp)?.dateValue() ?? Date(),
                updatedAt: (data["updatedAt"] as? Timestamp)?.dateValue() ?? Date()
            )
        }
    }

    static func downloadMetadata(ownerId: String, cacheKey: String) async throws -> OutfitCompositeRecord? {
        let snapshot = try await Firestore.firestore()
            .collection("users").document(ownerId)
            .collection("outfitComposites").document(cacheKey)
            .getDocument(source: .server)
        guard snapshot.exists, let data = snapshot.data() else { return nil }
        let decoder = Firestore.Decoder()
        return try decoder.decode(OutfitCompositeRecord.self, from: data)
    }

    static func downloadPNG(storagePath: String, maxBytes: Int64 = 12 * 1024 * 1024) async throws -> Data {
        let trimmed = storagePath.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("http://") || trimmed.hasPrefix("https://") {
            guard let url = URL(string: trimmed) else { throw NSError(domain: "OutfitComposite", code: 0) }
            let (data, response) = try await URLSession.shared.data(from: url)
            guard let http = response as? HTTPURLResponse, http.statusCode < 400, !data.isEmpty else {
                throw NSError(domain: "OutfitComposite", code: httpStatus(from: response))
            }
            guard Int64(data.count) <= maxBytes else {
                throw NSError(domain: "OutfitComposite", code: -2, userInfo: [NSLocalizedDescriptionKey: "Image too large"])
            }
            return data
        }
        return try await Storage.storage().reference(withPath: trimmed).data(maxSize: maxBytes)
    }

    /// Size of a stored PNG without downloading it; nil when missing or unreadable.
    static func storedPNGSize(storagePath: String) async -> Int64? {
        let trimmed = storagePath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.hasPrefix("http://") || trimmed.hasPrefix("https://") {
            guard let url = URL(string: trimmed) else { return nil }
            var request = URLRequest(url: url)
            request.httpMethod = "HEAD"
            guard let (_, response) = try? await URLSession.shared.data(for: request),
                  let http = response as? HTTPURLResponse, http.statusCode < 400 else { return nil }
            return http.expectedContentLength
        }
        do {
            return try await Storage.storage().reference(withPath: trimmed).getMetadata().size
        } catch {
            DebugLog.log("[OutfitComposite] stored PNG lookup failed path=\(trimmed) reason=\(error.localizedDescription)")
            return nil
        }
    }

    private static func httpStatus(from response: URLResponse) -> Int {
        (response as? HTTPURLResponse)?.statusCode ?? 0
    }
}