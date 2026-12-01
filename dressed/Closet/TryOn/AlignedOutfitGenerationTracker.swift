import Foundation
import Observation

/// Tracks in-flight on-demand aligned-outfit cache renders (parallel combos).
@MainActor
@Observable
final class AlignedOutfitGenerationTracker {
    private static var instances: [String: AlignedOutfitGenerationTracker] = [:]

    static func shared(for ownerId: String) -> AlignedOutfitGenerationTracker {
        let key = ownerId.trimmingCharacters(in: .whitespacesAndNewlines)
        if let existing = instances[key] { return existing }
        let created = AlignedOutfitGenerationTracker()
        instances[key] = created
        return created
    }

    static func comboKey(_ garmentIds: [String]) -> String {
        Array(Set(garmentIds)).sorted().joined(separator: ",")
    }

    private(set) var activeComboKeys: Set<String> = []

    private init() {}

    func begin(garmentIds: [String]) {
        let key = Self.comboKey(garmentIds)
        guard !key.isEmpty else { return }
        activeComboKeys.insert(key)
    }

    func end(garmentIds: [String]) {
        activeComboKeys.remove(Self.comboKey(garmentIds))
    }

    func isGenerating(garmentIds: [String]) -> Bool {
        activeComboKeys.contains(Self.comboKey(garmentIds))
    }

    var isGeneratingAny: Bool { !activeComboKeys.isEmpty }
}

extension Notification.Name {
    static let alignedOutfitCacheReady = Notification.Name("AlignedOutfitCacheReady")
}