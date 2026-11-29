import Foundation

/// Builds worn-outfit garment-id sets that include a newly saved closet piece.
enum OutfitCombinationPlanner {
    /// Cartesian product of other body slots, capped — not every subset of the closet.
    static func combinationsIncluding(
        newItem: ClothingItem,
        closet: [ClothingItem],
        maxCombos: Int = TryOnVersions.outfitPrefetchMaxCombos
    ) -> [[String]] {
        guard let anchorSlot = TryOnBodySlot.slot(for: newItem) else { return [] }
        let others = closet.filter { $0.id != newItem.id }
        var pools: [TryOnBodySlot: [ClothingItem]] = [:]
        for slot in TryOnBodySlot.allCases {
            var candidates = others.filter { TryOnBodySlot.slot(for: $0) == slot }
            if slot == anchorSlot {
                candidates = [newItem]
            } else if candidates.isEmpty {
                continue
            }
            pools[slot] = candidates
        }
        pools[anchorSlot] = [newItem]

        let orderedSlots: [TryOnBodySlot] = [.top, .bottom, .shoes, .headwear]
        let activeSlots = orderedSlots.filter { pools[$0]?.isEmpty == false }
        guard activeSlots.count >= 2 else { return [] }

        var results: [[String]] = []
        var seen = Set<String>()
        func walk(_ index: Int, _ picked: [ClothingItem]) {
            guard results.count < maxCombos else { return }
            guard index < activeSlots.count else {
                let ids = picked.map(\.id).sorted()
                let key = ids.joined(separator: ",")
                guard seen.insert(key).inserted else { return }
                results.append(ids)
                return
            }
            let slot = activeSlots[index]
            guard let choices = pools[slot] else {
                walk(index + 1, picked)
                return
            }
            for item in choices {
                walk(index + 1, picked + [item])
            }
        }
        walk(0, [])

        // Prefer the default outfit shape first when it includes the new item.
        let defaultIds = OutfitDefaults.defaultWorn(from: closet).values.map(\.id)
        results.sort { lhs, rhs in
            let lDefault = Set(lhs) == Set(defaultIds + [newItem.id]) || Set(lhs).isSubset(of: Set(defaultIds + [newItem.id]))
            let rDefault = Set(rhs) == Set(defaultIds + [newItem.id]) || Set(rhs).isSubset(of: Set(defaultIds + [newItem.id]))
            if lDefault != rDefault { return lDefault }
            return lhs.count < rhs.count
        }
        return Array(results.prefix(maxCombos))
    }
}