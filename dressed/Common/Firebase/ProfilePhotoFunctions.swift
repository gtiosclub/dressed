import FirebaseAuth
import FirebaseStorage
import UIKit

enum ProfilePhotoError: LocalizedError {
    case uploadFailed

    var errorDescription: String? {
        "Your profile photo couldn’t upload. Please try again."
    }
}

@MainActor
protocol ProfilePhotoFunctions {
    func upload(_ jpeg: Data, ownerId: String, photoId: String) async throws -> String
    func delete(path: String) async throws
    func load(path: String) async throws -> UIImage?
}

@MainActor
struct FirebaseProfilePhotoFunctions: ProfilePhotoFunctions {
    static let maxBytes = 2 * 1024 * 1024

    static func isValidPath(_ path: String, ownerId: String? = nil) -> Bool {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0] == "profilePhotos",
              isValidFirestoreDocumentId(String(parts[1])),
              parts[2].hasSuffix(".jpg"),
              UUID(uuidString: String(parts[2].dropLast(4))) != nil else { return false }
        guard let ownerId else { return true }
        return parts[1] == ownerId
    }

    func upload(_ jpeg: Data, ownerId: String, photoId: String) async throws -> String {
        let path = "profilePhotos/\(ownerId)/\(photoId).jpg"
        guard Auth.auth().currentUser?.uid == ownerId,
              Self.isValidPath(path, ownerId: ownerId),
              !jpeg.isEmpty, jpeg.count <= Self.maxBytes else { throw PrototypeImportError.invalidImage }
        let metadata = StorageMetadata()
        metadata.contentType = "image/jpeg"
        do {
            _ = try await Storage.storage().reference(withPath: path).putDataAsync(jpeg, metadata: metadata)
            return path
        } catch {
            throw ProfilePhotoError.uploadFailed
        }
    }

    func delete(path: String) async throws {
        guard let uid = Auth.auth().currentUser?.uid, Self.isValidPath(path, ownerId: uid) else { return }
        try await Storage.storage().reference(withPath: path).delete()
    }

    func load(path: String) async throws -> UIImage? {
        guard Self.isValidPath(path) else { return nil }
        let bytes = try await Storage.storage().reference(withPath: path).data(maxSize: Int64(Self.maxBytes))
        try Task.checkCancellation()
        return UIImage(data: bytes)
    }
}
