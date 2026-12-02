import Combine
import FirebaseFirestore
import Foundation

enum UserProfileError: LocalizedError, Equatable {
    case invalidUserId
    case invalidUsername
    case invalidDisplayName

    var errorDescription: String? {
        switch self {
        case .invalidUserId:
            "Invalid user identifier."
        case .invalidUsername:
            "Username must be 2–30 characters using lowercase letters, numbers, periods, or underscores."
        case .invalidDisplayName:
            "Display name must be 1–50 characters."
        }
    }
}

protocol UserProfileFunctions {
    func fetch(userId: String) async throws -> UserProfile?
    func fetch(userIds: [String]) async throws -> [String: UserProfile]
    func upsert(_ profile: UserProfile) async throws
    /// Profiles whose username starts with `prefix` (lowercased, without "@").
    func search(usernamePrefix prefix: String, limit: Int) async throws -> [UserProfile]
    func fetchRecent(limit: Int) async throws -> [UserProfile]
}

extension UserProfileFunctions {
    func search(usernamePrefix prefix: String, limit: Int) async throws -> [UserProfile] { [] }
    func fetchRecent(limit: Int) async throws -> [UserProfile] { [] }
}

enum UserSearchQuery {
    private static let allowed = Set("abcdefghijklmnopqrstuvwxyz0123456789._")

    /// Lowercased username prefix from what was typed ("@Ja" -> "ja"), or nil when no username could match.
    static func usernamePrefix(from query: String) -> String? {
        var text = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if text.hasPrefix("@") { text.removeFirst() }
        guard !text.isEmpty, text.count <= 30, text.allSatisfy(allowed.contains) else { return nil }
        return text
    }
}

struct FirebaseUserProfileFunctions: UserProfileFunctions {
    private let db = Firestore.firestore()

    func fetch(userId: String) async throws -> UserProfile? {
        guard isValidFirestoreDocumentId(userId) else { return nil }
        let document = try await db
            .collection("users")
            .document(userId)
            .getDocument()
        guard document.exists else { return nil }
        return try document.data(as: UserProfile.self)
    }

    func fetch(userIds: [String]) async throws -> [String: UserProfile] {
        let validIds = Array(Set(userIds.filter(isValidFirestoreDocumentId))).sorted()
        guard !validIds.isEmpty else { return [:] }
        let batchSize = 30
        var result: [String: UserProfile] = [:]
        for start in stride(from: 0, to: validIds.count, by: batchSize) {
            let batch = Array(validIds[start..<min(start + batchSize, validIds.count)])
            let snapshot = try await db
                .collection("users")
                .whereField(FieldPath.documentID(), in: batch)
                .getDocuments()
            for document in snapshot.documents {
                if let profile = try? document.data(as: UserProfile.self) {
                    result[profile.id] = profile
                }
            }
        }
        return result
    }

    func upsert(_ profile: UserProfile) async throws {
        guard isValidFirestoreDocumentId(profile.id) else {
            throw UserProfileError.invalidUserId
        }
        let data = try Firestore.Encoder().encode(profile)
        let document = db.collection("users").document(profile.id)
        _ = try await db.runTransaction { transaction, errorPointer in
            do {
                let existing = try transaction.getDocument(document)
                let update = Self.preservingCreationTimestamp(data, existing: existing.data())
                transaction.setData(update, forDocument: document)
            } catch { errorPointer?.pointee = error as NSError }
            return nil
        }
    }

    // Date round-tripping can change nanoseconds; rules require this timestamp to be immutable.
    nonisolated static func preservingCreationTimestamp(
        _ encoded: [String: Any], existing: [String: Any]?
    ) -> [String: Any] {
        var data = encoded
        if let createdAt = existing?["createdAt"] { data["createdAt"] = createdAt }
        return data
    }

    func search(usernamePrefix prefix: String, limit: Int) async throws -> [UserProfile] {
        guard !prefix.isEmpty else { return [] }
        // Single-field range query; Firestore indexes `username` automatically.
        let snapshot = try await db
            .collection("users")
            .whereField("username", isGreaterThanOrEqualTo: prefix)
            .whereField("username", isLessThan: prefix + "\u{f8ff}")
            .order(by: "username")
            .limit(to: limit)
            .getDocuments()
        return snapshot.documents.compactMap { try? $0.data(as: UserProfile.self) }
    }

    func fetchRecent(limit: Int) async throws -> [UserProfile] {
        guard limit > 0 else { return [] }
        let snapshot = try await db
            .collection("users")
            .order(by: "createdAt", descending: true)
            .limit(to: limit)
            .getDocuments()
        return snapshot.documents.compactMap { try? $0.data(as: UserProfile.self) }
    }
}

final class DemoUserProfileFunctions: UserProfileFunctions {
    private let defaults: UserDefaults
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    private static let seededProfiles: [String: UserProfile] = {
        let baseDate = Date(timeIntervalSince1970: 1_790_000_000)
        let entries: [(id: String, username: String, displayName: String)] = [
            ("jane", "jane", "Jane"),
            ("alex", "alex", "Alex"),
            ("riley", "riley", "Riley"),
            ("sam", "sam", "Sam"),
            ("jordan", "jordan", "Jordan"),
            ("lee", "lee", "Lee"),
            ("preview_user", "preview_user", "Preview User"),
            ("user38483", "user38483", "User 38483"),
            ("dressed_demo", "dressed_demo", "Dressed Demo")
        ]
        var dict: [String: UserProfile] = [:]
        for entry in entries {
            dict[entry.id] = UserProfile(
                id: entry.id,
                schemaVersion: 1,
                username: entry.username,
                displayName: entry.displayName,
                avatarPath: nil,
                createdAt: baseDate,
                updatedAt: baseDate
            )
        }
        return dict
    }()

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func fetch(userId: String) async throws -> UserProfile? {
        try Task.checkCancellation()
        guard isValidFirestoreDocumentId(userId) else { return nil }
        if let data = defaults.data(forKey: storageKey(for: userId)),
           let stored = try? decoder.decode(UserProfile.self, from: data) {
            return stored
        }
        return Self.seededProfiles[userId]
    }

    func fetch(userIds: [String]) async throws -> [String: UserProfile] {
        try Task.checkCancellation()
        var result: [String: UserProfile] = [:]
        for userId in Set(userIds) where isValidFirestoreDocumentId(userId) {
            if let profile = try await fetch(userId: userId) {
                result[userId] = profile
            }
        }
        return result
    }

    func upsert(_ profile: UserProfile) async throws {
        try Task.checkCancellation()
        guard isValidFirestoreDocumentId(profile.id) else {
            throw UserProfileError.invalidUserId
        }
        let data = try encoder.encode(profile)
        defaults.set(data, forKey: storageKey(for: profile.id))
    }

    func search(usernamePrefix prefix: String, limit: Int) async throws -> [UserProfile] {
        try Task.checkCancellation()
        guard !prefix.isEmpty else { return [] }
        var all = Self.seededProfiles
        for id in all.keys {
            if let stored = try await fetch(userId: id) { all[id] = stored }
        }
        return all.values
            .filter { $0.username.hasPrefix(prefix) }
            .sorted { $0.username < $1.username }
            .prefix(limit)
            .map { $0 }
    }

    func fetchRecent(limit: Int) async throws -> [UserProfile] {
        try Task.checkCancellation()
        guard limit > 0 else { return [] }
        var all = Self.seededProfiles
        for id in all.keys {
            if let stored = try await fetch(userId: id) { all[id] = stored }
        }
        return all.values
            .sorted { $0.username < $1.username }
            .prefix(limit)
            .map { $0 }
    }

    private func storageKey(for userId: String) -> String {
        "demoUserProfile.\(userId)"
    }
}

extension DiscoveryPostSource {
    static var currentUserProfiles: any UserProfileFunctions {
        if isDemo { return DemoUserProfileFunctions() }
        return FirebaseUserProfileFunctions()
    }
}

@MainActor
final class UserProfileStore: ObservableObject {
    @Published private(set) var profiles: [String: UserProfile] = [:]
    private let service: any UserProfileFunctions
    private let photos: any ProfilePhotoFunctions

    init(service: any UserProfileFunctions, photos: (any ProfilePhotoFunctions)? = nil) {
        self.service = service
        self.photos = photos ?? FirebaseProfilePhotoFunctions()
    }

    func profile(for userId: String) -> UserProfile? {
        profiles[userId]
    }

    func handle(for userId: String) -> String {
        if let username = profiles[userId]?.username, !username.isEmpty {
            return "@\(username)"
        }
        return "@\(userId)"
    }

    func displayName(for userId: String) -> String {
        if let name = profiles[userId]?.displayName, !name.isEmpty {
            return name
        }
        return userId
    }

    /// People whose username starts with the typed text; found profiles are cached for handles elsewhere.
    func searchPeople(matching query: String, limit: Int = 6) async throws -> [UserProfile] {
        guard let prefix = UserSearchQuery.usernamePrefix(from: query) else { return [] }
        let found = try await service.search(usernamePrefix: prefix, limit: limit)
        for profile in found { profiles[profile.id] = profile }
        return found
    }

    func suggestedPeople(excluding excludedIds: Set<String>, limit: Int = 6) async throws -> [UserProfile] {
        guard limit > 0 else { return [] }
        let fetchLimit = min(40, limit + excludedIds.count + 6)
        let recent = try await service.fetchRecent(limit: fetchLimit)
        for profile in recent { profiles[profile.id] = profile }
        return Array(recent.filter { !excludedIds.contains($0.id) }.prefix(limit))
    }

    func loadIfNeeded(userIds: [String]) async {
        let missing = Array(Set(userIds.filter {
            isValidFirestoreDocumentId($0) && profiles[$0] == nil
        }))
        guard !missing.isEmpty else { return }
        do {
            let fetched = try await service.fetch(userIds: missing)
            guard !Task.isCancelled else { return }
            for (id, profile) in fetched {
                profiles[id] = profile
            }
        } catch {
            return
        }
    }

    func ensureOwnProfile(userId: String, accountName: String?) async {
        guard isValidFirestoreDocumentId(userId) else { return }
        do {
            if let existing = try await service.fetch(userId: userId) {
                guard !Task.isCancelled else { return }
                profiles[userId] = existing
                return
            }
            let now = Date()
            let sanitizedDisplayName = Self.sanitizeDisplayName(accountName, fallbackUserId: userId)
            let sanitizedUsername = Self.sanitizeUsername(accountName, fallbackUserId: userId)
            let created = UserProfile(
                id: userId,
                schemaVersion: 1,
                username: sanitizedUsername,
                displayName: sanitizedDisplayName,
                avatarPath: nil,
                createdAt: now,
                updatedAt: now
            )
            try await service.upsert(created)
            guard !Task.isCancelled else { return }
            profiles[userId] = created
        } catch {
            return
        }
    }

    func saveOwnProfile(userId: String, username: String, displayName: String, photoJPEG: Data? = nil) async throws {
        guard isValidFirestoreDocumentId(userId) else {
            throw UserProfileError.invalidUserId
        }
        let normalizedUsername = username.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard Self.isValidUsername(normalizedUsername) else {
            throw UserProfileError.invalidUsername
        }
        let normalizedDisplayName = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedDisplayName.isEmpty, normalizedDisplayName.count <= 50 else {
            throw UserProfileError.invalidDisplayName
        }

        let existing: UserProfile?
        if let cached = profiles[userId] {
            existing = cached
        } else {
            let fetched = try await service.fetch(userId: userId)
            existing = fetched ?? profiles[userId]
        }
        var uploadedPath: String?
        if let photoJPEG {
            uploadedPath = try await photos.upload(photoJPEG, ownerId: userId, photoId: UUID().uuidString)
        }
        let now = Date()
        let updated = UserProfile(
            id: userId,
            schemaVersion: 1,
            username: normalizedUsername,
            displayName: normalizedDisplayName,
            avatarPath: uploadedPath ?? existing?.avatarPath,
            createdAt: existing?.createdAt ?? now,
            updatedAt: now
        )
        do {
            try Task.checkCancellation()
            try await service.upsert(updated)
        } catch {
            if let uploadedPath { try? await photos.delete(path: uploadedPath) }
            throw error
        }
        profiles[userId] = updated
        if let uploadedPath, let oldPath = existing?.avatarPath, oldPath != uploadedPath {
            try? await photos.delete(path: oldPath)
        }
    }

    static func isValidUsername(_ username: String) -> Bool {
        guard username.count >= 2, username.count <= 30 else { return false }
        return username.unicodeScalars.allSatisfy { scalar in
            (scalar >= "a" && scalar <= "z")
                || (scalar >= "0" && scalar <= "9")
                || scalar == "."
                || scalar == "_"
        }
    }

    private static func sanitizeUsername(_ accountName: String?, fallbackUserId: String) -> String {
        let seed = (accountName?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
            ? accountName!
            : fallbackUserId
        let filtered = seed.lowercased().unicodeScalars.compactMap { scalar -> Character? in
            if (scalar >= "a" && scalar <= "z")
                || (scalar >= "0" && scalar <= "9")
                || scalar == "."
                || scalar == "_" {
                return Character(scalar)
            }
            if scalar == " " || scalar == "-" {
                return "_"
            }
            return nil
        }
        var candidate = String(filtered.prefix(30))
        if candidate.count < 2 {
            let fallback = fallbackUserId.lowercased().unicodeScalars.compactMap { scalar -> Character? in
                if (scalar >= "a" && scalar <= "z")
                    || (scalar >= "0" && scalar <= "9")
                    || scalar == "."
                    || scalar == "_" {
                    return Character(scalar)
                }
                return nil
            }
            candidate = String(fallback.prefix(30))
        }
        if candidate.count < 2 {
            candidate = "user_\(candidate)"
        }
        return String(candidate.prefix(30))
    }

    private static func sanitizeDisplayName(_ accountName: String?, fallbackUserId: String) -> String {
        let trimmedAccount = accountName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !trimmedAccount.isEmpty {
            return String(trimmedAccount.prefix(50))
        }
        let trimmedId = fallbackUserId.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedId.isEmpty {
            return String(trimmedId.prefix(50))
        }
        return "Dressed User"
    }
}
