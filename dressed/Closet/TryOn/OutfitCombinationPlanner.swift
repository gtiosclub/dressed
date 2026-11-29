import Foundation

/// Builds worn-outfit garment-id sets that include a newly saved closet piece.
enum OutfitCombinationPlanner {
    /// Cartesian product of other body slots, capped — not every subset of the closet.
    /// IDs currently worn on the avatar (try-on draft), when available.
    static func combinationsIncluding(
        newItem: ClothingItem,
        closet: [ClothingItem],
        wornGarmentIds: [String]? = nil,
        maxCombos: Int = TryOnVersions.outfitPrefetchMaxCombos
    ) -> [[String]] {
        guard let anchorSlot = TryOnBodySlot.slot(for: newItem) else { return [] }
        let byID = Dictionary(uniqueKeysWithValues: closet.map { ($0.id, $0) })
        let others = closet.filter { $0.id != newItem.id }
        var pools: [TryOnBodySlot: [ClothingItem]] = [:]
        for slot in TryOnBodySlot.allCases {
            var candidates = others.filter { TryOnBodySlot.slot(for: $0) == slot }
            if slot == anchorSlot {
                candidates = [newItem]
            } else if candidates.isEmpty {
                continue
            }
            candidates.sort { $0.createdAt > $1.createdAt }
            pools[slot] = candidates
        }
        pools[anchorSlot] = [newItem]

        let orderedSlots: [TryOnBodySlot] = [.top, .bottom, .shoes, .headwear]
        let activeSlots = orderedSlots.filter { pools[$0]?.isEmpty == false }
        guard activeSlots.count >= 2 else { return [] }

        var results: [[String]] = []
        var seen = Set<String>()
        func walk(_ index: Int, _ picked: [ClothingItem]) {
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

        let referenceIds = referenceWornSet(
            newItem: newItem,
            closet: closet,
            wornGarmentIds: wornGarmentIds
        )
        results.sort { lhs, rhs in
            sortRank(lhs, referenceIds: referenceIds, byID: byID)
                < sortRank(rhs, referenceIds: referenceIds, byID: byID)
        }
        return Array(results.prefix(maxCombos))
    }

    /// Avatar-worn pieces with the saved item in its slot; falls back to closet defaults.
    private static func referenceWornSet(
        newItem: ClothingItem,
        closet: [ClothingItem],
        wornGarmentIds: [String]?
    ) -> Set<String> {
        guard let anchor = TryOnBodySlot.slot(for: newItem) else { return [] }
        if let wornGarmentIds, !wornGarmentIds.isEmpty {
            var bySlot: [TryOnBodySlot: String] = [:]
            for id in wornGarmentIds where id != newItem.id {
                guard let item = closet.first(where: { $0.id == id }),
                      let slot = TryOnBodySlot.slot(for: item) else { continue }
                bySlot[slot] = id
            }
            bySlot[anchor] = newItem.id
            if bySlot.count >= 2 { return Set(bySlot.values) }
        }
        var ids = OutfitDefaults.defaultWorn(from: closet).values.map(\.id)
        ids.append(newItem.id)
        return Set(ids)
    }

    /// Lower sorts first: exact avatar-worn match, then most overlap, then older alternatives.
    private static func sortRank(
        _ combo: [String],
        referenceIds: Set<String>,
        byID: [String: ClothingItem]
    ) -> (Int, Int, TimeInterval) {
        let set = Set(combo)
        let exact = set == referenceIds ? 0 : 1
        let overlapPenalty = -set.intersection(referenceIds).count
        let minCreated = combo.compactMap { byID[$0]?.createdAt.timeIntervalSince1970 }.min() ?? 0
        return (exact, overlapPenalty, minCreated)
    }
}