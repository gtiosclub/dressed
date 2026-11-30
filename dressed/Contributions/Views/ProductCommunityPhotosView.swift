import Combine
import SwiftUI

struct ProductCommunityPhoto: Decodable, Identifiable {
    let id: String
    let productId: String
    let ownerId: String
    let imageURL: String
    let ownershipConfirmed: Bool
    let createdAt: Double
}

@MainActor
protocol ProductCommunityPhotoService {
    func photos(productId: String) async throws -> [ProductCommunityPhoto]
    func remove(id: String) async throws
    func report(id: String, reason: String) async throws
    func image(path: String) async throws -> Data
}

@MainActor
struct HTTPProductCommunityPhotoService: ProductCommunityPhotoService {
    let api: HTTPProductContributionService

    private func safeID(_ id: String) throws -> String {
        guard !id.isEmpty, id.count <= 200,
              id.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_" )).contains($0) }) else {
            throw ContributionError.invalidURL
        }
        return id
    }

    func photos(productId: String) async throws -> [ProductCommunityPhoto] {
        struct Result: Decodable { let photos: [ProductCommunityPhoto] }
        let data = try await api.request("v1/products/\(safeID(productId))/community-photos")
        return try JSONDecoder().decode(Result.self, from: data).photos
    }

    func remove(id: String) async throws {
        _ = try await api.request("v1/community-photos/\(safeID(id))", method: "DELETE")
    }

    func report(id: String, reason: String) async throws {
        struct Report: Encodable { let reason: String }
        _ = try await api.request("v1/community-photos/\(safeID(id))/report", body: JSONEncoder().encode(Report(reason: reason)))
    }

    func image(path: String) async throws -> Data { try await api.image(path) }
}

@MainActor
final class ProductCommunityPhotosModel: ObservableObject {
    @Published private(set) var photos: [ProductCommunityPhoto] = []
    @Published private(set) var handles: [String: String] = [:]
    @Published private(set) var loading = false
    @Published private(set) var busy = false
    @Published var error: String?
    @Published var feedback: String?
    let service: any ProductCommunityPhotoService
    private let profiles: any UserProfileFunctions
    private var loadRequest = UUID()
    private var currentProductId: String?

    init(service: any ProductCommunityPhotoService, profiles: any UserProfileFunctions = FirebaseUserProfileFunctions()) {
        self.service = service
        self.profiles = profiles
    }

    func load(productId: String) async {
        let request = UUID()
        loadRequest = request
        if currentProductId != productId {
            photos = []; handles = [:]; feedback = nil
            currentProductId = productId
        }
        loading = true
        error = nil
        defer { if loadRequest == request { loading = false } }
        do {
            let fetched = try await service.photos(productId: productId).filter { $0.productId == productId }
            try Task.checkCancellation()
            guard loadRequest == request else { return }
            photos = fetched
            let users = try? await profiles.fetch(userIds: fetched.map(\.ownerId))
            try Task.checkCancellation()
            guard loadRequest == request else { return }
            handles = users?.mapValues { "@" + $0.username } ?? [:]
        } catch is CancellationError { return }
        catch {
            if loadRequest == request { self.error = "Couldn’t load community photos." }
        }
    }

    func remove(_ photo: ProductCommunityPhoto) async -> Bool {
        guard !busy else { return false }
        busy = true
        error = nil; feedback = nil
        defer { busy = false }
        do {
            try await service.remove(id: photo.id)
            // An in-flight pre-delete list must not resurrect the removed tile.
            loadRequest = UUID(); loading = false
            photos.removeAll { $0.id == photo.id }
            feedback = "Photo removed from this product."
            return true
        } catch {
            self.error = "Couldn’t remove this photo. Try again."
            return false
        }
    }

    func report(_ photo: ProductCommunityPhoto, reason: String) async {
        guard !busy else { return }
        busy = true
        error = nil; feedback = nil
        defer { busy = false }
        do {
            try await service.report(id: photo.id, reason: reason)
            feedback = "Report sent for review."
        } catch { self.error = "Couldn’t send the report. Try again." }
    }
}

/// Optional member photos live on product detail only; Discovery tiles stay cutout-only.
struct ProductCommunityPhotosView: View {
    let productId: String
    let ownerId: String
    @StateObject private var model: ProductCommunityPhotosModel
    @State private var selected: ProductCommunityPhoto?
    @State private var removing: ProductCommunityPhoto?
    @State private var reporting: ProductCommunityPhoto?
    @State private var actionTask: Task<Void, Never>?

    init(productId: String, ownerId: String, service: (any ProductCommunityPhotoService)? = nil) {
        self.productId = productId
        self.ownerId = ownerId
        _model = StateObject(wrappedValue: ProductCommunityPhotosModel(service: service ?? HTTPProductCommunityPhotoService(api: HTTPProductContributionService(ownerId: ownerId))))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DSSpacing.md) {
            Text("Community Photos").font(DSFont.bodyEmphasis).accessibilityAddTraits(.isHeader)
            Text("Shared by people who matched this product. Ownership is self-reported.")
                .font(DSFont.search).foregroundStyle(DSColor.textMuted)
            if model.loading { ProgressView("Loading photos…") }
            if let error = model.error {
                Text(error).font(DSFont.search).foregroundStyle(DSColor.destructive)
                Button("Try Again") { actionTask = Task { await model.load(productId: productId) } }
                    .buttonStyle(.ds(.text))
            } else if !model.loading && model.photos.isEmpty {
                Text("No community photos yet.").font(DSFont.body).foregroundStyle(DSColor.textMuted)
            }
            if let feedback = model.feedback {
                Text(feedback).font(DSFont.search).foregroundStyle(DSColor.textMuted)
            }
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: DSSpacing.md) {
                ForEach(model.photos) { photo in
                    Button { selected = photo } label: {
                        VStack(alignment: .leading, spacing: DSSpacing.sm) {
                            CommunityPhotoImage(photo: photo, service: model.service)
                                .aspectRatio(1, contentMode: .fit)
                                .clipShape(RoundedRectangle(cornerRadius: DSRadius.md))
                            Text(credit(photo)).font(DSFont.search).foregroundStyle(DSColor.textPrimary)
                                .lineLimit(2)
                        }
                    }
                    .buttonStyle(.dsPress)
                    .accessibilityIdentifier("product.communityPhoto.\(photo.id)")
                }
            }
        }
        .task(id: productId) { await model.load(productId: productId) }
        .onDisappear { actionTask?.cancel() }
        .sheet(item: $selected) { photo in
            NavigationStack {
                ScrollView {
                    VStack(alignment: .leading, spacing: DSSpacing.lg) {
                        CommunityPhotoImage(photo: photo, service: model.service)
                            .aspectRatio(1, contentMode: .fit)
                            .clipShape(RoundedRectangle(cornerRadius: DSRadius.md))
                        Text(credit(photo)).font(DSFont.bodyEmphasis)
                        if let error = model.error { Text(error).foregroundStyle(DSColor.destructive) }
                        if let feedback = model.feedback { Text(feedback).foregroundStyle(DSColor.textMuted) }
                        if photo.ownerId == ownerId {
                            Button("Remove Photo", role: .destructive) { removing = photo }.buttonStyle(.ds(.secondary))
                        } else {
                            Button("Report Photo") { reporting = photo }.buttonStyle(.ds(.secondary))
                        }
                    }.padding(DSSpacing.lg)
                }
                .background(DSColor.background)
                .navigationTitle("Community Photo")
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { selected = nil } } }
                .disabled(model.busy)
                .confirmationDialog("Remove this photo from the product?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } })) {
                    Button("Remove Photo", role: .destructive) {
                        guard let photo = removing else { return }
                        actionTask = Task { if await model.remove(photo) { selected = nil } }
                    }
                }
                .confirmationDialog("Report this photo", isPresented: Binding(get: { reporting != nil }, set: { if !$0 { reporting = nil } })) {
                    Button("Wrong Product") { report(photo, reason: "wrong_product") }
                    Button("Inappropriate Photo") { report(photo, reason: "inappropriate_photo") }
                    Button("Photo Rights Concern") { report(photo, reason: "photo_rights") }
                }
            }
        }
    }

    private func credit(_ photo: ProductCommunityPhoto) -> String {
        let handle = model.handles[photo.ownerId] ?? "a community member"
        return "\(photo.ownershipConfirmed ? "Owned" : "Shared") by \(handle)"
    }

    private func report(_ photo: ProductCommunityPhoto, reason: String) {
        actionTask = Task { await model.report(photo, reason: reason) }
    }
}

private struct CommunityPhotoImage: View {
    let photo: ProductCommunityPhoto
    let service: any ProductCommunityPhotoService
    @State private var image: UIImage?
    @State private var failed = false

    var body: some View {
        DSColor.tile.overlay {
            if let image { Image(uiImage: image).resizable().scaledToFit() }
            else if failed { DSIcon("TablerPhoto", size: 24).foregroundStyle(DSColor.iconMuted) }
            else { ProgressView() }
        }
        .clipped()
        .task(id: photo.imageURL) {
            image = nil; failed = false
            do {
                let data = try await service.image(path: photo.imageURL)
                try Task.checkCancellation()
                image = UIImage(data: data)
                failed = image == nil
            } catch is CancellationError { return }
            catch { failed = true }
        }
    }
}
