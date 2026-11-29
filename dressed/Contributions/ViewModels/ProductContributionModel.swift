import Combine
import FirebaseAuth
import Foundation
import UIKit

struct ContributionPhoto: Codable, Identifiable {
    var id = UUID().uuidString
    var data: Data
    var role = "front"
    var mediaId: String?
}

struct ContributionDraft: Codable {
    var id = UUID().uuidString
    var title = ""
    var category = "other"
    var brand = ""
    var styleCode = ""
    var color = ""
    var url = ""
    var photos: [ContributionPhoto] = []
    var choice = ""
    var targetId = ""
    var publicCredit = false
    var submissionLocked = false
    var receipt: ContributionReceipt?
}

struct ContributionReceipt: Codable, Identifiable {
    let id: String
    let state: String
    let productId: String?
    let points: Int
    let reason: String?
    var title: String?
}

struct ContributionHistory: Codable {
    var contributions: [ContributionReceipt] = []
    var points = 0
}

struct ContributionMatch: Codable, Identifiable {
    let id: String
    let title: String
    let brand: String
    let color: String
    let imageURL: String?
    let reason: String
}

struct ContributionPayload: Encodable {
    struct Photo: Encodable { let id: String; let role: String }
    let clientRequestId: String
    let title: String
    let category: String
    let brand: String
    let styleCode: String
    let color: String
    let url: String
    let photos: [Photo]
    let choice: String
    let targetId: String
    let publicCredit: Bool
    let confirmSharedCatalog: Bool

    init(_ draft: ContributionDraft) {
        clientRequestId = draft.id; title = draft.title; category = draft.category
        brand = draft.brand; styleCode = draft.styleCode; color = draft.color; url = draft.url
        photos = draft.photos.compactMap { photo in photo.mediaId.map { Photo(id: $0, role: photo.role) } }
        choice = draft.choice; targetId = draft.targetId; publicCredit = draft.publicCredit
        confirmSharedCatalog = true
    }
}

@MainActor
protocol ProductContributionService {
    func upload(_ photo: ContributionPhoto) async throws -> String
    func matches(_ draft: ContributionDraft) async throws -> [ContributionMatch]
    func submit(_ draft: ContributionDraft) async throws -> ContributionReceipt
    func history() async throws -> ContributionHistory
    func image(_ path: String) async throws -> Data
}

enum ContributionError: LocalizedError {
    case unavailable, authentication, invalidImage, server(Int), invalidURL
    var errorDescription: String? {
        switch self {
        case .unavailable: "Catalog contributions aren’t connected yet. Your draft is saved on this device."
        case .authentication: "Sign in again to submit your contribution."
        case .invalidImage: "This photo could not be read. Try a different photo."
        case .invalidURL: "Enter a public HTTPS retailer product link, or leave it blank."
        case .server(409): "This submission has changed. Check My Contributions before starting another."
        case .server(429): "Today’s contribution limit has been reached. Your draft is saved."
        case .server: "The contribution service could not finish. Your draft is saved; please retry."
        }
    }
}

@MainActor
struct HTTPProductContributionService: ProductContributionService {
    let ownerId: String
    static var baseURL: URL? {
        #if DEBUG
        if let raw = ProcessInfo.processInfo.environment["CONTRIBUTION_API_URL"], let url = URL(string: raw),
           url.scheme == "https" || (url.scheme == "http" && url.host == "127.0.0.1") { return url }
        #endif
        guard let raw = Bundle.main.object(forInfoDictionaryKey: "ContributionAPIBaseURL") as? String,
              let url = URL(string: raw), url.scheme == "https", url.host != nil else { return nil }
        return url
    }

    func request(_ path: String, body: Data? = nil, query: [URLQueryItem] = []) async throws -> Data {
        guard let baseURL = Self.baseURL else { throw ContributionError.unavailable }
        guard let user = Auth.auth().currentUser, user.uid == ownerId else { throw ContributionError.authentication }
        let token = try await user.getIDToken()
        var components = URLComponents(url: baseURL.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        components.queryItems = query.isEmpty ? nil : query
        var request = URLRequest(url: components.url!)
        request.timeoutInterval = 30
        request.httpMethod = body == nil ? "GET" : "POST"
        request.httpBody = body
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if body != nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw ContributionError.server((response as? HTTPURLResponse)?.statusCode ?? 503)
        }
        return data
    }

    func upload(_ photo: ContributionPhoto) async throws -> String {
        struct Upload: Encodable { let clientRequestId: String; let image: String }
        struct Result: Decodable { let id: String }
        let body = try JSONEncoder().encode(Upload(clientRequestId: photo.id, image: photo.data.base64EncodedString()))
        return try JSONDecoder().decode(Result.self, from: await request("v1/contribution-photos", body: body)).id
    }
    func matches(_ draft: ContributionDraft) async throws -> [ContributionMatch] {
        struct Result: Decodable { let matches: [ContributionMatch] }
        return try JSONDecoder().decode(Result.self, from: await request("v1/contribution-matches", body: JSONEncoder().encode(ContributionPayload(draft)))).matches
    }
    func submit(_ draft: ContributionDraft) async throws -> ContributionReceipt {
        try JSONDecoder().decode(ContributionReceipt.self, from: await request("v1/contributions", body: JSONEncoder().encode(ContributionPayload(draft))))
    }
    func history() async throws -> ContributionHistory {
        try JSONDecoder().decode(ContributionHistory.self, from: await request("v1/contributions"))
    }
    func image(_ path: String) async throws -> Data {
        if path.hasPrefix("/v1/contribution-photos/") { return try await request(String(path.dropFirst())) }
        guard let url = ProductLinkValidation.normalize(path) else { throw ContributionError.invalidURL }
        // Retailer images receive no Firebase token.
        return try await URLSession.shared.data(from: url).0
    }
}

@MainActor
final class ProductContributionModel: ObservableObject {
    enum Step { case details, matches, preview, submitted }
    @Published var draft: ContributionDraft
    @Published var step = Step.details
    @Published var matches: [ContributionMatch] = []
    @Published var history = ContributionHistory()
    @Published var busy = false
    @Published var progress = ""
    @Published var error: String?
    @Published var matchUnavailable = false
    let service: any ProductContributionService
    private let file: URL
    let targetProduct: CatalogProduct?

    init(ownerId: String, initialURL: String = "", product: CatalogProduct? = nil, service: (any ProductContributionService)? = nil) {
        targetProduct = product
        #if DEBUG
        let fixture = ProcessInfo.processInfo.arguments.contains("-mockSignedIn") && ProcessInfo.processInfo.arguments.contains("-contributionFixture")
        self.service = service ?? (fixture ? FixtureContributionService() : HTTPProductContributionService(ownerId: ownerId) as any ProductContributionService)
        #else
        self.service = service ?? HTTPProductContributionService(ownerId: ownerId)
        #endif
        let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        #if DEBUG
        let directory = fixture ? "ContributionTestFixtures" : "Contributions"
        #else
        let directory = "Contributions"
        #endif
        file = root.appendingPathComponent(directory).appendingPathComponent(Data((ownerId + (product.map { "-product-" + $0.id } ?? "")).utf8).base64EncodedString().replacingOccurrences(of: "/", with: "_") + ".json")
        if let data = try? Data(contentsOf: file), let stored = try? JSONDecoder().decode(ContributionDraft.self, from: data) {
            draft = stored
            step = stored.receipt == nil ? (stored.submissionLocked ? .preview : .details) : .submitted
        } else {
            draft = ContributionDraft(); draft.url = product?.productURL?.absoluteString ?? initialURL
            draft.title = product?.title ?? ""
            draft.category = product?.category.rawValue ?? "other"
        }
        #if DEBUG
        if fixture && ProcessInfo.processInfo.arguments.contains("-contributionFixtureReset") {
            draft = ContributionDraft(); draft.title = "Blue denim jacket"; draft.brand = "Example"
            draft.styleCode = "J123"; draft.color = "Blue"; draft.category = "outerwear"; step = .details
            for color in [UIColor.blue, UIColor.cyan] {
                let data = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 60)).jpegData(withCompressionQuality: 0.8) { context in
                    color.setFill(); context.fill(CGRect(x: 0, y: 0, width: 40, height: 60))
                }
                draft.photos.append(ContributionPhoto(data: data))
            }
        }
        #endif
    }

    var valid: Bool {
        !draft.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        (!draft.photos.isEmpty || ProductLinkValidation.normalize(draft.url) != nil)
    }
    @discardableResult
    func persist() -> Bool {
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(draft).write(to: file, options: [.atomic, .completeFileProtection])
            return true
        } catch { self.error = "Could not save this draft on this device. Please free storage and retry."; return false }
    }
    func addPhoto(_ data: Data) throws {
        guard draft.photos.count < 8, let image = UIImage(data: data), image.size.width > 0, image.size.height > 0 else {
            throw ContributionError.invalidImage
        }
        let scale = min(1, 1200 / max(image.size.width, image.size.height))
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        let format = UIGraphicsImageRendererFormat(); format.scale = 1; format.opaque = true
        let clean = UIGraphicsImageRenderer(size: size, format: format).image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
        guard let bytes = clean.jpegData(compressionQuality: 0.8), bytes.count <= 2_000_000 else { throw ContributionError.invalidImage }
        if !draft.photos.contains(where: { $0.data == bytes }) { draft.photos.append(ContributionPhoto(data: bytes)) }
        persist()
    }
    func findMatches() async {
        guard valid else { return }
        busy = true; error = nil; matchUnavailable = false
        defer { busy = false }
        do {
            if !draft.url.isEmpty && ProductLinkValidation.normalize(draft.url) == nil { throw ContributionError.invalidURL }
            for index in draft.photos.indices where draft.photos[index].mediaId == nil {
                try Task.checkCancellation()
                progress = "Uploading photo \(index + 1) of \(draft.photos.count)…"
                draft.photos[index].mediaId = try await service.upload(draft.photos[index])
                persist()
            }
            progress = "Looking for existing products…"
            if let targetProduct {
                choose("same", target: targetProduct.id)
                return
            }
            matches = try await service.matches(draft)
            draft.choice = ""; draft.targetId = ""; step = .matches
            persist()
        } catch is CancellationError { progress = "Paused. Your draft is saved." }
        catch { self.error = error.localizedDescription; matchUnavailable = true }
    }
    func choose(_ choice: String, target: String = "") {
        draft.choice = choice; draft.targetId = target; step = .preview; persist()
    }
    func submit() async {
        busy = true; error = nil; draft.submissionLocked = true
        defer { busy = false }
        guard persist() else { return }
        do {
            draft.receipt = try await service.submit(draft)
            step = .submitted; persist(); await refreshHistory()
        } catch { self.error = error.localizedDescription }
    }
    func refreshHistory() async {
        do {
            history = try await service.history()
            if let receipt = draft.receipt, let updated = history.contributions.first(where: { $0.id == receipt.id }) {
                draft.receipt = updated; persist()
            }
        } catch { self.error = error.localizedDescription }
    }
    func startNew() {
        draft = ContributionDraft()
        draft.title = targetProduct?.title ?? ""
        draft.category = targetProduct?.category.rawValue ?? "other"
        draft.url = targetProduct?.productURL?.absoluteString ?? ""
        matches = []; step = .details; error = nil; persist()
    }
}

@MainActor
struct ContributionCatalogService: CatalogSearching {
    func search(query: String, category: ClothingCategory?) async throws -> CatalogSearchResponse {
        guard let owner = Auth.auth().currentUser?.uid else { throw ContributionError.authentication }
        struct Response: Decodable { let products: [RetailCatalogRecord]; let total: Int; let nextOffset: Int? }
        var items = [URLQueryItem(name: "q", value: query), URLQueryItem(name: "limit", value: "100")]
        if let category { items.append(URLQueryItem(name: "category", value: category.rawValue)) }
        let data = try await HTTPProductContributionService(ownerId: owner).request("v1/products", query: items)
        let result = try JSONDecoder().decode(Response.self, from: data)
        return CatalogSearchResponse(products: result.products.map(\.catalogProduct), total: result.total, nextOffset: result.nextOffset)
    }
}

struct ProductContributionCredit: Codable, Identifiable {
    let id: String
    let kind: String
    let userId: String?
    let createdAt: Double
}

struct ProductVerification: Codable {
    let state: String
    let url: URL?
    let checkedAt: Double?
    let expiresAt: Double?
    var label: String {
        if state == "needs_recheck" { return "Retailer link needs recheck" }
        guard state == "retailer_link_checked" else { return "Community submitted" }
        guard let expiresAt, expiresAt > Date().timeIntervalSince1970 else { return "Retailer link needs recheck" }
        return "Retailer link checked"
    }
}

enum ContributionCurrentUser {
    static var id: String { Auth.auth().currentUser?.uid ?? "" }
}

#if DEBUG
/// Only selected by fixture-backed XCUITests, never the normal signed-in flow.
@MainActor
final class FixtureContributionService: ProductContributionService {
    private var accepted: ContributionReceipt?
    func upload(_ photo: ContributionPhoto) async throws -> String { photo.id }
    func matches(_ draft: ContributionDraft) async throws -> [ContributionMatch] {
        if ProcessInfo.processInfo.arguments.contains("-contributionFixtureFailure") { throw ContributionError.server(503) }
        return [ContributionMatch(id: "fixture-jacket", title: "Blue denim jacket", brand: "Example", color: "Blue", imageURL: nil, reason: "Same brand and style code; check the color")]
    }
    func submit(_ draft: ContributionDraft) async throws -> ContributionReceipt {
        let result = ContributionReceipt(id: draft.id, state: "pending_review", productId: nil, points: 0, reason: nil, title: draft.title)
        accepted = result
        return result
    }
    func history() async throws -> ContributionHistory {
        ContributionHistory(contributions: accepted.map { [$0] } ?? [], points: 0)
    }
    func image(_ path: String) async throws -> Data { throw ContributionError.invalidImage }
}
#endif
