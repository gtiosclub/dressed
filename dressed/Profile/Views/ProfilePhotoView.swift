import Combine
import FirebaseAuth
import FirebaseStorage
import ImageIO
import SwiftUI

/// The photo remains an authenticated Storage object; no public download token is created.
@MainActor
protocol ProfilePhotoImageLoading {
    func image(path: String) async throws -> UIImage?
}

@MainActor
struct FirebaseProfilePhotoImageLoader: ProfilePhotoImageLoading {
    private static let cache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 48
        cache.totalCostLimit = 16 * 1024 * 1024
        return cache
    }()

    static func isProfilePhotoPath(_ path: String) -> Bool {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0] == "profilePhotos",
              isValidFirestoreDocumentId(String(parts[1])),
              parts[2].hasSuffix(".jpg") else { return false }
        return UUID(uuidString: String(parts[2].dropLast(4))) != nil
    }

    func image(path: String) async throws -> UIImage? {
        guard Self.isProfilePhotoPath(path), let viewerId = Auth.auth().currentUser?.uid else { return nil }
        try Task.checkCancellation()
        // A different signed-in account cannot reuse the previous viewer's cached access.
        let key = "\(viewerId):\(path)" as NSString
        if let image = Self.cache.object(forKey: key) { return image }
        let operation = ProfilePhotoDownload()
        let data = try await operation.data(path: path)
        try Task.checkCancellation()
        guard Auth.auth().currentUser?.uid == viewerId,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 512,
                kCGImageSourceShouldCacheImmediately: true
              ] as CFDictionary) else { return nil }
        let image = UIImage(cgImage: thumbnail)
        Self.cache.setObject(image, forKey: key, cost: thumbnail.bytesPerRow * thumbnail.height)
        return image
    }
}

/// Firebase's async data API doesn't cancel its download when its Swift task is cancelled.
@MainActor
private final class ProfilePhotoDownload {
    private var download: StorageDownloadTask?

    func data(path: String) async throws -> Data {
        defer { download = nil }
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                download = Storage.storage().reference(withPath: path).getData(maxSize: 1024 * 1024) { data, error in
                    if let error { continuation.resume(throwing: error) }
                    else if let data { continuation.resume(returning: data) }
                    else { continuation.resume(throwing: URLError(.cannotDecodeContentData)) }
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.download?.cancel() }
        }
    }
}

@MainActor
final class ProfilePhotoImageModel: ObservableObject {
    @Published private(set) var image: UIImage?
    @Published private(set) var loadedPath: String?
    private let loader: any ProfilePhotoImageLoading
    private var requestId = UUID()

    init(loader: (any ProfilePhotoImageLoading)? = nil) {
        self.loader = loader ?? FirebaseProfilePhotoImageLoader()
    }

    func load(path: String?) async {
        let request = UUID()
        requestId = request
        image = nil
        loadedPath = nil
        guard let path else { return }
        do {
            let loaded = try await loader.image(path: path)
            try Task.checkCancellation()
            guard requestId == request else { return }
            image = loaded
            loadedPath = path
        } catch {
            // Keep the initial when the photo is missing, unavailable or cancelled.
        }
    }
}

/// One reusable circular photo for profile headers and the photo editor.
struct ProfilePhotoView: View {
    let path: String?
    let name: String
    let size: CGFloat
    var image: Image? = nil
    @StateObject private var model = ProfilePhotoImageModel()

    private var displayedImage: Image? {
        if let image { return image }
        // Guard during the render before a new .task starts as well as during loading.
        guard model.loadedPath == path, let loaded = model.image else { return nil }
        return Image(uiImage: loaded)
    }

    var body: some View {
        Circle()
            .fill(DSColor.tile)
            .frame(width: size, height: size)
            .overlay {
                if let displayedImage {
                    displayedImage.resizable().scaledToFill()
                } else {
                    Text(profileInitial(name))
                        .font(DSFont.navTitle)
                        .foregroundStyle(DSColor.textMuted)
                }
            }
            .clipShape(Circle())
            .overlay(Circle().stroke(DSColor.brand.opacity(0.3), lineWidth: 1))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(displayedImage == nil ? "No profile photo" : "Profile photo")
            .task(id: path) { await model.load(path: image == nil ? path : nil) }
    }
}

#Preview {
    ProfilePhotoView(path: nil, name: "Neal", size: 80)
}
