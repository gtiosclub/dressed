import Combine
import FirebaseAuth
import FirebaseStorage
import ImageIO
import UIKit

protocol ProfilePhotoService {
    func upload(ownerId: String, jpeg: Data) async throws -> String
    func read(path: String) async throws -> Data
    func delete(path: String) async throws
}

enum ProfilePhotoError: LocalizedError {
    case invalidImage, invalidPath, authentication

    var errorDescription: String? {
        switch self {
        case .invalidImage: "Couldn’t read this photo. Choose a different image."
        case .invalidPath: "This profile photo could not be loaded."
        case .authentication: "Sign in again to change your profile photo."
        }
    }
}

struct FirebaseStorageProfilePhotoService: ProfilePhotoService {
    static let maxBytes = 1_048_576

    func upload(ownerId: String, jpeg: Data) async throws -> String {
        guard Auth.auth().currentUser?.uid == ownerId else { throw ProfilePhotoError.authentication }
        guard !jpeg.isEmpty, jpeg.count <= Self.maxBytes else { throw ProfilePhotoError.invalidImage }
        let path = "profilePhotos/\(ownerId)/\(UUID().uuidString).jpg"
        guard Self.valid(path: path, ownerId: ownerId) else { throw ProfilePhotoError.invalidPath }
        let metadata = StorageMetadata()
        metadata.contentType = "image/jpeg"
        metadata.cacheControl = "private, max-age=3600"
        _ = try await Storage.storage().reference(withPath: path).putDataAsync(jpeg, metadata: metadata)
        return path
    }

    func read(path: String) async throws -> Data {
        guard Self.valid(path: path) else { throw ProfilePhotoError.invalidPath }
        return try await Storage.storage().reference(withPath: path).data(maxSize: Int64(Self.maxBytes))
    }

    func delete(path: String) async throws {
        guard let uid = Auth.auth().currentUser?.uid,
              Self.valid(path: path, ownerId: uid) else { throw ProfilePhotoError.authentication }
        try await Storage.storage().reference(withPath: path).delete()
    }

    static func valid(path: String, ownerId: String? = nil) -> Bool {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0] == "profilePhotos", !parts[1].isEmpty,
              ownerId.map({ String(parts[1]) == $0 }) ?? true,
              parts[2].hasSuffix(".jpg"),
              UUID(uuidString: String(parts[2].dropLast(4))) != nil else { return false }
        return true
    }
}

/// Crop values are measured relative to the square preview, so rotation/resizing
/// never changes the result. Output is a fresh raster with no source metadata.
enum ProfilePhotoCrop {
    static func clampedOffset(_ offset: CGSize, imageSize: CGSize, zoom: CGFloat) -> CGSize {
        guard imageSize.width > 0, imageSize.height > 0 else { return .zero }
        let scale = max(1 / imageSize.width, 1 / imageSize.height) * zoom
        let x = max(0, (imageSize.width * scale - 1) / 2)
        let y = max(0, (imageSize.height * scale - 1) / 2)
        return CGSize(width: min(x, max(-x, offset.width)), height: min(y, max(-y, offset.height)))
    }

    static func normalizedImage(data: Data) throws -> UIImage {
        guard data.count <= 30 * 1024 * 1024,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 2048,
                kCGImageSourceShouldCacheImmediately: true
              ] as CFDictionary) else { throw ProfilePhotoError.invalidImage }
        return UIImage(cgImage: image)
    }

    static func jpeg(image: UIImage, zoom: CGFloat, offset: CGSize) throws -> Data {
        guard image.size.width > 0, image.size.height > 0 else { throw ProfilePhotoError.invalidImage }
        let side: CGFloat = 512
        let safeZoom = min(4, max(1, zoom))
        let safeOffset = clampedOffset(offset, imageSize: image.size, zoom: safeZoom)
        let scale = max(side / image.size.width, side / image.size.height) * safeZoom
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        let rect = CGRect(x: (side - size.width) / 2 + safeOffset.width * side,
                          y: (side - size.height) / 2 + safeOffset.height * side,
                          width: size.width, height: size.height)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let output = UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(x: 0, y: 0, width: side, height: side))
            image.draw(in: rect)
        }
        guard let jpeg = output.jpegData(compressionQuality: 0.85),
              jpeg.count <= FirebaseStorageProfilePhotoService.maxBytes else { throw ProfilePhotoError.invalidImage }
        return jpeg
    }
}

@MainActor
final class ProfilePhotoModel: ObservableObject {
    @Published private(set) var selectedImage: UIImage?
    @Published private(set) var currentImage: UIImage?
    @Published private(set) var isBusy = false
    @Published private(set) var removingPhoto = false
    @Published var errorMessage: String?
    @Published var zoom: CGFloat = 1
    @Published var offset: CGSize = .zero

    let ownerId: String
    private let service: any ProfilePhotoService
    private var uploadedPath: String?
    private var uploadedJPEG: Data?

    init(ownerId: String, service: any ProfilePhotoService = FirebaseStorageProfilePhotoService()) {
        self.ownerId = ownerId
        self.service = service
    }

    var hasChanges: Bool { selectedImage != nil || removingPhoto }

    func loadCurrent(path: String?) async {
        guard let path else { currentImage = nil; return }
        do {
            let data = try await service.read(path: path)
            try Task.checkCancellation()
            currentImage = UIImage(data: data)
        } catch is CancellationError { return }
        catch { errorMessage = "Couldn’t load your current photo. You can still choose a replacement." }
    }

    func preparePhoto(_ data: Data) {
        do {
            selectedImage = try ProfilePhotoCrop.normalizedImage(data: data)
            zoom = 1; offset = .zero; removingPhoto = false; errorMessage = nil
        } catch { errorMessage = error.localizedDescription }
    }

    func markForRemoval() {
        removingPhoto = true
        selectedImage = nil
        errorMessage = nil
    }

    func clampCrop() {
        zoom = min(4, max(1, zoom))
        if let selectedImage {
            offset = ProfilePhotoCrop.clampedOffset(offset, imageSize: selectedImage.size, zoom: zoom)
        }
    }

    func save(userProfiles: UserProfileStore) async -> Bool {
        guard !isBusy, hasChanges else { return false }
        isBusy = true; errorMessage = nil
        defer { isBusy = false }
        let oldPath = userProfiles.profile(for: ownerId)?.avatarPath
        do {
            let newPath: String?
            if removingPhoto {
                newPath = nil
            } else if let selectedImage {
                let jpeg = try ProfilePhotoCrop.jpeg(image: selectedImage, zoom: zoom, offset: offset)
                // Reuse a completed upload when only the Firestore response failed.
                if uploadedJPEG != jpeg || uploadedPath == nil {
                    uploadedPath = try await service.upload(ownerId: ownerId, jpeg: jpeg)
                    uploadedJPEG = jpeg
                }
                newPath = uploadedPath
            } else { return false }
            try await userProfiles.setProfilePhotoPath(userId: ownerId, path: newPath)
            // A failed profile write may have committed remotely. Never delete its
            // new photo speculatively; only retire the old photo after confirmation.
            if let oldPath, oldPath != newPath,
               FirebaseStorageProfilePhotoService.valid(path: oldPath, ownerId: ownerId) {
                try? await service.delete(path: oldPath)
            }
            return true
        } catch {
            errorMessage = "Couldn’t save your profile photo. Your selection is still here; try again."
            return false
        }
    }
}
