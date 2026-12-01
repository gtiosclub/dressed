import Foundation

/// Builds worn-outfit garment-id sets that include a newly saved closet piece.
enum OutfitCombinationPlanner {
    /// Cartesian product of body slots, capped — not every subset of the closet.
    /// IDs currently worn on the avatar (try-on draft), when available.
    static func combinationsIncluding(
        newItem: ClothingItem,
        closet: [ClothingItem],
        wornGarmentIds: [String]? = nil,
        maxCombos: Int = TryOnVersions.outfitPrefetchMaxCombos
    ) -> [[String]] {
        guard let anchorSlot = TryOnBodySlot.slot(for: newItem) else { return [] }
        var overrides: [TryOnBodySlot: [ClothingItem]] = [anchorSlot: [newItem]]
        let raw = enumerateSlotCombos(closet: closet, excludingItemID: nil, slotOverrides: overrides)
        return prioritize(
            raw,
            closet: closet,
            wornGarmentIds: wornGarmentIds,
            anchorItem: newItem,
            maxCombos: maxCombos
        )
    }

    /// Backfill: all slot combos sorted like avatar-worn first (no anchor piece).
    static func combinationsPrioritizingWorn(
        closet: [ClothingItem],
        wornGarmentIds: [String]?,
        maxCombos: Int = TryOnVersions.outfitBackfillMaxCombos
    ) -> [[String]] {
        let raw = enumerateSlotCombos(closet: closet, excludingItemID: nil, slotOverrides: nil)
        return prioritize(
            raw,
            closet: closet,
            wornGarmentIds: wornGarmentIds,
            anchorItem: nil,
            maxCombos: maxCombos
        )
    }

    /// One small pass per existing piece (avatar-worn combos first within each pass).
    static func combinationsForExistingPieces(
        closet: [ClothingItem],
        wornGarmentIds: [String]?,
        maxCombosPerPiece: Int = 6,
        maxTotal: Int = TryOnVersions.outfitBackfillMaxCombos
    ) -> [[String]] {
        var seen = Set<String>()
        var results: [[String]] = []
        for item in closet.sorted(by: { $0.createdAt > $1.createdAt }) {
            guard results.count < maxTotal else { break }
            let batch = combinationsIncluding(
                newItem: item,
                closet: closet,
                wornGarmentIds: wornGarmentIds,
                maxCombos: maxCombosPerPiece
            )
            for combo in batch {
                let key = combo.sorted().joined(separator: ",")
                guard seen.insert(key).inserted else { continue }
                results.append(combo)
                if results.count >= maxTotal { break }
            }
        }
        return results
    }

    private static func enumerateSlotCombos(
        closet: [ClothingItem],
        excludingItemID: String?,
        slotOverrides: [TryOnBodySlot: [ClothingItem]]?
    ) -> [[String]] {
        let others = closet.filter { $0.id != excludingItemID }
        var pools: [TryOnBodySlot: [ClothingItem]] = [:]
        for slot in TryOnBodySlot.allCases {
            if let override = slotOverrides?[slot] {
                pools[slot] = override
                continue
            }
            var candidates = others.filter { TryOnBodySlot.slot(for: $0) == slot }
            if candidates.isEmpty { continue }
            candidates.sort { $0.createdAt > $1.createdAt }
            pools[slot] = candidates
        }
        for (slot, items) in slotOverrides ?? [:] {
            pools[slot] = items
        }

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
        return results
    }

    private static func prioritize(
        _ raw: [[String]],
        closet: [ClothingItem],
        wornGarmentIds: [String]?,
        anchorItem: ClothingItem?,
        maxCombos: Int
    ) -> [[String]] {
        let byID = Dictionary(uniqueKeysWithValues: closet.map { ($0.id, $0) })
        let referenceIds = referenceWornSet(
            closet: closet,
            wornGarmentIds: wornGarmentIds,
            anchorItem: anchorItem
        )
        let sorted = raw.sorted { lhs, rhs in
            sortRank(lhs, referenceIds: referenceIds, byID: byID)
                < sortRank(rhs, referenceIds: referenceIds, byID: byID)
        }
        return Array(sorted.prefix(maxCombos))
    }

    /// Avatar-worn pieces; optional anchor replaces that slot (new upload).
    private static func referenceWornSet(
        closet: [ClothingItem],
        wornGarmentIds: [String]?,
        anchorItem: ClothingItem?
    ) -> Set<String> {
        if let anchor = anchorItem, let anchorSlot = TryOnBodySlot.slot(for: anchor) {
            if let wornGarmentIds, !wornGarmentIds.isEmpty {
                var bySlot: [TryOnBodySlot: String] = [:]
                for id in wornGarmentIds where id != anchor.id {
                    guard let item = closet.first(where: { $0.id == id }),
                          let slot = TryOnBodySlot.slot(for: item) else { continue }
                    bySlot[slot] = id
                }
                bySlot[anchorSlot] = anchor.id
                if bySlot.count >= 2 { return Set(bySlot.values) }
            }
            var ids = OutfitDefaults.defaultWorn(from: closet).values.map(\.id)
            ids.append(anchor.id)
            return Set(ids)
        }
        if let wornGarmentIds, wornGarmentIds.count >= 2 {
            return Set(wornGarmentIds)
        }
        return Set(OutfitDefaults.defaultWorn(from: closet).values.map(\.id))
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