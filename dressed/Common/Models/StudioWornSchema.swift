import Foundation

/// The avatar outfit the owner wore most recently, so every signed-in device shows the same look.
/// Firestore `users/{uid}/tryOn/worn`; last write wins by `updatedAt` (the device clock of the pick).
nonisolated struct StudioWornRecord: Codable, Equatable {
    static let documentId = "worn"
    static let currentSchemaVersion = 1

    var schemaVersion: Int
    var ownerId: String
    /// Closet item id keyed by `ClothingCategory.rawValue`.
    var itemIdsByCategory: [String: String]
    var updatedAt: Date

    init(ownerId: String, worn: [ClothingCategory: ClothingItem], updatedAt: Date) {
        schemaVersion = Self.currentSchemaVersion
        self.ownerId = ownerId
        itemIdsByCategory = Dictionary(uniqueKeysWithValues: worn.map { ($0.key.rawValue, $0.value.id) })
        self.updatedAt = updatedAt
    }

    init(ownerId: String, itemIdsByCategory: [String: String], updatedAt: Date) {
        schemaVersion = Self.currentSchemaVersion
        self.ownerId = ownerId
        self.itemIdsByCategory = itemIdsByCategory
        self.updatedAt = updatedAt
    }
}
