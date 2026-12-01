import Foundation

#if DEBUG
/// Ten sample posts from made-up friends, shown in Friends (Debug builds only) while the signed-in
/// account has no real friends' posts and `-seedFriendsFixture` explicitly enables them in a mocked session. They use bundled demo photos, never
/// reach the backend, and disappear as soon as a real followed or own post exists.
enum FriendsSampleFixtures {
    static let idPrefix = "friends_sample_"

    static func isSample(_ post: Post) -> Bool {
        post.id.hasPrefix(idPrefix)
    }

    static let posts: [Post] = {
        let entries: [(author: String, caption: String, items: [(String, ClothingCategory)])] = [
            ("mia.wears", "Layers for the first cold morning.", [("Wool overcoat", .outerwear), ("Straight jeans", .pants)]),
            ("jun_fits", "Simple tee and jeans.", [("Navy tee", .tops), ("Light wash jeans", .pants)]),
            ("olivia.k", "Cardigan weather is back.", [("Chunky cardigan", .tops), ("Wide-leg jeans", .pants)]),
            ("theo_layers", "Olive on olive.", [("Utility jacket", .outerwear), ("Chinos", .pants)]),
            ("sana.style", "Gallery day.", [("Puffer jacket", .outerwear), ("Black trousers", .pants)]),
            ("mia.wears", "Thrifted the whole thing.", [("Vintage blazer", .outerwear), ("Pleated skirt", .skirts)]),
            ("jun_fits", "Monochrome Monday.", [("Black knit", .tops), ("Black jeans", .pants)]),
            ("olivia.k", "Brunch fit.", [("Linen shirt", .tops), ("Loafers", .shoes)]),
            ("theo_layers", "Rain check.", [("Trench coat", .outerwear), ("Boots", .shoes)]),
            ("sana.style", "Comfiest jeans I own.", [("Oversized hoodie", .tops), ("Barrel jeans", .pants)])
        ]
        let now = Date()
        return entries.enumerated().map { index, entry in
            Post(
                id: "\(idPrefix)\(index)",
                schemaVersion: 1,
                authorId: entry.author,
                caption: entry.caption,
                outfitSnapshot: PublishedOutfitSnapshot(
                    name: entry.caption,
                    items: entry.items.enumerated().map { itemIndex, item in
                        PublishedClothingSnapshot(
                            sourceItemId: "\(idPrefix)\(index)_\(itemIndex)",
                            name: item.0,
                            category: item.1,
                            mediaPath: "",
                            productURL: nil
                        )
                    }
                ),
                mediaPath: "",
                createdAt: now.addingTimeInterval(-Double(index + 1) * 5 * 3600)
            )
        }
    }()
}
#endif
