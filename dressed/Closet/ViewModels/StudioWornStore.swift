import Foundation

/// Persists avatar-studio clothing picks per account (same Application Support tree as the closet).
enum StudioWornStore {
    private struct SavedWorn: Codable {
        var schemaVersion: Int
        var itemIdsByCategory: [String: String]
    }

    static func load(ownerId: String, closet: [ClothingItem]) -> [ClothingCategory: ClothingItem] {
        let url = file(for: ownerId)
        guard let data = try? Data(contentsOf: url),
              let saved = try? JSONDecoder().decode(SavedWorn.self, from: data) else {
            return [:]
        }
        let byID = Dictionary(uniqueKeysWithValues: closet.map { ($0.id, $0) })
        var worn: [ClothingCategory: ClothingItem] = [:]
        for (raw, id) in saved.itemIdsByCategory {
            guard let category = ClothingCategory(rawValue: raw),
                  let item = byID[id] else { continue }
            worn[category] = item
        }
        return worn
    }

    static func save(_ worn: [ClothingCategory: ClothingItem], ownerId: String) {
        let url = file(for: ownerId)
        let directory = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let itemIdsByCategory = Dictionary(uniqueKeysWithValues: worn.map { ($0.key.rawValue, $0.value.id) })
        let payload = SavedWorn(schemaVersion: 1, itemIdsByCategory: itemIdsByCategory)
        guard let data = try? JSONEncoder().encode(payload) else { return }
        try? data.write(to: url, options: .atomic)
    }

    private static func file(for ownerId: String) -> URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("PrototypeCloset", isDirectory: true)
            .appendingPathComponent(ownerId, isDirectory: true)
            .appendingPathComponent("studio-worn.json")
    }
}