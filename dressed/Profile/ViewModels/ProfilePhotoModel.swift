import Combine
import PhotosUI
import SwiftUI

@MainActor
final class ProfilePhotoModel: ObservableObject {
    @Published private(set) var image: UIImage?
    @Published private(set) var jpeg: Data?
    @Published private(set) var isLoading = false
    @Published private(set) var error: String?
    private let service: any ProfilePhotoFunctions

    init(service: (any ProfilePhotoFunctions)? = nil) {
        self.service = service ?? FirebaseProfilePhotoFunctions()
    }

    func load(path: String?) async {
        image = nil
        guard let path else { return }
        do {
            let loaded = try await service.load(path: path)
            try Task.checkCancellation()
            image = loaded
        } catch { /* Keep the initial when the image is unavailable. */ }
    }

    func select(_ item: PhotosPickerItem?) async {
        guard let item else { return }
        isLoading = true
        error = nil
        jpeg = nil
        image = nil
        defer { isLoading = false }
        do {
            guard let data = try await item.loadTransferable(type: Data.self),
                  let selected = UIImage(data: data) else { throw PrototypeImportError.invalidImage }
            try Task.checkCancellation()
            let encoded = try PostPhotoEncoding.jpeg(selected, maxDimension: 800)
            guard encoded.count <= FirebaseProfilePhotoFunctions.maxBytes else { throw PrototypeImportError.invalidImage }
            jpeg = encoded
            image = UIImage(data: encoded)
        } catch {
            if !Task.isCancelled { self.error = "Couldn’t open that photo. Please choose another." }
        }
    }
}
