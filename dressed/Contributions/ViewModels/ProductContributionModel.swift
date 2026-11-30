import Combine
import FirebaseAuth
import Foundation
import UIKit

struct ContributionPhoto: Codable, Identifiable {
    var id = UUID().uuidString
    var data: Data?
    var imageURL: String?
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
    var submissionId: String?
    var expectedRevision: Int?
    var shareGallery: Bool?
    var ownershipConfirmed: Bool?
}

struct ContributionReceipt: Codable, Identifiable {
    let id: String
    let state: String
    let productId: String?
    let points: Int
    let reason: String?
    var title: String?
    var revision: Int?

    var statusTitle: String {
        switch state {
        case "pending_review": "In Review"
        case "changes_requested": "Changes Requested"
        case "awaiting_cover": "Accepted, Awaiting Cover"
        case "accepted": "Contribution Accepted"
        case "rejected": "Not Accepted"
        default: "Status Unavailable"
        }
    }

    var statusDetail: String {
        switch state {
        case "pending_review": "Your submission was received. It has not been published yet."
        case "changes_requested": "A reviewer needs a change before this can be accepted."
        case "awaiting_cover": "Product details are accepted. A clean, approved cover is still needed before it appears in Discovery."
        case "accepted": "Your contribution was accepted into the catalog. Only approved product imagery appears in Discovery."
        case "rejected": "This contribution was not accepted. Review the reason below."
        default: "Refresh to check the latest status."
        }
    }
}

struct ContributionHistory: Codable {
    var contributions: [ContributionReceipt] = []
    var points = 0
}

struct ContributionSubmissionDetail: Decodable {
    struct Submission: Decodable {
        struct Photo: Decodable { let id: String; let role: String; let imageURL: String? }
        let id: String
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
        let shareGallery: Bool?
        let ownershipConfirmed: Bool?
        let revision: Int
    }
    let submission: Submission
    let receipt: ContributionReceipt

    func revisionDraft() throws -> ContributionDraft {
        guard receipt.state == "changes_requested" else { throw ContributionError.server(409) }
        var draft = ContributionDraft()
        draft.submissionId = submission.id
        draft.expectedRevision = submission.revision
        draft.title = submission.title; draft.category = submission.category
        draft.brand = submission.brand; draft.styleCode = submission.styleCode
        draft.color = submission.color; draft.url = submission.url
        draft.choice = submission.choice; draft.targetId = submission.targetId
        draft.publicCredit = submission.publicCredit
        draft.shareGallery = submission.shareGallery ?? false
        draft.ownershipConfirmed = submission.ownershipConfirmed ?? false
        draft.photos = submission.photos.map {
            ContributionPhoto(id: UUID().uuidString, data: nil, imageURL: $0.imageURL,
                              role: $0.role, mediaId: $0.id)
        }
        return draft
    }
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
    let expectedRevision: Int?
    let shareGallery: Bool
    let ownershipConfirmed: Bool

    init(_ draft: ContributionDraft, includingRevision: Bool = true) {
        clientRequestId = draft.id; title = draft.title; category = draft.category
        brand = draft.brand; styleCode = draft.styleCode; color = draft.color; url = draft.url
        photos = draft.photos.compactMap { photo in photo.mediaId.map { Photo(id: $0, role: photo.role) } }
        choice = draft.choice; targetId = draft.targetId; publicCredit = draft.publicCredit
        confirmSharedCatalog = true
        expectedRevision = includingRevision ? draft.expectedRevision : nil
        shareGallery = draft.shareGallery ?? false
        ownershipConfirmed = shareGallery && (draft.ownershipConfirmed ?? false)
    }
}

@MainActor
protocol ProductContributionService {
    func upload(_ photo: ContributionPhoto) async throws -> String
    func matches(_ draft: ContributionDraft) async throws -> [ContributionMatch]
    func submit(_ draft: ContributionDraft) async throws -> ContributionReceipt
    func history() async throws -> ContributionHistory
    func detail(id: String) async throws -> ContributionSubmissionDetail
    func image(_ path: String) async throws -> Data
}

extension ProductContributionService {
    func detail(id: String) async throws -> ContributionSubmissionDetail { throw ContributionError.unavailable }
}

/// Reject redirects for authenticated requests rather than risk forwarding a token
/// outside the configured API route. Public retailer images use a separate session.
private final class ContributionNoRedirect: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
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

    static func authenticatedMediaURL(_ path: String, baseURL: URL) -> URL? {
        let apiRoot = baseURL.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + "/"
        let candidate: URL?
        if path.hasPrefix("/v1/") || path.hasPrefix("v1/") {
            candidate = URL(string: apiRoot + (path.hasPrefix("/") ? String(path.dropFirst()) : path))
        } else { candidate = URL(string: path) }
        guard let candidate, candidate.scheme == baseURL.scheme,
              candidate.host?.lowercased() == baseURL.host?.lowercased(),
              candidate.port == baseURL.port, candidate.user == nil, candidate.password == nil,
              candidate.fragment == nil,
              candidate.path.hasPrefix(baseURL.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")).isEmpty
                  ? "/v1/" : "/" + baseURL.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + "/v1/"),
              !candidate.path.components(separatedBy: "/").contains("..") else { return nil }
        return candidate
    }

    func request(_ path: String, body: Data? = nil, query: [URLQueryItem] = [], method: String? = nil) async throws -> Data {
        guard let baseURL = Self.baseURL else { throw ContributionError.unavailable }
        guard let url = Self.authenticatedMediaURL(path, baseURL: baseURL),
              var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { throw ContributionError.invalidURL }
        if !query.isEmpty { components.queryItems = query }
        guard let requestURL = components.url else { throw ContributionError.invalidURL }
        guard let user = Auth.auth().currentUser, user.uid == ownerId else { throw ContributionError.authentication }
        let token = try await user.getIDToken()
        var request = URLRequest(url: requestURL)
        request.timeoutInterval = 30
        request.httpMethod = method ?? (body == nil ? "GET" : "POST")
        request.httpBody = body
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if body != nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        let session = URLSession(configuration: .ephemeral, delegate: ContributionNoRedirect(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw ContributionError.server((response as? HTTPURLResponse)?.statusCode ?? 503)
        }
        return data
    }

    func upload(_ photo: ContributionPhoto) async throws -> String {
        struct Upload: Encodable { let clientRequestId: String; let image: String }
        struct Result: Decodable { let id: String }
        guard let data = photo.data else { throw ContributionError.invalidImage }
        let body = try JSONEncoder().encode(Upload(clientRequestId: photo.id, image: data.base64EncodedString()))
        return try JSONDecoder().decode(Result.self, from: await request("v1/contribution-photos", body: body)).id
    }
    func matches(_ draft: ContributionDraft) async throws -> [ContributionMatch] {
        struct Result: Decodable { let matches: [ContributionMatch] }
        return try JSONDecoder().decode(Result.self, from: await request("v1/contribution-matches", body: JSONEncoder().encode(ContributionPayload(draft, includingRevision: false)))).matches
    }
    func submit(_ draft: ContributionDraft) async throws -> ContributionReceipt {
        let path: String
        if let id = draft.submissionId {
            guard Self.safeID(id) else { throw ContributionError.invalidURL }
            path = "v1/contributions/\(id)/revise"
        } else { path = "v1/contributions" }
        return try JSONDecoder().decode(ContributionReceipt.self, from: await request(path, body: JSONEncoder().encode(ContributionPayload(draft))))
    }
    func history() async throws -> ContributionHistory {
        try JSONDecoder().decode(ContributionHistory.self, from: await request("v1/contributions"))
    }
    func detail(id: String) async throws -> ContributionSubmissionDetail {
        guard Self.safeID(id) else { throw ContributionError.invalidURL }
        return try JSONDecoder().decode(ContributionSubmissionDetail.self, from: await request("v1/contributions/\(id)"))
    }
    private static func safeID(_ id: String) -> Bool {
        !id.isEmpty && id.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_-" )).contains($0) }
    }
    func image(_ path: String) async throws -> Data {
        if let baseURL = Self.baseURL, Self.authenticatedMediaURL(path, baseURL: baseURL) != nil {
            return try await request(path)
        }
        guard let url = ProductLinkValidation.normalize(path) else { throw ContributionError.invalidURL }
        // Retailer images receive no Firebase token, even when their paths contain /v1/.
        let (data, response) = try await URLSession.shared.data(from: url)
        guard let response = response as? HTTPURLResponse, (200..<300).contains(response.statusCode) else {
            throw ContributionError.invalidImage
        }
        return data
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
    private var suspendedDraft: (draft: ContributionDraft, step: Step)?
    var hasSuspendedDraft: Bool { suspendedDraft != nil }
    var revisionReplacesDraft: Bool {
        guard let saved = suspendedDraft?.draft else { return false }
        return saved.receipt == nil && (!saved.title.isEmpty || !saved.url.isEmpty || !saved.photos.isEmpty)
    }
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
            try JSONEncoder().encode(suspendedDraft?.draft ?? draft).write(to: file, options: [.atomic, .completeFileProtection])
            return true
        } catch { self.error = "Could not save this draft on this device. Please free storage and retry."; return false }
    }
    func addPhoto(_ data: Data) throws {
        guard !draft.submissionLocked else { throw ContributionError.server(409) }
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
        guard valid, !busy, !draft.submissionLocked else { return }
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
            if draft.submissionId == nil, let targetProduct {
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
        guard !busy else { return }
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
    func openSubmission(_ receipt: ContributionReceipt) async {
        guard !busy else { return }
        busy = true; error = nil; progress = "Loading submission…"
        defer { busy = false }
        do {
            let detail = try await service.detail(id: receipt.id)
            try Task.checkCancellation()
            var restored = ContributionDraft()
            restored.title = detail.submission.title
            restored.receipt = detail.receipt
            restored.submissionId = detail.submission.id
            restored.submissionLocked = true
            if suspendedDraft == nil, draft.receipt?.id != receipt.id {
                suspendedDraft = (draft, step)
            }
            draft = restored
            step = .submitted
            persist()
        } catch { self.error = error.localizedDescription }
    }

    func reviseSubmission() async {
        guard !busy, let receipt = draft.receipt, receipt.state == "changes_requested" else { return }
        busy = true; error = nil; progress = "Preparing revision…"
        defer { busy = false }
        do {
            let detail = try await service.detail(id: receipt.id)
            try Task.checkCancellation()
            let revision = try detail.revisionDraft()
            suspendedDraft = nil
            draft = revision
            matches = []; matchUnavailable = false
            step = .details
            persist()
        } catch { self.error = error.localizedDescription }
    }

    func returnToDraft() {
        guard let suspendedDraft else { return }
        draft = suspendedDraft.draft; step = suspendedDraft.step
        self.suspendedDraft = nil
        persist()
    }

    func startNew() {
        suspendedDraft = nil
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
