import Foundation

/// Persists avatar-studio clothing picks per account (same Application Support tree as the closet).
enum StudioWornStore {
    private struct SavedWorn: Codable {
        var schemaVersion: Int
        var itemIdsByCategory: [String: String]
        /// When the owner made this pick; nil for starter outfits and files saved before cloud sync.
        var updatedAt: Date?
    }

    static func load(ownerId: String, closet: [ClothingItem]) -> [ClothingCategory: ClothingItem] {
        guard let saved = loadSaved(ownerId: ownerId) else { return [:] }
        let byID = Dictionary(uniqueKeysWithValues: closet.map { ($0.id, $0) })
        var worn: [ClothingCategory: ClothingItem] = [:]
        for (raw, id) in saved.itemIdsByCategory {
            guard let category = ClothingCategory(rawValue: raw),
                  let item = byID[id] else { continue }
            worn[category] = item
        }
        return worn
    }

    static func savedUpdatedAt(ownerId: String) -> Date? {
        loadSaved(ownerId: ownerId)?.updatedAt
    }

    static func save(_ worn: [ClothingCategory: ClothingItem], ownerId: String, updatedAt: Date? = nil) {
        let url = file(for: ownerId)
        let directory = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let itemIdsByCategory = Dictionary(uniqueKeysWithValues: worn.map { ($0.key.rawValue, $0.value.id) })
        let payload = SavedWorn(schemaVersion: 1, itemIdsByCategory: itemIdsByCategory, updatedAt: updatedAt)
        guard let data = try? JSONEncoder().encode(payload) else { return }
        try? data.write(to: url, options: .atomic)
    }

    private static func loadSaved(ownerId: String) -> SavedWorn? {
        guard let data = try? Data(contentsOf: file(for: ownerId)) else { return nil }
        return try? JSONDecoder().decode(SavedWorn.self, from: data)
    }

    private static func file(for ownerId: String) -> URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("PrototypeCloset", isDirectory: true)
            .appendingPathComponent(ownerId, isDirectory: true)
            .appendingPathComponent("studio-worn.json")
    }
}
